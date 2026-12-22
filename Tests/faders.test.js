"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { spawnSync } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const F = require("../Mac/techniques/faders");
const caps = { volume: true, gain: true, keyShift: true, keyRestoreSafe: true, keyMatch: true };
const source = name => fs.readFileSync(path.join(__dirname, "../Mac", name + ".swift"), "utf8");
const swift = source("Aspects/Faders");

test("a channel overlay is optional and only uses positively available controls", () => {
    assert.equal(globalThis.RelayTechniques.faders, F);
    for (const absent of [undefined, null, {}, { volume: 1, gain: "true", keyShift: true }]) {
        assert.deepEqual(F.blend({ caps: absent, key: "C", nextKey: "B" }), []);
    }
    for (const issue of [{ at: 0.5 }, { at: -4096 }, { at: 4096 }, { beats: 8 }, { beats: 36 },
        { beats: 288 }, { level: 0 }, { level: 1 }, { level: NaN }]) {
        assert.deepEqual(F.blend({ caps, ...issue }), []);
    }
    assert.deepEqual(F.blend({ caps: { gain: true } }).map(x => x.do), ["fader.matchGain", "fader.check"]);
    assert.ok(F.blend({ caps: { volume: true } }).every(s => s.arg.lane === "volume"));
});

test("ramp builders reject unsafe floors, invalid timings and outgoing gain changes", () => {
    for (const bad of [{ deck: "mix" }, { lane: "filter" }, { deck: "out", to: 0.75 },
        { deck: "out", lane: "gain", to: 0.4 }, { lane: "gain", to: 0.61 }, { to: 0.64 },
        { to: 1.1 }, { to: NaN }, { beats: 0.5 }, { beats: 257 }, { at: 0.3 }, { curve: "cut" }]) {
        assert.deepEqual(F.ramp({ at: 0, to: 0.8, ...bad }), []);
    }
    assert.equal(F.restore({ at: 3.25, beats: 2.5 })[1].beat, 6.25);
    assert.deepEqual(F.matchGain({ at: Infinity }), []);
});

test("tuning needs exact free capability, inverse and one semitone of relative-major distance", () => {
    const tune = (key, nextKey, allowed = caps) => F.tune({ at: -8, caps: allowed, key, nextKey });
    for (const unsafe of [{}, { keyRestoreSafe: false }, { keyShift: false }, { keyShift: 1 }]) {
        assert.deepEqual(tune("D", "Eb", Object.keys(unsafe).length ? { ...caps, ...unsafe } : unsafe), []);
    }
    for (const bad of ["", "D", "Am", "8A", "8B", "B, +1", "13A", "B major?", "--", null]) {
        assert.deepEqual(tune("C", bad), []);
    }
    for (const [out, incoming, n] of [["C", "B", 1], ["D", "e flat", -1], ["8B", "1B", 1],
        ["A minor", "G sharp minor", 1], ["D♭", "C", 1]]) {
        const [s] = tune(out, incoming);
        assert.equal(s.do, "key.match");
        assert.equal(s.arg.semitones, n);
        assert.equal(s.deck, "in");
    }
    assert.equal(tune("C", "B", { ...caps, keyMatch: false })[0].do, "key.shift");
    assert.equal(tune("C", "G#m")[0].do, "key.shift");
});

test("simulate 8–64 bars both directions over a complete base crossfade", () => {
    for (const out of [0, 1]) for (const beats of [32, 64, 128, 256]) {
        const steps = F.blend({ at: -beats, beats, caps, key: "C", nextKey: "B" });
        const [key, gain, prep, gainRead, prepRead, open, openRead, exit, exitRead] = steps;
        assert.equal(key.beat, -beats - 8);
        assert.equal(gain.do, "fader.matchGain");
        assert.ok(gainRead.beat <= -beats - 1 && prepRead.beat <= -beats - 1);
        assert.ok(open.beat > -beats && openRead.beat < exit.beat && exitRead.beat < 0);
        for (const [ride, read] of [[gain, gainRead], [prep, prepRead], [open, openRead], [exit, exitRead]]) {
            assert.equal(read.do, "fader.check");
            assert.equal(read.deck, ride.deck);
            assert.equal(read.beat, ride.beat + ride.arg.beats + 0.5);
            assert.equal(read.arg.lane, ride.arg.lane);
        }
        assert.ok(steps.every(s => Number.isInteger(s.beat * 4) && /^(key|fader)\./.test(s.do)));
        for (let beat = -beats; beat <= 0; beat += 0.25) {
            const level = [1, 1], progress = s => Math.max(0, Math.min(1, (beat - s.beat) / s.arg.beats));
            level[1 - out] = 1 - (1 - prep.arg.to) * (1 - progress(open)) ** 2;
            level[out] = 1 - (1 - exit.arg.to) * progress(exit) ** 2;
            const xf = out === 0 ? 1 + beat / beats : -beat / beats;
            assert.ok(level[0] * (1 - xf) + level[1] * xf >= 0.75);
            if (beat === 0) assert.equal(level[1 - out], 1);
        }
    }
});

// Use the production quantizer, ownership state, key parser and automation
// clock. Substitute a step counter for the physical control. No AX or GUI.
test("Swift rides restore the exact offset at every interruption and refuse stale readings", t => {
    const lanes = source("AutomationLanes");
    const policy = swift.slice(swift.indexOf("enum ChannelLevel"), swift.indexOf("extension Engine"));
    const clocks = lanes.slice(lanes.indexOf("enum Curve:"), lanes.indexOf("struct TickHistogram"));
    const program = [
        "import Foundation",
        "enum Lane: Hashable { case crossfader, volume(Int), gain(Int), tempo(Int) }",
        "struct BridgeIssue: Error { init(_ text: String) {} }",
        policy, clocks,
        `
        for bad in ["B", "B,", "B,,0", "B, --1", "unknown, 0", "E, 1 st extra", "A, +13", "012B, 0", "B, 0,"] {
            precondition(KeyReadout.parse(bad) == nil)
        }
        let a = KeyReadout.parse("e flat minor, −1 st")!
        precondition(a.shift == -1 && a.key == FaderKey("D#m"))
        precondition(FaderKey("8B") == FaderKey("C"))
        precondition(FaderKey("8A") == FaderKey("Am"))
        precondition(FaderKey("C")!.step(toward: FaderKey("B")!) == -1)
        precondition(ChannelLevel.trim(0.43, toward: 0.42, gain: true, outgoing: false) == nil)
        precondition(ChannelLevel.trim(0.42, toward: 0.50, gain: true, outgoing: false) == nil)
        precondition(ChannelLevel.trim(0.53, toward: 0.42, gain: true, outgoing: true) == nil)
        for d in 0...1 {
            for lane in [Lane.volume(d), .gain(d)] {
                let gain = lane == .gain(d)
                for original in (gain ? [0.42, 0.53, 0.65] : [0.82, 0.91, 0.97, 1]) {
                    let target = ChannelLevel.trim(original, toward: gain ? 0.35 : 0.65, gain: gain, outgoing: false)!
                    if gain { precondition(ChannelLevel.same(original - target, 0.05)) }
                    let begin = ContinuousClock.now
                    var ramp = Ramp(lane: lane, from: original, to: target, start: begin, seconds: 1,
                        curve: .sCurve, sent: original, lastSend: nil, lastRead: begin)
                    var ride = FadersState.Ride(track: "sample", original: original, expected: original, target: target, phase: .preparation)
                    var actual = original, finished = false
                    for tick in 0...200 {
                        let result = try ramp.advance(at: begin.advanced(by: .milliseconds(8 * tick)), quantum: 0.05,
                            learn: tick == 0, gap: 0.015, read: { actual }, send: { up in
                                let previous = actual
                                let next = ride.next(up: up, actual: actual)!
                                actual = ((actual - 0.05) * 100).rounded() / 100
                                ride.expected = next
                                precondition(ride.owns(actual))
                                precondition(!ride.owns(nil) && !ride.owns(.nan) && !ride.owns(previous))
                                precondition(ride.next(up: up, actual: previous) == nil)
                                precondition(ride.next(up: !up, actual: actual) == nil)
                                precondition(ride.next(up: up, actual: actual - 0.05) == nil)
                                var interrupted = ride
                                interrupted.target = original
                                var restored = actual
                                while !ChannelLevel.same(restored, original) {
                                    interrupted.expected = interrupted.next(up: true, actual: restored)!
                                    restored = ((restored + 0.05) * 100).rounded() / 100
                                }
                                precondition(interrupted.owns(original))
                                precondition(interrupted.next(up: true, actual: original) == nil)
                            })
                        if result.finished { finished = true; break }
                    }
                    precondition(finished && ride.owns(target))
                }
            }
        }
        print("verified")
        `
    ].join("\n");
    const cache = process.env.SWIFT_MODULECACHE_PATH || path.join(os.tmpdir(), "relay-faders-modules");
    const run = spawnSync("swift", ["-module-cache-path", cache, "-"], { input: program, encoding: "utf8", timeout: 90000 });
    if (run.error?.code === "ENOENT" && process.platform !== "darwin") return t.skip("Swift unavailable");
    assert.equal(run.status, 0, run.stderr || String(run.error));
    assert.match(run.stdout, /verified/);
});

test("tuner menu writes are guarded separately from slider capability and checks require pause", () => {
    assert.match(swift, /caps\["keyShiftFree"\] == true, caps\["keyRestoreSafe"\] == true/);
    assert.match(swift, /!match \|\| caps\["keyMatchFree"\] == true/);
    assert.match(swift, /try checkOwnership\(tuning.track,[\s\S]+readKey\(d\) == before,[\s\S]+maskedAndPaused[\s\S]+try djay.menu/);
    assert.doesNotMatch(swift, /djay\.press|link\.press|confirmLane|AXUIElementPerformAction/);
    assert.match(swift, /func extrasFaders[^\n]+\n\s*try requirePausedDecks\(\)/);
    assert.match(swift, /if fadersState.checking[\s\S]+allSatisfy\(\{ djay\?\.toggleState\("Play \/ Pause", \$0\) == false/);
});
