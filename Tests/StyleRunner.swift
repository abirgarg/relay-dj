// Offline bridge test. Runs the bundled JavaScript through JavaScriptCore
// and the real MoveRunner, with in-memory decks and no AX or keyboard I/O.
import Foundation
import JavaScriptCore

@MainActor
private final class TestMixer: DeckOps {
    let from: Int
    var live: Set<Int>
    var fader = 0.0
    var kills = Set<String>(), loops = Set<Int>(), effects = Set<Int>(), filters = Set<Int>()
    var count = 0

    init(from: Int) { self.from = from; live = [from] }
    func stepStarted(_ index: Int, _ label: String) {
        precondition(index == count && !label.isEmpty)
        count += 1
    }
    func play(_ deck: Int) async throws {
        precondition(deck != from && live.insert(deck).inserted)
    }
    func pause(_ deck: Int) async throws {
        precondition(deck == from && fader == 1 && live.remove(deck) != nil)
    }
    func fade(toward deck: Int, from: Double, to: Double, seconds: Double) async throws {
        precondition(fader == from && to > from && seconds > 0)
        try await crossfade(to, toward: deck)
    }
    func crossfade(_ position: Double, toward deck: Int) async throws {
        precondition(deck != from && live.contains(deck) && (0...1).contains(position))
        fader = position
    }
    func sync(_ deck: Int) async throws { precondition(deck != from && !live.contains(deck)) }
    func eq(_ deck: Int, _ band: Band, _ kill: Bool) async throws {
        let key = "\(deck) \(band.rawValue)"
        if kill { precondition(kills.insert(key).inserted) }
        else { precondition(kills.remove(key) != nil) }
    }
    func filterStep(_ deck: Int, _ steps: Int) async throws {
        precondition(steps != 0)
        filters.insert(deck)
    }
    func filterReset(_ deck: Int) async throws { precondition(filters.remove(deck) != nil) }
    func loopSet(_ deck: Int, beats: Double) async throws {
        precondition([4.0, 16.0].contains(beats) && deck != from && !live.contains(deck))
        precondition(loops.insert(deck).inserted)
    }
    func loopOff(_ deck: Int) async throws { precondition(loops.remove(deck) != nil) }
    func roll(_ deck: Int, size: Int, seconds: Double) async throws {
        precondition(deck == from && live.contains(deck) && (2...4).contains(size) && seconds > 0)
    }
    func fx(_ deck: Int, _ on: Bool) async throws {
        if on { precondition(effects.insert(deck).inserted) }
        else { precondition(effects.remove(deck) != nil) }
    }
    func brake(_ deck: Int) async throws { preconditionFailure("unexpected brake") }
    func loopHalf(_ deck: Int) async throws { preconditionFailure("unexpected loop shortening") }
    func transition(to deck: Int) async throws { preconditionFailure("unexpected native transition") }
}

@main
@MainActor
private enum StyleRunner {
    static func main() async throws {
        let js = JSContext()!
        let path = CommandLine.arguments.dropFirst().first ?? "Mac/Planner.js"
        js.evaluateScript(try String(contentsOfFile: path, encoding: .utf8))
        precondition(js.exception == nil, String(describing: js.exception))
        let map: [[String: Any]] = zip(["Intro", "Groove", "Breakdown", "Buildup", "Drop", "Chorus", "Outro"],
                                       [8, 40, 8, 8, 16, 16, 16]).map { ["name": $0, "bars": $1] }
        let song: [String: Any] = ["map": map, "bpm": 126.0, "key": "8A", "energy": 0.6]
        let caps = ["sync": true, "eq": true, "filter": true, "step": true, "loops": true, "rolls": true, "fx": true]
        let styles = ["edit": ["hookReply", "skipBeat"], "hypnotic": ["spiral", "shadow"],
                      "techno": ["rollingLock", "pressure"], "latin": ["latinSwing"]]
        for (style, moves) in styles {
            var recent = [String]()
            for id in moves {
                let input: [String: Any] = ["style": style, "caps": caps, "recent": recent,
                    "out": song.merging(["index": 1, "barsLeft": 40]) { _, b in b }, "in": song,
                    "window": ["min": 10, "max": 48, "target": 40]]
                let raw = js.objectForKeyedSubscript("planHandoff")!.call(withArguments: [input])!
                guard js.exception == nil, let plan = raw.toDictionary(), let actual = plan["id"] as? String,
                      let rows = plan["steps"] as? [[String: Any]] else { fatalError("Bridge failed \(String(describing: js.exception))") }
                precondition(actual == id, "\(actual) instead of \(id)")
                let steps = rows.compactMap(MoveStep.init)
                precondition(!steps.isEmpty && rows.count == steps.count)
                for from in 0...1 {
                    let mixer = TestMixer(from: from)
                    let runner = MoveRunner(ops: mixer, from: from, beat: 60 / 126)
                    for (index, step) in steps.enumerated() { try await runner.perform(step, index: index) }
                    precondition(mixer.live == [1 - from] && mixer.fader == 1)
                    precondition(mixer.kills.isEmpty && mixer.loops.isEmpty && mixer.effects.isEmpty && mixer.filters.isEmpty)
                }
                print("Offline \(id) · \(steps.count) steps · both directions passed")
                recent.append(id)
            }
        }
    }
}
