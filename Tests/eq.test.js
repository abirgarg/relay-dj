"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const eq = require("../Mac/techniques/eq.js");

test("registered sweeps preserve arguments and wait a tick before endpoint checks", () => {
    assert.equal(globalThis.RelayTechniques.eq, eq);
    for (const band of ["low", "mid", "high"]) {
        const cut = eq.sweep({at: -8, deck: "in", band, to: 0, beats: 4, curve: "easeOut"});
        const back = eq.restore({at: 0, deck: "in", band, beats: 4});
        assert.deepEqual(cut[0].arg, {band, to: 0, beats: 4, curve: "easeOut"});
        assert.deepEqual([...cut, ...back].map(s => [s.beat, s.do]),
            [[-8, "eq.ramp"], [-3.75, "eq.check"], [0, "eq.restore"], [4.25, "eq.check"]]);
        assert.equal(back[0].arg.to, undefined);
        assert.ok([...cut, ...back].every(s => s.arg.band === band && s.deck === "in" && s.label));
    }
});

test("exchange ducks the incoming band, then trades it in one paired step", () => {
    for (const [band, build, floor] of [["low", eq.bassSwap, 0.05], ["mid", eq.trade, 0.3], ["high", eq.trade, 0.3]]) {
        const steps = build({at: 0, prep: -32, band, beats: 1});
        assert.deepEqual(steps.map(s => [s.beat, s.deck, s.do]), [
            [-32, "in", "eq.ramp"], [-27.75, "in", "eq.check"],
            [0, "mix", "eq.swap"], [1.25, "mix", "eq.check"]
        ]);
        assert.equal(steps[0].arg.to, floor);
        assert.deepEqual(steps[2].arg, {band, beats: 1, floor});
        assert.ok(steps.every(s => s.arg.band === band && s.label));
    }
});

test("only stabs use toggles and always pair a matching release within one beat", () => {
    for (const beats of [0.25, 0.5, 0.75, 1]) {
        const [a, b] = eq.stab({at: -beats, deck: "in", band: "high", beats});
        assert.equal(a.do, "eq.stab");
        assert.equal(b.do, "eq.release");
        assert.equal(b.beat, 0);
        assert.equal(a.deck, b.deck);
        assert.deepEqual(a.arg, b.arg);
    }
});

test("rejects off-grid timing, unsafe cuts, malformed controls and unprepared swaps", () => {
    for (const opts of [{at: 1.1}, {deck: "mix"}, {band: "bass"}, {beats: 0}, {beats: Infinity},
        {to: NaN}, {to: -0.1}, {to: 2}, {curve: "bad"}, {to: 0, beats: 0.5}, {to: 0, curve: "linear"}])
        assert.throws(() => eq.sweep({to: 0.2, ...opts}), RangeError);
    assert.throws(() => eq.bassSwap({at: 2}), RangeError);
    assert.throws(() => eq.bassSwap({prep: -4}), RangeError);
    assert.throws(() => eq.trade({band: "low"}), RangeError);
    assert.throws(() => eq.trade({floor: 0}), RangeError);
    assert.throws(() => eq.stab({beats: 1.25}), RangeError);
});

test("the entry clears both bass lanes and opens mids with an eased swap", () => {
    for (const swap of ["snap","roll","glide"]) {
        const s=eq.highsFirstEntry({entry:-32, swap});
        assert.equal(s.find(x=>x.do==="eq.swap").beat,0);
        assert.deepEqual(eq.eqViolations(s,{inAudibleAt:-32, outSilentAt:12}),[]);
    }
    for(const bars of [8,16,32]) {
        const s=eq.hypnoticWeave({bars});
        assert.deepEqual(eq.eqViolations(s,{inAudibleAt:-4*bars,outSilentAt:16}),[]);
        assert.equal(s.filter(x=>x.do==="eq.trade").length,2);
    }
    const [pair] = eq.midTrade({withHighs:true});
    assert.equal(pair.arg.bands, "mid,high");
    assert.equal(eq.carve({depth:"scoop"})[0].arg.depth,0.65);
    assert.throws(()=>eq.pumpBass({depth:0}),RangeError);
    assert.throws(()=>eq.hypnoticWeave({bars:9}),RangeError);
});
test("EQ schedule checks flag hard kills, off-key bass exchanges, stuck stabs and two full basses",()=>{
    const flag = (s,key) => assert.ok(eq.eqViolations(s,{inAudibleAt:-32, outSilentAt:16}).some(x=>x.rule===key),key);
    flag([{beat:0,deck:"out",do:"lowKill"}],"abruptKill");
    flag([{beat:4,deck:"mix",do:"eq.swap",arg:{band:"low",floor:0.05,beats:1}}],"abruptKill");
    flag([{beat:0,deck:"out",do:"eq.stab",arg:{band:"mid"}}],"longStab");
    flag([{beat:-1,deck:"out",do:"eq.stab"},{beat:1,deck:"out",do:"eq.release"}],"longStab");
    flag([{beat:-32,deck:"in",do:"play"},{beat:4,deck:"out",do:"pause"}],"doubleBass");
    flag([{beat:0,deck:"mix",do:"eq.ramp",arg:{beats:Infinity}}],"invalid");
});
