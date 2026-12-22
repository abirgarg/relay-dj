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

test("pre-roll leaves a full redraw for SYNC readback, holds through the layer and glides at exit", () => {
    const steps = tempo.overlap({ at: -64, beats: 80 });
    assert.deepEqual(steps.map(s => [s.beat, s.do]), [
        [-76, "tempo.prepare"], [-70, "tempo.sync"], [-65, "tempo.check"],
        [-24, "tempo.check"], [16, "tempo.glide"]
    ]);
    assert.ok(steps[0].beat + steps[0].arg.beats < steps[1].beat);
    assert.equal(steps[1].deck, "in");
    assert.ok((steps[2].beat - steps[1].beat) * 60 / 250 >= 1.1);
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

test("style targets climb smoothly, hold after 85%, and never drop a fast opener", () => {
    for (const [style, lane] of Object.entries(tempo.LANES)) {
        const targets = Array.from({ length: 101 }, (_, i) => tempo.rampTarget(i / 100, undefined, undefined, style));
        assert.equal(targets[0], lane.start);
        assert.ok(targets.every((n, i) => !i || (n >= targets[i - 1] && n - targets[i - 1] < 0.5)));
        assert.ok(targets.slice(85).every(n => n === lane.peak));
        assert.equal(tempo.rampTarget(1, 150, 135, style), 150);
        assert.equal(tempo.pickOpener([null, lane.start + 1, lane.start - 1], style), 2);
    }
    assert.equal(tempo.styleLane("techno").id, "hardtechno");
    assert.equal(tempo.nextScore("festival", null, 130), 0);
    assert.ok(tempo.nextScore("festival", 126, 127, {progress: 0.4}) > tempo.nextScore("festival", 126, 125, {progress: 0.4}));
});

test("matched displays cannot hide native jumps, audible jumps or unknown readings", () => {
    for (const [a, b, live, incoming] of [[140,70,140,140], [75,150,75,75], [100,94,95,95],
        [100,106.1,105,105], [100,100,100,94], [100,100,100,106.1], [100,100,NaN,100], [100,100,100,null]]) {
        for (const sync of [true, false]) {
            const plan = tempo.syncPlan(a, b, { outLive: live, inLive: incoming, sync });
            assert.equal(plan.ok, false);
            assert.ok(plan.reason);
        }
        assert.equal(tempo.nextScore("festival", a, b, {live, inLive: incoming}), 0);
    }
    assert.equal(tempo.syncPlan(100, 106).ok, true);
    assert.equal(tempo.syncPlan(100, 105, {style: "hypnotic"}).ok, false);
    assert.equal(tempo.syncPlan(120, 120).mode, "none");
});

test("manual and linked plans meet within one nudge across the lane", () => {
    for (let i = -59; i <= 60; ++i) {
        const incoming = 130 * (1 + i / 1000);
        for (const sync of [false, true]) {
            const plan = tempo.syncPlan(130, incoming, { sync });
            assert.ok(plan.ok);
            for (const p of [plan.outPitch, plan.inPitch]) assert.ok(p > -0.06 && p <= 0.06);
            assert.ok(Math.abs(130 * (1 + plan.outPitch) - incoming * (1 + plan.inPitch)) < 0.14);
            assert.ok(plan.rideBeats % 4 === 0 && plan.rideBeats * 0.0025 >= Math.abs(plan.outPitch));
        }
    }
    assert.equal(tempo.syncPlan(100, 105, {sync:false}).outPitch, 0.05);
    assert.equal(tempo.syncPlan(100, 105).outPitch, 0.004);
    assert.equal(tempo.syncPlan(100, 98, {sync:false}).inPitch, 0.02);
});

test("manual schedules budget the full ride, two checks and a planned glide", () => {
    const steps = tempo.overlap({sync:false, change:0.06, matchBeats:8, glideBpm:131.6});
    assert.deepEqual(steps.map(x => x.do), ["tempo.match","tempo.check","tempo.check","tempo.glide"]);
    assert.equal(steps[0].arg.beats, 24);
    assert.equal(steps[3].arg.bpm, 131.6);
    assert.equal(tempo.unsync()[0].do, "tempo.unsync");
    assert.equal(tempo.lock()[0].deck, "mix");
    assert.throws(() => tempo.unsync({deck:"mix"}));
    assert.throws(() => tempo.overlap({sync:false,matchBeats:7}));
    assert.throws(() => tempo.glide({bpm:NaN}));
});

test("glide quantization respects audible limits even near the pitch stops", () => {
    for (let i = -59; i <= 60; ++i) {
        const live = 128 * (1 + i / 1000);
        for (const planned of [90, 128, 170]) {
            const pitch = tempo.glideTarget(128, live, {planned});
            const ratio = 128 * (1 + pitch) / live;
            assert.ok(ratio >= 0.99 - 1e-9 && ratio <= 1.04 + 1e-9);
        }
    }
});

test("the set speeds up only as far as the playlist can follow", () => {
    // Set 26: Techno aimed at 139.4 on a 134 BPM song, with only 134s left.
    const songs = [134, 134, 134, 134, 128, 125], opts = { fresh: songs, progress: 0.6, start: 134 };
    const aim = tempo.reachable("techno", 142, 134, 136.2, opts);
    const follows = bpm => songs.filter(n => !/^(Slower|Outside)/.test(tempo.auditionReasonV2("techno", 134, n, { live: bpm, progress: 0.6, start: 134 }))).length;
    assert.ok(aim >= 136.2 * 0.99 - 0.06 && aim < 137, String(aim));
    assert.ok(follows(aim + 0.25) >= 3 && follows(139.4) === 0);
    // Enough faster songs: the plan stands. Nothing known: the plan stands too.
    assert.equal(tempo.reachable("techno", 137, 134, 136, { ...opts, fresh: [136, 137, 138, 140] }), 137);
    assert.equal(tempo.reachable("techno", 137, 134, 136, {}), 137);
    assert.equal(tempo.reachable("techno", 137, 134, 136, { ...opts, fresh: [90, 100] }), 137);
    // One new song beats any number of repeats, and repeats beat nothing.
    assert.ok(tempo.reachable("techno", 139, 134, 136, { ...opts, fresh: [133], again: [139, 139, 139] }) < 135.8);
    assert.ok(tempo.reachable("techno", 139, 134, 136, { ...opts, fresh: [], again: [134] }) < 136.8);
    // Too slow for now: hold back, as far as the room can't hear.
    const back = tempo.reachable("techno", 139, 134, 138, { ...opts, fresh: [128, 129] });
    assert.ok(Math.abs(back - 138 * 0.99) < 0.11, String(back));
    let seed = 11;
    const rnd = () => (seed = (seed * 1664525 + 1013904223) >>> 0) / 2 ** 32;
    for (let k = 0; k < 2000; k++) {
        const native = 118 + 22 * rnd(), live = native * (0.99 + 0.05 * rnd()), want = live * (1 + 0.04 * rnd());
        const style = ["techno", "hypnotic", "mainstage", "festival"][k % 4], fresh = Array.from({ length: 8 }, () => 110 + 40 * rnd());
        const got = tempo.reachable(style, want, native, live, { fresh, progress: rnd(), start: native });
        assert.ok(got <= want + 0.051 && got >= Math.min(want, live * 0.99) - 0.051, JSON.stringify({ native, live, want, got }));
    }
});
