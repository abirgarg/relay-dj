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

test("FX builds clear the final beat, echo catches it, brake follows the handoff", () => {
    for (const at of [0, 4, 12]) {
        for (const effect of ["flanger", "gate", "echo"]) {
            const pair = effect === "echo" ? knobs.echoThrow({ at }) : knobs.build({ at, effect, beats: 16 });
            assert.deepEqual(pair.map(s => s.beat), effect === "echo" ? [at - 1, at + 1] : [at - 16, at - 1]);
            assert.deepEqual(pair.map(s => s.do), ["fx.on", "fx.off"]);
            assert.ok(pair.every(s => s.arg === effect && s.deck === "out" && s.label));
        }
    }
    assert.deepEqual(knobs.brake().map(s => [s.beat, s.do, s.deck]), [[1, "fx.brake", "out"]]);
});

test("reject unreachable targets, wrong FX names, early brakes and off-grid cues", () => {
    for (const at of [-0.2, NaN, Infinity, null, "2"]) {
        for (const build of Object.values(builders)) assert.throws(() => build({ at }), RangeError);
    }
    for (const beats of [0, 1, 2.2, -8, NaN]) {
        for (const build of [knobs.hpfOut, knobs.lpfIn, knobs.build]) assert.throws(() => build({ beats }), RangeError);
    }
    for (const to of [0, 0.45, 0.5, 0.62, 1]) assert.throws(() => knobs.hpfOut({ to }), RangeError);
    for (const from of [0, 0.23, 0.5, 0.65, 1]) assert.throws(() => knobs.lpfIn({ from }), RangeError);
    for (const effect of ["echo", "Gate Pro", 3, ""]) assert.throws(() => knobs.build({ effect }), RangeError);
    for (const at of [0, -1, -2]) assert.throws(() => knobs.brake({ at }), RangeError);
});

test("no knob builder changes transport, tempo, loops, EQ or crossfader position", () => {
    const allowed = new Set(["knob.filter", "knob.confirm", "fx.on", "fx.off", "fx.brake", "knob.breathe", "fx.echoThrow"]);
    for (const s of Object.values(builders).flatMap(build => build())) {
        assert.ok(allowed.has(s.do) && Number.isInteger(4 * s.beat) && s.label);
    }
});

test("FX require checked assignments and guarded menu access, with no assignment changes", () => {
    const source = fs.readFileSync(path.join(__dirname, "../Mac/Aspects/Knobs.swift"), "utf8");
    assert.match(source, /menuChecked\(assignment\) == true/);
    assert.match(source, /menuAvailable\(assignment\)/);
    assert.match(source, /menuAvailable\(path\)/);
    assert.doesNotMatch(source, /\.press\(\.fx|\.menu\(assignment\)|AXUIElementPerformAction|AXUIElementSetAttributeValue/);
    assert.match(source, /incomingAudible\(1 - deck, fullyAcross: true\)[\s\S]+link\.press\(\.brake\(deck\)\)/);
});

test("unknown and disabled FX are silent, positive slot evidence enables timed accents", () => {
    for (const caps of [{}, { echo: false }, { fx1: 1, gate: "true" }]) {
        for (const build of [knobs.echoThrow, knobs.gateBuild, knobs.flangerSweep]) assert.deepEqual(build({ caps }), []);
    }
    const caps = { fx1: true, gate: true, fx2: true };
    assert.equal(knobs.echoThrow({ beats: 2, caps })[0].do, "fx.echoThrow");
    assert.deepEqual(knobs.gateBuild({ caps }).map(s => s.arg.slot), [3, 3]);
    assert.deepEqual(knobs.flangerSweep({ caps }).map(s => s.arg.slot), [2, 2]);
    assert.deepEqual(knobViolations(knobs.tensionBuild({ caps })), []);
});

test("knob validator catches missing releases, filter jumps, lane overlaps and overlapping effects", () => {
    const [first] = knobs.echoThrow();
    const issues = knobViolations([first, ...knobs.gateBuild({ at: 4 }),
        ...knobs.breathe({ at: 4 }), { do: "knob.filter", beat: 6, deck: "in", arg: { beats: 0.5, to: 0.7 } }]);
    for (const rule of ["echo-without-off", "fx-overlap", "filter-off-neutral", "filter-jump", "filter-overlap"])
        assert.ok(issues.some(s => s.rule === rule), rule);
    assert.deepEqual(knobViolations(knobs.lowpassIntro()), []);
    for (const depth of [0, 0.12, 0.25]) assert.throws(() => knobs.breathe({ depth }), RangeError);
});
