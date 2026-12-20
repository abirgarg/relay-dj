import AppKit
import JavaScriptCore

// Trigger pads and hot cues (part 9). See docs/aspects/CONTRACT.md and docs/djay-controls.md.
/// Pads aspect state (part 9 adds fields here).
struct PadsState {}

extension Engine {
    func tidyPads(_ deck: Int) async {}
    func cleanUpPads() async {}
    /// Namespaced steps `pad.*`.
    func performPads(_ step: MoveStep, _ ctx: StepContext) async throws {
        throw BridgeIssue("Unknown pads step \(step.action).")
    }
    /// Live feature check (--extras) of this aspect's controls. Runs with both
    /// decks loaded and paused; must leave them paused and restored.
    func extrasPads(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {}
}
