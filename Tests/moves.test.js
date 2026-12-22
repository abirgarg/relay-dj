// The move library: every move is prep → layer → swap → exit on phrase
// lines, uses the aspects' real verbs, and degrades musically (never a hole)
// when a capability is off.
const test = require("node:test"), a = require("node:assert/strict");
const P = require("../Mac/Planner.js");

const FULL = { sync: true, eq: true, filter: true, step: true, loops: true, rolls: true, fx: true, echo: true, flanger: true, gate: true,
    drops: true, quantize: true, volume: true, gain: true, xfCurve: true, native: true };
const map = list => list.map(([name, bars]) => ({ name, bars }));
const outMap = map([["Intro", 16], ["Groove", 32], ["Breakdown", 16], ["Buildup", 8], ["Drop", 32], ["Groove", 32], ["Outro", 16], ["Trim", 0]]);
const inMap = map([["Intro", 16], ["Groove", 16], ["Buildup", 8], ["Drop", 32], ["Breakdown", 16], ["Drop", 32], ["Outro", 16], ["Trim", 0]]);
const WINDOWS = [{ min: 28, max: 32 }, { min: 44, max: 48 }, { min: 52, max: 56 }, { min: 84, max: 88 }];
const LIBRARY = Object.keys(P.MOVES).filter(id => !P.MOVES[id].fixed);

function force(id, caps = FULL, o = {}) {
    for (const w of WINDOWS) for (const style of [o.style, "mainstage", "auto", "hypnotic", "festival", "techno"]) {
        if (!style) continue;
        const p = P.planHandoff({ style, caps, recent: [], progress: 0.5,
            out: { map: outMap, index: 1, barsLeft: 30, bpm: 128, nativeBpm: 128, key: "8A", complete: true, ...o.out },
            in: { map: inMap, bpm: o.inBpm ?? 128.6, nativeBpm: o.inBpm ?? 128.6, key: "9A" },
            window: { ...w, target: (w.min + w.max) / 2 } }, { only: id });
        if (p) return p;
    }
    return null;
}
const ctx = (caps = FULL, inBpm = 128.6) => ({ caps, out: { map: outMap, bpm: 128, nativeBpm: 128 }, in: { map: inMap, bpm: inBpm, nativeBpm: inBpm } });
const at = (p, pred) => p.steps.filter(pred);

test("every move is prep → layer → swap → exit on phrase lines", () => {
    for (const id of LIBRARY) {
        const p = force(id);
        a.ok(p, id + " fits the test songs");
        const play = at(p, s => s.do === "play")[0];
        const pause = at(p, s => s.do === "pause")[0];
        a.equal(play.beat, p.lead ? -4 * p.lead : 0, id);
        // Prep: before Play the incoming is only prepared (masked) and the
        // outgoing at most starts a tension build.
        for (const s of at(p, s => s.beat < play.beat && s.deck === "in"))
            a.match(s.do, /^(eq\.(ramp|check)|knob\.(filter|confirm)|fader\.(ramp|check|matchGain)|key\.|loop\.(prep|extend)|pad\.prepare|tempo\.sync)$/, id + " prep " + s.do);
        // Layer: the incoming rides in from its Play for at least eight bars,
        // except the switch-up that starts on its drop.
        const xf = at(p, s => /^xf\.(ramp|cut|slam)$/.test(s.do));
        if (p.designedDrop) {
            a.equal(id, "switchUp");
            a.deepEqual(xf.map(s => [s.do, s.beat]), [["xf.slam", 0]]);
        } else {
            a.equal(xf[0].beat, play.beat, id + " blends in from Play");
            a.ok(xf[0].arg.to <= 0.5 && xf[0].arg.beats >= 4, id + " eases in");
        }
        // Swap on the 1.
        a.ok(p.steps.some(s => s.beat === 0 && ["eq.swap", "xf.slam", "xf.cut"].includes(s.do)), id + " key moment on the 1");
        // Exit: the crossfader reaches the incoming on a phrase line, then the pause.
        const last = xf.at(-1);
        const exit = last.do === "xf.ramp" ? last.beat + last.arg.beats : last.beat;
        a.equal(exit % 16, 0, id + " exits on a phrase line or half a phrase after the swap");
        a.ok(pause.beat > exit && pause.beat <= exit + 2, id + " pauses right after the exit");
        if (!p.designedDrop) a.ok(exit - play.beat >= 32, id + " overlaps eight bars or more");
        a.deepEqual(P.validateMove(p, ctx()), [], id);
    }
});

// Crossfader (constant power) and channel faders only: the level each song has
// left at a beat, in dB. EQ and the songs themselves come on top.
function levels(p, beat) {
    const lanes = { xf: 0, in: 1, out: 1 };
    const play = p.steps.find(s => s.do === "play").beat;
    for (const s of p.steps.slice().sort((x, y) => x.beat - y.beat)) {
        if (s.beat > beat) break;
        const lane = s.do.startsWith("xf.") ? "xf" : s.arg?.lane === "volume" ? s.deck : null;
        const to = s.do === "xf.slam" ? 1 : s.do === "fader.restore" ? 1 : s.arg?.to;
        if (!lane || !Number.isFinite(to)) continue;
        const part = s.arg?.beats ? Math.min(1, (beat - s.beat) / s.arg.beats) : 1;
        lanes[lane] += (to - lanes[lane]) * part;
    }
    const db = x => 20 * Math.log10(Math.max(x, 1e-4)), angle = lanes.xf * Math.PI / 2;
    return { out: db(Math.cos(angle) * lanes.out), in: beat < play ? -80 : db(Math.sin(angle) * lanes.in) };
}

test("a layered blend has no hole: the new song is on top right after the 1", () => {
    // Set 11 measured 5–7 LU less here with the crossfader left at centre.
    for (const id of ["layerBlend", "filterBlend", "rollingSwap", "pressureSwap", "drumLayer", "echoBlend", "drumAnswer", "percussionTrade"]) {
        const p = force(id);
        for (let beat = p.steps.find(s => s.do === "play").beat; beat < 0; beat++)
            a.ok(levels(p, beat).out >= -3.1, `${id} thins the old song at ${beat}: ${levels(p, beat).out}`);
        for (let beat = 4; beat <= 32; beat++)
            a.ok(levels(p, beat).in >= -1, `${id} holds the new song back at ${beat}: ${levels(p, beat).in}`);
        a.ok(levels(p, 8).out >= -12, `${id} keeps the old song as texture`);
    }
});

test("the short-runway blends hand over at their swap too", () => {
    for (const id of ["emergency", "quickTrade"]) {
        const p = { steps: P.moveSteps(id, FULL, { bpm: 128, nextBpm: 130, style: "mainstage", barsLeft: 16, room: 90, incomingRoom: 100 }).steps };
        for (let beat = 0; beat < 16; beat++) a.ok(levels(p, beat).out >= -3.1, `${id} out at ${beat}`);
        for (let beat = 20; beat <= 32; beat++) a.ok(levels(p, beat).in >= -1, `${id} in at ${beat}: ${levels(p, beat).in}`);
    }
});

test("each move turns off any optional control without leaving a hole", () => {
    const optional = ["eq", "filter", "loops", "rolls", "fx", "echo", "flanger", "gate", "volume", "gain", "xfCurve", "sync", "quantize"];
    for (const id of LIBRARY) {
        const full = force(id);
        for (const cap of optional) {
            const caps = { ...FULL, [cap]: cap === "quantize" ? undefined : false };
            const p = force(id, caps);
            if (id === "switchUp" && cap === "quantize") {
                a.equal(p, null, "A direct drop needs Beat quantization");
                continue;
            }
            a.ok(p, `${id} without ${cap}`);
            a.deepEqual(P.validateMove(p, ctx(caps)), [], `${id} without ${cap}`);
            a.equal(at(p, s => s.do === "play").length, 1);
            a.equal(at(p, s => s.do === "pause")[0].beat - at(p, s => s.do === "play")[0].beat >= 1, true);
            if (p.lead === full.lead) {
                // An effect may hold the fader open longer. The exit line stays.
                const exit = steps => { const x = at({ steps }, s => /^xf\.(ramp|cut|slam)$/.test(s.do)).at(-1); return [x.do, x.beat + (x.arg.beats ?? 0)]; };
                a.deepEqual(exit(p.steps), exit(full.steps), `${id} keeps its exit without ${cap}`);
            }
        }
    }
});

test("without EQ the filters swap the bass on the 1; with neither, the crossfader carries the move", () => {
    const filterOnly = { ...FULL, eq: false };
    const p = force("layerBlend", filterOnly);
    a.equal(at(p, s => /^eq\./.test(s.do)).length, 0);
    a.ok(at(p, s => s.do === "knob.filter" && s.beat === 0).length === 2, "incoming opens and outgoing thins on the 1");
    const bare = { step: true, quantize: true, drops: true };
    for (const id of ["layerBlend", "echoBlend", "dropSwap", "switchUp", "phraseCut"]) {
        const q = force(id, bare);
        a.ok(q, id);
        a.ok(q.steps.every(s => /^(play|pause|xf\.|pad\.prepare|tempo\.(prepare|match|check|glide)|jog\.)/.test(s.do)), id + " " + q.steps.map(s => s.do));
        a.deepEqual(P.validateMove(q, ctx(bare)), [], id);
    }
});

test("tempo: SYNC when verified, a manual match otherwise, a jog watch only without SYNC", () => {
    const synced = force("layerBlend");
    const sync = at(synced, s => s.do === "tempo.sync")[0], play = at(synced, s => s.do === "play")[0];
    a.ok(sync && sync.beat < play.beat && sync.deck === "in");
    a.equal(at(synced, s => /^jog\./.test(s.do)).length, 0);
    a.ok(at(synced, s => s.do === "tempo.glide").every(s => s.beat === at(synced, x => x.do === "pause")[0].beat));
    const manual = force("hypnoticWeave", { ...FULL, sync: false }, { inBpm: 130 });
    const match = at(manual, s => s.do === "tempo.match")[0];
    a.ok(match && match.beat < at(manual, s => s.do === "play")[0].beat, "the live deck rides to the incoming tempo before Play");
    a.ok(at(manual, s => /^jog\./.test(s.do)).length > 0, "a long unsynced layer gets jog checks");
    for (const s of at(manual, s => /^jog\./.test(s.do)))
        a.ok(!manual.steps.some(x => (x.do === "eq.swap" || /^xf\.(cut|slam|stab)|^tempo\./.test(x.do)) && Math.abs(x.beat - s.beat) < 1));
    // Outside the lane nothing is planned in any style.
    for (const inBpm of [64, 120, 137]) for (const id of LIBRARY) a.equal(force(id, FULL, { inBpm }), null, `${id} at ${inBpm}`);
});

test("the glide aims at the set's slowly rising tempo plan", () => {
    const early = P.planHandoff({ style: "mainstage", caps: FULL, recent: [], progress: 0.1, setStart: 126,
        out: { map: outMap, index: 1, barsLeft: 30, bpm: 126, nativeBpm: 126 }, in: { map: inMap, bpm: 126.5, nativeBpm: 126.5 },
        window: { min: 28, max: 32, target: 30 } });
    const late = P.planHandoff({ style: "mainstage", caps: FULL, recent: [], progress: 0.9, setStart: 126,
        out: { map: outMap, index: 1, barsLeft: 30, bpm: 126, nativeBpm: 126 }, in: { map: inMap, bpm: 126.5, nativeBpm: 126.5 },
        window: { min: 28, max: 32, target: 30 } });
    const glide = p => p.steps.find(s => s.do === "tempo.glide").arg.bpm;
    a.ok(glide(late) > glide(early), `${glide(early)} → ${glide(late)}`);
});

test("pads: a cue drop via pad.prepare when quantized, roll stabs only on phrase ends; no cue writes", () => {
    const p = force("switchUp");
    const prep = at(p, s => s.do === "pad.prepare")[0];
    a.deepEqual([prep.deck, prep.beat, prep.arg.role, prep.arg.required], ["in", -12, "drop", 1]);
    a.equal(prep.arg.entry, p.entry);
    for (const id of LIBRARY) for (const s of at(force(id), s => /^pad\./.test(s.do))) {
        a.ok(["pad.prepare", "pad.stab", "pad.juggle"].includes(s.do), id);
        if (s.do !== "pad.prepare") a.equal((s.beat + 1) % 32, 0, id + " fill ends on a phrase line");
    }
});

test("effects play on the outgoing deck, only with their own proof, and the switch turns all of them off", () => {
    const effects = p => at(p, s => /^fx\.(set|on|ramp|rate|off)$/.test(s.do));
    for (const id of LIBRARY) {
        const all = effects(force(id));
        a.ok(all.length && all.every(s => s.deck === "out"), id);
        for (const name of ["echo", "flanger", "gate"])
            a.ok(effects(force(id, { ...FULL, [name]: false })).every(s => s.arg.effect !== name), `${id} without ${name}`);
        a.equal(effects(force(id, { ...FULL, fx: false })).length, 0, id);
        a.equal(effects(force(id, { ...FULL, echo: false, flanger: false, gate: false })).length, 0, id);
    }
});

test("every move runs in both deck directions through the same relative steps", () => {
    // Steps name decks as out/in/mix only; the runner maps them to deck 1 or 2.
    for (const id of LIBRARY) for (const s of force(id).steps) a.ok(["out", "in", "mix"].includes(s.deck), id);
});

test("a dry echo exit never uses a late pad, and fills only on a phrase line", () => {
    const caps = { ...FULL, fx: false };
    const p = force("echoBlend", caps);
    a.ok(p.steps.every(s => s.do !== "loop.fill" || (s.beat + 1) % 32 === 0));
    a.ok(p.steps.every(s => !/^fx\.|^pad\./.test(s.do)));
    a.deepEqual(P.validateMove(p, ctx(caps)), []);
});

test("paired controls need their preparation, arrival and return steps", () => {
    const p = force("layerBlend");
    for (const action of ["tempo.prepare", "tempo.sync", "tempo.glide", "eq.swap", "eq.trade", "fader.restore", "knob.filter"]) {
        const steps = p.steps.filter(s => s.do !== action);
        a.ok(steps.length < p.steps.length, action);
        a.ok(P.validateMove({ ...p, steps }, ctx()).length, action);
    }
    a.ok(P.validateMove({ ...p, keyOffset: p.keyOffset + 8 }, ctx()).some(v => v.rule === "loop"));
});

test("SYNC needs a full readback window for every mapped and short move", () => {
    for (const id of [...LIBRARY, "emergency", "quickTrade"]) {
        const p = P.MOVES[id].fixed ? P.moveSteps(id, FULL, { bpm: 128, nextBpm: 128.6 }) : force(id);
        const check = p.steps.find(s => s.do === "tempo.check");
        const sync = p.steps.find(s => s.do === "tempo.sync");
        a.ok(check.beat - sync.beat >= 5, id);
        const steps = p.steps.map(s => s === sync ? { ...s, beat: check.beat - 4 } : s);
        a.ok(P.validateMove({ ...p, steps }, ctx()).some(v => v.rule === "tempo"), id);
    }
    const urgent = P.moveSteps("emergency", FULL, { bpm: 128, nextBpm: 128.6, barsLeft: 3.99 });
    a.equal(urgent.reason, "runway");
});

test("a faster live set holds its speed instead of chasing an earlier tempo target", () => {
    const p = P.chooseMove({ style: "festival", bpm: 137, nextBpm: 137, setStart: 126, progress: 0.75, caps: FULL });
    a.equal(p.steps.find(s => s.do === "tempo.glide").arg.bpm, 137);
});
