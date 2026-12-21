import Foundation

// Performs one planned transition step. Steps are timed in beats from the key
// moment (beat 0): the section boundary of the outgoing song where the drop,
// bass swap or cut lands. The engine schedules them on djay's bar grid; each
// operation verifies its own effect in djay and throws if it did not happen.
@MainActor
protocol DeckOps: AnyObject {
    func play(_ deck: Int) async throws
    func pause(_ deck: Int) async throws
    func fade(toward deck: Int, from: Double, to: Double, seconds: Double) async throws
    func transition(to deck: Int) async throws
    func crossfade(_ position: Double, toward deck: Int) async throws
    func sync(_ deck: Int) async throws
    func eq(_ deck: Int, _ band: Band, _ kill: Bool) async throws
    func filterStep(_ deck: Int, _ steps: Int) async throws
    func filterReset(_ deck: Int) async throws
    func loopSet(_ deck: Int, beats: Double) async throws
    func loopHalf(_ deck: Int) async throws
    func loopOff(_ deck: Int) async throws
    func roll(_ deck: Int, size: Int, seconds: Double) async throws
    func brake(_ deck: Int) async throws
    func fx(_ deck: Int, _ on: Bool) async throws
    func stepStarted(_ index: Int, _ label: String)
    /// Namespaced steps ("xf.ramp", "pad.set", …), routed to their aspect.
    func performExtended(_ step: MoveStep, from: Int, beat: Double, holdLimit: Double?) async throws
}

extension DeckOps {
    func performExtended(_ step: MoveStep, from: Int, beat: Double, holdLimit: Double?) async throws {
        throw BridgeIssue("Unsupported transition step \(step.action).")
    }
}

struct MoveStep {
    let beat: Double
    let action: String
    let deck: String          // "out", "in" or "mix"
    let number: Double?
    let text: String?
    let options: [String: Double]
    let strings: [String: String]      // text options of a namespaced step, e.g. lane: "eq.low"
    let customLabel: String?           // shown in Relay's step list, from the planner
    let leadBeats: Double?             // send-ahead in beats, e.g. quantized pad presses

    init?(_ raw: [String: Any]) {
        guard let beat = raw["beat"] as? Double ?? (raw["beat"] as? Int).map(Double.init),
              beat.isFinite, abs(beat) <= 4096,
              let action = raw["do"] as? String, !action.isEmpty, !action.hasPrefix("."), !action.hasSuffix("."),
              let deck = raw["deck"] as? String, ["in", "out", "mix"].contains(deck) else { return nil }
        self.beat = beat; self.action = action; self.deck = deck
        if let n = raw["arg"] as? Double { number = n } else if let n = raw["arg"] as? Int { number = Double(n) } else { number = nil }
        text = raw["arg"] as? String
        var o = [String: Double]()
        var t = [String: String]()
        if let dict = raw["arg"] as? [String: Any] {
            for (k, v) in dict {
                if let d = v as? Double { o[k] = d } else if let i = v as? Int { o[k] = Double(i) }
                else if let b = v as? Bool { o[k] = b ? 1 : 0 } else if let x = v as? String { t[k] = x }
            }
        }
        guard o.values.allSatisfy({ $0.isFinite && abs($0) <= 4096 }),
              number.map({ $0.isFinite && abs($0) <= 4096 }) ?? true else { return nil }
        options = o
        strings = t
        customLabel = (raw["label"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        leadBeats = raw["lead"] as? Double ?? (raw["lead"] as? Int).map(Double.init)
        guard leadBeats.map({ $0.isFinite && abs($0) <= 4 }) ?? true else { return nil }
    }

    /// "xf" for "xf.ramp"; empty for the classic single-word actions.
    var namespace: String { action.contains(".") ? String(action.split(separator: ".")[0]) : "" }

    var band: Band { Band(rawValue: text ?? "low") ?? .low }

    /// Seconds before its beat that a step is sent. Play, loops and rolls are
    /// sent early and land on the beat through djay's quantize; instant
    /// controls make up for reading djay's bar line a little late. Halving a
    /// loop waits until the loop has just restarted.
    func lead(_ secondsPerBeat: Double) -> Double {
        if let leadBeats { return leadBeats * secondsPerBeat }
        switch action {
        case "play", "loopSet": return 0.3 * secondsPerBeat
        case "roll": return 0.12 * secondsPerBeat
        case "loopHalf": return -0.06
        default: return 0.03
        }
    }

    var label: String {
        if let customLabel { return customLabel }
        let side = deck == "in" ? "incoming" : "outgoing"
        let bandName = ["low": "bass", "mid": "mids", "high": "highs"][text ?? "low"] ?? "bass"
        switch action {
        case "sync": return "Sync"
        case "lowKill": return deck == "in" ? "Cut incoming bass" : "Cut outgoing bass"
        case "lowRestore": return deck == "in" ? "Bass in" : "Restore bass"
        case "eqKill": return "Cut \(side) \(bandName)"
        case "eqRestore": return deck == "in" ? "\(bandName.prefix(1).uppercased() + bandName.dropFirst()) in" : "Restore \(bandName)"
        case "play": return "Start incoming"
        case "fade": return "Fade \(Int((options["from"] ?? 0) * 100))→\(Int((options["to"] ?? 1) * 100))%"
        case "xfade":
            if (number ?? 0.5) <= 0.01 { return "Back to outgoing" }
            return (number ?? 0.5) >= 0.99 ? "Crossfader across" : "Crossfader to centre"
        case "slam": return "Drop · crossfader slam"
        case "pause": return "Stop outgoing"
        case "transition": return "djay transition"
        case "filterStep": return deck == "in" ? ((number ?? 1) > 0 ? "Open incoming filter" : "Low-pass incoming") : "Filter rise"
        case "filterReset": return "Filter neutral"
        case "loopSet":
            if deck == "in" && number == 4 { return "Loop one bar" }
            return deck == "in" ? "Loop \(Int((number ?? 16) / 4)) bars" : "Loop \(Int(number ?? 4))"
        case "loopHalf": return "Loop ÷2"
        case "loopOff": return deck == "in" ? "Release incoming loop" : "Loop off"
        case "cutTo": return "Drop"
        case "roll": return "Roll 1/" + ["16", "8", "4", "2", "1"][max(0, min(4, Int(options["size"] ?? 3) - 1))]
        case "brake": return "Brake"
        case "fxOn": return "Echo on"
        case "fxOff": return "Echo off"
        default:
            // Builders label their steps; a few helper steps come unlabelled.
            let names = ["jog.check": "Check phase", "jog.align": "Nudge into phase", "jog.watch": "Ride the jog",
                         "phrase.check": "Check beat alignment", "tempo.check": "Check tempo", "eq.check": "Check EQ",
                         "fader.check": "Check channel", "knob.confirm": "Check filter", "loop.prep": "Confirm loop size"]
            return names[action] ?? action
        }
    }
}

@MainActor
struct MoveRunner {
    let ops: DeckOps
    let from: Int
    let beat: Double           // seconds per beat of the outgoing deck

    func perform(_ step: MoveStep, index: Int, holdLimit: Double? = nil) async throws {
        let to = 1 - from
        ops.stepStarted(index, step.label)
        let deck = step.deck == "out" ? from : to
        switch step.action {
        case "sync": try await ops.sync(deck)
        case "lowKill": try await ops.eq(deck, .low, true)
        case "lowRestore": try await ops.eq(deck, .low, false)
        case "eqKill": try await ops.eq(deck, step.band, true)
        case "eqRestore": try await ops.eq(deck, step.band, false)
        case "play": try await ops.play(deck)
        case "pause": try await ops.pause(deck)
        case "cutTo": try await ops.play(deck); try await ops.crossfade(1, toward: deck)
        case "slam": try await ops.crossfade(1, toward: to)
        case "xfade": try await ops.crossfade(step.number ?? 0.5, toward: to)
        case "transition": try await ops.transition(to: to)
        case "fade":
            let beats = step.options["beats"] ?? 16
            try await ops.fade(toward: to, from: step.options["from"] ?? 0, to: step.options["to"] ?? 1, seconds: beats * beat)
        case "filterStep": try await ops.filterStep(deck, Int(step.number ?? 1))
        case "filterReset": try await ops.filterReset(deck)
        case "loopSet", "loop": try await ops.loopSet(deck, beats: step.number ?? 4)
        case "loopHalf": try await ops.loopHalf(deck)
        case "loopOff": try await ops.loopOff(deck)
        case "roll":
            var seconds = (step.options["beats"] ?? 2) * beat
            if let holdLimit { seconds = min(seconds, holdLimit) }
            if seconds > 0.08 { try await ops.roll(deck, size: Int(step.options["size"] ?? 3), seconds: seconds) }
        case "brake": try await ops.brake(deck)
        case "fxOn": try await ops.fx(deck, true)
        case "fxOff": try await ops.fx(deck, false)
        default:
            guard !step.namespace.isEmpty else { throw BridgeIssue("Unknown transition step \(step.action).") }
            try await ops.performExtended(step, from: from, beat: beat, holdLimit: holdLimit)
        }
    }
}
