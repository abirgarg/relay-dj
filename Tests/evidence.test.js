"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
require("../Mac/techniques");
const {checkVerdict} = require("../Mac/Planner");
function load(deck, capturedSeconds) {
    return {deck, capturedSeconds, atStart:true, titleMatched:true, autoPlayed:false, paused:true};
}
function clock(live, capturedSeconds) {
    const active = [live === 1,live === 2];
    return {live, capturedSeconds, before:[98,81], after:[98 - +active[0],81 - +active[1]], playing:active, moving:active.slice()};
}
function sample() {
    return {schemaVersion:2, kind:"set", assisted:false, completed:true, finalPaused:false,
        syncBefore:[false,true], syncAfter:[false,true], lanes:{finished:22, failed:0},
        features:[], timeToMusicSeconds:8, bothDecksReadySeconds:30, openingSectionCounts:[1,7],
        loads:[load(1,3),load(2,14),load(1,136)],
        clocks:[clock(1,10),clock(2,125),clock(2,155),clock(1,220)],
        handoffs:[
            {move:"blend",from:1,to:2, incomingStartSeconds:96, keySeconds:116, outgoingPauseSeconds:121,
             loadCount:2, incomingPlaying:true, outgoingPaused:true, paths:[[0,0.26,0.5],[0.5,0.86,1]]},
            {move:"longBlend",from:2,to:1, incomingStartSeconds:165, keySeconds:195, outgoingPauseSeconds:217,
             loadCount:3, incomingPlaying:true, outgoingPaused:true, paths:[[0,0.1,0.2,0.37,0.68,0.98,1]]}
        ]};
}
function parked() {
    const r = sample(); r.clocks.push(clock(0,250)); r.finalPaused = true; return r;
}
test("the report proves a real return load and measured playback in both directions", () => {
    const r = sample();
    assert.equal(checkVerdict(r), "PASS");
    r.assisted = true;
    assert.equal(checkVerdict(r), "ASSISTED");
    const handoff = parked(); handoff.kind = "handoff";
    assert.equal(checkVerdict(handoff), "PASS");
    handoff.clocks.splice(2,1);
    assert.equal(checkVerdict(handoff), "INCONCLUSIVE");
});
test("inconsistent controls, timestamps, clock readings and paths never pass", () => {
    for (const edit of [
        r=>r.loads.pop(), r=>r.loads[2].capturedSeconds=119, r=>r.loads[2].deck=2,
        r=>r.loads[0].paused=false, r=>r.handoffs[1].loadCount=4,
        r=>r.handoffs[0].incomingPlaying=false, r=>r.handoffs[0].outgoingPaused=false,
        r=>r.handoffs[0].incomingStartSeconds=135, r=>r.handoffs[0].paths=[[0,0,0]],
        r=>r.handoffs[0].paths=[[0,1]], r=>r.handoffs[0].paths=[[0,0.1,0.29],[0.84,1]],
        r=>r.handoffs[0].paths=[[0,0.3,NaN,0.6,1]], r=>r.handoffs[0].paths=[[0,0.12,0.6,1.1]],
        r=>r.handoffs[1].move=r.handoffs[0].move, r=>r.clocks[0].after[0]+=2,
        r=>r.clocks[1].after[1]=81, r=>r.clocks[1].after[0]-=1, r=>r.clocks[2].playing[0]=true,
        r=>r.clocks[1].capturedSeconds=160, r=>r.lanes.failed++, r=>r.syncAfter[1]=false,
        r=>r.features.push({control:"fader",outcome:"restore failed"}), r=>r.handoffs.pop(),
        r=>r.openingSectionCounts=[2,0], r=>r.failure="released", r=>r.completed=false,
        r=>r.finalPaused=true, r=>r.clocks=[], r=>r.handoffs[0]=null
    ]) {
        const r=sample(); edit(r);
        assert.notEqual(checkVerdict(r), "PASS", String(edit));
    }
});
test("only a designed drop can prove a two-point cut", () => {
    const r = sample(), a = r.handoffs[0];
    a.paths = [[0,1]]; a.designedDrop = true;
    assert.equal(checkVerdict(r), "PASS");
    a.paths = [[1,1]];
    assert.equal(checkVerdict(r), "INCONCLUSIVE");
});
test("startup needs hidden, fast playback, two observed maps, no adoption and both clocks parked", () => {
    const r = parked();
    Object.assign(r,{kind:"startup", hiddenWindow:true, background:true, handoffs:[], clocks:[clock(1,10),clock(0,32)]});
    r.loads.pop();
    assert.equal(checkVerdict(r), "PASS");
    for (const patch of [{hiddenWindow:false},{background:false},{timeToMusicSeconds:15.1},{adoptedDeck:1},
        {finalPaused:false},{openingSectionCounts:[0,3]},{loads:r.loads.slice(1)}]) {
        assert.notEqual(checkVerdict({...r,...patch}),"PASS");
    }
});
test("the feature inventory distinguishes verification from a lack of evidence", () => {
    const r = parked();
    Object.assign(r,{kind:"extras",features:[{control:"xf.ramp",outcome:"verified 50%"}]});
    assert.equal(checkVerdict(r),"INCONCLUSIVE");
    r.checks = [{label:"Fader",result:"verified"}];
    assert.equal(checkVerdict(r),"PASS");
    for (const result of ["failed","unavailable","skipped"]) {
        r.checks[0].result = result;
        assert.equal(checkVerdict(r),"INCONCLUSIVE");
    }
});
