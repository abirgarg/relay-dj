"use strict";
// One phrase accent on a live deck. No transport, cue, mixer or second
// deck operations. Swift owns scheduling, baseline checks and restoration.
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    if (typeof module !== "undefined" && typeof require === "function") {
        require("./structure.js");
        require("./loops.js");
        require("./songfx.js");
        require("./knobs.js");
    }

    // Each gesture has a checked destination and an eased, checked return.
    // The gap between the first check and the return lets the colour settle.
    function gesture(lane, at, to, rise, back, end = 0, curve = "sCurve") {
        const filter = lane === "filter";
        const step = (beat, action, arg, label) => ({ beat, do: action, deck: "out", arg, label });
        const sweep = (beat, target, beats, easing) => {
            const restore = target === null;
            const arg = { beats, curve: easing };
            if (!filter) arg.band = lane;
            if (!restore || filter) arg.to = restore ? 0.5 : target;
            const label = filter ? (restore ? "Return filter to centre" : target > 0.5 ? "Thin the bass" : "Soften top end") :
                (restore ? "Restore " : "Ease ") + lane + " EQ";
            return [
                step(beat, filter ? "knob.filter" : restore ? "eq.restore" : "eq.ramp", arg, label),
                step(beat + beats + 0.5, filter ? "knob.confirm" : "eq.check",
                    filter ? { to: arg.to } : { band: lane }, filter ? "Check filter" : "Check " + lane + " EQ")
            ];
        };
        return [...sweep(at, to, rise, curve), ...sweep(back, null, end - back, "sCurve")];
    }

    // Into the song's own drop everything grows and lets go exactly on the 1.
    const DROP = 0;
    const lift = (beats, to) => T.knobs.liftIntoDrop({ at: DROP, beats, to });
    const rolls = (ctx, beats) => T.loops.rollBuild({ drop: DROP, beats, intoDrop: ctx.intoDrop, outEndBeat: 4 * ctx.barsAfter });

    // All offsets are beats relative to the next verified phrase line.
    // Single-lane answers leave the kick and melody free to carry the song.
    // Each entry: name, the controls it needs, its steps.
    const motifs = {
        festivalRise: ["Festival rise", ["filter"], () => gesture("filter", -16, 0.65, 12, -2, 0, "exp")],
        bassRelease: ["Bass release", ["eq"], () => gesture("low", -8, 0.3, 4, -2, 0, "easeIn")],
        drumLift: ["Drum lift", ["filter"], () => gesture("filter", -8, 0.6, 4, -2)],
        hatSnap: ["Hat return", ["eq"], () => gesture("high", -8, 0.3, 3, -2)],
        deepSwell: ["Eight-bar swell", ["filter"], () => gesture("filter", -32, 0.35, 14, -16)],
        slowShimmer: ["Slow hat fade", ["eq"], () => gesture("high", -24, 0.35, 10, -12)],
        softFocus: ["Melody reveal", ["filter"], () => gesture("filter", -16, 0.4, 6, -8, 0, "easeOut")],
        leadReturn: ["Lead return", ["eq"], () => gesture("mid", -16, 0.4, 6, -8)],
        hatAnswer: ["Percussion answer", ["eq"], () => [
            ...gesture("high", -16, 0.4, 2, -12, -10), ...gesture("high", -7, 0.35, 2, -3)
        ]],
        drumAnswer: ["Two drum swells", ["filter"], () => [
            ...gesture("filter", -16, 0.55, 2, -12, -10), ...gesture("filter", -7, 0.6, 2, -3)
        ]],
        topShade: ["Soft hat dip", ["eq"], () => gesture("high", -6, 0.45, 2, -3)],
        softShade: ["Gentle filter dip", ["filter"], () => gesture("filter", -6, 0.45, 2, -3)],
        // The bass drops out and slams back on the line. Works under a voice too.
        // Two bars or one: in 73 measured songs half of the gaps in the bass
        // lasted about half a bar, and three in four a bar or less.
        bassDrop: ["Bass drop", ["eq"], () => gesture("low", -8, 0.1, 3, -1, 0, "easeIn")],
        bassCut: ["Bass cut", ["eq"], () => gesture("low", -4, 0.15, 2, -1, 0, "easeIn")],
        // A small drop: thin and stuttering, then everything on the 1. A held
        // roll blocks the next step, so the way back starts just before it.
        miniDrop: ["Small drop", ["filter", "rolls"], () => [
            ...gesture("filter", -16, 0.7, 12, -1.5, 0, "exp"), ...T.loops.phraseFill({ deck: "out", end: 0, size: 4, beats: 1 })
        ]],
        bassStutter: ["Bass drop with a stutter", ["eq", "rolls"], () => [
            ...gesture("low", -8, 0.1, 4, -1.5, 0, "easeIn"), ...T.loops.phraseFill({ deck: "out", end: 0, size: 3, beats: 1 })
        ]],
        jetDrop: ["Flanger rise and bass drop", ["flanger", "eq"], caps => [
            ...T.songfx.flangerRise({ beats: 16, wet: 0.6, caps }), ...gesture("low", -8, 0.1, 4, -1, 0, "easeIn")
        ]],
        lastBeat: ["Last-beat roll", ["rolls"], () => T.loops.phraseFill({ deck: "out", end: 0, size: 4, beats: 1 })],
        echoAnswer: ["Echo answer", ["echo"], caps => T.songfx.echoOut({ beats: 1, wet: 0.35, rate: 0.75, release: 0, caps })],
        jetAnswer: ["Flanger swell", ["flanger"], caps => T.songfx.swirl({ beats: 16, wet: 0.35, caps })],
        longSwirl: ["Slow flanger swirl", ["flanger"], caps => T.songfx.swirl({ beats: 24, wet: 0.35, caps })],
        gateTease: ["Gate chops", ["gate"], caps => T.songfx.gateOut({ beats: 4, wet: 0.6, rate: 0.5, caps })],
        echoStab: ["Quick echo", ["echo"], caps => T.songfx.echoOut({ beats: 1, wet: 0.5, rate: 0.5, release: 0, caps })],
        // Only into the song's own drop.
        dropRolls: ["Fast loops into the drop", ["rolls", "filter"], (caps, ctx) => [...lift(8, 0.65), ...rolls(ctx, 8)]],
        jetRolls: ["Flanger rise and fast loops into the drop", ["flanger", "rolls", "filter"], (caps, ctx) => [
            ...T.songfx.flangerRise({ beats: 16, caps }), ...lift(4, 0.6), ...rolls(ctx, 4)
        ]],
        gateRush: ["Gate chops into the drop", ["gate", "filter"], caps => [
            ...T.songfx.gateBuild({ beats: 8, wet: 0.7, caps }), ...lift(8, 0.65)
        ]],
        jetEcho: ["Flanger rise and echo into the drop", ["flanger", "echo"], caps => [
            ...T.songfx.flangerRise({ beats: 16, caps }),
            ...T.songfx.echoOut({ beats: 2, wet: 0.5, rate: 0.5, release: 0, caps })
        ]],
        quickRolls: ["Quick loops into the drop", ["rolls"], (caps, ctx) => rolls(ctx, 4)]
    };

    // Lists are ordered by musical fit. A different phrase, a section
    // change or a recent gesture can move a quieter answer to the front.
    const styles = {
        mainstage: ["echoAnswer", "bassStutter", "jetDrop", "gateTease", "miniDrop", "bassDrop", "jetAnswer", "drumLift", "hatSnap", "festivalRise", "lastBeat"],
        festival: ["jetDrop", "miniDrop", "echoAnswer", "bassStutter", "gateTease", "festivalRise", "bassDrop", "jetAnswer", "drumLift", "lastBeat", "hatSnap"],
        techno: ["gateTease", "bassStutter", "drumLift", "echoAnswer", "bassDrop", "miniDrop", "jetDrop", "hatSnap", "jetAnswer", "lastBeat"],
        hypnotic: ["longSwirl", "deepSwell", "echoAnswer", "slowShimmer", "softFocus"],
        edit: ["echoAnswer", "bassStutter", "leadReturn", "jetAnswer", "softFocus", "bassCut", "hatSnap"],
        latin: ["echoAnswer", "hatAnswer", "drumAnswer", "bassCut", "jetAnswer", "drumLift", "hatSnap"],
        cut: ["gateTease", "bassStutter", "lastBeat", "echoAnswer", "bassCut", "drumLift", "hatSnap"]
    };
    // On the line in the middle of a phrase: two bars at most.
    const shorts = {
        mainstage: ["gateTease", "echoStab", "lastBeat", "bassCut", "hatSnap"],
        festival: ["echoStab", "gateTease", "bassCut", "lastBeat", "drumLift"],
        techno: ["lastBeat", "gateTease", "bassCut", "hatSnap", "echoStab"],
        cut: ["lastBeat", "echoStab", "gateTease", "bassCut"]
    };
    // Under a voice only the bass and the hats move.
    const underVoice = ["bassDrop", "bassCut", "bassRelease", "hatSnap"];
    const dropBuilds = {
        mainstage: ["dropRolls", "jetRolls", "gateRush", "jetEcho", "quickRolls"],
        festival: ["jetRolls", "dropRolls", "jetEcho", "gateRush", "quickRolls"],
        techno: ["dropRolls", "gateRush", "jetRolls", "quickRolls", "jetEcho"],
        hypnotic: ["jetEcho", "gateRush", "jetRolls", "quickRolls"],
        edit: ["quickRolls", "jetEcho", "dropRolls", "gateRush"],
        latin: ["quickRolls", "gateRush", "jetEcho", "dropRolls"],
        cut: ["quickRolls", "dropRolls", "gateRush"]
    };
    const quiet = ["topShade", "softShade"];
    const builds = ["festivalRise", "bassRelease", "drumLift", "hatSnap"];
    const spacious = ["longSwirl", "softFocus", "echoAnswer", "slowShimmer", "deepSwell"];
    const hasVoice = name => ["labelled", "possible"].includes(T.structure.vocalRisk(name));

    /// True when the line is the start of the song's own drop, or of its chorus
    /// after an instrumental build.
    function ownDrop(ctx) {
        const role = T.structure.role(ctx.role), next = T.structure.role(ctx.nextRole);
        return ctx.atEnd === true && !hasVoice(ctx.role) && role !== "drop" && (next === "drop" || (role === "build" && next === "hook"));
    }

    function choices(ctx) {
        if (!ctx || !Number.isFinite(ctx.barsAhead) || ctx.barsAhead <= 0 ||
            !Number.isFinite(ctx.bpm) || ctx.bpm < 40 || ctx.bpm > 250) return [];
        const raw = String(ctx.style || "mainstage").toLowerCase();
        const style = ["hardtechno", "hard-techno", "hard"].includes(raw) ? "techno" : raw;
        const role = T.structure.role(ctx.role), next = T.structure.role(ctx.nextRole);
        if (style === "native" || role === "trim" || role === "outro" || next === "trim") return [];
        const caps = ctx.caps || {};
        const intoDrop = ownDrop(ctx);
        const vocal = !intoDrop && (ctx.vocal === true || hasVoice(ctx.role) || hasVoice(ctx.nextRole));
        const rollable = caps.loops === true && caps.rolls === true && caps.quantize === true;
        const available = {
            eq: caps.eq === true, filter: caps.filter === true && caps.fx === true,
            rolls: rollable && (intoDrop || (["groove", "drop"].includes(role) && next !== "drop" && !vocal)),
            echo: caps.fx === true && caps.echo === true, flanger: caps.fx === true && caps.flanger === true,
            gate: caps.fx === true && caps.gate === true
        };
        const profile = Object.hasOwn(styles, style) ? styles[style] : styles.mainstage;
        const energy = Number.isFinite(ctx.energy) ? ctx.energy : 0.5;
        const progress = Number.isFinite(ctx.progress) ? ctx.progress : 0.5;
        const drive = energy >= 0.7 || (progress > 0.6 && energy >= 0.5);
        const recent = Array.isArray(ctx.recent) ? ctx.recent.slice(-4) : [];
        // The two shades are barely audible: a filler for the soft styles only.
        const soft = ["hypnotic", "edit", "latin"].includes(style) && ctx.short !== true ? quiet : [];
        let order = profile;
        if (intoDrop) order = [...(Object.hasOwn(dropBuilds, style) ? dropBuilds[style] : dropBuilds.mainstage), ...builds];
        // Its own drop plays on, with a stutter or a bass drop at the phrase end.
        else if (role === "drop" && !vocal && !soft.length)
            order = ctx.short === true ? ["lastBeat", "bassCut", "echoStab"] : ["bassStutter", "echoAnswer", "bassDrop", "gateTease", "hatSnap"];
        // Voices stay clean. An echo may carry their last beat over into an
        // instrumental part. The loud styles also drop the bass out and bring it
        // back on the 1, which leaves the voice alone.
        else if (vocal || role === "drop")
            order = [...(ctx.atEnd === true && next && !hasVoice(ctx.nextRole) ? ["echoAnswer"] : []),
                ...(soft.length ? [] : ctx.short === true ? ["bassCut", "hatSnap"] : [...underVoice, "drumLift"])];
        else if (ctx.short === true) order = role === "build" || next === "drop" ? [] : Object.hasOwn(shorts, style) ? shorts[style] : shorts.mainstage;
        else if (role === "break" || role === "intro") order = spacious;
        else if (role === "build" || next === "drop")
            order = ["hypnotic", "edit"].includes(style) ? ["longSwirl", "softFocus", "slowShimmer"] : ["jetAnswer", ...builds];
        else if (!drive && energy < 0.4) order = [...spacious, ...profile];
        else if (drive && style === "mainstage") order = ["bassStutter", "jetDrop", "gateTease", "miniDrop", ...profile];
        else if (drive && style === "techno" && ctx.index % 3 === 2) order = ["bassStutter", ...profile];
        const budget = Math.min(32, 4 * ctx.barsAhead);
        const context = { intoDrop, barsAfter: Number.isFinite(ctx.barsAfter) ? ctx.barsAfter : 0 };
        const shares = (a, b) => !!b && a.some(control => b.includes(control));
        const options = [];
        for (const id of new Set([...order, ...soft])) {
            const [name, controls, compose] = motifs[id];
            if (!controls.every(control => available[control])) continue;
            const steps = compose(caps, context).map((step, i) => [step, i])
                .sort((a, b) => a[0].beat - b[0].beat || a[1] - b[1]).map(x => x[0]);
            if (!steps.length || steps[0].beat - (steps[0].lead || 0) < -budget) continue;
            if (controls.includes("rolls") && intoDrop && !steps.some(step => step.do === "loop.rollOff")) continue;
            // An accent is optional. Leave the phrase alone if the only
            // possible gesture would repeat the previous one.
            if (recent.at(-1) === id) continue;
            const last = recent.lastIndexOf(id);
            const cost = options.length + (last < 0 ? 0 : 2 + last) +
                (!intoDrop && shares(controls, motifs[recent.at(-1)]?.[1]) ? 1.5 : 0);
            options.push({ cost, plan: { id, name, steps } });
        }
        return options.sort((a, b) => a.cost - b.cost).map(x => x.plan);
    }

    // Rebuild the complete permitted motif from the current capabilities.
    // Validate exact durations, leads, argument names, order and returns,
    // even after a JSON round trip with a different dictionary key order.
    function matches(actual, expected) {
        if (expected === null || typeof expected !== "object") return actual === expected;
        if (!actual || typeof actual !== "object" || Array.isArray(actual) !== Array.isArray(expected)) return false;
        if (Array.isArray(expected) && actual.length !== expected.length) return false;
        const keys = Object.keys(expected);
        return keys.length === Object.keys(actual).length && keys.every(k =>
            Object.hasOwn(actual, k) && matches(actual[k], expected[k]));
    }
    function validateSoloAccent(plan, ctx) {
        const problem = (rule, message, beat = 0) => [{ rule, message, beat }];
        if (!plan || !Array.isArray(plan.steps) || !plan.steps.length || plan.steps.length > 12)
            return problem("steps", "Expected one complete phrase accent");
        for (const step of plan.steps) {
            if (!step || step.deck !== "out" || !Number.isFinite(step.beat) || !Number.isInteger(4 * step.beat) ||
                step.beat < -32 || step.beat > 2) return problem("grid", "Invalid live deck or phrase timing");
        }
        const expected = choices(ctx).find(p => p.id === plan.id);
        if (!expected) return problem("context", "Accent unavailable for this phrase or control state");
        return matches(plan, expected) ? [] : problem("recipe", "Changed gesture or missing confirmation");
    }
    function planSoloAccent(ctx) {
        const plan = choices(ctx)[0];
        return plan && !validateSoloAccent(plan, ctx).length ? plan : null;
    }
    const api = { planSoloAccent, validateSoloAccent };
    T.solo = api;
    root.planSoloAccent = planSoloAccent;
    root.validateSoloAccent = validateSoloAccent;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
