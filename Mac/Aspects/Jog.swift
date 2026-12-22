import Foundation

struct JogState {
    struct Pulse {
        let deck: Int
        let pitch: Double
        let up: Bool
        let paused: Bool
        var returning = false
        /// One press is 0.1 BPM (0.07 % at 140) behind a 0.1 % display, so it
        /// can be invisible.
        /// Two always show, as one or two tenths.
        static let presses = 2
        func reached(_ actual: Double) -> Bool {
            let tenths = (actual - pitch) * 1000 * (up ? 1 : -1)
            return tenths > 0.9 && tenths < 2.1
        }
    }
    var pending: Pulse?

    // A direction in a plan is a constraint, never evidence of drift.
    static func direction(_ drift: PhraseDrift?, beat: Double, incoming: Bool,
                          tolerance: Double, requested: Double?) -> Bool? {
        guard let drift, drift.canCorrect, beat.isFinite, beat > 0,
              tolerance.isFinite, tolerance >= 0, drift.uncertaintyMs >= 0,
              abs(drift.offsetMs) > drift.uncertaintyMs + max(15, tolerance),
              abs(drift.offsetMs) + drift.uncertaintyMs < 450 * beat else { return nil }
        let up = (drift.offsetMs > 0) == incoming
        guard requested == nil || requested == (up ? 1 : -1) else { return nil }
        return up
    }
}

extension Engine {
    private func jogAvailable(_ d: Int) -> Bool {
        guard let djay, !Task.isCancelled, ownsPair(), tempoAllowsJog(d),
              !rampActive(.tempo(1 - d)), glideDeck != 1 - d,
              djay.toggleState("Sync", 1 - d) == false else { return false }
        return true
    }

    private func jogAt(_ d: Int, _ target: Double) -> Bool {
        guard let actual = laneValue(.tempo(d)) else { return false }
        return abs(actual - target) < 0.000001
    }

    private func jogMoved(_ p: JogState.Pulse) -> Bool {
        laneValue(.tempo(p.deck)).map(p.reached) ?? false
    }

    private func confirmJog(_ d: Int, _ arrived: () -> Bool) async throws {
        guard let link else { throw CancellationError() }
        // djay redraws the tempo readout about once a second.
        for _ in 0..<110 {
            if arrived() { return }
            try await link.wait(0.01)
        }
        guard arrived() else { throw BridgeIssue("Jog pitch unverified on deck \(d + 1).") }
    }

    private func restoreJog() async throws {
        guard let p = jogState.pending else { return }
        let d = p.deck
        if p.paused { try requirePausedDecks() }
        if !p.returning {
            // Never chase a changed pitch, a new song, or another owner's SYNC.
            guard let link, jogAvailable(d), jogMoved(p) else {
                throw BridgeIssue("Can't safely reverse the jog on deck \(d + 1).")
            }
            jogState.pending?.returning = true
            for _ in 0..<JogState.Pulse.presses { try link.press(.tempo(d, up: !p.up)) }
        }
        try await confirmJog(d) { jogAt(d, p.pitch) }
        jogState.pending = nil
        evidence?.feature("jog", d, "original pitch restored")
    }

    private func jogPulse(_ d: Int, up: Bool, paused: Bool, duration: Double,
                          start: ContinuousClock.Instant, budget: Double) async throws {
        if paused { try requirePausedDecks() }
        guard let link, jogState.pending == nil, jogAvailable(d),
              let pitch = laneValue(.tempo(d)), (-0.057...0.058).contains(pitch) else {
            evidence?.feature("jog", d, "skipped · pitch lane unavailable")
            return
        }
        // Reserve two AX readback windows plus scheduling margin.
        // The first redraw runs concurrently with the hold. Leave a full
        // second redraw after the reverse press, even for a short pulse.
        let room = budget - seconds(since: start)
        let hold = min(duration, room - 1.18)
        guard room >= 2.28, hold >= 0.12, paused || seconds(since: start) < 0.25 else {
            evidence?.feature("jog", d, "skipped · short window or stale reading")
            return
        }
        let p = JogState.Pulse(deck: d, pitch: pitch, up: up, paused: paused)
        let sent = ContinuousClock.now
        jogState.pending = p
        do {
            for _ in 0..<JogState.Pulse.presses { try link.press(.tempo(d, up: up)) }
            try await confirmJog(d) { jogMoved(p) }
            evidence?.feature("jog", d, up ? "+2 steps verified" : "-2 steps verified")
            while seconds(since: sent) < hold {
                try await link.wait(min(0.01, max(0, hold - seconds(since: sent))))
                if !paused { sampleGrid(0); sampleGrid(1) }
            }
            try await restoreJog()
        } catch {
            evidence?.feature("jog", d, "pulse failed")
            await tidyJog(d)
            throw error
        }
    }

    func tidyJog(_ deck: Int) async {
        guard jogState.pending?.deck == deck else { return }
        do { try await restoreJog() }
        catch { evidence?.feature("jog", deck, "restoration unverified") }
    }

    func cleanUpJog() async {
        if let d = jogState.pending?.deck { await tidyJog(d) }
    }

    func performJog(_ step: MoveStep, _ ctx: StepContext) async throws {
        let start = ContinuousClock.now
        let d = ctx.deck, args = step.options
        guard ["jog.align", "jog.watch", "jog.check", "jog.bend"].contains(step.action),
              step.deck != "mix" else { throw BridgeIssue("Unknown jog action or deck.") }
        let bend = step.action == "jog.bend"
        let drift = phraseDrift(from: ctx.from, to: ctx.to)
        if let drift, drift.offsetMs.isFinite {
            evidence?.feature("jog", d, "offset \(drift.offsetMs) ms · eligible \(drift.canCorrect)")
        }
        guard let up = JogState.direction(drift, beat: ctx.beat, incoming: d == ctx.to,
                  tolerance: args["toleranceMs"] ?? 15, requested: bend ? args["dir"] ?? 0 : nil) else {
            evidence?.feature("jog", d, "skipped · no matching proven drift")
            return
        }
        let ms = min(1500, args["ms"] ?? 1500)
        try await jogPulse(d, up: up, paused: false, duration: ms / 1000,
                           start: start, budget: ctx.holdLimit ?? 3)
    }

    func extrasJog(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {
        try requirePausedDecks()
        for up in [true, false] {
            try await attempt("Jog · deck 2 \(up ? "+" : "−")2 tempo steps and return") {
                try await jogPulse(1, up: up, paused: true, duration: 0.15, start: .now, budget: 3)
            }
            try requirePausedDecks()
            guard jogState.pending == nil else { throw BridgeIssue("Jog restoration unverified.") }
        }
    }
}
