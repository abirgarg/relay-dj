"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const tempo = require("../Mac/techniques/tempo");

test("tempo uses one straight lane, including SYNC candidates", () => {
    assert.equal(require("../Mac/techniques").tempo, tempo);
    for (const [bpm, next] of [[144, 72], [75, 150], [155, 77], [80, 159], [136, 125], [125, 133]]) {
        assert.equal(tempo.inLane(bpm, next), false);
        assert.equal(tempo.laneScore(bpm, next), 0);
        assert.equal(tempo.inLane(bpm, next, 1), false);
    }
    for (const invalid of [null, 0, undefined, -1, NaN, Infinity, "120", 39, 251]) {
        assert.equal(tempo.inLane(invalid, 120), false);
        assert.equal(tempo.laneScore(120, invalid), 0);
    }
});

test("exactly six percent slower fails even with fractional BPM, six percent faster passes", () => {
    for (const bpm of [60, 100, 123.4, 130, 138.2, 141, 154, 160, 200]) {
        assert.equal(tempo.inLane(bpm, bpm * 0.94), false);
        assert.equal(tempo.inLane(bpm, bpm * 0.94001), true);
        assert.equal(tempo.inLane(bpm, bpm * 1.06), true);
        assert.equal(tempo.inLane(bpm, bpm * 1.06001), false);
        assert.equal(tempo.inLane(bpm, bpm * 1.04, 0.04), true);
        assert.equal(tempo.inLane(bpm, bpm * 1.041, 0.04), false);
    }
});

test("ranking favors a slow rise, with a smaller lift at either end", () => {
    for (const p of [0, 0.5, 1]) {
        const score = n => tempo.laneScore(140, n, p);
        assert.ok(score(141) > score(140));
        assert.ok(score(140) > score(139));
        assert.ok(score(141) > score(147));
        assert.ok(score(133) > 0);
    }
    assert.ok(tempo.laneScore(100, 101, 0.5) > tempo.laneScore(100, 101, 1));
    let live = 128;
    for (let i = 0; i < 10; i++) {
        const pool = [live / 2, live - 2, live + 1, live + 6, live * 2];
        live = pool.sort((a, b) => tempo.laneScore(live, b, i / 10) - tempo.laneScore(live, a, i / 10))[0];
    }
    assert.equal(live, 138);
});

test("pre-roll leaves a beat for SYNC readback, holds through the layer and glides at exit", () => {
    const steps = tempo.overlap({ at: -64, beats: 80 });
    assert.deepEqual(steps.map(s => [s.beat, s.do]), [
        [-72, "tempo.prepare"], [-66, "tempo.sync"], [-65, "tempo.check"],
        [-24, "tempo.check"], [16, "tempo.glide"]
    ]);
    assert.ok(steps[0].beat + steps[0].arg.beats < steps[1].beat);
    assert.equal(steps[1].deck, "in");
    assert.equal(steps[2].arg.sync, 1);
    assert.equal(steps[4].arg.beats, 64);
    const manual = tempo.overlap({ sync: false });
    assert.ok(!manual.some(s => s.do === "tempo.sync"));
    assert.ok(manual.filter(s => s.do === "tempo.check").every(s => s.arg.sync === 0));
    assert.throws(() => tempo.overlap({ beats: 28 }));
    assert.throws(() => tempo.overlap({ beats: 33 }));
    assert.throws(() => tempo.overlap({ at: -2.1 }));
});

test("standalone ramps pair each nonblocking move with a later readback", () => {
    const [move, check] = tempo.ramp({ at: -32, to: -0.012, deck: "out", beats: 16 });
    assert.equal(move.do, "tempo.ramp");
    assert.equal(move.arg.to, -0.012);
    assert.equal(check.do, "tempo.check");
    assert.equal(check.deck, move.deck);
    assert.ok(check.beat > move.beat + move.arg.beats);
    for (const to of [NaN, undefined, -0.0595, -0.06, 0.061, -0.5, 1]) assert.throws(() => tempo.ramp({ to }));
    assert.throws(() => tempo.ramp({ to: 0, beats: 0 }));
    assert.throws(() => tempo.glide({ beats: 0 }));
    assert.throws(() => tempo.glide({ beats: NaN }));
});
