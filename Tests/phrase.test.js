"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const phrase = require("../Mac/techniques/phrase");

const map = (...pairs) => pairs.map(([name, bars]) => ({ name, bars }));
function context() {
    return {
        out: {
            map: map(["Trim", 3], ["Groove", 32], ["Buildup", 16], ["Drop", 32], ["Outro", 8]),
            index: 1, barsLeft: 24.25, bpm: 144
        },
        in: { map: map(["Trim", 1], ["Groove", 16], ["Drop", 32], ["Outro", 8]) },
        window: { min: 6, target: 40, max: 52 }, caps: { loops: true, drops: true }
    };
}

test("phrase pairs a build and drop on two musical downbeats, excluding leading trims", () => {
    const ctx = context(), before = JSON.stringify(ctx);
    const p = phrase.alignEntry(ctx);
    assert.equal(p.boundary, 2);
    assert.equal(p.entry, 1);
    assert.equal(p.landing, 2);
    assert.equal(p.outBar, 48);
    assert.equal(p.inBar, 16);
    assert.equal(p.bars, 40.25);
    assert.equal(p.lead, 16);
    assert.equal(p.keyOffset, 16);
    assert.equal(JSON.stringify(ctx), before);
    assert.equal(globalThis.RelayTechniques.phrase, phrase);
});

test("every available layer is a whole 8, 16 or 32 bars on each deck", () => {
    const ctx = context();
    ctx.in.map = map(["Intro", 32], ["Drop", 32]);
    const plans = phrase.candidates(ctx);
    assert.deepEqual(new Set(plans.map(p => p.lead)), new Set([8, 16, 32]));
    for (const p of plans) {
        assert.equal((p.outBar - p.lead) % 8, 0);
        assert.equal((p.inBar - p.keyOffset) % 8, 0);
        assert.equal(p.inBar % 8, 0);
        assert.equal(p.outBar % 8, 0);
        assert.ok(p.bars >= p.lead + 3);
    }
    for (const lead of [0, 1, 4, 7, 12, 24, 32.5, NaN]) assert.equal(phrase.alignEntry(ctx, { lead }), null);
});

test("known tempo mismatches cannot be rescued by a phrase or drop match", () => {
    const ctx = context();
    for (const ratio of [0.5, 0.94, 1.07, 2]) {
        ctx.in.bpm = ctx.out.bpm * ratio;
        assert.deepEqual(phrase.candidates(ctx), []);
        assert.equal(phrase.alignEntry(ctx, { dropCut: true }), null);
    }
    ctx.in.bpm = ctx.out.bpm * 1.02;
    assert.ok(phrase.alignEntry(ctx));
});

test("pre-roll, cue delay, target window and tail each reserve actual runway", () => {
    const ctx = context(), opts = { boundary: 1, entry: 1, lead: 16, prepBars: 3, preRollBeats: 16 };
    assert.ok(phrase.alignEntry(ctx, { ...opts, delaySeconds: 2 }));
    assert.equal(phrase.alignEntry(ctx, { ...opts, delaySeconds: 2.1 }), null);
    assert.equal(phrase.alignEntry(ctx, { ...opts, tail: 37 }), null);
    ctx.window.max = 24;
    assert.equal(phrase.alignEntry(ctx, opts), null);
    ctx.window = { min: 100, max: 130 };
    assert.deepEqual(phrase.candidates(ctx), []);
});

test("explicit drop cuts require a known drop cue and a build or peak exit", () => {
    const ctx = context(), opts = { dropCut: true };
    const p = phrase.alignEntry(ctx, opts);
    assert.equal(p.entry, 2);
    assert.equal(p.lead, 0);
    assert.equal(p.boundary, 2);
    assert.equal(phrase.alignEntry(ctx, { ...opts, boundary: 1 }), null);
    for (const label of ["Break / Drop", "Hook", "Dropout", "", "Pre-Drop"]) {
        ctx.in.map[2].name = label;
        assert.equal(phrase.alignEntry(ctx, opts), null, label);
    }
    ctx.in.map[2].name = "Drop 2";
    ctx.caps.drops = false;
    assert.equal(phrase.alignEntry(ctx, opts), null);
});

test("repeated labels stay distinct and unknown lengths cannot move downstream cues", () => {
    const ctx = context();
    ctx.in.map = map(["Groove", 8], ["Groove", 8], ["Drop", 16]);
    const opts = { entry: 1, lead: 8 };
    assert.equal(phrase.alignEntry(ctx, opts).inBar, 16);
    for (const bars of [1, 0, -1, 7.95, undefined, Infinity, "8"]) {
        ctx.in.map[0].bars = bars;
        assert.equal(phrase.alignEntry(ctx, opts), null);
    }
    ctx.out.index = -1;
    assert.deepEqual(phrase.candidates(ctx), []);
    assert.equal(phrase.alignEntry({}), null);
});

test("looped lead counts only bars traversed, and respects permissions and whole passes", () => {
    const ctx = context(), opts = { lead: 32, entry: 1, loop: { bars: 8, passes: 3 } };
    const p = phrase.alignEntry(ctx, opts);
    assert.equal(p.lead, 32);
    assert.equal(p.inBar, 16);
    assert.equal(p.keyOffset, 16);
    for (const loop of [{ bars: 2, passes: 9 }, { bars: 8, passes: 1.5 }, { bars: 16, passes: 3 }])
        assert.equal(phrase.alignEntry(ctx, { ...opts, loop }), null);
    ctx.caps.loops = false;
    assert.equal(phrase.alignEntry(ctx, opts), null);
});

test("phrase check is read-only, has no send-ahead and stays on the quarter-beat grid", () => {
    assert.deepEqual(phrase.check().map(s => [s.do, s.deck, s.beat, s.lead]), [["phrase.check", "mix", -4, 0]]);
    assert.equal(phrase.check({ at: -8.25 })[0].beat, -8.25);
    assert.deepEqual(phrase.check({ at: 1.2 }), []);
});

// Exercise the production Swift estimator directly with a virtual clock.
// No app, deck, wall-clock sleeps or audio input are involved.
test("BarGrid fits delayed countdowns, rejects stale fits and bounds drift decisions", {
    skip: process.platform !== "darwin" && "macOS Swift simulation"
}, () => {
    const fs = require("node:fs"), path = require("node:path");
    const { execFileSync } = require("node:child_process");
    const dir = fs.mkdtempSync(path.join(require("node:os").tmpdir(), "relay-phrase-"));
    try {
        const main = path.join(dir, "main.swift"), exe = path.join(dir, "grid");
        fs.writeFileSync(main, String.raw`
import Foundation
let origin = ContinuousClock.now
let now = origin.advanced(by: .seconds(61))
func simulate(_ bpm: Double, offset: Double, error: Double = 0, dropped: Bool = false,
              delay: Double = 0.155, rounding: Double = 0) -> BarGrid {
    let period = 240 / bpm
    var grid = BarGrid(anchor: origin.advanced(by: .seconds(offset + error)), bar: 0, period: 240 / (bpm + rounding))
    for i in 0...6100 {
        let t = Double(i) / 100
        if dropped && (i % 1235 < 55 || i > 4100 && i < 4600) { continue }
        let sec = Int(t), settled = floor(t - delay)
        let count = 16 - ((Int(floor((settled - offset) / period)) + 16) % 16)
        let value = String(format:"−%02d:%02d", (240-sec) / 60, (240-sec) % 60)
        let shift = grid.sample(clock: value, count: count, at: origin.advanced(by: .seconds(t)))
        precondition(abs(shift) <= 0.025001)
    }
    return grid
}
for bpm in [123.4, 128, 132, 145] {
    for error in [-0.45, 0.45] {
        let g = simulate(bpm, offset: 0.165, error: error, dropped: true, rounding: -0.05)
        precondition(abs(g.bar(at: now) * 240 / bpm - (61 - 0.165)) < 0.050)
        precondition(g.corrections > 0 && g.observations <= 48)
    }
}
var left = simulate(121, offset: 0.165)
let right = simulate(121, offset: 0.250)
let drift = left.drift(to: right, at: now)!
precondition(drift.canCorrect && abs(drift.offsetMs - 85) < 1)
precondition(right.drift(to: left, at: now)!.offsetMs < 0)
precondition(!left.drift(to: left, at: now)!.canCorrect)
precondition(left.drift(to: right, at: now.advanced(by: .seconds(2))) == nil)
let alias = simulate(120, offset: 0.165, error: 0.2)
precondition(alias.corrections == 0 && alias.confidence(at: now) == 0)
let late = simulate(132, offset: 0.2, delay: 0.4)
precondition(late.corrections == 0 && late.confidence(at: now) == 0)
let pivot = left.bar(at: now)
left.retime(1.8, at: now)
precondition(left.bar(at: now) == pivot)
precondition(abs(left.bar(at: left.time(ofBar: pivot + 8)) - pivot - 8) < 1e-9)
precondition(!left.drift(to: right, at: now)!.canCorrect)
let seek = now.advanced(by: .milliseconds(10))
left.sample(clock: "-00:17", count: 7, at: seek)
precondition(left.observations == 0 && left.drift(to: right, at: seek) == nil)
`);
        execFileSync("swiftc", [path.resolve(__dirname, "../Mac/BarGrid.swift"), main, "-o", exe], { cwd: dir });
        execFileSync(exe, [], { cwd: dir });
    } finally {
        fs.rmSync(dir, { recursive: true, force: true });
    }
});
