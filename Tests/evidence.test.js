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

function current(kind = "set") {
    const r = parked();
    Object.assign(r, {schemaVersion:3, kind, runID:"trial", style:"mainstage", background:true, hiddenWindow:true,
        fadersRestored:true, jumpSizeUnrestored:0, requestedSeconds:720, elapsedSeconds:732,
        musicStartSeconds:8, confirmedMotionSeconds:10.1, bothDecksReadySeconds:14.5, musicEndSeconds:729,
        tickJitterMs:{samples:2100,p50:7,p90:10,p99:14.9,max:17}});
    for (const h of r.handoffs) Object.assign(h, {incomingClockBefore:200, incomingClockAfter:199,
        incomingMotionSeconds:h.incomingStartSeconds+1, designedDrop:false});
    if (kind === "set") r.clocks = [clock(1,10),clock(2,125),clock(1,220),clock(1,728.9),clock(0,731)];
    else if (kind === "handoff") r.loads[1].capturedSeconds = 6;
    else {
        r.handoffs = [];
        r.loads.pop();
        r.musicEndSeconds = 14.6;
        r.clocks = [clock(1,10),clock(0,16)];
        delete r.tickJitterMs;
    }
    return r;
}
function rejectEdits(make, edits) {
    assert.equal(checkVerdict(make()), "PASS");
    for (const edit of edits) {
        const r = make();
        edit(r);
        assert.notEqual(checkVerdict(r), "PASS", String(edit));
    }
}
test("schema 3 measures both startup deadlines and accepts a pair preloaded while paused", () => {
    const make = () => current("startup");
    const r = make();
    r.bothDecksReadySeconds = r.musicEndSeconds = 15;
    assert.equal(checkVerdict(r), "PASS");
    r.loads[1].capturedSeconds = 6;
    r.bothDecksReadySeconds = 7;
    assert.equal(checkVerdict(r), "PASS");
    r.clocks[0].before[1] = r.clocks[0].after[1] = -1;
    assert.equal(checkVerdict(r), "INCONCLUSIVE");
    rejectEdits(make, [
        r => r.bothDecksReadySeconds = r.musicEndSeconds = 15.01,
        r => r.confirmedMotionSeconds = 7, r => r.musicEndSeconds = 13,
        r => r.musicStartSeconds = 10.5, r => r.loads[1].capturedSeconds = 15,
        r => r.clocks.push(clock(0,20)), r => r.clocks.pop(), r => r.hiddenWindow = "true",
        r => r.loads.splice(1,0,load(1,11)), r => r.fadersRestored = false, r => r.jumpSizeUnrestored = 1
    ]);
});
test("schema 3 requires measured incoming motion before every outgoing pause", () => {
    for (const kind of ["handoff", "set"]) {
        rejectEdits(() => current(kind), [
            r => delete r.handoffs[1].incomingClockBefore, r => r.handoffs[1].incomingClockAfter = 199.2,
            r => r.handoffs[0].incomingClockAfter = 0, r => r.handoffs[0].incomingClockBefore = "200",
            r => r.handoffs[1].incomingMotionSeconds = NaN, r => r.handoffs[0].incomingMotionSeconds = 96,
            r => r.handoffs[0].incomingMotionSeconds = 122, r => r.handoffs[1].incomingClockAfter = 205
        ]);
        const r = current(kind);
        r.handoffs[0].incomingMotionSeconds = 121;
        assert.equal(checkVerdict(r), "PASS");
    }
});
test("schema 3 checks every reload and a distinct live clock at the requested end before parking", () => {
    rejectEdits(() => current("handoff"), [
        r => r.loads[1].capturedSeconds = 15, r => r.loads[2].capturedSeconds = 155.1,
        r => r.loads[2].capturedSeconds = 124, r => r.clocks[2].capturedSeconds = 166,
        r => r.clocks[2].before[0] = r.clocks[2].after[0] = -1
    ]);
    rejectEdits(current, [
        r => r.loads.push(load(2,300)), r => r.clocks.splice(3,1), r => r.clocks[3] = clock(2,729),
        r => r.clocks[3].capturedSeconds = 727.99, r => r.clocks[3].capturedSeconds = 729.1,
        r => r.musicEndSeconds = 727, r => r.elapsedSeconds = 730, r => delete r.requestedSeconds,
        r => { r.finalPaused = false; r.clocks.pop(); },
        r => { r.loads.splice(2,0,load(2,130)); r.handoffs[1].loadCount++; }
    ]);
    const ui = current();
    delete ui.runID;
    ui.finalPaused = false;
    ui.clocks.pop();
    assert.equal(checkVerdict(ui), "PASS");
});
test("schema 3 checks measured directional fader travel, allowing only documented stabs and drop slams", () => {
    rejectEdits(current, [
        r => r.handoffs[1].paths = [[0,0.8,0.3,1]], r => r.handoffs[0].paths = [[0,0.5,0.501,1]],
        r => r.handoffs[0].paths = [[0,0.5],[0.5,0,0.5],[0.5,0.86,1]],
        r => Object.assign(r.handoffs[1],{paths:[[0,1]],designedDrop:true})
    ]);
    const r = current();
    r.handoffs[0].paths.splice(1,0,[0.5,1,0.5,1,0.5]);
    r.handoffs[0].schedule = [{do:"xf.stab",arg:{beats:1,every:0.5},options:{gate:"out"}}];
    Object.assign(r.handoffs[1],{paths:[[0,1]],designedDrop:true,schedule:[{do:"xf.slam",beat:0}]});
    assert.equal(checkVerdict(r), "PASS");
    r.handoffs[0].schedule[0].options.gate = "in";
    assert.equal(checkVerdict(r), "INCONCLUSIVE");
});
test("schema 3 sets require a genuine active tick histogram below 15 ms at p99", () => {
    rejectEdits(current, [
        r => { r.wakeLatenessMs = r.tickJitterMs; delete r.tickJitterMs; },
        r => r.tickJitterMs.samples = 0, r => r.tickJitterMs.samples = 1, r => r.lanes.finished = 0, r => r.tickJitterMs.samples = 1.5,
        r => r.tickJitterMs.p99 = 15, r => r.tickJitterMs.p50 = 11, r => r.tickJitterMs.p90 = 0,
        r => r.tickJitterMs.max = 14, r => r.tickJitterMs.p99 = NaN, r => r.tickJitterMs.p99 = "10"
    ]);
    const r = current();
    r.tickJitterMs.max = 14.86;
    assert.equal(checkVerdict(r), "PASS");
});

function extras() {
    const r = current("handoff");
    r.kind = "extras";
    r.clocks = [clock(0,75)];
    r.handoffs = [];
    r.loads.pop();
    r.checks = [{label:"Filter",result:"verified"}];
    r.songFXCapabilities = [];
    for (const deck of [1,2]) {
        r.songFXCapabilities.push({songFXGate:true, songFXEcho:true, songFXReverb:true});
        const read = (control, outcome) => r.features.push({control, deck, outcome});
        for (const name of ["echo","flanger","gate"]) {
            read(name,"on");
            read(name,"restored");
        }
        for (const name of ["gate","echo","reverb"]) {
            const control = "fxtab." + name;
            read(control,"on");
            read(control+".wetDry","two steps confirmed");
            read(control+".parameter","two steps confirmed");
            read(control,"off");
            read(control,"assignment, switch, beat and levels restored");
        }
    }
    return r;
}
test("schema 3 extras cannot promote skipped or unavailable effects, even outside attempted checks", () => {
    rejectEdits(extras, [
        r => r.features.push({deck:1,control:"gate",outcome:"unavailable"}),
        r => r.features.push({deck:2,control:"fxtab.gate",outcome:"skipped · no verified free slot"}),
        r => r.features.push({deck:2,control:"tempo",outcome:"lane checks skipped"}),
        r => r.songFXCapabilities[1].songFXEcho = false, r => delete r.songFXCapabilities,
        r => r.features.pop(), r => r.features.shift(), r => r.features.reverse(),
        r => r.features = r.features.filter(f => f.control !== "fxtab.echo.parameter"),
        r => r.checks[0].result = "unavailable", r => r.clocks.unshift(clock(1,35)),
        r => r.handoffs = current().handoffs, r => r.loads[0].deck = 2
    ]);
});
