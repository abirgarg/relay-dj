"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const knobs = require("../Mac/techniques/knobs.js");
const { knobViolations, ...builders } = knobs;

test("knobs register in the app's script environment and in Node", () => {
    const context = {};
    vm.runInNewContext(fs.readFileSync(require.resolve("../Mac/techniques/knobs.js"), "utf8"), context);
    assert.equal(require("../Mac/techniques").knobs, knobs);
    for (const name of Object.keys(builders)) {
        assert.deepEqual(JSON.parse(JSON.stringify(context.RelayTechniques.knobs[name]())), knobs[name]());
    }
});

test("HPF climbs into the swap and LPF opens under it with separate readbacks", () => {
    for (const at of [-4, 0, 8, 16.25]) {
        for (const beats of [4, 8, 16, 32]) {
            const hpf = knobs.hpfOut({ at, beats, to: 0.65 });
            const lpf = knobs.lpfIn({ at, beats, from: 0.35 });
            assert.equal(hpf[0].beat, at - beats);
            assert.deepEqual(hpf[0].arg, { to: 0.65, beats, curve: "easeIn" });
            assert.deepEqual(lpf.map(s => s.beat), [at - beats - 4, at - beats - 1.5, at - beats, at + 0.5]);
            assert.deepEqual(lpf[0].arg, { to: 0.35, beats: 2, curve: "sCurve" });
            assert.deepEqual(lpf[2].arg, { to: 0.5, beats, curve: "easeOut" });
            for (const [steps, deck] of [[hpf, "out"], [lpf, "in"]]) {
                for (let i = 0; i < steps.length; i += 2) {
                    const [start, check] = steps.slice(i);
                    assert.equal(start.do, "knob.filter");
                    assert.equal(start.deck, deck);
                    assert.equal(check.do, "knob.confirm");
                    assert.equal(check.deck, deck);
                    assert.equal(check.beat, start.beat + start.arg.beats + 0.5);
                    assert.equal(check.arg.to, start.arg.to);
                    assert.ok(!start.arg.wait);
                }
            }
        }
    }
});

test("under fast loops the bass thins out and the full sound lands exactly on the drop", () => {
    for (const at of [0, 32]) for (const beats of [4, 8, 16]) {
        const steps = knobs.liftIntoDrop({ at, beats, to: 0.6 });
        assert.deepEqual(steps.map(s => [s.beat - at, s.do, s.deck, s.arg.to]),
            [[-beats, "knob.filter", "out", 0.6], [-0.25, "knob.filter", "out", 0.5], [1, "knob.confirm", "out", 0.5]]);
        assert.ok(steps[0].beat + steps[0].arg.beats < steps[1].beat);
        assert.equal(steps[1].beat + steps[1].arg.beats, at);
        assert.deepEqual(knobViolations(steps, { outgoingEnds: false, dropAt: at }), []);
        // The same quick return anywhere else is a jump.
        assert.ok(knobViolations(knobs.liftIntoDrop({ at, beats }), { outgoingEnds: false }).some(v => v.rule === "filter-jump"));
        assert.ok(knobViolations(knobs.liftIntoDrop({ at, beats }), { dropAt: at + 4 }).some(v => v.rule === "filter-jump"));
    }
    assert.deepEqual(knobs.brake().map(s => [s.beat, s.do, s.deck]), [[1, "fx.brake", "out"]]);
});

test("reject unreachable targets, early brakes and off-grid cues", () => {
    for (const at of [-0.2, NaN, Infinity, null, "2"]) {
        for (const build of Object.values(builders)) assert.throws(() => build({ at }), RangeError);
    }
    for (const beats of [0, 1, 2.2, -8, NaN]) {
        for (const build of [knobs.hpfOut, knobs.lpfIn, knobs.filterRise, knobs.liftIntoDrop]) assert.throws(() => build({ beats }), RangeError);
    }
    for (const to of [0, 0.45, 0.5, 0.62, 1]) assert.throws(() => knobs.hpfOut({ to }), RangeError);
    for (const from of [0, 0.23, 0.5, 0.65, 1]) assert.throws(() => knobs.lpfIn({ from }), RangeError);
    for (const to of [0.5, 0.8]) assert.throws(() => knobs.liftIntoDrop({ to }), RangeError);
    for (const at of [0, -1, -2]) assert.throws(() => knobs.brake({ at }), RangeError);
});

test("no knob builder changes transport, tempo, loops, EQ or crossfader position", () => {
    const allowed = new Set(["knob.filter", "knob.confirm", "fx.brake", "knob.breathe"]);
    for (const s of Object.values(builders).flatMap(build => build())) {
        assert.ok(allowed.has(s.do) && Number.isInteger(4 * s.beat) && s.label);
    }
});

test("the brake waits until the new song is alone, and no control is written directly", () => {
    const source = fs.readFileSync(path.join(__dirname, "../Mac/Aspects/Knobs.swift"), "utf8");
    assert.doesNotMatch(source, /AXUIElementPerformAction|AXUIElementSetAttributeValue|menuChecked|Assignment/);
    assert.match(source, /playsAlone\(1 - deck\)[\s\S]+link\.press\(\.brake\(deck\)\)/);
});

test("knob validator catches filter jumps, interrupted breathing and a filter left open", () => {
    const issues = knobViolations([...knobs.breathe({ at: 4 }), { do: "knob.filter", beat: 6, deck: "in", arg: { beats: 0.5, to: 0.7 } }]);
    for (const rule of ["filter-off-neutral", "filter-jump", "filter-overlap"])
        assert.ok(issues.some(s => s.rule === rule), rule);
    assert.deepEqual(knobViolations(knobs.lowpassIntro()), []);
    for (const depth of [0, 0.12, 0.25]) assert.throws(() => knobs.breathe({ depth }), RangeError);
});
