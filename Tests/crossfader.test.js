"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const xf = require("../Mac/techniques/crossfader");

const builders = ["ramp", "ride", "centreHold", "blendIn", "blendOut", "cut", "slam", "slamOn1", "stab", "stabs", "curve"];

test("crossfader registers pure builders for the planner", () => {
    assert.equal(require("../Mac/techniques").crossfader, xf);
    for (const name of builders) {
        const a = xf[name](), b = xf[name]();
        assert.deepEqual(a, b, name);
        assert.notEqual(a[0].arg, b[0].arg, name);
        for (const s of a) {
            assert.equal(s.deck, "mix");
            assert.ok(s.do.startsWith("xf."));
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
    const custom = xf.centreHold({at: -64, beats: 24, hold: 32, exit: 8, curve: "constantPower"});
    assert.equal(custom[1].beat, -8);
    assert.equal(custom[1].arg.beats, 8);
    assert.ok(custom.every(s => s.arg.curve === "constantPower"));
    assert.deepEqual(xf.ride(), xf.centreHold());
});

test("blend in and out are eased ramps that end at centre and fully incoming", () => {
    const [i] = xf.blendIn();
    assert.deepEqual([i.beat, i.do, i.arg], [-32, "xf.ramp", {to: 0.5, beats: 16, curve: "sCurve"}]);
    const [o] = xf.blendOut({at: 16, beats: 8, curve: "constantPower"});
    assert.deepEqual([o.beat, o.arg], [16, {to: 1, beats: 8, curve: "constantPower"}]);
    assert.throws(() => xf.blendIn({to: 0}), RangeError);
    assert.deepEqual(xf.xfViolations([...xf.blendIn(), ...xf.blendOut()]), []);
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
    assert.equal(xf.slamOn1()[0].do, "xf.slam");
    assert.equal(xf.slamOn1()[0].arg.to, 1);
    assert.throws(() => xf.slam({at: 4}), RangeError);
    assert.throws(() => xf.slamOn1({at: -4}), RangeError);
    assert.throws(() => xf.cut({to: 0.5}), RangeError);
});

test("single stabs release through a ramp, never a second jump", () => {
    for (const to of [0, 1]) {
        const [hit, release] = xf.stab({at: -2, beats: 0.25, to});
        assert.equal(hit.do, "xf.cut");
        assert.deepEqual(hit.arg, {to, stab: 1});
        assert.equal(release.beat, -1.75);
        assert.equal(release.do, "xf.ramp");
        assert.deepEqual(release.arg, {to: 0.5, beats: 1, curve: "easeOut"});
    }
});

test("rhythmic stabs chop a bar on quarters or eighths, playable at 125 to 150 BPM", () => {
    const [s] = xf.stabs();
    assert.deepEqual([s.beat, s.do, s.arg], [-4, "xf.stab", {beats: 4, every: 0.5, gate: "in"}]);
    assert.match(s.label, /⅛/);
    assert.match(xf.stabs({every: 1})[0].label, /¼/);
    for (const bpm of [125, 132, 140, 150]) {
        assert.ok(xf.stabFeasible(bpm, 0.5) && xf.stabFeasible(bpm, 1), String(bpm));
        assert.equal(xf.stabFeasible(bpm, 0.25), false);
        xf.stabs({bpm});
    }
    for (const bad of [{every: 0.25}, {at: -3.5}, {beats: 0.5}, {beats: 12}, {beats: 3, every: 1, at: -4.25},
        {gate: "both"}, {bpm: 400}]) assert.throws(() => xf.stabs(bad), RangeError, JSON.stringify(bad));
});

test("curve steps name djay's Mixer ▸ Crossfade Curve items", () => {
    assert.deepEqual(xf.mixerCurves, ["default", "linear", "constantPower", "dipped", "cut"]);
    for (const curve of xf.mixerCurves) assert.equal(xf.curve({curve})[0].arg.curve, curve);
    assert.throws(() => xf.curve({curve: "sCurve"}), RangeError);
    assert.equal(xf.curveFor("hypnotic")[0].arg.curve, "constantPower");
    assert.equal(xf.curveFor("mainstage")[0].arg.curve, "constantPower");
    assert.equal(xf.curveFor("festival")[0].arg.curve, "default");
    assert.deepEqual(xf.curveFor("native"), []);
    assert.equal(xf.curveFor("techno", {at: -96})[0].beat, -96);
});

test("validator: no jump to an inaudible song except the slam on the one", () => {
    assert.deepEqual(xf.xfViolations(xf.slamOn1()), []);
    assert.equal(xf.xfViolations(xf.cut({at: -8})).length, 1);
    assert.equal(xf.xfViolations([{beat: 4, do: "slam", deck: "mix"}]).length, 1);
    // The old classic chop: centre from silence, back out, centre again.
    const classic = [{beat: -14, do: "xfade", deck: "mix", arg: 0.5}, {beat: -12, do: "xfade", deck: "mix", arg: 0},
        {beat: -8, do: "xfade", deck: "mix", arg: 0.5}];
    assert.equal(xf.xfViolations(classic).length, 2);
    // Jumping back to an outgoing that left the mix bars ago.
    assert.equal(xf.xfViolations([...xf.blendIn({at: -32, beats: 8, to: 1}), ...xf.cut({at: 0, to: 0})]).length, 1);
});

test("validator: layered moves, stabs and single stabs from centre pass", () => {
    const set = [...xf.curveFor("techno"), ...xf.centreHold({at: -32, beats: 16, hold: 8, exit: 16}),
        ...xf.stabs({at: -8, beats: 4}), ...xf.stab({at: -3, beats: 0.5, to: 0})];
    set.splice(2, 1, ...xf.ramp({at: -4 + 4, beats: 16, to: 1}));
    assert.deepEqual(xf.xfViolations(set), []);
    assert.deepEqual(xf.xfViolations([{beat: -16, do: "lane.ramp", deck: "mix", arg: {lane: "xf", to: 0.5, beats: 8}},
        ...xf.stabs({at: -8})], {incoming: 0}), []);
});

test("validator: stabs off-centre, curve mid-mix, overlaps and cut-curve ramps fail", () => {
    assert.match(xf.xfViolations(xf.stabs())[0].message, /centre/);
    assert.match(xf.xfViolations([...xf.blendIn({at: -16, beats: 8}), ...xf.curve({at: -4})])[0].message, /mid-mix/);
    assert.match(xf.xfViolations([...xf.blendIn({at: -16, beats: 16}), ...xf.cut({at: -8, to: 1})])[0].message, /before the previous/);
    const cutCurve = [...xf.curve({curve: "cut"}), ...xf.blendIn()];
    assert.match(xf.xfViolations(cutCurve)[0].message, /before it is audible/);
    assert.deepEqual(xf.xfViolations([...xf.curve({curve: "linear"}), ...xf.blendIn()]), []);
    assert.equal(xf.xfViolations([{beat: -4, do: "xf.ramp", deck: "mix", arg: {to: 0.5, beats: 0.5}}]).length, 1);
});

test("rejects malformed, off-grid and impossible moves", () => {
    for (const options of [{to: -1}, {to: Infinity}, {to: "1"}, {beats: 0}, {beats: NaN},
        {at: 0.1}, {at: "4"}, {curve: "cut"}]) assert.throws(() => xf.ramp(options), RangeError);
    for (const beats of [0, 0.1, 1.25]) assert.throws(() => xf.stab({beats}), RangeError);
    assert.throws(() => xf.ride({hold: -1}), RangeError);
    assert.throws(() => xf.ride({exit: 0}), RangeError);
});

test("the production stab clock waits for every observation and never catches up in bursts", t => {
    const fs = require("node:fs"), path = require("node:path"), {spawnSync} = require("node:child_process");
    const text = fs.readFileSync(path.join(__dirname,"../Mac/Aspects/Crossfader.swift"),"utf8");
    const code = text.slice(text.indexOf("struct XFStabs {"), text.indexOf("struct CrossfaderState {"));
    assert.match(code,/func next/);
    const run=spawnSync("swift",["-"],{encoding:"utf8",input:`
        import Foundation
        struct BridgeIssue: Error { init(_ msg:String) {} }
        ${code}
        for gate in [0.0, 1.0] {
            for spacing in [0.08, 0.12, 0.25] {
                var m = XFStabs(cuts: 8, step: spacing, isolate: gate, parked:false)
                for i in 0..<16 {
                    let at = Double(i)*spacing
                    let next = try m.next(at:at, confirmed:true)
                    precondition(next == .press(i%2 == 0 ? gate : 0.5))
                    let before = try m.next(at:at+0.02, confirmed:false)
                    precondition(before == .wait)
                }
                let done = try m.next(at:16 * spacing, confirmed:true)
                precondition(done == .complete)
                var late = XFStabs(cuts: 2, step:spacing, isolate: gate, parked:true)
                precondition((try? late.next(at:spacing, confirmed:true)) == nil)
                _ = try late.next(at:0, confirmed:true)
                precondition((try? late.next(at:2*spacing, confirmed:false)) == nil)
            }
        }`});
    if (run.error?.code === "ENOENT") return t.skip("Swift is unavailable");
    assert.equal(run.status,0,run.stderr);
});
