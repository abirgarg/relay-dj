const test = require("node:test"), a = require("node:assert/strict");
const P = require("../Mac/Planner.js");

// Every verified control, including djay's three free effects.
const caps = { sync: true, eq: true, filter: true, step: true, loops: true, rolls: true, fx: true, echo: true, flanger: true, gate: true,
    drops: true, quantize: true, volume: true, gain: true, xfCurve: true, native: true };
const effect = (p, name) => has(p, "fx.on", "out").some(s => s.arg.effect === name);
const map = list => list.map(([name, bars]) => ({ name, bars }));
// Outgoing bars: Intro 0, Groove 16, Breakdown 48, Buildup 64, Drop 72, Groove 104, Outro 136.
// From bar 18 the key moment can be the groove end (30 bars), the breakdown
// end (46), the build end (54) or the drop end (86).
const outMap = map([["Intro", 16], ["Groove", 32], ["Breakdown", 16], ["Buildup", 8], ["Drop", 32], ["Groove", 32], ["Outro", 16], ["Trim", 0]]);
const inMap = map([["Intro", 16], ["Groove", 16], ["Buildup", 8], ["Drop", 32], ["Breakdown", 16], ["Drop", 32], ["Outro", 16], ["Trim", 0]]);
const WINDOWS = { groove: { min: 28, max: 32, target: 30 }, breakdown: { min: 44, max: 48, target: 46 },
    build: { min: 52, max: 56, target: 54 }, long: { min: 84, max: 88, target: 86 } };
function plan(style, at, o = {}) {
    return P.planHandoff({
        style, caps: { ...caps, ...o.caps }, recent: o.recent || [], progress: o.progress ?? 0.5,
        out: { map: outMap, index: 1, barsLeft: 30, bpm: 128, nativeBpm: 128, key: "8A", energy: 0.6, complete: true, ...o.out },
        in: { map: inMap, bpm: 128.6, nativeBpm: 128.6, key: "9A", energy: 0.7, ...o.in },
        window: WINDOWS[at]
    }, o.only ? { only: o.only } : {});
}
const has = (p, action, deck) => p.steps.filter(s => s.do === action && (!deck || s.deck === deck));
const ctx = { caps, out: { map: outMap, bpm: 128, nativeBpm: 128 }, in: { map: inMap, bpm: 128.6, nativeBpm: 128.6 } };

test("Mainstage is the default and picks the move family from the section pair", () => {
    a.equal(P.resolveStyle(""), "mainstage");
    const groove = plan("mainstage", "groove");
    a.equal(groove.context, "groove");
    // The owner's call of 22 Dec, "less like mixing, more like a DJ": a groove
    // may hand over to a drop as well, and layers stay at 8–16 bars.
    a.ok(["layerBlend", "filterBlend", "rollingSwap", "echoBlend", "dropSwap"].includes(groove.id), groove.id);
    a.ok(groove.lead >= 8 && groove.lead <= 16, "8–16 bar layer: " + groove.lead);
    a.equal(inMap[groove.landing].name, "Drop", "lands on the new song's drop");
    a.ok(has(groove, "eq.swap").some(s => s.beat === 0), "bass swap on the 1");
    const layered = plan("mainstage", "groove", { only: "layerBlend" });
    a.ok(has(layered, "fader.ramp").length && has(layered, "fader.restore").length, "channel-fader moves");
    const breakdown = plan("mainstage", "breakdown");
    a.equal(breakdown.context, "breakdown");
    a.ok(["dropSwap", "doubleDrop"].includes(breakdown.id), breakdown.id);
    a.equal(P.sectionContext(inMap, breakdown.landing) === "groove" && inMap[breakdown.landing].name, "Drop");
    const build = plan("mainstage", "build");
    a.equal(build.context, "build");
    a.ok(["switchUp", "tensionSwitch", "doubleDrop"].includes(build.id), build.id);
    a.ok(has(build, "xf.slam").some(s => s.beat === 0) || build.id === "doubleDrop", "the incoming drop lands on the 1");
});

test("Switch-up: tension build, a cue drop via pads, the incoming drop on the 1", () => {
    const p = plan("mainstage", "build", { only: "switchUp" });
    a.equal(p.designedDrop, true);
    a.equal(p.lead, 0);
    a.equal(inMap[p.entry].name, "Drop");
    const prep = has(p, "pad.prepare", "in")[0];
    a.ok(prep && prep.beat === -12 && prep.arg.required === 1, "pad cue drop prepared on the masked deck, clear of the fast loops");
    a.equal(has(p, "play")[0].beat, 0);
    a.equal(has(p, "xf.slam")[0].beat, 0);
    a.ok(has(p, "knob.filter", "out").some(s => s.arg.to >= 0.65 && s.beat < 0), "filter rise");
    // Three mixes in a row build differently, and one of them loops.
    const builds = [[], ["a"], ["a", "b"]].map(recent => plan("mainstage", "build", { only: "switchUp", recent }));
    a.ok(builds.every(b => effect(b, "gate") || has(b, "loop.rollTo", "out").length >= 2), "chops or fast loops into the drop");
    a.ok(builds.some(b => effect(b, "gate")) && builds.some(b => has(b, "loop.rollTo", "out").length), "both take turns");
    a.ok(builds.every(b => effect(b, "flanger") && (effect(b, "gate") || effect(b, "echo"))), "a flanger rise, and an echo over the 1");
    // A zero-lead cut needs positive Beat quantization even if the
    // structure otherwise proves both sides of the drop.
    for (const quantize of [false, undefined])
        a.equal(plan("mainstage", "build", { only: "switchUp", caps: { quantize } }), null);
});

test("Tension build: gate chops only over an audible incoming layer", () => {
    for (const variant of [{}, { gate: false }, { gate: false, rolls: false }]) {
        const p = plan("mainstage", "build", { only: "tensionSwitch", caps: variant });
        const gate = has(p, "fx.on").filter(s => s.arg.effect === "gate").concat(has(p, "xf.stab"));
        a.equal(gate.length, 1, JSON.stringify(variant));
        a.ok(gate[0].beat > has(p, "play")[0].beat + 8, "the incoming is up before the chops");
        a.deepEqual(P.validateMove(p, { ...ctx, caps: { ...caps, ...variant } }), []);
    }
});

test("Hard techno: 16–32 bar layers, bass swap on the 1, high-pass sweeps and echo throws", () => {
    const seen = new Set(), recent = [];
    let echo = 0, hpf = 0;
    for (let i = 0; i < 6; i++) {
        const p = plan("techno", i % 2 ? "groove" : "long", { recent });
        recent.push(p.id); seen.add(p.id);
        a.ok(p.lead >= 16 && p.lead <= 32, p.id + " lead " + p.lead);
        a.ok(has(p, "eq.swap").some(s => s.beat === 0), p.id + " swaps bass on the 1");
        if (has(p, "knob.filter", "out").some(s => s.arg.to > 0.5)) hpf++;
        if (effect(p, "echo")) echo++;
    }
    a.ok(seen.size >= 3, [...seen].join(","));
    a.ok(hpf >= 4 && echo >= 1, `high-pass ${hpf}, echo ${echo}`);
});

test("Hypnotic: 32–64 bar weaves, fader blends, filter breathing, mid/high trades and a slow swirl", () => {
    const p = plan("hypnotic", "long", { only: "hypnoticWeave" });
    a.ok([32, 64].includes(p.lead), "lead " + p.lead);
    const trades = has(p, "eq.trade").map(s => s.arg.bands);
    a.deepEqual(trades, ["high", "mid"]);
    a.ok(has(p, "eq.swap").some(s => s.beat === 0 && s.arg.beats === 4), "bass glides over four beats");
    a.ok(has(p, "knob.breathe").length, "filter breathing");
    a.ok(has(p, "fader.restore", "in").length, "channel-fader blend");
    a.ok(effect(p, "flanger") && effect(p, "echo"), "a slow flanger swirl and a dotted echo");
    a.equal(has(p, "loop.rollTo").length, 0, "no fast loops in a hypnotic weave");
    const dry = plan("hypnotic", "long", { only: "hypnoticWeave", caps: { flanger: false, echo: false } });
    a.equal(has(dry, "fx.on").length, 0, "no effect without its proof");
    a.equal(has(dry, "play")[0].beat, has(p, "play")[0].beat, "the base move stays intact");
    const recent = [];
    for (let i = 0; i < 4; i++) recent.push(plan("hypnotic", "long", { recent }).id);
    a.ok(new Set(recent).size >= 3, recent.join(","));
});

test("Festival: drop swaps, double drops, cue drops and fast loops into the drop, never at the end of a song", () => {
    const ids = new Set();
    for (const at of ["breakdown", "build", "groove"]) {
        const recent = [];
        for (let i = 0; i < 3; i++) {
            const p = plan("festival", at, { recent });
            if (!p) continue;
            recent.push(p.id); ids.add(p.id);
            a.ok(p.lead <= 16, p.id);
            a.ok(!has(p, "loop.halve").length && !has(p, "loop.build").length, "no halving builds");
            if (has(p, "loop.rollTo").length) {
                a.equal(p.landing != null && inMap[p.landing].name, "Drop", p.id);
                a.deepEqual(has(p, "loop.rollOff").map(s => s.beat), [0], p.id);
            }
        }
    }
    for (const id of ["dropSwap", "doubleDrop", "switchUp", "tensionSwitch"]) a.ok(ids.has(id), id + " in " + [...ids]);
    // Near the end of the outgoing song, or into a slower one, nothing loops.
    for (const recent of [[], ["a"], ["a", "b"]]) {
        const near = { map: outMap.slice(0, 4).concat(map([["Drop", 8], ["Trim", 0]])) };
        const end = plan("festival", "build", { only: "switchUp", recent, out: near });
        a.ok(end, "a switch-up still fits near the end");
        a.equal(has(end, "loop.rollTo").length, 0, "no fast loops near the end of a song");
        const slower = plan("festival", "build", { only: "switchUp", recent, in: { bpm: 124.5, nativeBpm: 124.5 } });
        a.ok(!slower || !has(slower, "loop.rollTo").length, "no fast loops into a slower song");
    }
});

test("every mix colours the change with one of djay's effects, and builds into a drop", () => {
    // Breakdowns and hypnotic layers stay open: an effect, but no fast loops.
    const calm = ["hypnoticWeave", "breathingBlend", "pulseLayer", "hookReveal", "drumAnswer"];
    let drops = 0, looped = 0;
    for (const id of Object.keys(P.MOVES).filter(id => !P.MOVES[id].fixed))
        for (const style of ["mainstage", "techno", "hypnotic", "festival", "auto", "edit", "latin", "cut"])
            for (const at of Object.keys(WINDOWS)) for (const recent of [[], ["a"], ["a", "b"]]) {
                const p = plan(style, at, { only: id, recent });
                if (!p) continue;
                a.ok(has(p, "fx.on", "out").length, `${style} ${id} without an effect`);
                a.equal(has(p, "fx.on").length, has(p, "fx.off").length, id);
                if (inMap[p.landing]?.name !== "Drop") a.equal(has(p, "loop.rollTo").length, 0, `${id} loops into ${inMap[p.landing]?.name}`);
                else if (!calm.includes(id)) {
                    drops++;
                    if (has(p, "loop.rollTo").length) looped++;
                    else a.ok(effect(p, "gate"), `${style} ${id} without a build`);
                }
            }
    a.ok(drops > 100 && looped / drops > 0.6, `${looped} of ${drops} mixes into a drop use fast loops`);
});

test("Auto, edits, latin, cut and native still work", () => {
    for (const style of ["auto", "edit", "latin", "cut"]) {
        const p = plan(style, style === "latin" ? "groove" : "build");
        a.ok(p, style);
        a.deepEqual(P.validateMove(p, ctx), [], style + " " + p.id);
    }
    a.equal(plan("native", "groove"), null);
    const native = P.chooseMove({ style: "native", bpm: 128, nextBpm: 128, caps, room: 200 });
    a.deepEqual(native.steps.map(s => s.do), ["sync", "transition", "pause"]);
    const cut = plan("cut", "groove");
    a.ok(has(cut, "xf.cut").length || has(cut, "xf.slam").length, "cuts on the phrase line");
});

// ---- whole sets: variety, pacing and the energy arc
const SONGS = [
    map([["Intro", 16], ["Groove", 32], ["Breakdown", 16], ["Buildup", 8], ["Drop", 32], ["Groove", 32], ["Outro", 16], ["Trim", 0]]),
    map([["Intro", 16], ["Groove", 16], ["Buildup", 8], ["Drop", 32], ["Breakdown", 16], ["Drop", 32], ["Outro", 16], ["Trim", 0]]),
    map([["Intro", 32], ["Groove", 32], ["Break", 16], ["Groove", 32], ["Outro", 32], ["Trim", 0]]),
    map([["Trim", 1], ["Intro", 8], ["Build", 8], ["Drop", 16], ["Breakdown", 16], ["Build", 8], ["Drop", 32], ["Outro", 16], ["Trim", 0]])
];
function runSet(style, minutes = 30, seed = 1) {
    let r = seed;
    const rnd = () => (r = (Math.imul(1664525, r) + 1013904223) >>> 0) / 4294967296;
    const share = P.trackShare(minutes * 60, 12, 360, style);
    const recent = [], intensity = [];
    let seconds = 0, bpm = 126, i = 0;
    while (seconds < minutes * 60) {
        const next = bpm * (1 + 0.004 * rnd());
        const out = SONGS[i % SONGS.length], inc = SONGS[(i + 1 + Math.floor(rnd() * 3)) % SONGS.length];
        const target = Math.max(12, Math.round(share * bpm / 240));
        const s = { style, caps, recent: recent.slice(), progress: seconds / (minutes * 60),
            out: { map: out, index: 1, barsLeft: Math.min(out[1].bars - 1, 4 + Math.floor(rnd() * 8)), bpm, nativeBpm: bpm, key: "8A", complete: true },
            in: { map: inc, bpm: next, nativeBpm: next, key: "8A" }, window: { min: 4, max: 160, target } };
        const p = P.planHandoff(s) || P.chooseMove({ ...s, bpm, nextBpm: next, key: "8A", nextKey: "8A", room: 400 });
        a.ok(p && p.steps.length, style + " handoff " + i);
        recent.push(p.id);
        intensity.push(P.MOVES[p.id].intensity);
        seconds += Math.max(share, (p.lead || 0) * 240 / bpm);
        bpm = next; i++;
    }
    return { ids: recent, intensity };
}

test("Variety: no move twice in a row and at least four distinct moves per 30 minutes", () => {
    for (const style of ["mainstage", "techno", "hypnotic", "festival", "auto", "edit", "latin", "cut"]) {
        for (const seed of [1, 7, 42]) {
            const { ids } = runSet(style, 30, seed);
            for (let k = 1; k < ids.length; k++) a.notEqual(ids[k], ids[k - 1], style + " " + ids.join(","));
            a.ok(new Set(ids).size >= 4, style + " " + ids.join(","));
        }
    }
});

test("The energy arc rises through the set", () => {
    for (const style of ["mainstage", "festival", "techno", "auto"]) {
        const { intensity } = runSet(style, 60, 3);
        const third = Math.max(1, Math.floor(intensity.length / 3));
        const avg = xs => xs.reduce((x, y) => x + y, 0) / xs.length;
        a.ok(avg(intensity.slice(-third)) >= avg(intensity.slice(0, third)) - 1e-9,
            style + " " + intensity.map(x => x.toFixed(2)).join(","));
        a.ok(P.intensityTarget(style, 1) > P.intensityTarget(style, 0), style);
    }
});

test("four styles use different rhythms with the controls available on a dry mixer", () => {
    const dry = { echo: false, gate: false, flanger: false };
    const edit = plan("edit", "groove", { only: "callResponse", caps: dry });
    a.ok(has(edit, "xf.stab").some(s => s.arg.beats === 2));
    a.ok(has(edit, "pad.juggle").some(s => s.arg.size === 3 && s.beat === -1) || has(edit, "loop.rollTo", "out").length, "a pad juggle or fast loops into the 1");
    const latin = plan("latin", "groove", { only: "percussionTrade", caps: dry });
    a.deepEqual(has(latin, "eq.trade").map(s => [s.arg.bands, s.beat]), [["high", -24], ["mid", -8]]);
    a.ok(has(latin, "knob.breathe").some(s => s.arg.every === 4));
    const hypnotic = plan("hypnotic", "long", { only: "pulseLayer", caps: dry });
    a.ok(has(hypnotic, "knob.breathe", "in").some(s => s.arg.every === 16));
    a.equal(has(hypnotic, "eq.swap")[0].arg.beats, 4);
    const techno = plan("techno", "groove", { only: "pressureSwap", caps: dry });
    a.ok(has(techno, "xf.stab").some(s => s.arg.beats === 4));
    a.equal(has(techno, "eq.swap")[0].arg.beats, 1);
});

test("dry, unmapped sets rotate at least four distinct arrangements in each Relay style", () => {
    for (const style of Object.keys(P.STYLES).filter(id => id !== "native")) {
        const recent = [], patterns = new Set();
        for (let i = 0; i < 12; ++i) {
            const p = P.chooseMove({ style, caps: { step: true, quantize: true, eq: true, filter: true, rolls: true, sync: true },
                room: 240, bpm: 128, nextBpm: 129, progress: i / 11, recent });
            a.notEqual(p.id, recent.at(-1));
            a.equal(p.designedDrop, false);
            recent.push(p.id);
            patterns.add(JSON.stringify(p.steps.filter(s => !s.do.startsWith("tempo."))));
        }
        a.ok(patterns.size >= 4, style + " " + recent.join(","));
    }
});

test("a dry edit keeps the outgoing lyric clear, then reveals the hook on the one", () => {
    const p = P.planHandoff({ style: "edit", shape: "arc", progress: 0.42, caps: { ...caps, fx: false },
        out: { map: map([["Vocal", 32], ["Groove", 32]]), index: 0, barsLeft: 27, bpm: 128, key: "8A" },
        in: { map: map([["Verse", 8], ["Chorus", 8], ["Drums", 8], ["Hook", 16], ["Groove", 32]]), bpm: 129, key: "9A" },
        window: { min: 26, max: 28, target: 27 } });
    a.deepEqual([p.id, p.entry, p.lead, p.landing], ["hookReveal", 2, 8, 3]);
    a.equal(has(p, "eq.trade")[0].beat, -8);
    a.equal(has(p, "eq.swap")[0].arg.beats, 2);
    a.ok(p.steps.every(s => !/^fx|^pad|^loop/.test(s.do)));
});

test("a double drop refuses clashing keys and ambiguous labels", () => {
    a.equal(plan("festival", "build", { only: "doubleDrop", in: { key: "3B" } }), null);
    for (const only of ["dropSwap", "doubleDrop", "tensionSwitch", "switchUp"]) {
        const ambiguous = inMap.map(x => x.name === "Drop" ? { ...x, name: "Drop / Chorus" } : x);
        a.equal(plan("festival", "build", { only, in: { map: ambiguous } }), null, only);
    }
});

test("16 bars to the grid line still fits four distinct dry arrangements per style", () => {
    const expected = { mainstage: "rollingSwap", techno: "pressureSwap", festival: "anthemRise",
        hypnotic: "pulseLayer", edit: "hookReveal", latin: "drumAnswer" };
    const dry = { step: true, quantize: true, eq: true, filter: true, sync: true, fx: false };
    for (const [style, signature] of Object.entries(expected)) {
        const recent = [];
        for (let i = 0; i < 12; i++) {
            const p = P.chooseMove({ style, shape: "arc", progress: i / 11, caps: dry, barsLeft: 16, room: 90,
                incomingRoom: 80, bpm: 128, nextBpm: 129, recent });
            a.equal(p.lead, 8, style);
            a.equal(p.designedDrop, false);
            a.notEqual(p.id, recent.at(-1));
            a.ok(p.steps.every(s => !/^fx|^pad|^loop/.test(s.do)));
            a.deepEqual(P.validateMove(p, { caps: dry }), []);
            recent.push(p.id);
        }
        a.ok(recent.includes(signature) && new Set(recent).size >= 4, style + " " + recent);
    }
});
