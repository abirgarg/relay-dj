// The owner's banned patterns (docs/aspects/CONTRACT.md §5): one rule test
// each, the two hated moves of the 0.6 build as fixtures, and a property test
// over hundreds of random song pairs, maps and capability sets in every
// style. Every plan the planner returns must pass validateMove and each
// aspect validator on its own.
const test = require("node:test"), a = require("node:assert/strict");
const P = require("../Mac/Planner.js");
const T = globalThis.RelayTechniques;

const rules = (steps, extra = {}, ctx = {}) => [...new Set(P.validateMove({ steps, ...extra },
    { caps: { eq: true, filter: true, loops: true, rolls: true, step: true, sync: true, echo: true, fx: true, brake: true, native: true }, ...ctx }).map(v => v.rule))];

// Relay 0.6's "Loop build into drop": loop 4 beats on the outgoing at the
// end of the song, halve 4 → 2 → 1 → ½, then slam into the next song.
const LEGACY_LOOP_BUILD = [{ beat: -16, do: "sync", deck: "in" }, { beat: -16, do: "loopSet", deck: "out", arg: 4 },
    { beat: -8, do: "loopHalf", deck: "out" }, { beat: -4, do: "loopHalf", deck: "out" }, { beat: -2, do: "loopHalf", deck: "out" },
    { beat: 0, do: "play", deck: "in" }, { beat: 0, do: "slam", deck: "mix" }, { beat: 0.5, do: "loopOff", deck: "out" },
    { beat: 1, do: "pause", deck: "out" }];
// Relay 0.6's "Roll into drop": ½, ¼ then ⅛-beat rolls into a cut.
const LEGACY_ROLL_CUT = [{ beat: -16, do: "sync", deck: "in" }, { beat: -8, do: "roll", deck: "out", arg: { size: 4, beats: 4 } },
    { beat: -4, do: "roll", deck: "out", arg: { size: 3, beats: 2 } }, { beat: -2, do: "roll", deck: "out", arg: { size: 2, beats: 2 } },
    { beat: 0, do: "play", deck: "in" }, { beat: 0, do: "slam", deck: "mix" }, { beat: 1, do: "pause", deck: "out" }];

test("today's loop build and roll cut both fail the validator", () => {
    const build = rules(LEGACY_LOOP_BUILD);
    a.ok(build.includes("loop"), build.join(","));
    a.ok(build.includes("overlap"), "a cut into a song that isn't on its drop");
    const roll = rules(LEGACY_ROLL_CUT);
    a.ok(roll.includes("loop"), roll.join(","));
    a.ok(roll.includes("overlap"));
    // Even as a designed drop the loop halving stays banned.
    a.ok(rules(LEGACY_LOOP_BUILD, { designedDrop: true }).includes("loop"));
});

// A clean 8-bar layered base the rule tests mutate.
const base = () => [
    { beat: -40, do: "eq.ramp", deck: "in", arg: { band: "low", to: 0.05, beats: 4, curve: "easeOut" } },
    { beat: -32, do: "play", deck: "in", lead: 0.3 },
    { beat: -32, do: "xf.ramp", deck: "mix", arg: { to: 0.5, beats: 8, curve: "sCurve" } },
    { beat: 0, do: "eq.swap", deck: "mix", arg: { band: "low", beats: 1, floor: 0.05 } },
    { beat: 16, do: "xf.ramp", deck: "mix", arg: { to: 1, beats: 16, curve: "sCurve" } },
    { beat: 33, do: "pause", deck: "out" }];

test("the clean layered base passes", () => {
    a.deepEqual(P.validateMove({ steps: base(), lead: 8 }, { caps: { eq: true, step: true } }), []);
});

test("banned 1: loop halving below a beat, or a halving build at the end of a song", () => {
    const below = base().concat([{ beat: -12, do: "loop.prep", deck: "out", arg: { beats: 2 } },
        { beat: -8, do: "loop.build", deck: "out", arg: { from: 2, halvings: 2, min: 1, drop: 0 }, lead: 0.3 }]);
    a.ok(rules(below, { lead: 8 }).includes("loop"));
    const end = base().concat(T.loops.buildIntoDrop({ intoDrop: true, outEndBeat: 200, from: 4, halvings: 1 }));
    a.ok(rules(end, { lead: 8 }, { outEndBeat: 40, intoDrop: true }).includes("loop"), "16 bars or less left");
    a.ok(!rules(end, { lead: 8 }, { outEndBeat: 200, intoDrop: true }).includes("loop"), "lawful mid-song build");
    const long = base().concat([{ beat: -2, do: "loop.fill", deck: "out", arg: { size: 4, beats: 2 }, lead: 0.12 }]);
    a.ok(rules(long, { lead: 8 }).includes("loop"), "a roll longer than a beat");
});

test("banned 2: half-time switches and songs 6 % or more slower", () => {
    const at = (inBpm, outBpm = 128) => rules(base(), { lead: 8 }, { out: { bpm: outBpm, nativeBpm: outBpm }, in: { bpm: inBpm, nativeBpm: inBpm } });
    a.ok(at(64).includes("tempo"));
    a.ok(at(65).includes("tempo"), "near half time");
    a.ok(at(256).includes("tempo"), "double time");
    a.ok(at(120).includes("tempo"), "6.25 % slower");
    a.ok(at(136).includes("tempo"), "over 6 % faster");
    a.ok(!at(126).includes("tempo"));
    a.ok(!at(130).includes("tempo"));
});

test("banned 3: an overlap under eight bars without a planned drop cut", () => {
    const short = base().map(s => s.do === "play" || (s.do === "xf.ramp" && s.beat < 0) ? { ...s, beat: -16 } : s)
        .map(s => s.do === "eq.ramp" ? { ...s, beat: -24 } : s);
    a.ok(rules(short, { lead: 4 }).includes("overlap"));
    const cut = [{ beat: 0, do: "play", deck: "in", lead: 0.3 }, { beat: 0, do: "xf.slam", deck: "mix", arg: { to: 1 } }, { beat: 1, do: "pause", deck: "out" }];
    a.ok(rules(cut, { lead: 0 }).includes("overlap"), "a slam into a song that isn't on its drop");
    const plan = { lead: 0, designedDrop: true, boundary: 0, entry: 0, keyOffset: 0, landing: 0 };
    const context = { caps: { quantize: true, step: true }, out: { map: [{ name: "Build", bars: 16 }, { name: "Groove", bars: 8 }] },
        in: { map: [{ name: "Drop", bars: 16 }] } };
    a.deepEqual(rules(cut, plan, context), [], "a mapped drop cut is the exception");
    a.ok(rules(cut, plan).includes("overlap"), "a flag alone proves no drop");
    a.ok(rules(cut, plan, { ...context, caps: { step: true } }).includes("overlap"));
    a.ok(rules([{ ...cut[0], lead: 0 }, ...cut.slice(1)], plan, context).includes("overlap"));
    for (const change of [{ entry: null }, { boundary: null }, { landing: 1 }, { keyOffset: 8 }])
        a.ok(rules(cut, { ...plan, ...change }, context).includes("overlap"));
    a.ok(rules(cut, plan, { ...context, in: { map: [{ name: "Hook", bars: 16 }] } }).includes("overlap"));
});

test("banned 4: an un-eased full EQ kill on an audible layer", () => {
    const kill = base().concat([{ beat: -8, do: "eqKill", deck: "out", arg: "mid" }, { beat: 8, do: "eqRestore", deck: "out", arg: "mid" }]);
    a.ok(rules(kill, { lead: 8 }).includes("eq"));
    const snap = base().concat([{ beat: -8, do: "eq.ramp", deck: "out", arg: { band: "mid", to: 0, beats: 0.25, curve: "linear" } }]);
    a.ok(rules(snap, { lead: 8 }).includes("eq"));
    const double = base().filter(s => s.do !== "eq.ramp");
    a.ok(rules(double, { lead: 8 }).includes("eq"), "two basses for the whole layer");
    const stab = base().concat(T.eq.stab({ at: -0.5, deck: "out", band: "mid", beats: 0.5 }));
    a.ok(!rules(stab, { lead: 8 }).includes("eq"), "a deliberate stab is allowed");
});

test("banned 5: the crossfader jumping to a song that isn't audible", () => {
    const jump = base().map(s => s.do === "xf.ramp" && s.beat < 0 ? { beat: -32, do: "xf.cut", deck: "mix", arg: { to: 1 } } : s);
    a.ok(rules(jump, { lead: 8 }).includes("crossfader"));
    const legacy = base().concat([{ beat: -20, do: "xfade", deck: "mix", arg: 0 }]);
    a.ok(rules(legacy, { lead: 8 }).includes("crossfader"));
});

test("banned 6: any silence gap", () => {
    const early = base().map(s => s.do === "pause" ? { ...s, beat: 20 } : s);
    a.ok(rules(early, { lead: 8 }).includes("gap"), "outgoing stopped while still in the mix");
    const before = base().map(s => s.do === "xf.ramp" && s.beat < 0 ? { ...s, beat: -36 } : s);
    a.ok(rules(before, { lead: 8 }).includes("gap"), "crossfader toward a deck that isn't playing");
    const brake = base().concat([{ beat: 8, do: "fx.brake", deck: "out" }]);
    a.ok(rules(brake, { lead: 8 }).includes("gap"), "braking the outgoing while it is heard");
});

test("capabilities gate every step", () => {
    const caps = { eq: true, step: true }, check = (steps, more) => P.validateMove({ steps, lead: 8 }, { caps: { ...caps, ...more } });
    const echo = base().concat(T.songfx.echoOut({ at: 16, caps: { echo: true } }));
    a.ok(check(echo).some(v => v.rule === "caps"));
    a.ok(check(echo, { fx: true }).some(v => v.rule === "caps"), "the switch alone proves no effect");
    a.deepEqual(check(echo, { fx: true, echo: true }), []);
    a.ok(check(echo, { fx: false, echo: true }).length, "effects switched off");
    const loops = base().concat(T.loops.rollBuild({ intoDrop: true, outEndBeat: 200 })), into = { intoDrop: true, outEndBeat: 200 };
    const rolled = more => P.validateMove({ steps: loops, lead: 8 }, { caps: { ...caps, ...more }, ...into });
    a.ok(rolled({ quantize: true }).some(v => v.rule === "caps"), "fast loops need the roll keys");
    a.deepEqual(rolled({ rolls: true, quantize: true }), []);
});

// ---- property test
let seed = 20261221;
const rnd = () => (seed = (Math.imul(1664525, seed) + 1013904223) >>> 0) / 4294967296;
const pick = xs => xs[Math.floor(rnd() * xs.length)];
const NAMES = ["Intro", "Groove", "Breakdown", "Buildup", "Drop", "Chorus", "Verse", "Outro", "Break", "Build", "Drop 2", "Hook", "Instrumental", "Climax", "Bridge"];
function randomMap() {
    const out = rnd() < 0.3 ? [{ name: "Trim", bars: 1 }] : [];
    const n = 4 + Math.floor(rnd() * 8);
    for (let i = 0; i < n; i++) out.push({ name: pick(NAMES), bars: pick([8, 8, 16, 16, 16, 32, 4, 12, 24]) });
    if (rnd() < 0.7) out.push({ name: "Trim", bars: 0 });
    return out;
}
const CAPS = ["eq", "filter", "loops", "rolls", "sync", "step", "native", "quantize", "volume", "gain", "xfCurve", "echo", "flanger", "gate",
    "drops", "brake", "fx", "earlyCue", "keyShift", "keyRestoreSafe", "keyMatch"];
const VERBS = /^(play|pause|sync|transition|xf\.(ramp|cut|slam|stab|curve)|eq\.(ramp|restore|swap|trade|check|carve|stab|release)|knob\.(filter|confirm|breathe)|fx\.(set|on|ramp|rate|off)|loop\.(prep|extend|hold|release|fill|rollTo|rollOff)|tempo\.(prepare|sync|match|check|glide)|pad\.(prepare|stab|juggle)|jog\.(align|watch|check|bend)|fader\.(ramp|restore|check|matchGain)|key\.(shift|match)|phrase\.check)$/;
const STYLES = ["mainstage", "techno", "hypnotic", "festival", "auto", "edit", "latin", "cut", "native"];

test("property: every planned move in every style passes every rule and validator", () => {
    let planned = 0, fallbacks = 0, refused = 0;
    const seen = new Set();
    for (let n = 0; n < 420; n++) {
        const caps = {};
        for (const c of CAPS) caps[c] = rnd() < 0.72;
        if (rnd() < 0.6) caps.quantize = true;
        const outMap = randomMap(), inMap = randomMap();
        const first = outMap[0].name === "Trim" ? 1 : 0;
        const index = first + Math.floor(rnd() * Math.min(3, outMap.length - first - 1));
        const barsLeft = Math.floor(rnd() * outMap[index].bars);
        const bpm = 118 + rnd() * 30;
        const inBpm = rnd() < 0.15 ? bpm * pick([0.5, 2, 0.93, 1.07]) : bpm * (1 + rnd() * 0.1 - 0.04);
        const inLane = inBpm / bpm - 1 > -0.06 && inBpm / bpm - 1 <= 0.06;
        const recent = rnd() < 0.5 ? [] : [pick(Object.keys(P.MOVES))];
        for (const style of STYLES) {
            const s = { style, caps, recent, progress: rnd(), setStart: 124,
                out: { map: outMap, index, barsLeft, bpm, nativeBpm: bpm, key: pick(["8A", "9A", "3B", "2A", ""]), energy: rnd(), complete: rnd() < 0.5 },
                in: { map: inMap, bpm: inBpm, nativeBpm: inBpm, key: pick(["8A", "9A", "3B", ""]), energy: rnd() },
                window: { min: 4, max: 4 + rnd() * 120, target: 8 + rnd() * 80 } };
            const p = P.planHandoff(s);
            const ctx = { caps, out: { map: outMap, bpm, nativeBpm: bpm, complete: s.out.complete, originBar: 0 }, in: { map: inMap, bpm: inBpm, nativeBpm: inBpm } };
            if (p) {
                planned++;
                seen.add(style + ":" + p.id);
                a.ok(inLane, `${style} ${p.id} planned outside the tempo lane ${bpm.toFixed(1)} → ${inBpm.toFixed(1)}`);
                a.notEqual(p.id, recent.at(-1), "no move twice in a row");
                const errors = P.validateMove(p, ctx);
                a.deepEqual(errors, [], `${style} ${p.id} ${JSON.stringify(errors.slice(0, 3))}`);
                for (const st of p.steps) a.match(st.do, VERBS, `${style} ${p.id} uses ${st.do}`);
                // Each aspect validator independently.
                const play = p.steps.find(x => x.do === "play").beat;
                a.deepEqual(T.crossfader.xfViolations(p.steps), []);
                a.deepEqual(T.loops.loopViolations(p.steps, { intoDrop: true, outEndBeat: Infinity }).filter(v => v.rule !== "endBuild"), []);
                a.deepEqual(T.knobs.knobViolations(p.steps, { inAudibleFrom: play }), []);
                if (p.steps.some(x => /^eq\./.test(x.do))) a.deepEqual(T.eq.eqViolations(p.steps, { inAudibleAt: play }).filter(v => v.rule !== "leftOpen" || v.deck === "in"), []);
                a.deepEqual(T.phrase.phraseViolations(p.steps, { lead: p.lead, designedDrop: p.designedDrop }), []);
                a.equal(play, p.lead ? -4 * p.lead : 0);
                if (!p.designedDrop) a.ok(p.lead >= 8, "eight bars or more");
            } else if (style !== "native") {
                const f = P.chooseMove({ ...s, bpm, nextBpm: inBpm, nativeBpm: bpm, nextNativeBpm: inBpm, key: s.out.key, nextKey: s.in.key, room: 60 + rnd() * 300 });
                if (f.id === "refused") {
                    refused++;
                    a.deepEqual(f.steps, []);
                    a.ok(!inLane || !caps.quantize || !caps.step || f.reason === "runway", f.reason);
                    continue;
                }
                fallbacks++;
                a.notEqual(f.id, recent.at(-1));
                a.equal(f.designedDrop, false);
                a.ok(inLane, `fallback ${f.id} outside the lane`);
                a.deepEqual(P.validateMove({ steps: f.steps, lead: f.lead }, { caps, out: { bpm, nativeBpm: bpm }, in: { bpm: inBpm, nativeBpm: inBpm } }), [], `fallback ${style} ${f.id}`);
            }
        }
    }
    a.ok(planned > 600, "planned " + planned);
    a.ok(refused > 20 && fallbacks > 100, `fallbacks ${fallbacks}, refused ${refused}`);
    for (const id of ["layerBlend", "dropSwap", "switchUp", "rollingSwap", "hypnoticWeave", "echoBlend", "phraseCut"])
        a.ok([...seen].some(x => x.endsWith(":" + id)), id + " exercised");
});

test("historical fader curves and isolation strokes govern gate coverage", () => {
    const sim = P.simulateMix(base());
    a.equal(sim.positionAt(-36), 0);
    a.equal(sim.positionAt(-30), 0.078125);
    a.equal(sim.positionAt(-24), 0.5);
    a.equal(sim.positionAt(24), 0.75);
    a.equal(sim.positionAt(32), 1);
    const caps = { eq: true, step: true, fx: true, gate: true };
    for (const [rule, gate] of [["fx", T.songfx.gateBuild({ at: 0, beats: 8, caps })], ["fx", T.songfx.gateOut({ at: 0, beats: 4, caps })]]) {
        const check = steps => P.validateMove({ steps, lead: 8 }, { caps });
        a.deepEqual(check(base().concat(gate)), []);
        const early = gate.map(s => ({ ...s, beat: s.beat - 26 }));
        a.ok(check(base().concat(early)).some(x => x.rule === rule), "gate during entry");
        const stab = T.crossfader.stabs({ at: -3, every: 0.5, beats: 1, gate: "in", bpm: 128 });
        a.ok(check(base().concat(gate, stab)).some(x => x.rule === rule), "isolation inside gate");
        for (let i = 0; i < gate.length; ++i) {
            // Doubling the speed is optional, and setting it twice changes nothing.
            const missing = gate.filter((_, j) => j !== i), matters = gate[i].do !== "fx.rate";
            a.equal(check(base().concat(missing)).some(x => x.rule === rule), matters, "missing " + gate[i].do);
            a.equal(check(base().concat(gate, gate[i])).some(x => x.rule === rule), matters, "duplicate " + gate[i].do);
        }
    }
});

test("one safe exit, matched controls and no late or duplicate pad fills", () => {
    const check = steps => P.validateMove({ steps, lead: 8 }, { caps: { step: true, eq: true, volume: true, rolls: true, quantize: true } });
    for (const action of ["play", "pause", "xf.ramp", "eq.ramp", "eq.swap"]) {
        a.ok(check(base().filter(x => x.do !== action)).length, "missing " + action);
        a.ok(check(base().concat(base().find(x => x.do === action))).length, "duplicate " + action);
    }
    const pad = T.pads.stab({ at: -1 })[0];
    for (const extra of [[pad, pad], [{ ...pad, beat: 31 }], [{ ...pad, arg: { size: 3, beats: 0.75 } }],
        [pad, ...T.loops.phraseFill({ end: 0 })], [{ beat: -40, do: "pad.prepare", deck: "in", arg: { role: "drop", entry: 1 } }]])
        a.ok(check(base().concat(extra)).some(x => x.rule === "pads"));
    const orphan = T.faders.ramp({ at: -40, lane: "volume", to: 0.7 });
    a.ok(check(base().concat(orphan)).some(x => x.rule === "faders"));
    const mute = { beat: -40, do: "lane.ramp", deck: "in", arg: { lane: "volume", to: 0, beats: 4 } };
    a.ok(check(base().concat(mute)).some(x => x.rule === "faders"));
    const fake = { beat: 0, do: "transition", deck: "mix" };
    a.ok(check(base().concat(fake)).some(x => x.rule === "transport"));
});
