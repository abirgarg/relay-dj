"use strict";
const test = require("node:test"), a = require("node:assert/strict");
const fs = require("node:fs"), vm = require("node:vm"), path = require("node:path");
const T = require("../Mac/techniques");
const { planSoloAccent: plan, validateSoloAccent: validate } = T.solo;
const dry = { eq: true, filter: true, fx: true };
const fx = { fx: true, echo: true, flanger: true, gate: true };
const full = { ...dry, ...fx, loops: true, rolls: true, quantize: true };
const base = { bpm: 128, barsAhead: 8, role: "groove", nextRole: "groove", progress: 0.4, energy: 0.56, index: 0, caps: dry };
const styles = ["mainstage", "festival", "techno", "hypnotic", "edit", "latin", "cut", "auto"];

test("solo entry points load in the same order as JavaScriptCore", () => {
    const dir = path.join(__dirname, "..", "Mac", "techniques");
    const js = vm.createContext({});
    for (const file of fs.readdirSync(dir).filter(f => f.endsWith(".js") && f !== "index.js").sort())
        vm.runInContext(fs.readFileSync(path.join(dir, file), "utf8"), js);
    vm.runInContext(fs.readFileSync(path.join(dir, "../Planner.js"), "utf8"), js);
    a.equal(js.planSoloAccent, js.RelayTechniques.solo.planSoloAccent);
    a.equal(js.validateSoloAccent, js.RelayTechniques.solo.validateSoloAccent);
    const p = JSON.parse(JSON.stringify(js.planSoloAccent(base)));
    a.deepEqual(p, plan(base));
    a.equal(js.validateSoloAccent(p, base).length, 0);
});

test("six styles open with distinct dry gestures and vary on subsequent phrases", () => {
    const openings = new Set();
    for (const style of styles.slice(0, 6)) {
        const recent = [];
        for (let i = 0; i < 8; i++) {
            const ctx = { ...base, style, index: i, recent };
            const p = plan(ctx);
            if (!i) openings.add(JSON.stringify(p.steps.map(({ beat, do: action, arg }) => [beat, action, arg])));
            a.notEqual(p.id, recent.at(-1));
            a.deepEqual(validate(p, ctx), []);
            recent.push(p.id);
        }
        a.ok(new Set(recent).size >= 3, style + " " + recent);
    }
    a.ok(openings.size >= 5);
    a.notEqual(plan({ ...base, energy: 0.2 }).id, plan({ ...base, energy: 0.9 }).id);
});

test("with djay's effects every style colours its phrases, and never twice the same way in a row", () => {
    for (const style of styles) for (const energy of [0.3, 0.56, 0.9]) {
        const recent = [];
        let effects = 0;
        for (let i = 0; i < 12; i++) {
            const ctx = { ...base, style, energy, index: i, recent, caps: full }, p = plan(ctx);
            a.deepEqual(validate(p, ctx), []);
            a.notEqual(p.id, recent.at(-1));
            if (p.steps.some(s => s.do === "fx.on")) effects++;
            recent.push(p.id);
        }
        a.ok(effects >= 3 && effects <= 10, `${style} ${energy}: ${effects} of 12`);
        a.ok(new Set(recent).size >= 4, `${style} ${energy}: ${recent}`);
    }
});

test("into the song's own drop every style builds, with fast loops that let go exactly on it", () => {
    const into = { ...base, role: "Buildup", nextRole: "Drop", atEnd: true, barsAfter: 48, caps: full };
    for (const style of styles) {
        const recent = [];
        let rolled = 0;
        for (let i = 0; i < 6; i++) {
            const ctx = { ...into, style, index: i, recent }, p = plan(ctx);
            a.deepEqual(validate(p, ctx), []);
            const at = name => p.steps.filter(s => s.do === name).map(s => s.beat);
            if (at("loop.rollTo").length) {
                rolled++;
                a.deepEqual(at("loop.rollOff"), [0]);
                a.ok(p.steps.filter(s => s.do === "loop.rollTo").every(s => s.beat >= -8 && s.beat < 0 && s.arg.size >= 3));
            }
            // Everything lets go on the drop. Only an echo's last repeats ring on.
            a.ok(at("fx.off").every(beat => beat <= 0));
            a.deepEqual(T.loops.loopViolations(p.steps, { intoDrop: true, outEndBeat: 192 }), []);
            a.deepEqual(T.knobs.knobViolations(p.steps, { outgoingEnds: false, dropAt: 0 }), []);
            a.deepEqual(T.songfx.fxViolations(p.steps, { caps: full, covered: () => true, intoDrop: true }), []);
            recent.push(p.id);
        }
        a.ok(rolled >= 1, style);
        a.ok(new Set(recent).size >= 3, style);
        // A chorus after an instrumental build counts as a drop. Nearly any
        // other line, a voice, or a song that is almost over does not.
        a.ok(plan({ ...into, style, nextRole: "Chorus" }).steps.length);
        for (const other of [{ nextRole: "Verse" }, { nextRole: "Groove" }, { atEnd: false }, { role: "Verse" }, { role: "Vocal build" }, { barsAfter: 12 }]) {
            const p = plan({ ...into, style, ...other });
            a.ok(!p || !p.steps.some(s => /^loop\.roll/.test(s.do)), `${style} ${JSON.stringify(other)}`);
        }
    }
});

test("entire dry envelopes fit and restore under all supported tempo and runway combinations", () => {
    const ids = new Set();
    for (const style of styles) for (const bpm of [40, 128, 150, 250]) for (const barsAhead of [1.5, 2, 3.5, 4, 6, 8, 20])
        for (const caps of [{ eq: true }, { filter: true, fx: true }, dry]) {
            const ctx = { ...base, style, bpm, barsAhead, caps };
            const p = plan(ctx);
            // Under two bars only the faint shades fit: the loud styles skip them.
            if (!p) { a.ok(barsAhead < 2.5 && !["hypnotic", "edit", "latin"].includes(style), style + barsAhead); continue; }
            ids.add(p.id);
            const steps = p.steps;
            a.deepEqual(validate(JSON.parse(JSON.stringify(p)), ctx), []);
            a.ok(steps.length === 4 || steps.length === 8);
            a.ok(steps[0].beat >= -Math.min(32, 4 * barsAhead));
            a.ok(steps.at(-1).beat <= 2);
            a.deepEqual(T.eq.eqViolations(steps, { inAudibleAt: 100 }), []);
            a.deepEqual(T.knobs.knobViolations(steps, { outgoingEnds: false }), []);
            a.equal(new Set(steps.map(s => s.arg.band || "filter")).size, 1);
            for (let i = 0; i < steps.length; i += 2) {
                const sweep = steps[i], check = steps[i + 1], arg = sweep.arg;
                a.equal(sweep.deck, "out");
                a.equal(check.deck, "out");
                a.ok(arg.beats >= (i % 4 && arg.band === "low" ? 1 : 2));   // the bass may slam back within a beat
                a.ok(sweep.beat + arg.beats + 0.5 <= check.beat);
                if (i > 0) a.ok(sweep.beat > steps[i - 1].beat);
                if (arg.band) {
                    a.ok(caps.eq);
                    a.equal(sweep.do, i % 4 ? "eq.restore" : "eq.ramp");
                    if (i % 4 === 0) a.ok(arg.to >= (arg.band === "low" ? 0.1 : 0.3) && arg.to <= 0.45 && Number.isInteger(Math.round(arg.to * 1000) / 50));
                    a.equal(check.do, "eq.check");
                    a.equal(check.arg.band, arg.band);
                } else {
                    a.ok(caps.filter && caps.fx);
                    a.equal(sweep.do, "knob.filter");
                    a.ok(arg.to >= 0.35 && arg.to <= 0.7 && Number.isInteger(arg.to * 20));
                    if (i % 4) a.equal(arg.to, 0.5);
                    a.equal(check.do, "knob.confirm");
                    a.equal(check.arg.to, arg.to);
                }
            }
        }
    a.ok(ids.size >= 11);
});

test("protect vocals and drops and leave disabled controls untouched", () => {
    for (const role of ["Verse", "Vocal build", "Rap", "Chorus", "Hook", "Pre-Chorus"]) {
        const ctx = { ...base, role, caps: full, energy: 0.9, style: "techno", index: 2 };
        for (const recent of [[], ["bassRelease"]]) {
            const p = plan({ ...ctx, recent });
            a.ok(["bassDrop", "bassCut", "bassRelease", "hatSnap", "drumLift"].includes(p.id), p.id);
            const soft = plan({ ...ctx, style: "latin", recent });
            a.ok(["topShade", "softShade"].includes(soft.id), soft.id);
            a.equal(soft.steps[0].arg.to, 0.45);
        }
        // At its very end an echo may carry the last beat over, but only into
        // a part without a voice.
        a.equal(plan({ ...ctx, atEnd: true, nextRole: "Groove" }).id, "echoAnswer");
        a.ok(["bassDrop", "bassCut", "bassRelease", "hatSnap", "drumLift"].includes(plan({ ...ctx, atEnd: true, nextRole: "Verse" }).id));
    }
    for (const override of [{ style: "native" }, { role: "trim" }, { role: "outro" }, { caps: {} },
        { caps: { ...fx, fx: false, filter: true } }, { caps: { eq: 1, filter: "true", fx: true } },
        { bpm: NaN }, { bpm: 251 }, { barsAhead: Infinity }, { barsAhead: 1.49 }, { barsAhead: -3 }])
        a.equal(plan({ ...base, ...override }), null);
});

test("only one measured half-beat roll on the final beat of a groove", () => {
    const ctx = { ...base, style: "techno", short: true, energy: 0.85, caps: { ...full, echo: false, flanger: false, gate: false, eq: false } };
    const p = plan(ctx);
    a.deepEqual(p.steps, T.loops.phraseFill({ deck: "out", end: 0, size: 4, beats: 1 }));
    for (const key of ["quantize", "rolls", "loops"])
        a.ok(validate(p, { ...ctx, caps: { ...full, [key]: false } }).length);
    for (const override of [{ role: "Phrase" }, { role: "Vocal Groove" }, { nextRole: "hook" }, { nextRole: "Drop" },
        { vocal: true }, { role: "Buildup" }, { barsAhead: 0.25 }]) a.ok(validate(p, { ...ctx, ...override }).length);
});

test("an effect needs its own proof and an untouched recipe that ends switched off", () => {
    for (const [style, effect] of [["mainstage", "echo"], ["festival", "flanger"], ["techno", "gate"], ["hypnotic", "flanger"]]) {
        const ctx = { ...base, style, caps: { fx: true, [effect]: true } };
        const p = plan(ctx), steps = p.steps;
        a.deepEqual(validate(p, ctx), []);
        a.ok(steps.every(s => s.arg.effect === effect && s.deck === "out"));
        a.equal(steps[0].do, "fx.set");
        a.equal(steps.at(-1).do, "fx.off");
        a.ok(steps.at(-1).beat <= 0.5);
        for (const caps of [{ fx: true }, { [effect]: true }, { fx: false, [effect]: true }]) {
            a.equal(plan({ ...ctx, caps }), null);
            a.ok(validate(p, { ...ctx, caps }).length);
        }
        for (let i = 0; i < steps.length; i++) a.ok(validate({ ...p, steps: steps.filter((_, j) => i !== j) }, ctx).length);
    }
});

test("reject tampering, reordered checks, stale timing and additional operations", () => {
    const p = plan(base);
    for (const action of ["play", "xf.ramp", "pause", "eq.swap", "loop.halve", "fx.brake", "fx.on", "pad.prepare", "fader.ramp"])
        a.ok(validate({ ...p, steps: [{ ...p.steps[0], do: action }, ...p.steps.slice(1)] }, base).length);
    for (const change of [s => s.pop(), s => s.reverse(), s => { s[0].deck = "in"; }, s => { s[0].lead = 0.25; },
        s => { s[0].beat = NaN; }, s => { s[0].arg.to = 0; }, s => { s[0].arg.beats = 1; },
        s => { s[2].arg.to = 0.55; }, s => { s[1].beat -= 0.25; }, s => { s[3].beat = 3; }]) {
        const copy = structuredClone(p);
        change(copy.steps);
        a.ok(validate(copy, base).length);
    }
    a.ok(validate(p, { ...base, barsAhead: 1 }).length);
    a.ok(validate(p, { ...base, recent: [p.id] }).length);
    a.ok(validate(null, base).length);
});

test("the loud styles have something for every four bars, and more than half of it is heard clearly", () => {
    const strong = ["bassDrop", "bassCut", "bassStutter", "miniDrop", "jetDrop", "gateTease", "echoStab", "echoAnswer", "jetAnswer", "lastBeat"];
    for (const style of ["mainstage", "auto", "festival", "techno", "cut"]) for (const role of ["Groove", "Drop"]) {
        const recent = [];
        let clear = 0, wide = 0;
        for (let i = 0; i < 16; i++) {
            // Four-bar lines alternate between the middle and the end of a phrase.
            const ctx = { ...base, style, role, nextRole: "", energy: 0.8, index: i, short: i % 2 === 0, barsAhead: 3.5, recent, caps: full }, p = plan(ctx);
            a.ok(p, `${style} ${role} ${i}`);
            a.deepEqual(validate(p, ctx), []);
            a.ok(p.steps.at(-1).beat <= 0.5 && p.steps[0].beat >= -14);
            a.notEqual(p.id, recent.at(-1));
            if (strong.includes(p.id)) clear++;
            if (ctx.short) a.ok(p.steps.filter(s => !/set$/.test(s.do))[0].beat >= -8, p.id + " is short");
            else wide++;
            recent.push(p.id);
        }
        a.ok(clear >= 10, `${style} ${role} ${recent}`);
        a.ok(new Set(recent).size >= 4, `${style} ${role} ${recent}`);
    }
});

test("a bass drop comes back on the line and leaves the voice alone", () => {
    const ctx = { ...base, style: "mainstage", role: "Verse", caps: full };
    const p = plan(ctx);
    a.equal(p.id, "bassDrop");
    const [down, , back] = p.steps;
    a.deepEqual([down.beat, down.arg.to, back.beat + back.arg.beats], [-8, 0.1, 0]);     // two bars, no longer
    a.ok(p.steps.every(s => s.arg.band === "low"));
    a.deepEqual(T.eq.eqViolations(p.steps, { inAudibleAt: 100 }), []);
    // A stutter holds the runner: nothing else may start inside it.
    for (const id of ["bassStutter", "miniDrop"]) {
        const c = { ...base, style: "festival", caps: { ...full, echo: false, flanger: false, gate: false } };
        let q, recent = [];
        for (let i = 0; i < 12 && q?.id !== id; i++) { q = plan({ ...c, recent }); recent = [...recent, q.id].slice(-4); }
        a.equal(q.id, id);
        const fill = q.steps.find(s => s.do === "loop.fill");
        a.ok(!q.steps.some(s => s !== fill && s.beat >= fill.beat && s.beat < fill.beat + fill.arg.beats), id);
    }
});
