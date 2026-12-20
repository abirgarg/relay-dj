import AppKit
import JavaScriptCore

// Transport: play, pause and proof that the right deck is moving.
extension Engine {
    // MARK: transport
    func playing(_ deck: Int) -> Bool { djay?.read(deck).playing == true }

    func play(_ deck: Int) async throws {
        guard let djay else { throw CancellationError() }
        if playing(deck) { return }
        setDeckState(deck, "Starting")
        lastPress[deck] = .now
        try djay.press(djay.deckName("Play / Pause", deck))
        for _ in 0..<20 {
            try await link!.wait(0.05)
            if playing(deck) { setDeckState(deck, "Playing"); note("Deck \(deck + 1) playing"); return }
        }
        throw BridgeIssue("Deck \(deck + 1) didn't start. One Play press was sent.")
    }

    func pause(_ deck: Int) async throws {
        guard let djay else { throw CancellationError() }
        guard playing(deck) else { return }
        grids[deck] = nil
        setDeckState(deck, "Pausing")
        try djay.press(djay.deckName("Play / Pause", deck))
        for _ in 0..<20 {
            try await link!.wait(0.05)
            if !playing(deck) { setDeckState(deck, "Paused"); note("Deck \(deck + 1) paused"); return }
        }
        throw BridgeIssue("Deck \(deck + 1) didn't pause. One Pause press was sent.")
    }

    /// Two readings over 1.2 s: the remaining time must change on a playing
    /// deck and stay fixed on a paused one. djay's clock has one-second steps.
    func confirmMotion(live: Int?) async throws -> [Bool] {
        guard let djay else { throw CancellationError() }
        let before = [djay.read(0), djay.read(1)]
        try await idle(1.25)
        let after = [djay.read(0), djay.read(1)]
        let moving = (0...1).map { i -> Bool in
            guard let a = before[i].remaining ?? before[i].elapsed, let b = after[i].remaining ?? after[i].elapsed else { return false }
            return abs(a - b) >= 0.9
        }
        evidence?.clocks.append(ClockSample(live: live.map { $0 + 1 } ?? 0,
            before: before.map { $0.remaining ?? -1 }, after: after.map { $0.remaining ?? -1 },
            playing: after.map { $0.playing }, moving: moving))
        if let live {
            guard moving[live], after[live].playing else { throw BridgeIssue("Deck \(live + 1) isn't advancing.") }
            guard !moving[1 - live], !after[1 - live].playing else { throw BridgeIssue("Both decks are running. Relay stopped before the next step.") }
        } else {
            guard !moving[0], !moving[1], !after[0].playing, !after[1].playing else { throw BridgeIssue("A deck is still running.") }
        }
        return moving
    }
}
