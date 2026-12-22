"use strict";
const test = require("node:test"), a = require("node:assert/strict");
const P = require("../Mac/Planner");
const caps = {sync:true, eq:true, filter:true, step:true, loops:true, rolls:true, fx:true, echo:true, flanger:true,
    gate:true, drops:true, quantize:true, volume:true, gain:true, xfCurve:true, earlyCue:true};
const map = pairs => pairs.map(([name, bars]) => ({name, bars}));
// Only anonymous section lengths. Peak and the old window reproduced the
// 169 s entry / 200 s swap on the two 22 Dec opening reports.
const opening = map([["Intro",16],["Intro",8],["Verse",8],["Chorus",8],["Groove",16],["Chorus",16],
    ["Groove",16],["Breakdown",16],["Buildup",16],["Drop",16],["Trim",9]]);
const follower = map([["Trim",0],["Intro",16],["Verse",8],["Chorus",8],["Break",8],["Chorus",8],
    ["Drop",8],["Groove",8],["Verse",8],["Groove",16],["Break",8],["Buildup",16],["Drop",8],["Outro",8]]);
function scenario(style, shape, bpm, livedBars) {
    const bar = 240 / bpm, total = style === "auto" ? 1800 : 900;
    const count = Math.ceil(total / P.trackShare(total, 1, 600, style)) + 1;
    const share = P.turnSeconds(total, count, 298, style, bpm, 1, 0, shape, []);
    const lived = livedBars * bar;
    const window = P.turnWindow(share, lived, bar, 100);
    const ctx = { style, caps, shape, recent:[], progress:lived/total, index:1, window, setStart:bpm,
        out: {map:opening,index:0,barsLeft:16-livedBars, bpm, nativeBpm:bpm, key:"B",complete:true},
        in: {map:follower,bpm:bpm+3,nativeBpm:bpm+3,key:"Gb",complete:true},room:260-lived,incomingRoom:260 };
    const move = P.planHandoff(ctx);
    return { ctx, move, share, window, swap:move && (move.bars+livedBars)*bar };
}
test("the two reported openers change hands on nearby phrases, including at Peak", () => {
    for (const style of ["auto","mainstage"]) for (const shape of ["peak","arc","lift","flow"]) {
        for (const at of [10.25, 11, 12.5, 14.75]) {
            const {move, share, swap, window} = scenario(style,shape,125,at);
            a.ok(move, [style,shape,at].join(" "));
            a.ok(share <= 65 && swap <= 78 && swap >= 42, style+" "+shape+" "+swap);
            a.ok(move.bars >= window.min && move.bars <= window.max);
            a.ok(move.lead >= 8 || (move.designedDrop && follower[move.landing]?.name === "Drop"));
            a.ok(move.steps[0].beat / 4 + move.bars >= 1);
        }
    }
});
test("the retry stays local even with a six-minute runway and handles a long reload", () => {
    for (let bpm=90; bpm<=178; bpm+=4) for (const lived of [0, 12, 36, 92, 130]) {
        const bar = 240/bpm, w = P.turnWindow(72, lived, bar, 250);
        a.ok(w.min >= 2 && w.min <= w.target && w.target <= w.max);
        a.ok(w.retry <= w.target+12 && w.max <= w.target+8 && w.max <= w.retry && w.retry <= 250);
        a.ok(w.max >= 20);
        a.ok(P.turnWindow(72,lived,bar,7).retry <= 7 && P.turnWindow(72,lived,bar,7).wide <= 7);
        a.ok(w.wide >= w.retry && w.wide <= w.target+20);
    }
    a.equal(P.turnWindow(72,12,0,65),null);
    a.equal(P.turnWindow(72,12,2,1),null);
    a.equal(P.turnWindow(72,12,2,NaN),null);
});
test("the next turn changes length with musical context; only the long styles pause after a big reveal", () => {
    for (const bpm of [118,125,134,145]) {
        const time = (style,i,prev) => P.turnSeconds(1800,18,305,style,bpm,i,0.78,"peak",prev);
        for (const style of ["mainstage","auto","techno","festival","edit","latin","cut","hypnotic"]) {
            const first = time(style,1,[]), afterDrop = time(style,3,["dropSwap"]), push = time(style,3,["layerBlend"]);
            a.ok(first <= (style==="hypnotic" ? 125 : 70));
            // The long styles give a big moment room; the others answer it.
            const roomy = ["techno","latin","hypnotic"].includes(style);
            a.ok((roomy ? afterDrop > push : afterDrop === push) && push >= 30, [style,bpm,push,afterDrop].join(" "));
        }
        a.ok(time("hypnotic",1,[]) > time("techno",1,[]));
        a.ok(time("edit",1,[]) <= time("auto",1,[]));
    }
});
test("mapped techno has multiple safe short trades even on a 16-bar deadline", () => {
    const out = { map:map([["Groove",32],["Groove",64],["Outro",16]]), index:0,barsLeft:16,bpm:130,complete:true };
    const inc = {map:map([["Intro",8],["Groove",48],["Drop",32],["Outro",16]]),bpm:132,complete:true};
    const recent = [];
    for (let i=0;i<10;i++) {
        const p=P.planHandoff({style:"techno",out,in:inc,caps,recent,shape:"peak",progress:i/10,window:{min:10,target:14,max:16}});
        a.ok(p && p.lead === 8);
        a.notEqual(p.id,recent.at(-1));
        recent.push(p.id);
    }
    a.ok(new Set(recent).size >= 4,recent.join(" "));
});
test("a new song comes in with room to load the one after it", () => {
    // The only drop of the next song is 28 bars from its end. Coming in there
    // left 51 s, and one refused song ended a live set (22 Dec, set 22).
    const out = { map:map([["Groove",32],["Drop",32],["Groove",32],["Outro",16]]), index:0,barsLeft:20,bpm:130,complete:true };
    const inc = { map:map([["Intro",8],["Groove",16],["Chorus",16],["Groove",16],["Buildup",8],["Drop",16],["Outro",12]]),bpm:131,complete:true };
    const total = 92;
    for (const style of ["auto","mainstage","festival","techno","edit","cut","latin"]) for (let i=0;i<6;i++) {
        const p = P.planHandoff({style,out,in:inc,caps,recent:[],index:i+1,progress:i/6,cueSeconds:3.5,window:{min:5,target:16,max:24}});
        a.ok(p, style);
        const start = inc.map.slice(0,p.entry).reduce((s,x)=>s+x.bars,0)+(p.entryOffset||0)+(p.keyOffset||0);
        a.ok(total-start >= 42, `${style} ${p.id} leaves ${total-start} bars`);
    }
});
test("a plan leaves time to cue the parked song first", () => {
    const out = { map:map([["Buildup",16],["Drop",32],["Groove",32],["Outro",16]]), index:0,barsLeft:7,bpm:130,complete:true };
    const inc = { map:map([["Intro",8],["Drop",32],["Groove",32],["Drop",32],["Outro",16]]),bpm:131,complete:true };
    const at = cueSeconds => P.planHandoff({style:"cut",out,in:inc,caps,recent:[],cueSeconds,window:{min:2,target:8,max:12}});
    for (const p of [at(0), at(3.5)]) if (p) a.ok(p.bars + p.steps[0].beat/4 >= 1);
    const slow = at(3.5);
    if (slow) a.ok((slow.bars + slow.steps[0].beat/4) * 240/130 >= 3.5, `${slow.id} ${slow.bars} ${slow.steps[0].beat}`);
});
