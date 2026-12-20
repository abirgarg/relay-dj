import AppKit
import JavaScriptCore

// Knobs and FX: filter, echo and other FX, brake.
extension Engine {
    func filterStep(_ deck: Int, _ steps: Int) async throws {
        guard let djay else { throw CancellationError() }
        guard steps != 0, let before = djay.read(deck).filter else { return }
        let goal = max(0, min(1, before + Double(steps) * 0.05))
        if abs(goal - before) < 0.001 { return }
        filterTouched.insert(deck)
        try djay.step(djay.deckName("Filter", deck), up: steps > 0, times: abs(steps))
        try await link!.wait(0.05)
        guard let after = djay.read(deck).filter, abs(after - goal) < 0.026 else { throw BridgeIssue("The filter didn't move.") }
        if evidence?.features.contains(where: { $0["control"] as? String == "filter" && $0["deck"] as? Int == deck + 1 && $0["outcome"] as? String == "moved" }) == false {
            evidence?.feature("filter", deck, "moved")
        }
    }
    func filterReset(_ deck: Int) async throws {
        guard let djay else { throw CancellationError() }
        guard let now = djay.read(deck).filter else { return }
        let steps = Int(((0.5 - now) / 0.05).rounded())
        if steps != 0 { try djay.step(djay.deckName("Filter", deck), up: steps > 0, times: abs(steps)); try await link!.wait(0.05) }
        guard let after = djay.read(deck).filter, abs(after - 0.5) < 0.011 else { throw BridgeIssue("The filter didn't return to neutral.") }
        if filterTouched.remove(deck) != nil { evidence?.feature("filter", deck, "restored") }
    }

    /// Sets the loop length to `beats` with Loop Half / Double, reading the title back.
    func brake(_ deck: Int) async throws {
        guard let link else { throw CancellationError() }
        try link.press(.brake(deck))
        for _ in 0..<20 {
            try await link.wait(0.05)
            if !playing(deck) { evidence?.feature("brake", deck, "stopped"); setDeckState(deck, "Braking"); return }
        }
        evidence?.feature("brake", deck, "failed")
        throw BridgeIssue("Brake didn't stop deck \(deck + 1).")
    }
    func fx(_ deck: Int, _ on: Bool) async throws {
        guard let djay, let link else { throw CancellationError() }
        let path = ["Deck \(deck + 1)", "FX", "FX 1 Enabled"]
        if djay.menuChecked(path) == on { return }
        try link.press(.fx1(deck))
        try await link.wait(0.2)
        guard djay.menuChecked(path) == on else { evidence?.feature("echo", deck, "failed"); throw BridgeIssue("FX 1 didn't switch \(on ? "on" : "off").") }
        if on { ownedFX.insert(deck) } else { ownedFX.remove(deck) }
        evidence?.feature("echo", deck, on ? "on" : "restored")
    }

    /// Returns a deck to neutral after a move: loops, echo, EQ kills and the
    /// filter as they were, and SYNC off on the now silent outgoing deck.
}

/// Knobs and FX aspect state (part 4 adds fields here).
struct KnobsState {}

extension Engine {
    func tidyKnobs(_ deck: Int) async {
        if ownedFX.contains(deck) { try? await fx(deck, false) }
        if filterTouched.contains(deck) { try? await filterReset(deck) }
    }
    func cleanUpKnobs() async { for deck in 0...1 { await tidyKnobs(deck) } }
    /// Namespaced steps `knob.*` and `fx.*`.
    func performKnobs(_ step: MoveStep, _ ctx: StepContext) async throws {
        throw BridgeIssue("Unknown knob step \(step.action).")
    }
    /// Live feature check (--extras) of this aspect's controls. Runs with both
    /// decks loaded and paused; must leave them paused and restored.
    func extrasKnobs(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {}
}
