import AppKit
import JavaScriptCore

// Crossfader: jumps, slams, fades and djay's own transition.
extension Engine {
    // MARK: crossfader
    func faderToward(_ deck: Int) -> Double? {
        guard let x = djay?.crossfader() else { return nil }
        return deck == 1 ? x : 1 - x
    }
    func jump(to deck: Int) async throws {
        guard let link else { throw CancellationError() }
        try link.press(.crossfade(deck == 0 ? .left : .right))
        for _ in 0..<20 {
            try await link.wait(0.04)
            if let p = faderToward(deck), p >= 0.995 { refresh(); return }
        }
        throw BridgeIssue("The crossfader didn't reach deck \(deck + 1).")
    }

    /// Relay's own fade: djay's stepwise crossfader shortcut (2% a step) on a
    /// smooth schedule, with readback after every step.
    func fade(toward deck: Int, from: Double, to: Double, seconds duration: Double) async throws {
        guard let link else { throw CancellationError() }
        let began = ContinuousClock.now
        let key = DjayKey.crossfadeStep(deck == 1 ? .right : .left)
        var lastMove = ContinuousClock.now, lastValue = try xfPosition(deck)
        var sent = lastValue
        var path = [lastValue]
        while true {
            guard let p = faderToward(deck) else { throw BridgeIssue("Lost the crossfader reading.") }
            guard CrossfaderTakeover.permitted(p, previous: lastValue, sent: sent) else {
                flowState.hasControl = false
                throw CrossfaderTakeover()
            }
            try guardMixInput()
            if abs(p - lastValue) > 0.004 { lastMove = .now; lastValue = p; path.append(p) }
            if p >= to - 0.011 { break }
            let t = min(1, seconds(since: began) / max(0.5, duration))
            let s = t * t * (3 - 2 * t)
            let target = from + (to - from) * s
            if sent <= p + 0.011, p < target - 0.004 || t >= 1 {
                try link.press(key)
                sent = min(1, p + 0.02)
            }
            if seconds(since: lastMove) > 2.5 { throw BridgeIssue("The crossfader stopped responding.") }
            if seconds(since: began) > duration + 12 { throw BridgeIssue("The fade took too long.") }
            try await link.wait(duration < 6 ? 0.03 : 0.07)
            var m = mix; m.crossfader = djay?.crossfader(); mix = m
        }
        faderPath.append(path)
        refresh()
    }

    /// djay's own transition arrow. It starts the incoming deck and animates the
    /// crossfader at its own pace; a slow animation is finished after a deadline.
    func transition(to deck: Int) async throws {
        guard let link, let djay else { throw CancellationError() }
        try beginIncomingClock(deck)
        let began = ContinuousClock.now
        var path = [try xfPosition(deck)]
        try checkDispatchDeadline()
        try link.press(.transition(deck == 0 ? .left : .right))
        movesState.startedIncoming = true
        var assisted = false
        while true {
            try await link.wait(0.06)
            guard let p = faderToward(deck) else { throw BridgeIssue("Lost the crossfader reading.") }
            guard ownsPair(), p >= (path.last ?? 0) - 0.011 else {
                flowState.hasControl = false
                throw BridgeIssue("The native transition was interrupted. Control released.")
            }
            if movesState.incomingStartSeconds == nil, djay.toggleState("Play / Pause", deck) == true {
                movesState.incomingStartSeconds = seconds(since: started)
                setDeckState(deck, "Playing")
            }
            try sampleIncomingClock(deck)
            if p > 0.5, movesState.incomingStartSeconds == nil {
                throw BridgeIssue("djay moved the fader without confirming incoming playback.")
            }
            if abs(p - (path.last ?? 0)) > 0.004 { path.append(p) }
            if p >= 0.995 { break }
            let age = seconds(since: began)
            if age > 2.5 && path.count < 2 { throw BridgeIssue("djay didn't start its transition.") }
            if age > 12 && !assisted {
                guard movesState.incomingMotionSeconds != nil,
                      flowState.progress[deck].recentlyMoving(at: seconds(since: started)) else {
                    throw BridgeIssue("The native blend stalled without verified playback.")
                }
                assisted = true
                evidence?.assisted = true
                note("djay transition is slow · Relay finishes the fade")
                faderPath.append(path)
                let remaining = 1 - p
                try await fade(toward: deck, from: p, to: 1, seconds: max(2, remaining * 6))
                break
            }
            var m = mix; m.crossfader = djay.crossfader(); mix = m
        }
        if !assisted { faderPath.append(path) }
        guard movesState.incomingStartSeconds != nil, playing(deck) else {
            throw BridgeIssue("djay's transition didn't start deck \(deck + 1).")
        }
        // djay may have stopped the source itself. Record only the actual
        // readback time. No second toggle if the arrow already parked it.
        if djay.toggleState("Play / Pause", 1 - deck) == false {
            guard movesState.incomingMotionSeconds != nil else {
                throw BridgeIssue("djay ended its transition before incoming motion was confirmed.")
            }
            movesState.outgoingPauseSeconds = seconds(since: started)
        }
        refresh()
    }

    /// Jumps the crossfader to the outgoing side (0), the centre (0.5) or the
    /// incoming side (1) with djay's instant shortcuts, and reads it back.
    func crossfade(_ position: Double, toward deck: Int) async throws {
        guard let link else { throw CancellationError() }
        let target = position >= 0.99 ? 1.0 : position <= 0.01 ? 0.0 : 0.5
        let before = try xfPosition(deck)
        let side: Side = target == 0.5 ? .middle : ((target == 1) == (deck == 1) ? .right : .left)
        try guardMixInput()
        try checkDispatchDeadline()
        if target == 1 { slamSent = .now }
        try link.press(.crossfade(side))
        for _ in 0..<25 {
            try await link.wait(0.02)
            if let p = faderToward(deck), abs(p - target) < 0.02 {
                faderPath.append([before, p])
                if !holdUI { var m = mix; m.crossfader = djay?.crossfader(); mix = m }
                return
            }
        }
        throw BridgeIssue("The crossfader didn't reach \(target == 0.5 ? "the centre" : "deck \(target == 1 ? deck + 1 : 2 - deck)").")
    }
}


/// Permit one command in flight. A missed stroke cannot be replayed as a burst.
struct XFStabs {
    enum Next: Equatable { case wait, press(Double), complete }
    let cuts: Int
    let step: Double
    let isolate: Double
    let parked: Bool
    var sent = 0
    mutating func next(at age: Double, confirmed: Bool) throws -> Next {
        guard age.isFinite, step.isFinite, step >= 0.08 else { throw BridgeIssue("Invalid stab clock.") }
        let due = Double(sent) * step
        guard confirmed else {
            guard age < due + min(0.04, step * 0.4) else { throw BridgeIssue("Crossfader stab wasn't confirmed.") }
            return .wait
        }
        guard sent < cuts * 2 else { return .complete }
        if age < due { return .wait }
        guard age - due < step * 0.5 else { throw BridgeIssue("Crossfader stab missed the beat.") }
        sent += 1
        return .press(sent % 2 == 1 ? isolate : 0.5)
    }
}

struct CrossfaderState {
    struct Move {
        let deck: Int
        let action: String
        var target: Double
        let duration: Double
        let start = ContinuousClock.now
        var sampled = ContinuousClock.now
        var stalled: ContinuousClock.Instant?
        var unreadable: ContinuousClock.Instant?
        var path: [Double]
        var pattern: XFStabs?
    }
    var pending: Move?
    /// The user's Mixer ▸ Crossfade Curve before Relay changed it ("default",
    /// "linear", "constantPower", "dipped", "cut"). Mirrored to UserDefaults so
    /// a crash or a stopped set is still restored by the next cleanup.
    var originalCurve: String?
    /// The curve Relay last confirmed.
    var curve: String?
    var stabs = 0
}

/// djay's Mixer ▸ Crossfade Curve items. Keys are the step argument.
enum XFCurve {
    static let titles: [(key: String, title: String)] = [
        ("default", "Default"), ("linear", "Linear"), ("constantPower", "Constant Power"),
        ("dipped", "Dipped"), ("cut", "Cut")]
    static let storeKey = "RelayCrossfadeCurveOriginal"
    static let lastKey = "RelayCrossfadeCurveLast"
    static func path(_ key: String) -> [String]? {
        titles.first { $0.key == key }.map { ["Mixer", "Crossfade Curve", $0.title] }
    }
}

extension Engine {
    // A positional performance control. Never restore an old position over
    // live audio. The crossfade curve is a djay preference, so the user's own
    // curve is put back exactly.
    func cleanUpCrossfader() async {
        automation.ramps[.crossfader] = nil
        crossfaderState.pending = nil
        if flowState.hasControl { await restoreXFCurve() }
    }

    private func xfPosition(_ deck: Int) throws -> Double {
        guard let p = faderToward(deck), (0...1).contains(p) else {
            throw BridgeIssue("Lost the crossfader reading.")
        }
        return p
    }

    private func xfReady(_ deck: Int) -> Bool {
        guard let djay, djay.toggleState("Play / Pause", deck) == true,
              let volume = Parse.percent(djay.value(djay.deckName("Line volume", deck))) else { return false }
        return volume > 0
    }

    func performCrossfader(_ step: MoveStep, _ ctx: StepContext) async throws {
        switch step.action {
        case "xf.curve": return await performXFCurve(step, ctx)
        case "xf.stab": return try await performXFStab(step, ctx)
        default: break
        }
        let slam = step.action == "xf.slam"
        guard ["xf.ramp", "xf.cut", "xf.slam"].contains(step.action),
              let to = step.options["to"] ?? (slam ? 1 : nil), (0...1).contains(to) else {
            throw BridgeIssue("Invalid crossfader step.")
        }
        guard (to == 0 || xfReady(ctx.to)), (to == 1 || xfReady(ctx.from)) else {
            throw BridgeIssue("The destination channel isn't playing at an open line volume.")
        }
        try verifyCrossfader(force: true)
        guard crossfaderState.pending == nil, !rampActive(.crossfader) else {
            throw BridgeIssue("The previous crossfader move is unfinished.")
        }
        let before = try xfPosition(ctx.to)
        if step.action == "xf.ramp" {
            let name = step.strings["curve"] ?? "sCurve"
            guard let curve = Curve(rawValue: name == "sharp" ? "exp" : name),
                  let beats = step.options["beats"], beats >= 1, ctx.beat > 0,
                  (beats * ctx.beat).isFinite else { throw BridgeIssue("Invalid crossfader ramp.") }
            try startXF(ctx.to, before: before, to: (to * 50).rounded() / 50,
                        seconds: beats * ctx.beat, curve: curve)
            return
        }
        if slam {
            guard step.beat == 0, to == 1 else { throw BridgeIssue("Drop slams belong on the one.") }
        } else {
            guard (to == 0 || to == 1), before > 0.01, before < 0.99,
                  step.options["stab"] != 1 || abs(before - 0.5) < 0.011 else {
                throw BridgeIssue("A cut needs both layers in the mix. Stab only from centre.")
            }
        }
        try sendXF(ctx.to, before: before, to: to, slam: slam)
    }

    private func startXF(_ deck: Int, before: Double, to: Double, seconds: Double, curve: Curve) throws {
        ramp(.crossfader, to: deck == 1 ? to : 1 - to, seconds: seconds, curve: curve)
        guard rampActive(.crossfader) else { throw BridgeIssue("Couldn't start the crossfader ramp.") }
        crossfaderState.pending = .init(deck: deck, action: "xf.ramp " + curve.rawValue,
                                        target: to, duration: seconds, path: [before])
    }

    private func sendXF(_ deck: Int, before: Double, to: Double, slam: Bool) throws {
        guard let link else { throw CancellationError() }
        let side: Side = (to == 1) == (deck == 1) ? .right : .left
        try guardMixInput()
        try checkDispatchDeadline()
        let sent = ContinuousClock.now
        try link.press(.crossfade(side))
        if slam { slamSent = sent }
        crossfaderState.pending = .init(deck: deck, action: slam ? "xf.slam" : "xf.cut",
                                        target: to, duration: 0, path: [before])
    }

    // MARK: crossfade curve (Mixer ▸ Crossfade Curve)

    /// The checked curve, or nil when the menu is unavailable or ambiguous.
    func readXFCurve() -> String? {
        guard let djay else { return nil }
        var found: String?
        for item in XFCurve.titles {
            guard let checked = djay.menuChecked(XFCurve.path(item.key)!) else { return nil }
            if checked {
                guard found == nil else { return nil }
                found = item.key
            }
        }
        return found
    }

    private func adoptStoredCurve() {
        if crossfaderState.originalCurve == nil,
           let expected = UserDefaults.standard.string(forKey: XFCurve.lastKey),
           let stored = UserDefaults.standard.string(forKey: XFCurve.storeKey), XFCurve.path(stored) != nil,
           readXFCurve() == expected {
            crossfaderState.curve = expected
            crossfaderState.originalCurve = stored
        }
    }

    private func rememberOriginalCurve(_ key: String?) {
        crossfaderState.originalCurve = key
        if let key { UserDefaults.standard.set(key, forKey: XFCurve.storeKey) }
        else {
            UserDefaults.standard.removeObject(forKey: XFCurve.storeKey)
            UserDefaults.standard.removeObject(forKey: XFCurve.lastKey)
        }
    }

    /// Sets and confirms a curve. Returns false (capability off) when djay
    /// doesn't expose the menu; throws when djay ignored the press.
    @discardableResult
    func setXFCurve(_ key: String) async throws -> Bool {
        guard let djay, let link, flowState.hasControl, let path = XFCurve.path(key) else { throw BridgeIssue("Unknown crossfade curve or no control.") }
        try link.ensureControl()
        guard caps["xfCurve"] != false, let current = readXFCurve() else {
            caps["xfCurve"] = false
            evidence?.feature("xf.curve", 0, "unavailable")
            return false
        }
        caps["xfCurve"] = true
        adoptStoredCurve()
        if let last = crossfaderState.curve, last != current {
            rememberOriginalCurve(nil)
            caps["xfCurve"] = false
            evidence?.feature("xf.curve", 0, "operator changed curve")
            return false
        }
        if crossfaderState.originalCurve == nil && current != key { rememberOriginalCurve(current) }
        if current != key {
            try djay.menu(path)
            UserDefaults.standard.set(key, forKey: XFCurve.lastKey)
            crossfaderState.curve = key
            var confirmed = false
            for _ in 0..<15 {
                try await link.wait(0.02)
                try automationTick()
                if readXFCurve() == key { confirmed = true; break }
            }
            guard confirmed else {
                evidence?.feature("xf.curve", 0, "not confirmed")
                throw BridgeIssue("djay didn't confirm the crossfade curve.")
            }
        }
        crossfaderState.curve = key
        if crossfaderState.originalCurve == key { rememberOriginalCurve(nil) }
        evidence?.feature("xf.curve", 0, "set \(key)")
        return true
    }

    /// Puts the user's curve back. Keeps the stored original when djay can't
    /// be reached, so the next cleanup tries again.
    func restoreXFCurve() async {
        guard flowState.hasControl, !Task.isCancelled else { return }
        adoptStoredCurve()
        defer { crossfaderState.curve = nil }
        guard let want = crossfaderState.originalCurve, let djay, let path = XFCurve.path(want) else { return }
        guard let link, (try? link.ensureControl()) != nil, let now = readXFCurve() else {
            evidence?.feature("xf.curve", 0, "restore pending")
            return
        }
        guard now == want || now == crossfaderState.curve else {
            rememberOriginalCurve(nil)
            evidence?.feature("xf.curve", 0, "operator changed curve")
            return
        }
        if now != want {
            guard let position = djay.crossfader(), position <= 0.005 || position >= 0.995 else {
                evidence?.feature("xf.curve", 0, "restore pending")
                return
            }
            try? djay.menu(path)
            for _ in 0..<15 {
                guard (try? await link.wait(0.02)) != nil else { return }
                if readXFCurve() == want { break }
            }
        }
        if readXFCurve() == want {
            rememberOriginalCurve(nil)
            evidence?.feature("xf.curve", 0, "restored")
        } else {
            evidence?.feature("xf.curve", 0, "restore failed")
            note("Couldn't restore djay's crossfade curve.")
        }
    }

    /// `xf.curve {curve}`. A curve change moves loudness at any mid position,
    /// so it only happens with the crossfader parked on one side. A curve is a
    /// flavour: unavailable or refused, the move carries on without it.
    private func performXFCurve(_ step: MoveStep, _ ctx: StepContext) async {
        let key = step.strings["curve"] ?? step.text ?? ""
        guard XFCurve.path(key) != nil else {
            evidence?.feature("xf.curve", ctx.to, "invalid")
            note("Unknown crossfade curve · skipped")
            return
        }
        guard crossfaderState.pending == nil, !rampActive(.crossfader),
              let p = faderToward(ctx.to), p <= 0.01 || p >= 0.99 else {
            evidence?.feature("xf.curve", ctx.to, "deferred")
            note("Crossfade curve skipped · the crossfader is mid-mix")
            return
        }
        do { try await setXFCurve(key) } catch {
            caps["xfCurve"] = false
            note("Crossfade curve unavailable · \(error.localizedDescription)")
        }
    }

    // MARK: rhythmic stabs

    /// A repeating gate is scheduled on the same tick as the other lanes.
    /// No other move step has to wait for the rhythm to finish.
    private func performXFStab(_ step: MoveStep, _ ctx: StepContext) async throws {
        let beats = step.options["beats"] ?? 4
        let every = step.options["every"] ?? 0.5
        let gate = step.strings["gate"] ?? "in"
        let cuts = beats / every
        guard [1, 0.5, 0.25].contains(every), (1...8).contains(beats), cuts == cuts.rounded(),
              ["in", "out"].contains(gate), ctx.beat > 0, ctx.beat.isFinite else {
            throw BridgeIssue("Invalid crossfader stab.")
        }
        guard xfReady(ctx.to), xfReady(ctx.from) else { throw BridgeIssue("Stabs need two playing channels.") }
        try beginStabs(ctx.to, gateIncoming: gate == "in", cuts: Int(cuts), slot: every * ctx.beat, parked: false)
    }

    private func beginStabs(_ deck: Int, gateIncoming: Bool, cuts: Int, slot: Double, parked: Bool) throws {
        try verifyCrossfader(force: true)
        let before = try xfPosition(deck)
        guard (1...32).contains(cuts), slot.isFinite, slot >= 0.16, abs(before - 0.5) < 0.011,
              crossfaderState.pending == nil, !rampActive(.crossfader) else {
            throw BridgeIssue("Stabs need an idle centre fader and 80 ms between keys.")
        }
        crossfaderState.pending = .init(deck: deck, action: "xf.stab", target: before, duration: Double(cuts) * slot,
            path: [before], pattern: XFStabs(cuts: cuts, step: slot / 2, isolate: gateIncoming ? 0 : 1, parked: parked))
        try verifyCrossfader(force: true)
    }

    private func advanceStabs(_ move: inout CrossfaderState.Move, value: Double) throws -> Bool {
        guard var pattern = move.pattern, let link, let djay else { throw CancellationError() }
        let age = seconds(since: move.start)
        let reached = abs(value - move.target) < 0.011
        if reached, abs((move.path.last ?? value) - value) > 0.004 {
            move.path.append(value)
            mix.crossfader = move.deck == 1 ? value : 1 - value
        }
        switch try pattern.next(at: age, confirmed: reached) {
        case .wait: break
        case .complete:
            guard move.path.count == 1 + pattern.cuts * 2, abs(value - 0.5) < 0.011 else {
                throw BridgeIssue("Missing crossfader stab readback.")
            }
            crossfaderState.stabs += pattern.cuts
            evidence?.extra["xfStabsSeen"] = crossfaderState.stabs
            evidence?.feature("xf.stab", move.deck, "verified")
            faderPath.append(move.path)
            return true
        case .press(let target):
            let ready = pattern.parked
                ? djay.toggleState("Play / Pause", 0) == false && djay.toggleState("Play / Pause", 1) == false
                : xfReady(0) && xfReady(1)
            guard ready else { throw BridgeIssue("Transport changed during crossfader stabs.") }
            if !pattern.parked { try guardMixInput() }
            let side: Side = target == 0.5 ? .middle : (target == 1) == (move.deck == 1) ? .right : .left
            try link.press(.crossfade(side))
            move.target = target
        }
        move.pattern = pattern
        return false
    }

    func verifyCrossfader(force: Bool = false) throws {
        guard var move = crossfaderState.pending else { return }
        let lane = automation.ramps[.crossfader]
        let interval = lane == nil ? 0.012 : 0.08
        guard force || seconds(since: move.sampled) >= interval else { return }
        move.sampled = .now
        do {
            guard let p = faderToward(move.deck), (0...1).contains(p) else {
                let since = move.unreadable ?? .now
                guard seconds(since: since) < 0.6 else { throw BridgeIssue("Lost the crossfader reading.") }
                move.unreadable = since
                crossfaderState.pending = move
                return
            }
            move.unreadable = nil
            if move.pattern != nil {
                let done = try advanceStabs(&move, value: p)
                crossfaderState.pending = done ? nil : move
                return
            }
            let last = move.path.last ?? p
            let error = abs(p - move.target)
            let sent = lane.map { move.deck == 1 ? $0.sent : 1 - $0.sent } ?? move.target
            if error > abs(last - move.target) + 0.011 || !CrossfaderTakeover.permitted(p, previous: last, sent: sent) {
                flowState.hasControl = false
                throw CrossfaderTakeover()
            }
            if abs(p - last) > 0.004 {
                move.path.append(p)
                move.stalled = nil
                if !holdUI { mix.crossfader = move.deck == 1 ? p : 1 - p }
            }
            if lane == nil && error <= 0.011 {
                faderPath.append(move.path)
                evidence?.feature(move.action, move.deck, "verified \(Int((p * 100).rounded()))%")
                crossfaderState.pending = nil
                return
            }
            if abs(sent - p) > 0.011 {
                if move.stalled == nil { move.stalled = .now }
            }
            if let since = move.stalled, seconds(since: since) > 0.65 {
                throw BridgeIssue("The crossfader stopped responding.")
            }
            if seconds(since: move.start) > move.duration + 1.5 {
                throw BridgeIssue("The crossfader didn't reach its target.")
            }
            crossfaderState.pending = move
        } catch is WindowUnavailable {
            crossfaderState.pending = move      // not sent: the next tick tries again
        } catch {
            faderPath.append(move.path)
            evidence?.feature(move.action, move.deck, "readback failed")
            automation.ramps[.crossfader] = nil
            crossfaderState.pending = nil
            throw error
        }
    }

    // Only after all scheduled steps or in the paused feature check.
    func finishCrossfader() async throws {
        guard let link else { throw CancellationError() }
        while crossfaderState.pending != nil {
            try await link.wait(0.008)
        }
    }

    /// Runs with both decks paused, so every move is silent. Leaves the
    /// crossfader on the side it found and djay's curve as the user had it.
    func extrasCrossfader(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {
        try await attempt("Crossfade curve set and restore") {
            try requirePausedDecks()
            guard let original = readXFCurve() else {
                caps["xfCurve"] = false
                evidence?.feature("xf.curve", 0, "unavailable")
                note("Mixer ▸ Crossfade Curve isn't readable · curve changes stay off")
                return
            }
            let other = original == "constantPower" ? "linear" : "constantPower"
            do {
                guard try await setXFCurve(other), readXFCurve() == other else {
                    throw BridgeIssue("The crossfade curve didn't change.")
                }
            } catch {
                await restoreXFCurve()
                throw error
            }
            await restoreXFCurve()
            guard readXFCurve() == original, crossfaderState.originalCurve == nil else {
                throw BridgeIssue("djay's crossfade curve wasn't restored.")
            }
        }
        try await attempt("Crossfader ride, stabs, cut and slam") {
            guard let djay, [0, 1].allSatisfy({ deck in
                let r = djay.read(deck)
                return r.playKnown && !r.playing
            }) else { throw BridgeIssue("Crossfader check requires both decks paused.") }
            let original = try xfPosition(1)
            guard original == 0 || original == 1 else {
                throw BridgeIssue("Crossfader check requires a deck endpoint.")
            }
            let home = Int(original)
            let away = 1 - home
            do {
                try startXF(away, before: 0, to: 0.5, seconds: 1.5, curve: .sCurve)
                try await finishCrossfader()
                // One bar of eighth-note stabs at 140 BPM, then the centre readback.
                try beginStabs(away, gateIncoming: true, cuts: 8, slot: 0.5 * 60 / 140, parked: true)
                try await finishCrossfader()
                try sendXF(away, before: try xfPosition(away), to: 1, slam: false)
                try await finishCrossfader()
                try sendXF(home, before: try xfPosition(home), to: 1, slam: true)
                try await finishCrossfader()
            } catch {
                await cleanUpCrossfader()
                if djay.toggleState("Play / Pause", 0) == false, djay.toggleState("Play / Pause", 1) == false { try await jump(to: home) }
                throw error
            }
            guard (try xfPosition(home)) >= 0.99 else { throw BridgeIssue("The crossfader didn't return home.") }
        }
    }
}
