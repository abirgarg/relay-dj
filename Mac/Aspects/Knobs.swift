import AppKit

// Only the assignments listed in the djay inventory are eligible. A slot
// number by itself says nothing about the effect the DJ has assigned today.
private enum DeckEffect: String, CaseIterable {
    case echo, flanger, gate

    var slot: Int {
        switch self { case .echo: return 1; case .flanger: return 2; case .gate: return 3 }
    }
    func toggle(_ deck: Int) -> [String] { ["Deck \(deck + 1)", "FX", "FX \(slot) Enabled"] }

    @MainActor
    func status(_ deck: Int, in djay: DjayControls) -> Bool? {
        let assignment = ["Deck \(deck + 1)", "FX", "FX \(slot) Assignment", rawValue.capitalized]
        let path = toggle(deck)
        guard djay.menuChecked(assignment) == true, djay.menuAvailable(assignment),
              djay.menuAvailable(path) else { return nil }
        return djay.menuChecked(path)
    }
}

struct KnobsState {
    fileprivate var original = [Int: Double]()
    fileprivate var target = [Int: Double]()
    fileprivate var effect = [Int: DeckEffect]() // only switches we found off and turned on
}

extension Engine {
    // MARK: Filters

    // Preserve the exact starting position, including non-neutral positions
    // in checks and legacy moves. Never drive a slider to a clipped end stop
    // if that would leave the original outside its 5% increment grid.
    private func startFilter(_ deck: Int, to target: Double, beats: Double, beat: Double, curve: Curve) throws {
        let lane = Lane.filter(deck)
        guard beats.isFinite, beats >= 0, beat.isFinite, beat > 0, (beats * beat).isFinite,
              (0...1).contains(target), let current = laneValue(lane), (0...1).contains(current) else {
            throw BridgeIssue("Invalid or unreadable filter on deck \(deck + 1).")
        }
        let original = knobsState.original[deck] ?? current
        let steps = (target - original) / 0.05
        guard abs(steps - steps.rounded()) < 0.0001 else {
            throw BridgeIssue("The filter target isn't reachable in 5% steps.")
        }
        knobsState.original[deck] = original
        knobsState.target[deck] = target
        filterTouched.insert(deck)
        ramp(lane, to: target, beats: beats, beat: beat, curve: curve)
        guard rampActive(lane) else { throw BridgeIssue("Couldn't start the filter sweep.") }
    }

    private func verifyFilter(_ deck: Int, at target: Double) async throws {
        let lane = Lane.filter(deck)
        guard let original = knobsState.original[deck], !rampActive(lane),
              try await confirmLane(lane, at: target),
              let actual = laneValue(lane), abs(actual - target) < 0.0001 else {
            evidence?.feature("filter", deck, "failed")
            throw BridgeIssue("Couldn't confirm the filter on deck \(deck + 1).")
        }
        if abs(original - actual) < 0.0001 {
            knobsState.original[deck] = nil
            knobsState.target[deck] = nil
            filterTouched.remove(deck)
            evidence?.feature("filter", deck, "restored")
        } else {
            evidence?.feature("filter", deck, "moved")
        }
    }

    // Hook for generic lane.ramp, so cleanup owns the original before the
    // very first tick. Named musical sweeps schedule their own confirmation.
    func performFilterLane(_ step: MoveStep, _ ctx: StepContext) async throws {
        guard step.deck == "in" || step.deck == "out",
              let to = step.options["to"], (0.25...0.75).contains(to),
              let curve = Curve(rawValue: step.strings["curve"] ?? "sCurve") else {
            throw BridgeIssue("Invalid filter sweep.")
        }
        let beats = step.options["beats"] ?? 4
        try startFilter(ctx.deck, to: to, beats: beats, beat: ctx.beat, curve: curve)
        if step.action == "lane.ramp", (step.options["wait"] ?? 0) > 0 {
            try await settle(.filter(ctx.deck), timeout: beats * ctx.beat + 1)
            try await verifyFilter(ctx.deck, at: to)
        }
    }

    func filterStep(_ deck: Int, _ steps: Int) async throws {
        guard steps != 0 else { return }
        guard let before = laneValue(.filter(deck)) else { throw BridgeIssue("Can't read the filter.") }
        let goal = max(0, min(1, before + Double(steps) * 0.05))
        if abs(goal - before) < 0.0001 { return }
        try startFilter(deck, to: goal, beats: 0, beat: 1, curve: .sCurve)
        try await settle(.filter(deck), timeout: 1)
        try await verifyFilter(deck, at: goal)
    }

    func filterReset(_ deck: Int) async throws {
        guard let original = knobsState.original[deck] else { return }
        // An interrupted sweep may still be queued. Cancel only this lane.
        automation.ramps[.filter(deck)] = nil
        try await verifyFilter(deck, at: original)
    }

    // MARK: FX

    func knobCapabilities(_ deck: Int) -> [String: Bool] {
        var available = [String: Bool]()
        for effect in DeckEffect.allCases {
            available[effect.rawValue] = options.fx && djay.flatMap { effect.status(deck, in: $0) } == false
        }
        return available
    }

    // Gate can erase a beat. Brake stops a deck. Require fresh play status
    // and an open incoming channel before either can take sound away.
    private func incomingAudible(_ incoming: Int, fullyAcross: Bool) -> Bool {
        guard let djay, let share = faderToward(incoming), ((fullyAcross ? 1.0 : 0.4)...1).contains(share),
              !rampActive(.volume(incoming)), !rampActive(.gain(incoming)),
              !fullyAcross || !rampActive(.crossfader) else { return false }
        if let fade = automation.ramps[.crossfader], (incoming == 1 ? fade.to : 1 - fade.to) < share { return false }
        let r = djay.read(incoming)
        return r.playKnown && r.playing && (r.remaining ?? 0) > 2 &&
            (r.volume ?? 0) >= 0.5 && (r.gain ?? 0) > 0 &&
            (0.25...0.75).contains(r.filter ?? -1) && r.eq.contains { ($0 ?? 0) > 0.1 }
    }

    // Return false only for an optional accent skipped before a write. Keep
    // ownership through missing readback so guarded cleanup can reconcile it.
    @discardableResult
    private func switchEffect(_ effect: DeckEffect, _ deck: Int, on: Bool, pausedCheck: Bool = false) async throws -> Bool {
        guard let djay, let link else { throw CancellationError() }
        if !on && knobsState.effect[deck] != effect { return false }
        if on && pausedCheck { try requirePausedDecks() }
        let covered = !on || pausedCheck || effect != .gate || incomingAudible(1 - deck, fullyAcross: false)
        let current = effect.status(deck, in: djay)
        if on {
            guard options.fx, covered, knobsState.effect[deck] == nil, current == false else {
                evidence?.feature(effect.rawValue, deck, "skipped")
                return false
            }
            knobsState.effect[deck] = effect
            ownedFX.insert(deck)
        } else if current == nil {
            throw BridgeIssue("Can't verify the assigned effect on deck \(deck + 1).")
        }
        if current != on {
            try djay.menu(effect.toggle(deck))
            let began = ContinuousClock.now
            repeat {
                try await link.wait(0.008)
                try automationTick()
                if djay.menuChecked(effect.toggle(deck)) == on { break }
            } while seconds(since: began) < 0.16
            guard effect.status(deck, in: djay) == on else {
                evidence?.feature(effect.rawValue, deck, "failed")
                throw BridgeIssue("Couldn't confirm \(effect.rawValue) on deck \(deck + 1).")
            }
        }
        if !on {
            knobsState.effect[deck] = nil
            ownedFX.remove(deck)
        }
        evidence?.feature(effect.rawValue, deck, on ? "on" : "restored")
        return true
    }

    func fx(_ deck: Int, _ on: Bool) async throws {
        try await switchEffect(.echo, deck, on: on)
    }

    func brake(_ deck: Int) async throws {
        guard let link, let djay else { throw CancellationError() }
        let outgoing = djay.read(deck)
        guard options.fx, djay.menuAvailable(["Deck \(deck + 1)", "Brake"]),
              outgoing.playKnown, outgoing.playing, incomingAudible(1 - deck, fullyAcross: true) else {
            evidence?.feature("brake", deck, "skipped")
            return
        }
        try link.press(.brake(deck))
        let began = ContinuousClock.now
        while seconds(since: began) < 1 {
            try await link.wait(0.008)
            try automationTick()
            let r = djay.read(deck)
            if r.playKnown && !r.playing && djay.read(1 - deck).playing {
                grids[deck] = nil
                setDeckState(deck, "Paused")
                evidence?.feature("brake", deck, "stopped")
                return
            }
        }
        evidence?.feature("brake", deck, "failed")
        throw BridgeIssue("Couldn't confirm the brake stop on deck \(deck + 1).")
    }

    func performKnobs(_ step: MoveStep, _ ctx: StepContext) async throws {
        switch step.action {
        case "knob.filter":
            try await performFilterLane(step, ctx)
        case "knob.confirm":
            guard step.deck == "in" || step.deck == "out", let to = step.options["to"],
                  knobsState.target[ctx.deck] == to else {
                throw BridgeIssue("Invalid filter confirmation.")
            }
            try automationTick()
            try await verifyFilter(ctx.deck, at: to)
        case "fx.on", "fx.off":
            guard step.deck == "out", let effect = DeckEffect(rawValue: step.text ?? "") else {
                throw BridgeIssue("Invalid effect request.")
            }
            try await switchEffect(effect, ctx.from, on: step.action == "fx.on")
        case "fx.brake":
            guard step.deck == "out" else { throw BridgeIssue("Only the outgoing deck can brake.") }
            guard (ctx.holdLimit ?? 1) >= 1 else {
                evidence?.feature("brake", ctx.from, "skipped")
                return
            }
            try await brake(ctx.from)
        default: throw BridgeIssue("Unknown knob step \(step.action).")
        }
    }

    func tidyKnobs(_ deck: Int) async {
        if let effect = knobsState.effect[deck] {
            do { try await switchEffect(effect, deck, on: false) }
            catch { evidence?.feature(effect.rawValue, deck, "failed") }
        }
        if knobsState.original[deck] != nil {
            do { try await filterReset(deck) }
            catch { note("Couldn't restore the filter on deck \(deck + 1).") }
        }
    }

    func cleanUpKnobs() async {
        for deck in 0...1 { await tidyKnobs(deck) }
    }

    func extrasKnobs(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {
        try requirePausedDecks()
        for deck in 0...1 {
            try await attempt("Filter sweeps on deck \(deck + 1)") {
                for goal in [0.65, 0.35] {
                    try self.requirePausedDecks()
                    try self.startFilter(deck, to: goal, beats: 2, beat: 0.5, curve: .sCurve)
                    try await self.settle(.filter(deck), timeout: 2)
                    try await self.verifyFilter(deck, at: goal)
                }
                try await self.filterReset(deck)
            }
            await tidyKnobs(deck)
            for effect in DeckEffect.allCases {
                try requirePausedDecks()
                guard options.fx, let djay, effect.status(deck, in: djay) == false else {
                    evidence?.feature(effect.rawValue, deck, "unavailable")
                    continue
                }
                try await attempt("\(effect.rawValue.capitalized) on deck \(deck + 1)") {
                    guard try await self.switchEffect(effect, deck, on: true, pausedCheck: true) else {
                        throw BridgeIssue("The effect is unavailable.")
                    }
                    try await self.switchEffect(effect, deck, on: false)
                }
                await tidyKnobs(deck)
            }
        }
        try requirePausedDecks()
    }
}

