// Offline bridge test. Runs the bundled technique modules and Planner.js
// through JavaScriptCore, then every move of every style through the real
// MoveStep parser and MoveRunner in both deck directions. An in-memory mixer
// simulates every namespaced step (crossfader, EQ, filter, effects, loops,
// tempo, pads, jog, channel faders) and checks what a DJ would hear:
// no crossfader move toward a silent deck, no lane collisions, no outgoing
// stop while it is in the mix, and every incoming control restored at the end.
// No AX, keyboard or audio I/O.
import Foundation
import JavaScriptCore

struct SimFailure: Error, CustomStringConvertible { let description: String }

@MainActor
private final class SimMixer: DeckOps {
    let from: Int
    var to: Int { 1 - from }
    var now = 0.0                       // beat of the step being performed
    var live: Set<Int>
    var count = 0
    // Crossfader toward the incoming deck: a ramp from → target over [start, end].
    var xfFrom = 0.0, xfTarget = 0.0, xfStart = -1e9, xfEnd = -1e9, xfBusy = -1e9
    var eq = [[0.5, 0.5, 0.5], [0.5, 0.5, 0.5]], eqBusy = [String: Double]()
    var filter = [0.5, 0.5], filterBusy = [-1e9, -1e9]
    var volume = [1.0, 1.0], gain = [0.5, 0.5]
    struct Effect {
        let setAt: Double, rated: Bool
        var onAt: Double?, offAt: Double?
        var busy = [String: Double]()
    }
    var effects = [String: Effect]()    // on the outgoing deck
    var bareGate: (from: Double, to: Double?)?      // chops with nothing underneath
    var rolling: Int?                   // the held fast loop: 5 = 1 beat, 4 = 1/2, 3 = 1/4
    let intoDrop: Bool                  // the incoming's drop lands on beat 0
    var loops = [false, false], armed = [false, false]
    var synced = false, jogged = 0, pads = 0
    var playAt: Double?, exitAt: Double?, filled = Set<Double>()
    var failures = [String]()

    init(from: Int, intoDrop: Bool) { self.from = from; self.intoDrop = intoDrop; live = [from] }

    func fail(_ message: String) { failures.append("beat \(now): \(message)") }
    func expect(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { fail(message()) } }

    func xf(_ t: Double) -> Double {
        if t >= xfEnd { return xfTarget }
        if t <= xfStart { return xfFrom }
        return xfFrom + (xfTarget - xfFrom) * (t - xfStart) / (xfEnd - xfStart)
    }
    func moveXF(to target: Double, beats: Double) {
        expect(now >= xfBusy - 1e-9, "crossfader move before the previous one landed")
        expect(target <= 0.01 || live.contains(to), "crossfader opens toward a silent incoming")
        expect(target >= 0.99 || live.contains(from), "crossfader returns to a stopped outgoing")
        if target == 1 { exitAt = now + beats }
        xfFrom = xf(now); xfTarget = target; xfStart = now; xfEnd = now + max(0, beats); xfBusy = xfEnd
    }
    func sounding(_ effect: String) -> Bool { effects[effect].map { $0.onAt != nil && $0.offAt == nil } ?? false }
    var covered: Bool { xf(now) >= 0.4 && live.contains(to) }
    var masked: Bool { xf(now) <= 0.005 && !live.contains(to) }
    func band(_ name: String?) -> Int { ["low": 0, "mid": 1, "high": 2][name ?? "low"] ?? 0 }
    func eqLane(_ deck: Int, _ b: Int, beats: Double) {
        let key = "\(deck)-\(b)"
        expect(now >= (eqBusy[key] ?? -1e9) - 1e-9, "two EQ moves on one band")
        eqBusy[key] = now + beats
    }

    // MARK: classic DeckOps
    func stepStarted(_ index: Int, _ label: String) {
        if index != count || label.isEmpty { fail("step order or label") }
        count += 1
    }
    func play(_ deck: Int) async throws {
        expect(deck == to && !live.contains(deck), "Play on the wrong deck")
        expect(xf(now) <= 0.005, "incoming started with the crossfader open")
        playAt = now
        live.insert(deck)
    }
    func pause(_ deck: Int) async throws {
        expect(deck == from, "pause on the incoming deck")
        expect(now >= xfEnd - 1e-9 && xf(now) >= 0.995, "outgoing paused while still in the mix")
        expect(live.contains(to), "outgoing paused before the incoming plays")
        expect(!effects.keys.contains(where: sounding), "outgoing paused with an effect on")
        expect(rolling == nil, "outgoing paused in a fast loop")
        live.remove(deck)
    }
    func fade(toward deck: Int, from: Double, to: Double, seconds: Double) async throws { fail("blocking fade in a new move") }
    func crossfade(_ position: Double, toward deck: Int) async throws { fail("legacy crossfader jump in a new move") }
    func transition(to deck: Int) async throws {
        expect(deck == to && !live.contains(deck) && xf(now) <= 0.005, "djay transition from a parked incoming")
        playAt = now
        live.insert(deck)
        moveXF(to: 1, beats: 32)
    }
    func sync(_ deck: Int) async throws { expect(deck == to && !live.contains(deck), "sync on a parked incoming"); synced = true }
    func eq(_ deck: Int, _ band: Band, _ kill: Bool) async throws { fail("legacy EQ kill in a new move") }
    func filterStep(_ deck: Int, _ steps: Int) async throws { fail("legacy filter step in a new move") }
    func filterReset(_ deck: Int) async throws { fail("legacy filter reset in a new move") }
    func loopSet(_ deck: Int, beats: Double) async throws { fail("legacy loop in a new move") }
    func loopHalf(_ deck: Int) async throws { fail("loop halving") }
    func loopOff(_ deck: Int) async throws { fail("legacy loop release in a new move") }
    func roll(_ deck: Int, size: Int, seconds: Double) async throws { fail("legacy roll in a new move") }
    func brake(_ deck: Int) async throws { fail("brake in a new move") }
    func fx(_ deck: Int, _ on: Bool) async throws { fail("legacy FX switch in a new move") }

    // MARK: namespaced steps
    func performExtended(_ step: MoveStep, from out: Int, beat: Double, holdLimit: Double?) async throws {
        let d = step.deck == "out" ? from : to
        let o = step.options, s = step.strings
        switch step.action {
        case "xf.curve": expect(xf(now) <= 0.01 || xf(now) >= 0.99, "curve changed mid-mix")
        case "xf.ramp":
            expect((o["beats"] ?? 0) >= 1, "crossfader ramp shorter than a beat")
            moveXF(to: o["to"] ?? -1, beats: o["beats"] ?? 0)
        case "xf.cut":
            let p = xf(now)
            expect(p > 0.01 && p < 0.99 && live.contains(to) && live.contains(from), "cut without both layers in the mix")
            moveXF(to: o["to"] ?? -1, beats: 0)
        case "xf.slam":
            expect(step.beat == 0, "slam off the one")
            moveXF(to: 1, beats: 0)
        case "xf.stab":
            expect(abs(xf(now) - 0.5) < 0.011 && now >= xfBusy, "stabs from a settled centre")
            expect(live.contains(to) && live.contains(from), "stabs need both layers")
            xfBusy = now + (o["beats"] ?? 4)
        case "eq.ramp", "eq.restore", "eq.carve":
            let b = band(s["band"])
            eqLane(d, b, beats: o["beats"] ?? 4)
            if step.action == "eq.ramp" { eq[d][b] = o["to"] ?? -1 }
            else if step.action == "eq.restore" { eq[d][b] = 0.5 }
            else { eq[d][b] = 0.5 * (1 - (o["depth"] ?? 0.4)) }
            expect((0...1).contains(eq[d][b]), "EQ target out of range")
        case "eq.swap":
            let b = band(s["band"])
            expect(step.deck == "mix" && abs(eq[to][b] - (o["floor"] ?? 0.05)) < 0.026, "swap needs the incoming band parked")
            expect(b != 0 || step.beat == 0, "bass swap off the one")
            eqLane(to, b, beats: o["beats"] ?? 1); eqLane(from, b, beats: o["beats"] ?? 1)
            eq[to][b] = 0.5; eq[from][b] = o["floor"] ?? 0.05
        case "eq.trade":
            for name in (s["bands"] ?? "").split(separator: ",").map(String.init) {
                let b = band(name)
                expect(b != 0, "bass trade")
                expect(eq[to][b] < 0.5 - 1e-9, "trade needs the incoming band ducked")
                eqLane(to, b, beats: o["beats"] ?? 8); eqLane(from, b, beats: o["beats"] ?? 8)
                eq[to][b] = 0.5; eq[from][b] = o["floor"] ?? 0.3
            }
        case "eq.check", "eq.stab", "eq.release": break
        case "knob.filter":
            expect(now >= filterBusy[d] - 1e-9, "two filter moves at once")
            expect(abs((o["to"] ?? 0.5) - filter[d]) < 0.15 || (o["beats"] ?? 0) >= 1 || (d == to && masked), "filter jump")
            filter[d] = o["to"] ?? 0.5
            filterBusy[d] = now + (o["beats"] ?? 4)
        case "knob.confirm": expect(abs((o["to"] ?? -1) - filter[d]) < 0.001, "filter confirm mismatch")
        case "knob.breathe":
            expect(now >= filterBusy[d] - 1e-9 && live.contains(d), "breathing on a busy or stopped filter")
            filterBusy[d] = now + (o["beats"] ?? 32)
        case "fx.set":
            let name = s["effect"] ?? "?"
            expect(step.deck == "out" && ["echo", "flanger", "gate"].contains(name) && effects[name] == nil, "effect set up twice or on the wrong deck")
            expect((0.05...1).contains(o["wet"] ?? -1) && (name == "flanger") == (o["rate"] == nil), "effect without a level or a division")
            effects[name] = Effect(setAt: now, rated: o["rate"] != nil)
        case "fx.on":
            guard let name = s["effect"], let e = effects[name] else { return fail("effect on before its set-up") }
            expect(e.onAt == nil && now >= e.setAt + 2, "no time to set the effect up")
            expect(live.contains(from) && xf(now) < 0.99, "effect on a song that nobody hears")
            expect(effects.keys.filter(sounding).count < 2 && !(name == "gate" ? sounding("echo") : name == "echo" && sounding("gate")), "crowded effects")
            if name == "gate", !covered { bareGate = (now, nil) }
            effects[name]!.onAt = now
        case "fx.ramp":
            guard let name = s["effect"], let lane = s["lane"], sounding(name) else { return fail("sweep of an effect that is off") }
            expect(now >= (effects[name]!.busy[lane] ?? -1e9) - 1e-9 && (0...1).contains(o["to"] ?? -1), "two sweeps on one effect control")
            effects[name]!.busy[lane] = now + (o["beats"] ?? 4)
        case "fx.rate":
            guard let name = s["effect"], sounding(name), effects[name]!.rated else { return fail("division of an effect that is off") }
            expect([0.25, 0.5, 0.75, 1].contains(o["rate"] ?? 0), "unknown division")
        case "fx.off":
            guard let name = s["effect"], sounding(name) else { return fail("effect off without on") }
            expect(effects[name]!.busy.values.allSatisfy { $0 <= now + 1e-9 }, "effect off during its sweep")
            expect(now - effects[name]!.onAt! <= (name == "flanger" ? 32 : 8), "effect on for too long")
            if name == "gate" { bareGate?.to = now }
            effects[name]!.offAt = now
        case "loop.rollTo":
            let size = Int(o["size"] ?? 0)
            expect(step.deck == "out" && live.contains(from) && !loops[from], "fast loop on a stopped or looping deck")
            expect(intoDrop && o["drop"] == 0 && now >= -8 && now < 0, "fast loop away from a drop")
            expect((3...5).contains(size) && size < (rolling ?? 6), "fast loops get shorter, down to a quarter beat")
            rolling = size
        case "loop.rollOff":
            expect(rolling != nil && now == 0, "fast loop not released on the drop")
            rolling = nil
        case "loop.prep": expect(!loops[d], "resizing an active loop")
        case "loop.extend":
            expect(!loops[d], "loop already active")
            loops[d] = true
            if !live.contains(d) { armed[d] = true; expect(masked, "intro loop armed on an audible deck") }
        case "loop.hold", "loop.build":
            expect(live.contains(d) && !loops[d] && rolling == nil, "hold a playing groove once")
            loops[d] = true
        case "loop.halve": expect(loops[d] && step.deck == "out", "halving outside a build")
        case "loop.release":
            expect(loops[d] && live.contains(d), "release a playing loop")
            let exit = o["at"] ?? -1, length = o["beats"] ?? 0
            expect(exit.truncatingRemainder(dividingBy: 32) == 0 && now == exit - min(4, length / 2), "incorrect loop release")
            loops[d] = false
        case "loop.fill", "loop.roll", "pad.stab", "pad.juggle":
            expect(live.contains(d) && !loops[d] && (d == to || rolling == nil), "fill on a stopped or looping deck")
            expect((o["beats"] ?? 1) <= 1, "fill longer than a beat")
            if step.namespace == "pad" {
                let juggle = step.action == "pad.juggle"
                expect(now < 0 && o["size"] == (juggle ? 3 : 4) && o["beats"] == (juggle ? 1 : 0.75), "unsupported pad fill")
            }
            let end = now + (step.namespace == "pad" ? 1 : (o["beats"] ?? 1))
            expect(end.truncatingRemainder(dividingBy: 32) == 0 && filled.insert(end).inserted, "stacked or off-phrase fill")
            pads += 1
        case "pad.prepare":
            expect(d == to && masked && !loops[d] && o["entry"] != nil && s["role"] == "drop", "unverified pad cue")
        case "tempo.prepare", "tempo.match": expect(!live.contains(to), "tempo meet after the incoming started")
        case "tempo.sync": expect(d == to && !live.contains(to), "SYNC on a playing incoming"); synced = true
        case "tempo.check", "tempo.lock": break
        case "tempo.glide": expect(d == to, "glide on the outgoing deck")
        case "tempo.ramp", "tempo.unsync": fail("unexpected tempo step \(step.action)")
        case "jog.align", "jog.watch", "jog.check", "jog.bend":
            expect(live.contains(d) && !synced, "jog on a stopped or synced deck")
            jogged += 1
        case "fader.ramp":
            let lane = s["lane"] ?? "volume", target = o["to"] ?? -1
            if lane == "gain" { expect(d == to && masked && (0.35...0.6).contains(target), "gain trim on an audible deck") ; gain[d] = target }
            else {
                if d == to { expect(target >= 0.65 && (masked || live.contains(d)), "incoming level") }
                else { expect(target >= 0.8 && live.contains(to) && live.contains(from), "outgoing ride while both play") }
                volume[d] = target
            }
        case "fader.restore": if (s["lane"] ?? "volume") == "volume" { volume[d] = 1 } else { gain[d] = 0.5 }
        case "fader.matchGain": expect(d == to && masked, "gain match on an audible deck")
        case "fader.check", "phrase.check": break
        case "key.shift", "key.match", "key.restore": expect(d == to && masked, "key change on an audible deck")
        default: fail("unsimulated step \(step.action)")
        }
    }

    func finish(designedDrop: Bool) {
        if let playAt, let exitAt {
            expect(designedDrop ? (playAt == 0 && exitAt == 0) : exitAt - playAt >= 32, "unexpected short overlap")
        } else { fail("missing transport or exit") }
        now = 1e6
        expect(live == [to], "only the incoming deck plays at the end")
        expect(xf(now) >= 0.995, "crossfader across at the end")
        expect(eq[to].allSatisfy { abs($0 - 0.5) < 1e-9 }, "incoming EQ restored")
        expect(abs(filter[to] - 0.5) < 1e-9, "incoming filter neutral")
        expect(abs(volume[to] - 1) < 1e-9, "incoming channel fully open")
        expect(effects.values.allSatisfy { $0.onAt != nil && $0.offAt != nil }, "every effect used and released")
        // Half of every chop is silence: alone it may only lead into a drop.
        if let bareGate { expect(intoDrop && bareGate.to == 0 && exitAt == 0, "chops leave holes in the music") }
        expect(!loops[0] && !loops[1] && rolling == nil, "loops released")
    }
}

@main
@MainActor
private enum StyleRunner {
    static func load(_ js: JSContext, _ planner: String) throws {
        let dir = (planner as NSString).deletingLastPathComponent + "/techniques"
        let files = try FileManager.default.contentsOfDirectory(atPath: dir)
            .filter { $0.hasSuffix(".js") && $0 != "index.js" }.sorted()
        for f in files {
            js.evaluateScript(try String(contentsOfFile: dir + "/" + f, encoding: .utf8))
            guard js.exception == nil else { throw SimFailure(description: "\(f): \(String(describing: js.exception))") }
        }
        js.evaluateScript(try String(contentsOfFile: planner, encoding: .utf8))
        guard js.exception == nil else { throw SimFailure(description: "Planner: \(String(describing: js.exception))") }
    }

    static func map(_ list: [(String, Int)]) -> [[String: Any]] { list.map { ["name": $0.0, "bars": $0.1] } }

    static var effects = 0, fastLoops = 0        // plans that use them

    static func run(_ rows: [[String: Any]], label: String, designedDrop: Bool = false, intoDrop: Bool = false) async throws -> Int {
        let steps = rows.compactMap(MoveStep.init)
        guard !steps.isEmpty, steps.count == rows.count else { throw SimFailure(description: "\(label): unparsable steps") }
        let ordered = steps.enumerated().sorted { ($0.element.beat, $0.offset) < ($1.element.beat, $1.offset) }.map(\.element)
        for from in 0...1 {
            let mixer = SimMixer(from: from, intoDrop: intoDrop)
            let runner = MoveRunner(ops: mixer, from: from, beat: 60 / 128)
            for (index, step) in ordered.enumerated() {
                mixer.now = step.beat
                try await runner.perform(step, index: index, holdLimit: 0.4)
            }
            mixer.finish(designedDrop: designedDrop)
            if !mixer.failures.isEmpty {
                throw SimFailure(description: "\(label) deck \(from + 1)→\(2 - from): " + mixer.failures.prefix(4).joined(separator: "; "))
            }
        }
        if steps.contains(where: { $0.action == "fx.on" }) { effects += 1 }
        if steps.contains(where: { $0.action == "loop.rollTo" }) { fastLoops += 1 }
        return steps.count
    }

    static func main() async throws {
        let js = JSContext()!
        let path = CommandLine.arguments.dropFirst().first ?? "Mac/Planner.js"
        try load(js, path)
        guard let table = js.evaluateScript("JSON.stringify(Object.fromEntries(Object.entries(STYLES).map(([k, v]) => [k, Object.keys(v.moves)])))")?.toString(),
              let styles = try JSONSerialization.jsonObject(with: Data(table.utf8)) as? [String: [String]] else {
            throw SimFailure(description: "No style table")
        }
        // Section pairs that put the key moment on a groove, a breakdown and a build.
        let outgoing = map([("Intro", 16), ("Groove", 32), ("Breakdown", 16), ("Buildup", 8), ("Drop", 32), ("Groove", 32), ("Outro", 16), ("Trim", 0)])
        let incoming = map([("Intro", 16), ("Groove", 16), ("Buildup", 8), ("Drop", 32), ("Breakdown", 16), ("Drop", 32), ("Outro", 16), ("Trim", 0)])
        let windows: [(index: Int, left: Double, target: Double)] = [(1, 30, 30), (1, 30, 46), (1, 30, 54), (2, 10, 12), (0, 12, 44), (1, 30, 100)]
        let full: [String: Bool] = ["eq": true, "filter": true, "loops": true, "rolls": true, "sync": true, "step": true, "native": true,
            "quantize": true, "volume": true, "gain": true, "xfCurve": true, "echo": true, "flanger": true, "gate": true, "drops": true]
        let manual = full.merging(["sync": false, "echo": false, "flanger": false, "gate": false]) { _, b in b }
        let bare: [String: Bool] = ["step": true, "quantize": true, "drops": true]
        let filterOnly = bare.merging(["filter": true]) { _, b in b }
        var total = 0, moves = 0
        for style in styles.keys.sorted() {
            for id in styles[style] ?? [] {
                for (capsName, caps) in [("full", full), ("manual tempo", manual), ("filter only", filterOnly), ("bare", bare)] {
                    var found: [String: Any]?
                    for w in windows where found == nil {
                        for inBpm in [128.0, 130.5] where found == nil {
                            let input: [String: Any] = ["style": style, "caps": caps, "recent": [String](), "progress": 0.6,
                                "out": ["map": outgoing, "index": w.index, "barsLeft": w.left, "bpm": 128.0, "nativeBpm": 128.0, "key": "8A", "complete": true],
                                "in": ["map": incoming, "bpm": inBpm, "nativeBpm": inBpm, "key": "9A"],
                                "window": ["min": 4, "max": 200, "target": w.target]]
                            let raw = js.objectForKeyedSubscript("planHandoff")!.call(withArguments: [input, ["only": id]])
                            guard js.exception == nil else { throw SimFailure(description: "\(style)/\(id): \(String(describing: js.exception))") }
                            if let p = raw?.toDictionary() as? [String: Any], p["id"] as? String == id { found = p }
                        }
                    }
                    guard let plan = found, let rows = plan["steps"] as? [[String: Any]] else {
                        // Without its controls a drop move may simply not exist; a groove move always must.
                        if capsName == "full" || capsName == "manual tempo" { throw SimFailure(description: "\(style)/\(id) has no plan with \(capsName) controls") }
                        continue
                    }
                    // The section of the incoming that starts on beat 0.
                    let names = incoming.compactMap { $0["name"] as? String }, bars = incoming.compactMap { $0["bars"] as? Int }
                    let landing = (plan["entry"] as? Int).map { bars[..<$0].reduce(0, +) + (plan["keyOffset"] as? Int ?? 0) }
                    let intoDrop = names.indices.contains { names[$0] == "Drop" && bars[..<$0].reduce(0, +) == landing }
                    total += try await run(rows, label: "\(style)/\(id) (\(capsName))", designedDrop: plan["designedDrop"] as? Bool == true, intoDrop: intoDrop)
                    moves += 1
                }
                print("Offline \(style) · \(id) · both directions passed")
            }
        }
        for id in ["blend", "longBlend", "emergency", "quickTrade", "native"] {
            for caps in [full, bare.merging(["native": true]) { _, b in b }] {
                let raw = js.objectForKeyedSubscript("moveSteps")!.call(withArguments: [id, caps, ["bpm": 128, "nextBpm": 129, "style": "mainstage"]])
                guard js.exception == nil, let plan = raw?.toDictionary() as? [String: Any], let rows = plan["steps"] as? [[String: Any]] else {
                    throw SimFailure(description: "fixed \(id) failed")
                }
                total += try await run(rows, label: "fixed \(id)")
                moves += 1
            }
            print("Offline fixed · \(id) · both directions passed")
        }
        // Exercise real fallback selection in addition to forced recipes.
        for style in styles.keys.sorted() {
            var recent = [String]()
            for left in [32, 24, 16, 4, 4] {
                let input: [String: Any] = ["style": style, "caps": full, "recent": recent,
                    "bpm": 128, "nextBpm": 129, "barsLeft": left, "room": 120, "incomingRoom": 120]
                let raw = js.objectForKeyedSubscript("chooseMove")!.call(withArguments: [input])
                guard js.exception == nil, let p = raw?.toDictionary() as? [String: Any],
                      let id = p["id"] as? String, id != recent.last, p["designedDrop"] as? Bool == false,
                      let rows = p["steps"] as? [[String: Any]] else { throw SimFailure(description: "fallback \(style) failed") }
                recent.append(id)
                total += try await run(rows, label: "fallback \(style)/\(id)")
                moves += 1
            }
        }
        guard effects > 0, fastLoops > 0 else { throw SimFailure(description: "\(effects) plans with effects, \(fastLoops) with fast loops") }
        print("Style runner: \(moves) plans, \(total) steps, both directions, no failures; \(effects) use effects, \(fastLoops) build into a drop with fast loops")
    }
}
