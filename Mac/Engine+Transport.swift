import AppKit
import JavaScriptCore

/// A stopped reading is actionable only with a still, readable clock over
/// at least one complete display second. Missing data breaks the streak.
struct StopEvidence {
    private var first: Double?
    private var clock: Double?
    private var count = 0

    mutating func observe(playing: Bool?, clock value: Double?, at seconds: Double) -> Bool {
        guard playing == false, let value, value.isFinite else {
            self = StopEvidence()
            return false
        }
        if clock != value { clock = value; first = seconds; count = 0 }
        count += 1
        return count >= 3 && seconds - (first ?? seconds) >= 1.2
    }
}

extension Engine {
    func playing(_ deck: Int) -> Bool { djay?.read(deck).playing == true }

    func play(_ deck: Int) async throws {
        guard let djay, let link else { throw CancellationError() }
        let state = djay.read(deck)
        guard state.playKnown else { throw BridgeIssue("Can't verify Play on deck \(deck + 1).") }
        if state.playing { return }
        setDeckState(deck, "Starting")
        lastPress[deck] = .now
        try djay.press(djay.deckName("Play / Pause", deck))
        for _ in 0..<30 {
            try await link.wait(0.05)
            let r = djay.read(deck)
            if r.playKnown, r.playing { setDeckState(deck, "Playing"); note("Deck \(deck + 1) playing"); return }
        }
        throw BridgeIssue("Deck \(deck + 1) didn't start. One Play press was sent.")
    }

    func pause(_ deck: Int) async throws {
        guard let djay, let link else { throw CancellationError() }
        let title = normalized(djay.read(deck).title)
        try await link.recoveringWindow {
            let state = djay.read(deck)
            guard state.playKnown, !title.isEmpty, normalized(state.title) == title else {
                throw BridgeIssue("Can't verify Pause on deck \(deck + 1).")
            }
            guard state.playing else { return }
            setDeckState(deck, "Pausing")
            try djay.press(djay.deckName("Play / Pause", deck))
        }
        for _ in 0..<30 {
            try await link.wait(0.05)
            let r = djay.read(deck)
            if r.playKnown, !r.playing {
                grids[deck] = nil
                setDeckState(deck, "Paused")
                note("Deck \(deck + 1) paused")
                return
            }
        }
        throw BridgeIssue("Deck \(deck + 1) didn't pause. One Pause press was sent.")
    }

    /// No further automatic changes (including cleanup presses) when the
    /// owner takes over. A single flicker suspends the runner for a recheck.
    func checkLive(_ live: Int) async throws {
        guard let djay, let link else { throw CancellationError() }
        var stopped = StopEvidence()
        let began = ContinuousClock.now
        repeat {
            let r = djay.read(live)
            if let expected = flowState.loadedTitles[live], !r.title.isEmpty, normalized(r.title) != expected {
                flowState.hasControl = false
                throw BridgeIssue("The live song changed. Control released.")
            }
            let position = faderToward(live)
            if let f = position, f < 0.995 {
                flowState.hasControl = false
                throw BridgeIssue("The crossfader moved. Relay released control.")
            }
            if position != nil, !r.title.isEmpty, r.playKnown, r.playing, r.remaining != nil { return }
            if stopped.observe(playing: r.playKnown ? r.playing : nil, clock: r.remaining, at: seconds(since: began)) {
                grids[live] = nil
                flowState.hasControl = false
                throw BridgeIssue("The live deck stopped. Control released.")
            }
            try await link.wait(0.61)
        } while seconds(since: began) < 3.2
        flowState.hasControl = false
        throw BridgeIssue("Can't verify the live deck's transport and clock. Control released.")
    }

    /// The display has one-second steps. Retry a late redraw, but never
    /// infer motion or a pause from a missing clock.
    func confirmMotion(live: Int?) async throws -> [Bool] {
        guard let djay else { throw CancellationError() }
        if let live { try await checkLive(live) }
        let before = [djay.read(0), djay.read(1)]
        for attempt in 0...2 {
            try await idle(attempt == 0 ? 1.25 : 0.6)
            if let live { try await checkLive(live) }
            let after = [djay.read(0), djay.read(1)]
            let moving = (0...1).map { i -> Bool in
                guard let a = before[i].remaining, let b = after[i].remaining else { return false }
                return i == live ? a - b >= 0.9 : abs(a - b) >= 0.9
            }
            let verified = (0...1).allSatisfy { i in
                let empty = i != live && before[i].title.isEmpty && after[i].title.isEmpty &&
                    before[i].remaining == nil && after[i].remaining == nil
                let clocks = before[i].remaining != nil && after[i].remaining != nil
                return (empty || clocks) && after[i].playKnown && after[i].playing == (i == live) && moving[i] == (i == live)
            }
            if !verified, attempt < 2 { continue }
            evidence?.clocks.append(ClockSample(live: live.map { $0 + 1 } ?? 0,
                before: before.map { $0.remaining ?? -1 }, after: after.map { $0.remaining ?? -1 },
                playing: after.map { $0.playing }, moving: moving, capturedSeconds: seconds(since: started)))
            guard verified else {
                flowState.hasControl = false
                throw BridgeIssue("Can't confirm both decks' clocks. Control released.")
            }
            flowState.live = live
            return moving
        }
        throw CancellationError()
    }
}
