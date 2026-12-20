import AppKit
import JavaScriptCore

// Channel faders, gain and key (tuners) (part 11). See docs/aspects/CONTRACT.md and docs/djay-controls.md.
/// Faders aspect state (part 11 adds fields here).
struct FadersState {}

extension Engine {
    func tidyFaders(_ deck: Int) async {}
    func cleanUpFaders() async {}
    /// Namespaced steps `fader / key.*`.
    func performFaders(_ step: MoveStep, _ ctx: StepContext) async throws {
        throw BridgeIssue("Unknown faders step \(step.action).")
    }
    /// Live feature check (--extras) of this aspect's controls. Runs with both
    /// decks loaded and paused; must leave them paused and restored.
    func extrasFaders(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {}
}
