"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const jog = require("../Mac/techniques/jog");

test("jog registers with the technique loader", () => {
    assert.equal(require("../Mac/techniques").jog, jog);
});

test("phaseFix leaves small offsets alone and refuses beat slips", () => {
    assert.equal(jog.phaseFix({ offsetMs: 0, bpm: 128 }).fix, false);
    assert.equal(jog.phaseFix({ offsetMs: 15, bpm: 128 }).reason, "in phase");
    assert.equal(jog.phaseFix({ offsetMs: -14.9, bpm: 128 }).fix, false);
    // Half a beat at 128 BPM is 234 ms: never wrap a slip into a nudge.
    const slip = jog.phaseFix({ offsetMs: 234, bpm: 128 });
    assert.equal(slip.fix, false);
    assert.equal(slip.reason, "beat slip");
    for (const bad of [{}, { offsetMs: NaN, bpm: 128 }, { offsetMs: 20, bpm: 0 }, { offsetMs: 20, bpm: 128, bendPct: 0 },
                       { offsetMs: 20, bpm: 128, maxMs: -1 }, { offsetMs: "20", bpm: 128 }]) {
        assert.equal(jog.phaseFix(bad).fix, false);
        assert.equal(jog.phaseFix(bad).reason, "invalid");
    }
});

test("phaseFix direction: a late incoming deck is pushed ahead", () => {
    assert.equal(jog.phaseFix({ offsetMs: 25, bpm: 130 }).dir, 1);
    assert.equal(jog.phaseFix({ offsetMs: -25, bpm: 130 }).dir, -1);
});

test("phaseFix picks the gentlest bend that fits and corrects exactly", () => {
    for (const offsetMs of [16, 20, 30, 45, 60, -22, -50]) {
        for (const maxMs of [800, 1500, 3000]) {
            const f = jog.phaseFix({ offsetMs, bpm: 128, maxMs, maxPresses: 20 });
            assert.equal(f.fix, true);
            assert.ok(f.presses >= 1 && f.presses <= 20);
            assert.ok(f.holdMs <= maxMs);
            assert.ok(f.holdMs >= 1);
            assert.ok(Math.abs(f.correctedMs + f.residualMs - Math.abs(offsetMs)) < 0.2);
            if (f.presses > 1) {
                // One press fewer must not have fitted.
                assert.ok(Math.abs(offsetMs) / ((f.presses - 1) / 640) > maxMs || f.presses === 20);
            }
            if (f.reason === "full") assert.ok(f.residualMs <= 1);
        }
    }
    // A two-press pulse is 0.2 BPM: 0.15625 % at 128 BPM.
    const f = jog.phaseFix({ offsetMs: 20, bpm: 128, maxMs: 2000, maxPresses: 20 });
    assert.deepEqual([f.presses, f.holdMs, f.pct], [7, 1829, 1.094]);
    assert.equal(f.reason, "full");
});

test("phaseFix caps the bend and reports what is left", () => {
    const f = jog.phaseFix({ offsetMs: 100, bpm: 126, maxMs: 1000, maxPresses: 10 });
    assert.equal(f.presses, 10);
    assert.equal(f.holdMs, 1000);
    assert.equal(f.correctedMs, 15.9);
    assert.equal(f.residualMs, 84.1);
    assert.equal(f.reason, "partial");
});

test("phaseFix never holds a big bend for a few milliseconds", () => {
    const f = jog.phaseFix({ offsetMs: 18, bpm: 128, maxMs: 100, minHoldMs: 120 });
    assert.ok(f.holdMs <= 100);
    const g = jog.phaseFix({ offsetMs: 30, bpm: 128, bendPct: 2, maxMs: 3000, minHoldMs: 120 });
    assert.ok(g.holdMs >= 120 || g.presses === 1);
});

test("phaseFix honours a measured Pitch Bend size", () => {
    const f = jog.phaseFix({ offsetMs: 40, bpm: 140, bendPct: 4, maxMs: 1000, maxPresses: 1 });
    assert.equal(f.presses, 1);
    assert.equal(f.holdMs, 1000);
    assert.equal(f.reason, "full");
});

test("driftPerBar: equal tempos don't drift, a slower incoming falls behind", () => {
    assert.equal(jog.driftPerBar({ bpmA: 128, bpmB: 128 }), 0);
    const d = jog.driftPerBar({ bpmA: 128, bpmB: 127.872 }); // 0.1 % slower
    assert.ok(Math.abs(d - 1.875) < 1e-9);
    assert.ok(jog.driftPerBar({ bpmA: 128, bpmB: 128.2 }) < 0);
    assert.ok(Number.isNaN(jog.driftPerBar({ bpmA: 0, bpmB: 128 })));
    assert.ok(Number.isNaN(jog.driftPerBar({})));
});

test("needsWatch: never with SYNC, only for long or drifting layers", () => {
    assert.equal(jog.needsWatch({ sync: true, bpmA: 128, bpmB: 125, overlapBars: 64 }), false);
    // Residual 0.05 % at 128 BPM is 0.94 ms/bar: 8 bars stay under 15 ms.
    assert.equal(jog.needsWatch({ sync: false, bpmA: 128, bpmB: 128, overlapBars: 8 }), false);
    assert.equal(jog.needsWatch({ sync: false, bpmA: 128, bpmB: 128, overlapBars: 32 }), true);
    assert.equal(jog.needsWatch({ sync: false, bpmA: 128, bpmB: 127.872, overlapBars: 8 }), true);
    assert.equal(jog.needsWatch({ sync: false, bpmA: null, bpmB: 128, overlapBars: 8 }), true);
    assert.equal(jog.needsWatch({ sync: false, bpmA: 128, bpmB: 128, overlapBars: 0 }), false);
});

test("builders stay on the beat grid and use known verbs", () => {
    const all = [
        ...jog.align({ at: -28.1 }),
        ...jog.bend({ at: 3, dir: -1, ms: 400, pct: 0.5 }),
        ...jog.watch({ from: -32, beats: 32 }),
        ...jog.forLayer({ from: -64, beats: 64, sync: false, bpmA: 128, bpmB: 128 }),
    ];
    assert.ok(all.length > 0);
    for (const s of all) {
        assert.ok(["jog.align", "jog.bend", "jog.watch", "jog.check"].includes(s.do), s.do);
        assert.equal(s.beat * 4, Math.round(s.beat * 4));
        assert.ok(["in", "out"].includes(s.deck));
    }
});

test("bend clamps its arguments", () => {
    const [s] = jog.bend({ dir: 1, presses: 99, ms: 99999, pct: 9 });
    assert.deepEqual(s.arg, { dir: 1, ms: 1500 });
    assert.equal(jog.bend({ dir: -3 })[0].arg.dir, -1);
});

test("watch arms once and checks on beat 2 of every bar", () => {
    const steps = jog.watch({ from: -32, beats: 32 });
    assert.equal(steps[0].do, "jog.watch");
    assert.deepEqual(steps[0].arg, { beats: 32, toleranceMs: 15 });
    const checks = steps.slice(1).map(s => s.beat);
    assert.deepEqual(checks, [-27, -23, -19, -15, -11, -7, -3]);
    assert.equal(jog.watch({ from: 0, beats: 32, everyBars: 2 }).length, 4);
});

test("forLayer stays out of synced and short layers", () => {
    assert.deepEqual(jog.forLayer({ from: -64, beats: 64, sync: true, bpmA: 128, bpmB: 128 }), []);
    assert.deepEqual(jog.forLayer({ from: -32, beats: 32, sync: false, bpmA: 128, bpmB: 128 }), []);
    const short = jog.forLayer({ from: -48, beats: 48, sync: false, bpmA: 128, bpmB: 128 });
    assert.equal(short[0].do, "jog.align"); // 12 bars at 128 BPM leave 11.25 ms of residual.
    const tight = jog.forLayer({ from: -40, beats: 40, sync: false, bpmA: 128, bpmB: 128, toleranceMs: 20 });
    assert.deepEqual(tight.map(s => [s.do, s.beat]), [["jog.align", -7]]);
    const long = jog.forLayer({ from: -64, beats: 64, sync: false, bpmA: 128, bpmB: 128 });
    assert.equal(long[0].do, "jog.watch");
    assert.equal(long[0].beat, -32);
    assert.ok(long.every(s => s.beat < 0));
});

test("default estimate is a partial single step and bad watch spans are rejected", () => {
    const f = jog.phaseFix({ offsetMs: 35, bpm: 128 });
    assert.deepEqual([f.presses, f.pct, f.correctedMs, f.reason], [1, 0.156, 2.3, "partial"]);
    for (const beats of [NaN, Infinity, 0, -1, 4097]) assert.deepEqual(jog.watch({ beats }), []);
    assert.deepEqual(jog.bend({ dir: 0 }), []);
});

test("production Swift handler with virtual decks and synthetic drift", {
    skip: process.platform !== "darwin" && "macOS Swift simulation"
}, () => {
    const fs = require("node:fs"), path = require("node:path");
    const { execFileSync } = require("node:child_process");
    const dir = fs.mkdtempSync(path.join(require("node:os").tmpdir(), "relay-jog-"));
    try {
        const harness = path.join(dir, "Mock.swift"), exe = path.join(dir, "test");
        fs.writeFileSync(harness, String.raw`
import Foundation
struct BridgeIssue: Error { init(_ text: String) {} }
struct StepContext { let deck: Int; let holdLimit: Double?; let from = 0, to = 1, beat = 0.5 }
struct MoveStep { let action: String; let deck: String; let options: [String: Double] }
enum Key { case tempo(Int, up: Bool) }
enum Lane { case tempo(Int) }
class Engine {
    var jogState = JogState()
    var link: Engine? { self }
    var djay: Engine? { self }
    var evidence: Engine? { self }
    var drift: PhraseDrift?
    var pitch = 0.012
    var writes = [Int]()
    var synced: Bool? = false
    var allowed = true, paused = false, takeover = false
    var ignore = 0
    var time = 0.0
    var glideDeck: Int?
    func toggleState(_ name: String, _ d: Int) -> Bool? { synced }
    func phraseDrift(from: Int, to: Int) -> PhraseDrift? { drift }
    func tempoAllowsJog(_ d: Int) -> Bool { allowed }
    func ownsPair() -> Bool { true }
    func rampActive(_ lane: Lane) -> Bool { false }
    func laneValue(_ lane: Lane) -> Double? { (pitch * 1000).rounded() / 1000 }
    func feature(_ name: String, _ d: Int, _ value: String) {}
    func seconds(since: ContinuousClock.Instant) -> Double { time }
    func sampleGrid(_ d: Int) {}
    func wait(_ delay: Double) async throws { time += delay + 0.000001; if takeover { synced = true } }
    func requirePausedDecks() throws { if !paused { throw BridgeIssue("playing") } }
    func press(_ k: Key) throws {
        if case let .tempo(d, up) = k {
            writes.append((d + 1) * (up ? 1 : -1))
            if ignore != (writes.count + 1) / 2 { pitch += (up ? 0.1 : -0.1) / 128 }   // a lost pulse
        }
    }
    func run(_ action: String = "jog.align", _ d: Int = 1, _ limit: Double = 3) async throws {
        time = 0
        try await performJog(MoveStep(action: action, deck: d == 1 ? "in" : "out", options: ["dir": 1]),
                             StepContext(deck: d, holdLimit: limit))
    }
}
@main struct Test {
    static func main() async throws {
        func drift(_ ms: Double, _ proven: Bool = true) -> PhraseDrift {
            PhraseDrift(offsetMs: ms, rateMsPerSecond: 0, uncertaintyMs: 5, confidence: 1, canCorrect: proven)
        }
        let e = Engine()
        for value in [nil, drift(40, false), drift(20), drift(.nan), drift(230)] {
            e.drift = value
            try await e.run()
        }
        e.drift = drift(-50)
        try await e.run("jog.bend")
        try await e.run("jog.watch", 1, 0.3)
        try await e.run("jog.watch", 1, 2.0)
        for s in [true, nil] { e.synced = s; try await e.run() }
        e.synced = false
        e.allowed = false
        try await e.run()
        precondition(e.writes.isEmpty)
        e.allowed = true
        try await e.run("jog.check")
        try await e.run("jog.watch", 0)
        e.drift = drift(40)
        try await e.run("jog.bend")
        try await e.run("jog.align", 0)
        precondition(e.writes == [-2,-2,2,2,1,1,-1,-1,2,2,-2,-2,-1,-1,1,1] && abs(e.pitch - 0.012) < 1e-8)
        for failed in 1...3 {
            let f = Engine()
            f.drift = drift(50)
            f.ignore = failed
            f.takeover = failed == 3
            do { try await f.run(); fatalError("missing failure") } catch {}
            await f.cleanUpJog()
            precondition(f.writes == (failed == 2 ? [2,2,-2,-2] : [2,2]))
        }
        let parked = Engine()
        do { try await parked.extrasJog { _, body in try await body() }; fatalError() } catch {}
        precondition(parked.writes.isEmpty)
        parked.paused = true
        try await parked.extrasJog { _, body in try await body() }
        precondition(parked.writes == [2,2,-2,-2,-2,-2,2,2] && parked.jogState.pending == nil)
    }
}
`);
        execFileSync("swiftc", ["-swift-version", "5", path.resolve(__dirname, "../Mac/BarGrid.swift"),
            path.resolve(__dirname, "../Mac/Aspects/Jog.swift"), harness, "-o", exe], { cwd: dir });
        execFileSync(exe, [], { cwd: dir, timeout: 5000 });
    } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});
