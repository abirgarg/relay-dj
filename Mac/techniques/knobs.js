"use strict";
// Filter and deck FX techniques. Pure functions: no djay access.
// Beats are relative to the key moment (beat 0). See docs/aspects/knobs.md.
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});

    const NEUTRAL = 0.5;
    const SLOT = { echo: 1, flanger: 2, gate: 3 };

    function grid(beat) {
        if (typeof beat !== "number" || !Number.isSafeInteger(beat * 4)) throw new RangeError("Use quarter beats");
        return beat;
    }
    function duration(beats, min = 2) {
        if (grid(beats) < min) throw new RangeError("Allow at least " + min + " beats");
        return beats;
    }
    function cutoff(value, min, max) {
        if (typeof value !== "number" || !Number.isInteger(Math.round(value * 1e6) / 1e6 * 20) || value < min || value > max)
            throw new RangeError("Use a moderate cutoff in 5% steps");
        return value;
    }
    // Capability gate: a missing `caps` means "plan it, the runner checks".
    // With live capability data, require a positive result.
    function capable(caps, effect) {
        if (!caps) return true;
        const v = caps[effect] ?? caps["fx" + SLOT[effect]];
        return v === true;
    }

    // The runner continues with the other lanes. Read back half a beat after
    // arrival, clear of the downbeat and of the curve's last slider increment.
    function sweep(deck, start, to, beats, curve, label, confirm = true) {
        const steps = [{ beat: start, do: "knob.filter", deck, arg: { to, beats, curve }, label }];
        if (confirm) steps.push({ beat: start + beats + 0.5, do: "knob.confirm", deck, arg: { to }, label });
        return steps;
    }

    function fxOn(slot, beat, label) {
        return { beat, do: "fx.on", deck: "out", arg: { slot }, label };
    }
    function fxOff(slot, beat, label) {
        return { beat, do: "fx.off", deck: "out", arg: { slot }, label };
    }

    // ── Filter ────────────────────────────────────────────────────────────

    // Short high-pass lift on the outgoing layer in the last bars.
    function hpfOut({ at = 0, beats = 8, to = 0.7 } = {}) {
        return sweep("out", grid(at) - duration(beats), cutoff(to, 0.55, 0.75), beats, "easeIn", "High-pass out");
    }

    // Incoming starts muffled (set while its channel is still masked) and opens.
    function lpfIn({ at = 0, beats = 16, from = 0.3 } = {}) {
        const start = grid(at) - duration(beats);
        return [
            ...sweep("in", start - 4, cutoff(from, 0.25, 0.45), 2, "sCurve", "Low-pass in"),
            ...sweep("in", start, NEUTRAL, beats, "easeOut", "Open incoming filter")
        ];
    }

    // Festival rise: the outgoing high-pass climbs on an exponential curve
    // (barely moving at first, steepest in the last bar) and lands on the
    // drop. `release` > 0 brings it back to neutral after the drop when the
    // outgoing layer stays audible; 0 leaves the silent deck to tidy.
    function filterRise({ at = 0, beats = 16, to = 0.75, release = 0 } = {}) {
        const start = grid(at) - duration(beats, 4);
        const steps = sweep("out", start, cutoff(to, 0.55, 0.75), beats, "exp", "Filter rise");
        if (grid(release) > 0) {
            duration(release);
            steps.push(...sweep("out", at + 1, NEUTRAL, release, "sCurve", "Filter back"));
        }
        return steps;
    }

    // Hypnotic intro: the incoming deck enters low-passed and opens in two
    // legs: a long S-curve to just under neutral, then the last bar eases
    // fully open, so the top end arrives with the swap.
    function lowpassIntro({ at = 0, beats = 32, from = 0.3 } = {}) {
        const start = grid(at) - duration(beats, 8);
        cutoff(from, 0.25, 0.4);
        const lastBar = 4;
        return [
            ...sweep("in", start - 4, from, 2, "sCurve", "Low-pass intro"),
            ...sweep("in", start, 0.45, beats - lastBar, "sCurve", "Open intro", false),
            ...sweep("in", at - lastBar, NEUTRAL, lastBar, "easeIn", "Open intro fully")
        ];
    }

    // Slow hypnotic swell on a lane: `depth` (±0.05…0.2, positive = high-pass)
    // away from the current position and back every `every` beats. The
    // runner returns at once and ends exactly where it started.
    function breathe({ at = 0, deck = "in", depth = 0.1, every = 8, beats = 32 } = {}) {
        if (deck !== "in" && deck !== "out") throw new RangeError("Breathe on in or out");
        if (typeof depth !== "number" || depth === 0 || Math.abs(depth) > 0.2 || !Number.isInteger(Math.round(depth * 1e6) / 1e6 * 20))
            throw new RangeError("Depth in 5% steps up to 20%");
        if (grid(every) < 4 || every % 4) throw new RangeError("Breathe on whole bars");
        if (grid(beats) < every || beats % every || beats > 256) throw new RangeError("Whole breaths only");
        return [{ beat: grid(at), do: "knob.breathe", deck, arg: { depth, every, beats }, label: "Filter breathing" }];
    }

    // ── FX ────────────────────────────────────────────────────────────────

    // Echo on the last beat (or word) of the outgoing layer; the runner
    // switches it off exactly `beats` later, so the repeats ride over the cut.
    function echoThrow(opts = {}) {
        const { at = 0, beats = 2, on, caps } = opts;
        const start = on === undefined ? grid(at) - 1 : grid(on);
        grid(at);
        if (grid(beats) < 0.5 || beats > 8) throw new RangeError("Echo for ½ to 8 beats");
        if (!capable(caps, "echo")) return [];
        if (opts.beats === undefined && on === undefined) {
            return [fxOn(1, start, "Echo throw"), fxOff(1, at + 1, "Release echo")].map(s => ({ ...s, arg: "echo" }));
        }
        return [{ beat: start, do: "fx.echoThrow", deck: "out", arg: { beats }, label: "Echo throw" }];
    }

    // Hard techno: gate chops the outgoing layer over the last bars and lets
    // go one beat before the drop. Only over a steady, audible incoming kick
    // (the runner checks). Dropped when caps say Gate is unavailable.
    function gateBuild({ at = 0, beats = 8, caps } = {}) {
        const start = grid(at) - duration(beats, 4);
        if (!capable(caps, "gate")) return [];
        return [fxOn(3, start, "Gate build"), fxOff(3, at - 1, "Release gate")];
    }

    // Festival / hypnotic: flanger swirl on the outgoing layer, released on
    // the last beat before the drop.
    function flangerSweep({ at = 0, beats = 16, caps } = {}) {
        const start = grid(at) - duration(beats, 4);
        if (!capable(caps, "flanger")) return [];
        return [fxOn(2, start, "Flanger sweep"), fxOff(2, at - 1, "Release flanger")];
    }

    // Legacy name for gateBuild / flangerSweep.
    function build({ at = 0, beats = 8, effect = "flanger", caps } = {}) {
        if (effect !== "flanger" && effect !== "gate") throw new RangeError("Choose flanger or gate");
        return (effect === "gate" ? gateBuild({ at, beats, caps }) : flangerSweep({ at, beats, caps })).map(s => ({ ...s, arg: effect }));
    }

    // The full tension stack into a drop on the outgoing deck:
    //   filter rise over `beats` (exponential),
    //   an FX layer over the last `fxBeats` ("flanger", "gate" or "none"),
    //   an echo throw on the last beat that carries over the cut.
    // FX never overlap: the build releases on -1 before the echo engages.
    function tensionBuild({ at = 0, beats = 16, to = 0.7, effect = "flanger", fxBeats = 8, echo = true, caps } = {}) {
        if (!["flanger", "gate", "none"].includes(effect)) throw new RangeError("Choose flanger, gate or none");
        if (grid(fxBeats) > beats) throw new RangeError("The FX layer must fit inside the rise");
        const steps = filterRise({ at, beats, to });
        if (effect !== "none") steps.push(...build({ at, beats: fxBeats, effect, caps }));
        if (echo && capable(caps, "echo")) steps.push(...echoThrow({ at, beats: 2 }));
        return steps.sort((a, b) => a.beat - b.beat);
    }

    function brake({ at = 1 } = {}) {
        if (grid(at) <= 0) throw new RangeError("Brake after the handoff");
        return [{ beat: at, do: "fx.brake", deck: "out", label: "Brake outgoing deck" }];
    }

    // ── Validator ─────────────────────────────────────────────────────────

    function slotOf(step) {
        const a = step.arg;
        if (a && typeof a === "object") {
            if (a.slot !== undefined) return a.slot;
            if (a.effect) return SLOT[a.effect];
        }
        if (typeof a === "number") return a;
        if (typeof a === "string") return SLOT[a];
        return undefined;
    }

    // Returns [{rule, beat, deck, message}] for a move's steps.
    // opts.outgoingEnds (default true): the outgoing deck is silenced and
    //   tidied after the move, so its filter may end off-neutral.
    // opts.inAudibleFrom / opts.outSilentFrom: beats bounding audibility.
    //   Defaults: the incoming deck from its first `play`/`cutTo`, the
    //   outgoing until the first `slam`/`cutTo`/`transition`.
    function knobViolations(steps, opts = {}) {
        const list = [...steps].map((s, i) => ({ s, i })).sort((a, b) => a.s.beat - b.s.beat || a.i - b.i).map(x => x.s);
        const out = [];
        const push = (rule, s, message) => out.push({ rule, beat: s.beat, deck: s.deck, message });
        const firstBeat = (pred) => { const f = list.find(pred); return f ? f.beat : undefined; };
        const inFrom = opts.inAudibleFrom ?? firstBeat(s => s.deck === "in" && (s.do === "play" || s.do === "cutTo")) ?? -Infinity;
        const outUntil = opts.outSilentFrom ?? firstBeat(s => ["slam", "cutTo", "transition"].includes(s.do)) ?? Infinity;
        const audible = (deck, beat) => deck === "in" ? beat >= inFrom : beat < outUntil;
        const outgoingEnds = opts.outgoingEnds !== false;

        const filter = { in: NEUTRAL, out: NEUTRAL };
        const breathing = { in: -Infinity, out: -Infinity };
        const fxOnAt = {};       // "deck:slot" -> step
        const busy = {};         // deck -> slot currently on
        const busyUntil = {};    // deck -> beat an echo throw releases

        for (const s of list) {
            const deck = s.deck;
            const filterTo = s.do === "knob.filter" ? s.arg && s.arg.to
                : s.do === "lane.ramp" && s.arg && s.arg.lane === "filter" ? s.arg.to : undefined;
            if (filterTo !== undefined) {
                const beats = s.arg.beats ?? 4;
                const curve = s.arg.curve ?? "sCurve";
                const delta = Math.abs(filterTo - filter[deck]);
                if (delta >= 0.15 - 1e-9 && audible(deck, s.beat) && (beats < 1 || (beats < 2 && curve === "linear")))
                    push("filter-jump", s, "Un-eased filter jump of " + Math.round(delta * 100) + "% on an audible layer");
                if (s.beat < breathing[deck])
                    push("filter-overlap", s, "Filter sweep interrupts a breathing movement");
                filter[deck] = filterTo;
            } else if (s.do === "filterStep") {
                const n = s.arg ?? 1;
                if (Math.abs(n) >= 3 && audible(deck, s.beat))
                    push("filter-jump", s, "Instant filter jump of " + Math.abs(n) * 5 + "% on an audible layer");
                filter[deck] = Math.max(0, Math.min(1, filter[deck] + n * 0.05));
            } else if (s.do === "filterReset") {
                if (Math.abs(filter[deck] - NEUTRAL) >= 0.15 - 1e-9 && audible(deck, s.beat))
                    push("filter-jump", s, "Filter snaps back to neutral on an audible layer");
                filter[deck] = NEUTRAL;
            } else if (s.do === "knob.breathe") {
                breathing[deck] = s.beat + ((s.arg && s.arg.beats) || 32);
            }

            const isOn = s.do === "fx.on" || s.do === "fxOn";
            const isOff = s.do === "fx.off" || s.do === "fxOff";
            if (isOn || isOff || s.do === "fx.echoThrow") {
                const d = deck;
                const slot = s.do === "fx.echoThrow" || s.do === "fxOn" || s.do === "fxOff" ? 1 : slotOf(s);
                const key = d + ":" + slot;
                if (isOn || s.do === "fx.echoThrow") {
                    if (busy[d] !== undefined || (busyUntil[d] ?? -Infinity) > s.beat)
                        push("fx-overlap", s, "Two effects at once on the same deck");
                    if (s.do === "fx.echoThrow") {
                        const beats = s.arg && typeof s.arg === "object" ? s.arg.beats : s.arg;
                        if (typeof beats !== "number" || !(beats >= 0.5 && beats <= 8))
                            push("echo-without-off", s, "Echo throw without a release length");
                        else busyUntil[d] = s.beat + beats;
                    } else {
                        busy[d] = slot;
                        fxOnAt[key] = s;
                    }
                } else if (fxOnAt[key]) {
                    delete fxOnAt[key];
                    if (busy[d] === slot) delete busy[d];
                }
            }
        }
        for (const s of Object.values(fxOnAt)) {
            if (slotOf(s) === 1 || s.do === "fxOn") push("echo-without-off", s, "Echo switched on and never off");
            else push("fx-left-on", s, "Effect switched on and never off");
        }
        for (const deck of ["in", "out"]) {
            if (deck === "out" && outgoingEnds) continue;
            if (Math.abs(filter[deck] - NEUTRAL) > 1e-9)
                out.push({ rule: "filter-off-neutral", beat: Infinity, deck, message: "Filter left at " + Math.round(filter[deck] * 100) + "%" });
        }
        return out;
    }

    const api = {
        hpfOut, lpfIn, filterRise, lowpassIntro, breathe,
        echoThrow, gateBuild, flangerSweep, build, tensionBuild, brake,
        knobViolations
    };
    T.knobs = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
