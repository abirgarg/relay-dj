import AppKit
import ApplicationServices

// Echo, Flanger and Gate from djay's FX tab, one of each on every deck. They
// are free, and their controls exist only while djay's FX bar is open. A slot
// counts only after djay itself names the effect in it ("Echo, FX 1, Deck 2");
// the menu's "FX 1 Assignment" lists what the effect plays on (Deck, Drums …),
// not which effect it is.
//
// Effects are decoration. One that doesn't answer is skipped and put back; it
// never stops the music. See docs/aspects/songfx.md.

enum DeckEffect: String, CaseIterable {
    case echo, flanger, gate

    var label: String { rawValue.capitalized }
    /// The divisions Relay uses, in beats. The flanger has none.
    var rates: [Double] {
        switch self {
        case .echo: return [0.25, 0.5, 0.75, 1]
        case .gate: return [0.25, 0.5, 1]
        case .flanger: return []
        }
    }
    /// The nearest position that djay's 5 % steps can reach from where the
    /// owner left a slider, so that the way back is exact.
    static func reachable(_ target: Double, from original: Double) -> Double {
        var steps = ((target - original) / 0.05).rounded()
        while original + steps * 0.05 < -0.0001 { steps += 1 }
        while original + steps * 0.05 > 1.0001 { steps -= 1 }
        return min(1, max(0, original + steps * 0.05))
    }
}

struct SongFXState {
    fileprivate struct Use {
        let slot: Int
        let wet: Double                       // the owner's settings, to put back
        let parameter: Double
        let rate: Double?
        var goal: [SongFXParameter: Double]   // where Relay last sent the sliders
        var on = false
        var dropped = false                   // skipped; only switched off and put back
        var offAt: ContinuousClock.Instant?
    }
    fileprivate var slots = [[DeckEffect: Int]](repeating: [:], count: 2)
    fileprivate var uses = [[DeckEffect: Use]](repeating: [:], count: 2)
    fileprivate var misses = [[DeckEffect: Int]](repeating: [:], count: 2)
    fileprivate var openedBar = false
    fileprivate var prepared = false
    /// An effect is switched on. Occupied: its settings aren't back yet.
    var active: Bool { uses.contains { $0.values.contains(where: \.on) } }
    var occupied: Bool { uses.contains { !$0.isEmpty } }
}

private struct EffectSkip: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

private extension DjayControls {
    /// djay's FX bar switch: one of exactly four view switches in the toolbar.
    func fxBar() -> (switch: AXUIElement, open: Bool, othersClosed: Bool)? {
        let roots = elements(link.window, "AXChildren")
        let toolbars = (roots + roots.filter { axText($0, "AXRole") == "AXGroup" }.flatMap { elements($0, "AXChildren") })
            .filter { axText($0, "AXRole") == "AXToolbar" }
        let groups = toolbars.flatMap { elements($0, "AXChildren") }.map { elements($0, "AXChildren") }
            .filter { $0.contains { axText($0, "AXHelp") == "FX Bar" } }
        guard groups.count == 1, let items = groups.first, items.count == 4,
              items.allSatisfy({ axText($0, "AXRole") == "AXCheckBox" && axText($0, "AXSubrole") == "AXToggle" }) else { return nil }
        let bars = items.filter { axText($0, "AXHelp") == "FX Bar" }
        let state = bars.first.map { axText($0, "AXValue") }
        guard bars.count == 1, let bar = bars.first, let state, ["0", "1"].contains(state) else { return nil }
        let others = items.filter { !CFEqual($0, bar) }.allSatisfy { axText($0, "AXValue") == "0" }
        return (bar, state == "1", others)
    }
}

extension Engine {
    // MARK: Readings

    func songFXValue(_ deck: Int, slot: Int, parameter: SongFXParameter) -> Double? {
        guard let djay, let v = Parse.percent(djay.value(djay.deckName(Self.fxSlider(parameter, slot), deck))),
              (0...1).contains(v) else { return nil }
        return v
    }

    func stepSongFX(_ deck: Int, slot: Int, parameter: SongFXParameter, up: Bool) throws {
        guard let djay, songFXState.uses[deck].values.contains(where: { $0.slot == slot }) else {
            throw EffectSkip(reason: "not set up")
        }
        try djay.step(djay.deckName(Self.fxSlider(parameter, slot), deck), up: up)
    }

    private static func fxSlider(_ parameter: SongFXParameter, _ slot: Int) -> String {
        parameter == .wetDry ? "Wet/dry, FX \(slot)" : "Parameter, FX \(slot)"
    }
    private func effectOn(_ deck: Int, _ slot: Int) -> Bool? { djay?.toggleState("Enabled, FX \(slot)", deck) }
    private func effectRate(_ deck: Int, _ slot: Int) -> Double? {
        djay.flatMap { Parse.beats($0.value($0.deckName("FX \(slot) Parameter", deck))) }
    }
    private func readable(_ effect: DeckEffect, _ deck: Int, _ slot: Int) -> Bool {
        songFXValue(deck, slot: slot, parameter: .wetDry) != nil && songFXValue(deck, slot: slot, parameter: .parameter) != nil &&
            (effect.rates.isEmpty || effectRate(deck, slot) != nil)
    }

    /// The effects that may be used on this deck right now: proven, switched
    /// off, readable, and not left alone after two misses.
    func songFXCapabilities(_ deck: Int) -> [String: Bool] {
        var ready = Dictionary(uniqueKeysWithValues: DeckEffect.allCases.map { ($0.rawValue, false) })
        guard options.fx, !songFXState.slots[deck].isEmpty, songFXState.uses[deck].isEmpty, let djay,
              djay.fxBar()?.open == true else { return ready }
        for (effect, slot) in songFXState.slots[deck] where (songFXState.misses[deck][effect] ?? 0) < 2 {
            ready[effect.rawValue] = effectOn(deck, slot) == false && readable(effect, deck, slot)
        }
        return ready
    }

    // MARK: Set-up

    /// Once per set, while the first song plays alone: opens djay's FX bar and
    /// proves each free effect by name. A missing bar only means no effects.
    func prepareEffects() async throws {
        guard options.fx, !songFXState.prepared, let djay, let link else { return }
        songFXState.prepared = true
        do {
            try await link.recoveringWindow {}
            guard let bar = djay.fxBar() else { throw EffectSkip(reason: "djay's FX bar isn't reachable") }
            if !bar.open {
                // Opening it would close another panel that the owner is using.
                guard bar.othersClosed else { throw EffectSkip(reason: "another djay panel is open") }
                try link.perform(bar.switch, "AXPress")
                songFXState.openedBar = true
            }
            let wanted = (0...1).flatMap { deck in DeckEffect.allCases.map { (deck, $0) } }
            func listed(_ effect: DeckEffect, _ deck: Int) -> [Int] {
                let names = djay.indexedElements()
                return (1...3).filter { names[djay.deckName("\(effect.label), FX \($0)", deck)] != nil }
            }
            let began = ContinuousClock.now
            repeat {
                try await link.wait(0.2)
                djay.rescan()
            } while seconds(since: began) < 2.5 && !wanted.allSatisfy { !listed($0.1, $0.0).isEmpty }
            for (deck, effect) in wanted {
                let found = listed(effect, deck)
                guard found.count == 1, let slot = found.first, effectOn(deck, slot) == false, readable(effect, deck, slot),
                      djay.menuChecked(["Deck \(deck + 1)", "FX", "FX \(slot) Assignment", "Deck"]) == true else {
                    evidence?.feature("fx.\(effect.rawValue)", deck, "unavailable")
                    continue
                }
                songFXState.slots[deck][effect] = slot
                evidence?.feature("fx.\(effect.rawValue)", deck, "ready")
            }
            let count = songFXState.slots.map(\.count).reduce(0, +)
            evidence?.extra["effectsReady"] = count
            note(count == 0 ? "No free djay effect could be confirmed" : "\(count) djay effects ready")
        } catch {
            if mustStop(error) { throw error }
            evidence?.extra["effectsReady"] = 0
            note("Effects stay off · \(error.localizedDescription)")
        }
    }

    /// The last clean-up step, because djay redraws its window.
    func closeEffectsBar() async {
        guard songFXState.openedBar, flowState.hasControl, let link, !link.cancelled, let djay else { return }
        songFXState.openedBar = false
        guard let bar = djay.fxBar(), bar.open else { return }
        do {
            try link.perform(bar.switch, "AXPress")
            try await link.wait(0.3)
        } catch { note("djay's FX bar stays open.") }
    }

    // MARK: Steps

    /// After a takeover, Release or a cancelled set nothing may be swallowed.
    private func mustStop(_ error: Error) -> Bool {
        error is CancellationError || Task.isCancelled || !flowState.hasControl || link?.cancelled != false
    }

    /// `fx.set {effect, wet, rate|param}` · `fx.on` · `fx.ramp {lane: wet|param,
    /// to, beats, curve}` · `fx.rate {rate}` · `fx.off`, each with `effect`.
    func performSongFX(_ step: MoveStep, _ ctx: StepContext) async throws {
        guard step.deck == "out", let effect = DeckEffect(rawValue: step.strings["effect"] ?? "") else {
            throw BridgeIssue("Invalid effect step.")
        }
        let deck = ctx.from
        do {
            switch step.action {
            case "fx.set":
                try setUp(effect, deck, wet: step.options["wet"], parameter: step.options["param"])
                if let rate = step.options["rate"] { try await setRate(effect, deck, to: rate) }
            case "fx.on": try await switchOn(effect, deck)
            case "fx.ramp":
                guard var use = songFXState.uses[deck][effect], use.on, !use.dropped else { return }
                guard let parameter: SongFXParameter = ["wet": .wetDry, "param": .parameter][step.strings["lane"] ?? ""],
                      let to = step.options["to"], let beats = step.options["beats"], beats > 0,
                      let curve = Curve(rawValue: step.strings["curve"] ?? "sCurve") else { throw EffectSkip(reason: "invalid sweep") }
                let goal = DeckEffect.reachable(to, from: parameter == .wetDry ? use.wet : use.parameter)
                use.goal[parameter] = goal
                songFXState.uses[deck][effect] = use
                ramp(.songFX(deck, use.slot, parameter), to: goal, beats: beats, beat: ctx.beat, curve: curve)
            case "fx.rate":
                guard let use = songFXState.uses[deck][effect], use.on, !use.dropped else { return }
                try await setRate(effect, deck, to: step.options["rate"] ?? 0)
            case "fx.off": try await switchOff(effect, deck)
            default: throw BridgeIssue("Unknown effect step \(step.action).")
            }
        } catch {
            if mustStop(error) { throw error }
            drop(effect, deck, error)
        }
    }

    /// Called by the automation loop when a wet or parameter sweep is lost.
    func songFXLaneLost(_ deck: Int, slot: Int, _ error: Error) {
        guard let effect = songFXState.uses[deck].first(where: { $0.value.slot == slot })?.key else { return }
        drop(effect, deck, error)
    }

    private func drop(_ effect: DeckEffect, _ deck: Int, _ error: Error) {
        songFXState.misses[deck][effect, default: 0] += 1
        songFXState.uses[deck][effect]?.dropped = true
        let reason = (error as? EffectSkip)?.reason ?? "no answer from djay"
        evidence?.feature("fx.\(effect.rawValue)", deck, "skipped · \(reason)")
        note("\(effect.label) on deck \(deck + 1) skipped · \(reason)")
    }

    private func setUp(_ effect: DeckEffect, _ deck: Int, wet: Double?, parameter: Double?) throws {
        guard options.fx, let slot = songFXState.slots[deck][effect], songFXState.uses[deck][effect] == nil,
              effectOn(deck, slot) == false, let wet, (0...1).contains(wet), parameter.map({ (0...1).contains($0) }) ?? true,
              let wetNow = songFXValue(deck, slot: slot, parameter: .wetDry),
              let parameterNow = songFXValue(deck, slot: slot, parameter: .parameter) else { throw EffectSkip(reason: "not free") }
        let rate = effect.rates.isEmpty ? nil : effectRate(deck, slot)
        guard effect.rates.isEmpty || rate != nil else { throw EffectSkip(reason: "division unreadable") }
        var goal: [SongFXParameter: Double] = [.wetDry: DeckEffect.reachable(wet, from: wetNow)]
        if let parameter { goal[.parameter] = DeckEffect.reachable(parameter, from: parameterNow) }
        songFXState.uses[deck][effect] = SongFXState.Use(slot: slot, wet: wetNow, parameter: parameterNow, rate: rate, goal: goal)
        // Silent until it is switched on: the sliders only have to arrive in time.
        for (p, value) in goal { glide(deck, slot, p, to: value) }
    }

    private func glide(_ deck: Int, _ slot: Int, _ parameter: SongFXParameter, to value: Double) {
        let lane = Lane.songFX(deck, slot, parameter)
        automation.quantum[lane.kind] = 0.05
        ramp(lane, to: value, seconds: 0.25, curve: .linear)
    }

    /// djay's minus and plus buttons walk its own list of divisions.
    private func setRate(_ effect: DeckEffect, _ deck: Int, to goal: Double) async throws {
        guard let djay, let link, let slot = songFXState.uses[deck][effect]?.slot else { return }
        for _ in 0..<8 {
            guard let now = effectRate(deck, slot) else { throw EffectSkip(reason: "division unreadable") }
            if now == goal { return }
            try djay.press(djay.deckName("FX \(slot) Parameter \(now > goal ? "minus" : "plus")", deck))
            let began = ContinuousClock.now
            while effectRate(deck, slot) == now {
                guard seconds(since: began) < 0.3 else { throw EffectSkip(reason: "division didn't change") }
                try await link.wait(0.008)
            }
        }
        throw EffectSkip(reason: "division out of reach")
    }

    private func switchOn(_ effect: DeckEffect, _ deck: Int) async throws {
        guard let use = songFXState.uses[deck][effect], !use.on, !use.dropped else { return }
        for (parameter, goal) in use.goal {
            guard !rampActive(.songFX(deck, use.slot, parameter)),
                  let now = songFXValue(deck, slot: use.slot, parameter: parameter), abs(now - goal) < 0.001 else {
                throw EffectSkip(reason: "not set in time")
            }
        }
        guard effectOn(deck, use.slot) == false else { throw EffectSkip(reason: "already in use") }
        songFXState.uses[deck][effect]?.on = true       // ours from the press on, whatever the display says
        try await pressSwitch(deck, use.slot, until: true)
        evidence?.feature("fx.\(effect.rawValue)", deck, "on")
    }

    /// One press, then the reading. A press that djay lost may be repeated.
    private func pressSwitch(_ deck: Int, _ slot: Int, until want: Bool) async throws {
        guard let djay, let link else { throw CancellationError() }
        for _ in 0..<2 {
            try djay.press(djay.deckName("Enabled, FX \(slot)", deck))
            let began = ContinuousClock.now
            while seconds(since: began) < 0.25 {
                if effectOn(deck, slot) == want { return }
                try await link.wait(0.008)
            }
            // A second press on an unread switch could undo the first one.
            guard effectOn(deck, slot) == !want else { break }
        }
        throw EffectSkip(reason: "switch didn't answer")
    }

    private func switchOff(_ effect: DeckEffect, _ deck: Int) async throws {
        guard let use = songFXState.uses[deck][effect], use.on, let djay, let link else { return }
        for p in [SongFXParameter.wetDry, .parameter] { automation.ramps[.songFX(deck, use.slot, p)] = nil }
        if effectOn(deck, use.slot) != false {
            do { try await pressSwitch(deck, use.slot, until: false) } catch {
                if mustStop(error) { throw error }
                // djay's menu has the same switch, also when the bar is closed.
                let path = ["Deck \(deck + 1)", "FX", "FX \(use.slot) Enabled"]
                if djay.menuChecked(path) == true { try djay.menu(path) }
                try await link.wait(0.1)
                guard djay.menuChecked(path) == false else { throw EffectSkip(reason: "still on") }
            }
        }
        songFXState.uses[deck][effect]?.on = false
        songFXState.uses[deck][effect]?.offAt = .now
        evidence?.feature("fx.\(effect.rawValue)", deck, "off")
    }

    // MARK: Putting back

    /// Switches Relay's effects off and returns every setting to where the
    /// owner had it.
    func tidySongFX(_ deck: Int) async {
        for effect in DeckEffect.allCases {
            guard flowState.hasControl, let link, !link.cancelled, let use = songFXState.uses[deck][effect] else { continue }
            do {
                try await switchOff(effect, deck)
                // An echo rings on for a few beats after it is switched off.
                if effect == .echo, let off = songFXState.uses[deck][effect]?.offAt {
                    try await link.wait(max(0, 2.6 - seconds(since: off)))
                }
                if let rate = use.rate { try await setRate(effect, deck, to: rate) }
                for (parameter, original) in [(SongFXParameter.wetDry, use.wet), (.parameter, use.parameter)] {
                    // The division buttons already moved the echo and gate parameter back.
                    if parameter == .parameter, !effect.rates.isEmpty { continue }
                    let lane = Lane.songFX(deck, use.slot, parameter)
                    glide(deck, use.slot, parameter, to: original)
                    try await settle(lane, timeout: 1.5)
                    guard let now = songFXValue(deck, slot: use.slot, parameter: parameter), abs(now - original) < 0.001 else {
                        throw EffectSkip(reason: "setting not back")
                    }
                }
                songFXState.uses[deck][effect] = nil
                evidence?.feature("fx.\(effect.rawValue)", deck, "restored")
            } catch {
                // The next mix and the end of the set try again.
                evidence?.feature("fx.\(effect.rawValue)", deck, "settings not back yet")
                note("\(effect.label) on deck \(deck + 1) isn't back to its old setting yet.")
            }
        }
    }

    func cleanUpSongFX() async {
        for deck in 0...1 {
            await tidySongFX(deck)
            for effect in songFXState.uses[deck].keys { evidence?.feature("fx.\(effect.rawValue)", deck, "restore failed") }
        }
    }

    // MARK: Feature check

    /// Live check on two paused decks: every proven effect is set, switched
    /// on, swept, switched off and put back. Silent, because nothing plays.
    func extrasSongFX(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {
        try requirePausedDecks()
        try await prepareEffects()
        for deck in 0...1 {
            for effect in DeckEffect.allCases {
                guard let slot = songFXState.slots[deck][effect] else { continue }
                try await attempt("\(effect.label) on deck \(deck + 1)") {
                    try self.requirePausedDecks()
                    let before = (self.songFXValue(deck, slot: slot, parameter: .wetDry),
                                  self.songFXValue(deck, slot: slot, parameter: .parameter), self.effectRate(deck, slot))
                    do {
                        try self.setUp(effect, deck, wet: 0.5, parameter: effect.rates.isEmpty ? 0.3 : nil)
                        if !effect.rates.isEmpty { try await self.setRate(effect, deck, to: 0.5) }
                        try await self.idle(0.5)
                        try await self.switchOn(effect, deck)
                        if effect.rates.isEmpty {
                            self.glide(deck, slot, .parameter, to: 0.6)
                            try await self.settle(.songFX(deck, slot, .parameter), timeout: 1.5)
                        } else { try await self.setRate(effect, deck, to: 0.25) }
                        try await self.switchOff(effect, deck)
                    } catch {
                        await self.tidySongFX(deck)
                        throw error
                    }
                    await self.tidySongFX(deck)
                    let after = (self.songFXValue(deck, slot: slot, parameter: .wetDry),
                                 self.songFXValue(deck, slot: slot, parameter: .parameter), self.effectRate(deck, slot))
                    guard self.songFXState.uses[deck].isEmpty, before == after, self.effectOn(deck, slot) == false else {
                        throw BridgeIssue("\(effect.label) didn't return to its old setting.")
                    }
                }
            }
        }
        try requirePausedDecks()
    }
}
