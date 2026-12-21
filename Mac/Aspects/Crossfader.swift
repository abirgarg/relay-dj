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
        var lastMove = ContinuousClock.now, lastValue = faderToward(deck) ?? 0
        var path = [lastValue]
        while true {
            guard let p = faderToward(deck) else { throw BridgeIssue("Lost the crossfader reading.") }
            if abs(p - lastValue) > 0.004 { lastMove = .now; lastValue = p; path.append(p) }
            if p >= to - 0.011 { break }
            let t = min(1, seconds(since: began) / max(0.5, duration))
            let s = t * t * (3 - 2 * t)
            let target = from + (to - from) * s
            if p < target - 0.004 || t >= 1 { try link.press(key) }
            if seconds(since: lastMove) > 2.5 { throw BridgeIssue("The crossfader stopped responding.") }
            if seconds(since: began) > duration + 12 { throw BridgeIssue("The fade took too long.") }
            try await link.wait(duration < 6 ? 0.03 : 0.07)
            try automationTick()
            var m = mix; m.crossfader = djay?.crossfader(); mix = m
        }
        faderPath.append(path)
        refresh()
    }

    /// djay's own transition arrow. It starts the incoming deck and animates the
    /// crossfader at its own pace; a slow animation is finished after a deadline.
    func transition(to deck: Int) async throws {
        guard let link else { throw CancellationError() }
        let began = ContinuousClock.now
        var path = [faderToward(deck) ?? 0]
        try link.press(.transition(deck == 0 ? .left : .right))
        var assisted = false
        while true {
            try await link.wait(0.06)
            guard let p = faderToward(deck) else { throw BridgeIssue("Lost the crossfader reading.") }
            if abs(p - (path.last ?? 0)) > 0.004 { path.append(p) }
            if p >= 0.995 { break }
            let age = seconds(since: began)
            if age > 2.5 && path.count < 2 { throw BridgeIssue("djay didn't start its transition.") }
            if age > 12 && !assisted {
                assisted = true
                evidence?.assisted = true
                note("djay transition is slow · Relay finishes the fade")
                let remaining = 1 - p
                try await fade(toward: deck, from: p, to: 1, seconds: max(2, remaining * 6))
                break
            }
            var m = mix; m.crossfader = djay?.crossfader(); mix = m
        }
        if !assisted { faderPath.append(path) }
        guard playing(deck) else { throw BridgeIssue("djay's transition didn't start deck \(deck + 1).") }
        refresh()
    }

    /// Jumps the crossfader to the outgoing side (0), the centre (0.5) or the
    /// incoming side (1) with djay's instant shortcuts, and reads it back.
    func crossfade(_ position: Double, toward deck: Int) async throws {
        guard let link else { throw CancellationError() }
        let target = position >= 0.99 ? 1.0 : position <= 0.01 ? 0.0 : 0.5
        let before = faderToward(deck) ?? 0
        let side: Side = target == 0.5 ? .middle : ((target == 1) == (deck == 1) ? .right : .left)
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

struct CrossfaderState {
    struct Move {
        let deck: Int
        let action: String
        let target: Double
        let duration: Double
        let start = ContinuousClock.now
        var sampled = ContinuousClock.now
        var stalled: ContinuousClock.Instant?
        var path: [Double]
    }
    var pending: Move?
}

extension Engine {
    // A positional performance control. Never restore an old position over
    // live audio. No djay mixer preference is changed by these curves.
    func cleanUpCrossfader() async {
        automation.ramps[.crossfader] = nil
        crossfaderState.pending = nil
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
        let sent = ContinuousClock.now
        try link.press(.crossfade(side))
        if slam { slamSent = sent }
        crossfaderState.pending = .init(deck: deck, action: slam ? "xf.slam" : "xf.cut",
                                        target: to, duration: 0, path: [before])
    }

    // Called by automationTick even while a shortcut has no active lane.
    // Judge a stall against commanded progress, allowing long eased tails.
    func verifyCrossfader(force: Bool = false) throws {
        guard var move = crossfaderState.pending else { return }
        let lane = automation.ramps[.crossfader]
        let interval = lane == nil ? 0.012 : 0.08
        guard force || seconds(since: move.sampled) >= interval else { return }
        move.sampled = .now
        do {
            let p = try xfPosition(move.deck)
            let last = move.path.last ?? p
            let error = abs(p - move.target)
            if error > abs(last - move.target) + 0.011 {
                throw BridgeIssue("The crossfader moved away from its target.")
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
            let sent = lane.map { move.deck == 1 ? $0.sent : 1 - $0.sent } ?? move.target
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
            try automationTick()
            try verifyCrossfader()
        }
    }

    func extrasCrossfader(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {
        try await attempt("Crossfader ride, cut and slam") {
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
                try sendXF(away, before: try xfPosition(away), to: 1, slam: false)
                try await finishCrossfader()
                try sendXF(home, before: try xfPosition(home), to: 1, slam: true)
                try await finishCrossfader()
            } catch {
                await cleanUpCrossfader()
                if djay.toggleState("Play / Pause", 0) == false, djay.toggleState("Play / Pause", 1) == false { try await jump(to: home) }
                throw error
            }
        }
    }
}
