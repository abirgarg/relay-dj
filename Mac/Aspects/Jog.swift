import AppKit
import JavaScriptCore

// Jog wheel, pitch bend and nudges (part 10). See docs/aspects/CONTRACT.md and docs/djay-controls.md.
/// Jog aspect state (part 10 adds fields here).
struct JogState {}

extension Engine {
    func tidyJog(_ deck: Int) async {}
    func cleanUpJog() async {}
    /// Namespaced steps `jog.*`.
    func performJog(_ step: MoveStep, _ ctx: StepContext) async throws {
        throw BridgeIssue("Unknown jog step \(step.action).")
    }
    /// Live feature check (--extras) of this aspect's controls. Runs with both
    /// decks loaded and paused; must leave them paused and restored.
    func extrasJog(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {}
}
