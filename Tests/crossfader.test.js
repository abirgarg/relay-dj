"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const xf = require("../Mac/techniques/crossfader");

test("crossfader registers pure builders for the planner", () => {
    assert.equal(require("../Mac/techniques").crossfader, xf);
    for (const build of Object.values(xf)) {
        const a = build(), b = build();
        assert.deepEqual(a, b);
        assert.notEqual(a[0].arg, b[0].arg);
        for (const s of a) {
            assert.equal(s.deck, "mix");
            assert.ok(s.label && Number.isInteger(s.beat * 4));
            assert.deepEqual(JSON.parse(JSON.stringify(s)), s);
        }
    }
});

test("ride holds centre through the overlap then exits on the one", () => {
    const [entry, exit] = xf.ride();
    assert.equal(entry.do, "xf.ramp");
    assert.equal(entry.beat, -32);
    assert.deepEqual(entry.arg, {to: 0.5, beats: 16, curve: "sCurve"});
    assert.equal(exit.beat, 0);
    assert.equal(exit.arg.to, 1);
    assert.equal(exit.arg.beats, 16);
    const custom = xf.ride({at: -64, beats: 24, hold: 32, exit: 8, curve: "constantPower"});
    assert.equal(custom[1].beat, -8);
    assert.equal(custom[1].arg.beats, 8);
    assert.ok(custom.every(s => s.arg.curve === "constantPower"));
});

test("targets land on two percent steps and preserve easing", () => {
    for (const curve of ["sharp", "sCurve", "constantPower", "easeOut"]) {
        const [s] = xf.ramp({at: -8, to: 0.337, curve, beats: 8});
        assert.deepEqual(s.arg, {to: 0.34, beats: 8, curve});
    }
});

test("only a drop slam can bypass the overlap, exactly at beat zero", () => {
    assert.equal(xf.cut()[0].do, "xf.cut");
    assert.equal(xf.slam()[0].do, "xf.slam");
    assert.equal(xf.slam()[0].arg.to, 1);
    assert.throws(() => xf.slam({at: 4}), RangeError);
    assert.throws(() => xf.cut({to: 0.5}), RangeError);
});

test("stabs release through a ramp, never a second jump", () => {
    for (const to of [0, 1]) {
        const [hit, release] = xf.stab({at: -2, beats: 0.25, to});
        assert.equal(hit.do, "xf.cut");
        assert.deepEqual(hit.arg, {to, stab: 1});
        assert.equal(release.beat, -1.75);
        assert.equal(release.do, "xf.ramp");
        assert.deepEqual(release.arg, {to: 0.5, beats: 1, curve: "easeOut"});
    }
});

test("rejects malformed, off-grid and impossible moves", () => {
    for (const options of [{to: -1}, {to: Infinity}, {to: "1"}, {beats: 0}, {beats: NaN},
        {at: 0.1}, {at: "4"}, {curve: "cut"}]) assert.throws(() => xf.ramp(options), RangeError);
    for (const beats of [0, 0.1, 1.25]) assert.throws(() => xf.stab({beats}), RangeError);
    assert.throws(() => xf.ride({hold: -1}), RangeError);
    assert.throws(() => xf.ride({exit: 0}), RangeError);
});
