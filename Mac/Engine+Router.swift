import AppKit

/// What a namespaced step needs to know when it runs.
struct StepContext {
    let from: Int                  // outgoing deck (0 or 1)
    let to: Int                    // incoming deck
    let deck: Int                  // the step's own deck: "out" → from, "in"/"mix" → to
    let beat: Double               // seconds per beat of the outgoing deck
    let holdLimit: Double?         // seconds until the next step is due, for held controls
}

// Routes namespaced transition steps ("xf.ramp", "eq.swap", "pad.set" …) to
// the aspect that owns the namespace. The table is fixed here so that each
// aspect only ever edits its own file. See docs/aspects/CONTRACT.md.
extension Engine {
    func performExtended(_ step: MoveStep, from: Int, beat: Double, holdLimit: Double?) async throws {
        let to = 1 - from
        let ctx = StepContext(from: from, to: to, deck: step.deck == "out" ? from : to, beat: beat, holdLimit: holdLimit)
        switch step.namespace {
        case "xf": try await performCrossfader(step, ctx)
        case "eq": try await performEQ(step, ctx)
        case "knob": try await performKnobs(step, ctx)
        case "fx":
            if step.action == "fx.brake" { try await performKnobs(step, ctx) } else { try await performSongFX(step, ctx) }
        case "phrase": try await performPhrase(step, ctx)
        case "struct": try await performStructure(step, ctx)
        case "loop": try await performLoops(step, ctx)
        case "tempo": try await performTempo(step, ctx)
        case "pad": try await performPads(step, ctx)
        case "jog": try await performJog(step, ctx)
        case "fader", "key": try await performFaders(step, ctx)
        case "lane": try await performLane(step, ctx)
        default: throw BridgeIssue("Unknown transition step \(step.action).")
        }
    }
}
