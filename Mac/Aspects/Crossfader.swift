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

/// Crossfader aspect state (part 2 adds fields here, e.g. the curve Relay found).
struct CrossfaderState {}

extension Engine {
    func cleanUpCrossfader() async {}
    /// Namespaced steps `xf.*`.
    func performCrossfader(_ step: MoveStep, _ ctx: StepContext) async throws {
        throw BridgeIssue("Unknown crossfader step \(step.action).")
    }
    /// Live feature check (--extras) of this aspect's controls. Runs with both
    /// decks loaded and paused; must leave them paused and restored.
    func extrasCrossfader(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {}
}
