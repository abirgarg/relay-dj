"use strict";
// Effects from djay's FX tab: Echo, Flanger and Gate, on the outgoing (or the
// only playing) deck. Pure functions: nothing here touches djay.
// Beats are relative to the key moment (beat 0). See docs/aspects/songfx.md.
//
// Measured on djay 6.0.2 (22 Dec 2026):
// - Echo keeps the dry sound and falls 6 dB per beat. Its repeats ring on
//   after a slam, after it is switched off and after the deck is paused.
// - Gate is locked to the beat: open for the first half of each division,
//   closed for the second half. The kick keeps its level.
// - Flanger keeps the level. Wet and parameter move in 5 % steps.
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});

    // rates: the divisions Relay uses, in beats. wet: the strongest setting.
    // longest: the most beats that the effect may stay on.
    const EFFECTS = Object.freeze({
        echo:    Object.freeze({ rates: Object.freeze([0.25, 0.5, 0.75, 1]), wet: 0.8, longest: 8 }),
        flanger: Object.freeze({ rates: null, wet: 0.8, longest: 32 }),
        gate:    Object.freeze({ rates: Object.freeze([0.25, 0.5, 1]), wet: 1, longest: 8 })
    });
    const SETUP = 4;                      // beats between setting an effect up and switching it on
    const known = effect => Object.hasOwn(EFFECTS, effect);
    const onGrid = (b, n) => Number.isFinite(b) && Number.isInteger(b / n);
    const fives = v => Number.isFinite(v) && Math.abs(v * 20 - Math.round(v * 20)) < 1e-6;
    /// Only an effect that was proven on this deck may be planned.
    const ready = (caps, effect) => !!caps && caps.fx !== false && caps[effect] === true;

    function place(at, beats, min, max) {
        if (!onGrid(at, 0.25) || Math.abs(at) > 4096) throw new RangeError("Place effects on the quarter-beat grid");
        if (!onGrid(beats, 1) || beats < min || beats > max) throw new RangeError(`Use ${min} to ${max} beats`);
    }
    const step = (beat, verb, effect, arg, label) => ({ beat, do: "fx." + verb, deck: "out", arg: { effect, ...arg }, label });

    // The song leaves in an echo. It is switched off just after `at`; the
    // repeats keep ringing over the new song and fade by themselves.
    function echoOut({ at = 0, beats = 2, wet = 0.7, rate = 1, release = 0.5, caps } = {}) {
        place(at, beats, 1, 6);
        if (!ready(caps, "echo")) return [];
        return [step(at - beats - SETUP, "set", "echo", { wet, rate }, "Set up echo"),
                step(at - beats, "on", "echo", {}, "Echo out"),
                step(at + release, "off", "echo", {}, "Let the echo ring")];
    }

    // Chops that double their speed half way and stop on `at`.
    function gateBuild({ at = 0, beats = 8, wet = 1, caps } = {}) {
        place(at, beats, 4, 8);
        if (!ready(caps, "gate")) return [];
        return [step(at - beats - SETUP, "set", "gate", { wet, rate: 0.5 }, "Set up gate"),
                step(at - beats, "on", "gate", {}, "Gate chops"),
                step(at - beats / 2, "rate", "gate", { rate: 0.25 }, "Double the chops"),
                step(at, "off", "gate", {}, "Release gate")];
    }

    // Even chops while the old song fades out under the new one.
    function gateOut({ at = 0, beats = 8, wet = 0.9, rate = 0.5, caps } = {}) {
        place(at, beats, 4, 8);
        if (!ready(caps, "gate")) return [];
        return [step(at - beats - SETUP, "set", "gate", { wet, rate }, "Set up gate"),
                step(at - beats, "on", "gate", {}, "Chop the old song out"),
                step(at, "off", "gate", {}, "Release gate")];
    }

    // A jet sweep that grows through a build and lets go on `at`.
    function flangerRise({ at = 0, beats = 16, wet = 0.7, caps } = {}) {
        place(at, beats, 8, 32);
        if (!ready(caps, "flanger")) return [];
        return [step(at - beats - SETUP, "set", "flanger", { wet: 0.1, param: 0.1 }, "Set up flanger"),
                step(at - beats, "on", "flanger", {}, "Flanger rise"),
                step(at - beats, "ramp", "flanger", { lane: "wet", to: wet, beats: beats - 1, curve: "easeIn" }, "Flanger rise"),
                step(at - beats, "ramp", "flanger", { lane: "param", to: 0.8, beats: beats - 1, curve: "exp" }, "Flanger rise"),
                step(at, "off", "flanger", {}, "Release flanger")];
    }

    // One slow swell up and back, for long hypnotic layers.
    function swirl({ at = 0, beats = 32, wet = 0.35, caps } = {}) {
        place(at, beats, 16, 32);
        if (!ready(caps, "flanger")) return [];
        const half = beats / 2;
        const both = (beat, w, p, curve, label) => [
            step(beat, "ramp", "flanger", { lane: "wet", to: w, beats: half - 1, curve }, label),
            step(beat, "ramp", "flanger", { lane: "param", to: p, beats: half - 1, curve }, label)];
        return [step(at - beats - SETUP, "set", "flanger", { wet: 0.05, param: 0.2 }, "Set up flanger"),
                step(at - beats, "on", "flanger", {}, "Slow swirl"),
                ...both(at - beats, wet, 0.7, "sCurve", "Slow swirl"),
                ...both(at - half, 0.05, 0.2, "sCurve", "Swirl back"),
                step(at, "off", "flanger", {}, "Release flanger")];
    }

    // ---- Validator ------------------------------------------------------

    /// Checks every `fx.*` step (except the brake) of one move or accent.
    /// ctx: {caps, pauseAt, covered(from, to), intoDrop}. A gate is silent for
    /// half of the time, so it needs the other song underneath (`covered`) or
    /// a proven drop to lead into.
    function fxViolations(steps, ctx = {}) {
        const out = [];
        const flag = (s, rule, message) => out.push({ beat: s.beat, deck: s.deck, rule, message });
        const list = (steps || []).filter(s => /^fx\./.test(s.do) && s.do !== "fx.brake")
            .map((s, i) => [s, i]).sort((a, b) => a[0].beat - b[0].beat || a[1] - b[1]).map(x => x[0]);
        const uses = new Map();
        for (const s of list) {
            const a = s.arg && typeof s.arg === "object" ? s.arg : {}, effect = a.effect, verb = s.do.slice(3);
            if (!known(effect)) { flag(s, "fx-effect", "Unknown effect"); continue; }
            const spec = EFFECTS[effect];
            if (s.deck !== "out") flag(s, "fx-deck", "Effects belong on the outgoing deck");
            if (!onGrid(s.beat, 0.25)) flag(s, "fx-grid", "Place effects on the quarter-beat grid");
            if (ctx.caps && !ready(ctx.caps, effect)) flag(s, "fx-caps", "This effect was not proven on the deck");
            let use = uses.get(effect);
            const allowed = { set: ["effect", "wet", "rate", "param"], on: ["effect"], off: ["effect"],
                ramp: ["effect", "lane", "to", "beats", "curve"], rate: ["effect", "rate"] }[verb];
            if (!allowed || Object.keys(a).some(k => !allowed.includes(k))) { flag(s, "fx-verb", "Unknown effect step"); continue; }
            const wetOK = v => fives(v) && v >= 0.05 - 1e-9 && v <= spec.wet + 1e-9;
            const paramOK = v => fives(v) && v >= 0 && v <= 1;
            if (verb === "set") {
                if (use) flag(s, "fx-once", "Use an effect once per move");
                if (!wetOK(a.wet)) flag(s, "fx-range", "Wet level outside its range");
                if (spec.rates ? !spec.rates.includes(a.rate) || a.param !== undefined : a.rate !== undefined || !paramOK(a.param))
                    flag(s, "fx-range", "Invalid effect setting");
                uses.set(effect, use = { set: s, busy: {} });
                continue;
            }
            if (!use) { flag(s, "fx-order", "Set the effect up first"); continue; }
            if (verb === "on") {
                if (use.on || use.off || s.beat < use.set.beat + 2) flag(s, "fx-order", "Allow two beats between set-up and use");
                use.on = s;
                continue;
            }
            if (!use.on || use.off) { flag(s, "fx-order", "The effect is not on"); continue; }
            if (verb === "ramp") {
                const wet = a.lane === "wet";
                if (!(wet ? wetOK(a.to) : a.lane === "param" && !spec.rates && paramOK(a.to)) || !onGrid(a.beats, 0.25) || a.beats < 1)
                    flag(s, "fx-range", "Invalid effect sweep");
                if (s.beat < (use.busy[a.lane] ?? -Infinity)) flag(s, "fx-lane", "Two sweeps on one effect control");
                use.busy[a.lane] = s.beat + a.beats;
            } else if (verb === "rate") {
                if (!spec.rates || !spec.rates.includes(a.rate) || s.beat < use.on.beat + 1) flag(s, "fx-range", "Invalid effect division");
                use.lastRate = s.beat;
            } else {
                use.off = s;
                const length = s.beat - use.on.beat;
                if (!(length > 0) || length > spec.longest) flag(s, "fx-length", `${effect} stays on for ${length} beats`);
                if (Object.values(use.busy).some(end => end > s.beat) || use.lastRate > s.beat - 0.5)
                    flag(s, "fx-lane", "The effect ends during a change");
                if (Number.isFinite(ctx.pauseAt) && s.beat > ctx.pauseAt) flag(s, "fx-late", "Switch effects off before the deck stops");
            }
        }
        const on = [];
        for (const [effect, use] of uses) {
            if (!use.on) flag(use.set, "fx-unused", "Prepared effect is never used");
            else if (!use.off) flag(use.on, "fx-left-on", "Effect is never switched off");
            else on.push({ effect, from: use.on.beat, to: use.off.beat, step: use.on });
        }
        for (const x of on) {
            const same = on.filter(y => y !== x && y.from < x.to && x.from < y.to);
            if (same.length > 1) flag(x.step, "fx-crowded", "At most two effects at once");
            if (x.effect === "gate") {
                if (same.some(y => y.effect === "echo")) flag(x.step, "fx-crowded", "An echo fills the gaps of the gate");
                if (ctx.intoDrop !== true && typeof ctx.covered === "function" && !ctx.covered(x.from, x.to))
                    flag(x.step, "fx-gap", "Gate needs the other song underneath");
            }
        }
        // A short held roll blocks the runner until it is over.
        for (const h of steps || []) {
            if (!["loop.fill", "loop.roll", "roll", "pad.stab", "pad.juggle"].includes(h.do)) continue;
            const end = h.beat + (h.arg?.beats ?? 1);
            for (const s of list) if (s.beat > h.beat && s.beat < end) flag(s, "fx-blocked", "A held fill would delay this step");
        }
        return out.sort((x, y) => x.beat - y.beat);
    }

    const api = { EFFECTS, ready, echoOut, gateBuild, gateOut, flangerRise, swirl, fxViolations };
    T.songfx = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
