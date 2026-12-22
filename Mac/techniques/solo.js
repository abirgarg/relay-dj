"use strict";
// One phrase accent on a live deck. No transport, cue, mixer or second
// deck operations. Swift owns scheduling, baseline checks and restoration.
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    if (typeof module !== "undefined" && typeof require === "function") {
        require("./structure.js");
        require("./loops.js");
        require("./songfx.js");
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

    // All offsets are beats relative to the next verified phrase line.
    // Single-lane answers leave the kick and melody free to carry the song.
    const motifs = {
        festivalRise: ["Festival rise", "filter", () => gesture("filter", -16, 0.65, 12, -2, 0, "exp")],
        bassRelease: ["Bass release", "eq", () => gesture("low", -8, 0.3, 4, -2, 0, "easeIn")],
        drumLift: ["Drum lift", "filter", () => gesture("filter", -8, 0.6, 4, -2)],
        hatSnap: ["Hat return", "eq", () => gesture("high", -8, 0.3, 3, -2)],
        deepSwell: ["Eight-bar swell", "filter", () => gesture("filter", -32, 0.35, 14, -16)],
        slowShimmer: ["Slow hat fade", "eq", () => gesture("high", -24, 0.35, 10, -12)],
        softFocus: ["Melody reveal", "filter", () => gesture("filter", -16, 0.4, 6, -8, 0, "easeOut")],
        leadReturn: ["Lead return", "eq", () => gesture("mid", -16, 0.4, 6, -8)],
        hatAnswer: ["Percussion answer", "eq", () => [
            ...gesture("high", -16, 0.4, 2, -12, -10), ...gesture("high", -7, 0.35, 2, -3)
        ]],
        drumAnswer: ["Two drum swells", "filter", () => [
            ...gesture("filter", -16, 0.55, 2, -12, -10), ...gesture("filter", -7, 0.6, 2, -3)
        ]],
        topShade: ["Soft hat dip", "eq", () => gesture("high", -6, 0.45, 2, -3)],
        softShade: ["Gentle filter dip", "filter", () => gesture("filter", -6, 0.45, 2, -3)],
        lastBeat: ["Last-beat roll", "roll", () => T.loops.phraseFill({ deck: "out", end: 0, size: 4, beats: 1 })],
        echoAnswer: ["Echo answer", "echo", caps => T.songfx.echoTail({ at: -2, caps, wet: 0.2 })],
        openSpace: ["Reverb swell", "reverb", caps => T.songfx.reverbWash({ at: 0, caps, wet: 0.2 })]
    };

    // Lists are ordered by musical fit. A different phrase, a section
    // change or a recent gesture can move a quieter answer to the front.
    const styles = {
        mainstage: ["drumLift", "hatSnap", "softFocus", "bassRelease", "festivalRise", "echoAnswer", "lastBeat"],
        festival: ["festivalRise", "bassRelease", "echoAnswer", "drumLift", "lastBeat", "hatSnap"],
        techno: ["hatSnap", "drumLift", "lastBeat", "bassRelease", "echoAnswer"],
        hypnotic: ["deepSwell", "slowShimmer", "openSpace", "softFocus"],
        edit: ["softFocus", "leadReturn", "echoAnswer", "openSpace", "hatSnap"],
        latin: ["hatAnswer", "drumAnswer", "drumLift", "echoAnswer", "hatSnap"],
        cut: ["lastBeat", "hatSnap", "drumLift", "bassRelease"]
    };
    const quiet = ["topShade", "softShade"];
    const builds = ["festivalRise", "bassRelease", "drumLift", "hatSnap"];
    const spacious = ["openSpace", "softFocus", "slowShimmer", "deepSwell"];
    const hasVoice = name => ["labelled", "possible"].includes(T.structure.vocalRisk(name));

    function choices(ctx) {
        if (!ctx || !Number.isFinite(ctx.barsAhead) || ctx.barsAhead <= 0 ||
            !Number.isFinite(ctx.bpm) || ctx.bpm < 40 || ctx.bpm > 250) return [];
        const raw = String(ctx.style || "mainstage").toLowerCase();
        const style = ["hardtechno", "hard-techno", "hard"].includes(raw) ? "techno" : raw;
        const role = T.structure.role(ctx.role), next = T.structure.role(ctx.nextRole);
        if (style === "native" || role === "trim" || role === "outro" || next === "trim") return [];
        const caps = ctx.caps || {};
        const vocal = ctx.vocal === true || hasVoice(ctx.role) || hasVoice(ctx.nextRole);
        const available = {
            eq: caps.eq === true, filter: caps.filter === true && caps.fx === true,
            roll: caps.loops === true && caps.rolls === true && caps.quantize === true &&
                role === "groove" && next !== "drop" && !vocal,
            echo: caps.fx === true && caps.songFXEcho === true,
            reverb: caps.fx === true && caps.songFXReverb === true
        };
        const profile = Object.hasOwn(styles, style) ? styles[style] : styles.mainstage;
        const energy = Number.isFinite(ctx.energy) ? ctx.energy : 0.5;
        const progress = Number.isFinite(ctx.progress) ? ctx.progress : 0.5;
        const drive = energy >= 0.7 || (progress > 0.6 && energy >= 0.5);
        const recent = Array.isArray(ctx.recent) ? ctx.recent.slice(-4) : [];
        let order = profile;
        if (vocal) order = [];
        else if (role === "drop") order = [];
        else if (role === "break" || role === "intro") order = spacious;
        else if (role === "build" || next === "drop")
            order = ["hypnotic", "edit"].includes(style) ? ["softFocus", "slowShimmer", "openSpace"] : builds;
        else if (!drive && energy < 0.4) order = [...spacious, ...profile];
        else if (drive && style === "mainstage") order = ["bassRelease", "drumLift", "festivalRise", ...profile];
        else if (drive && style === "techno" && ctx.index % 3 === 2) order = ["lastBeat", ...profile];
        const budget = Math.min(32, 4 * ctx.barsAhead);
        const options = [];
        for (const id of new Set([...order, ...quiet])) {
            const [name, control, compose] = motifs[id];
            if (!available[control]) continue;
            const steps = compose(caps);
            if (!steps.length || steps[0].beat - (steps[0].lead || 0) < -budget) continue;
            // An accent is optional. Leave the phrase alone if the only
            // possible gesture would repeat the previous one.
            if (recent.at(-1) === id) continue;
            const last = recent.lastIndexOf(id);
            const cost = options.length + (last < 0 ? 0 : 2 + last) +
                (motifs[recent.at(-1)]?.[1] === control ? 1.5 : 0);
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
        if (!plan || !Array.isArray(plan.steps) || !plan.steps.length || plan.steps.length > 8)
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
