"use strict";
// Filter techniques and the brake. Pure functions: no djay access.
// Echo, Flanger and Gate live in songfx.js.
// Beats are relative to the key moment (beat 0). See docs/aspects/knobs.md.
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});

    const NEUTRAL = 0.5;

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
    // The runner continues with the other lanes. Read back half a beat after
    // arrival, clear of the downbeat and of the curve's last slider increment.
    function sweep(deck, start, to, beats, curve, label, confirm = true) {
        const steps = [{ beat: start, do: "knob.filter", deck, arg: { to, beats, curve }, label }];
        if (confirm) steps.push({ beat: start + beats + 0.5, do: "knob.confirm", deck, arg: { to }, label });
        return steps;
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

    // Under fast loops into a drop: the bass thins out (a loop doubles the kick)
    // and the full sound comes back exactly on the drop.
    function liftIntoDrop({ at = 0, beats = 8, to = 0.65 } = {}) {
        const start = grid(at) - duration(beats, 4);
        return [{ beat: start, do: "knob.filter", deck: "out", arg: { to: cutoff(to, 0.55, 0.75), beats: beats - 1, curve: "exp" }, label: "Thin the bass" },
                { beat: at - 0.25, do: "knob.filter", deck: "out", arg: { to: NEUTRAL, beats: 0.25, curve: "linear" }, label: "Full sound on the drop" },
                { beat: at + 1, do: "knob.confirm", deck: "out", arg: { to: NEUTRAL }, label: "Check filter" }];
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

    // ── Brake ─────────────────────────────────────────────────────────────

    function brake({ at = 1 } = {}) {
        if (grid(at) <= 0) throw new RangeError("Brake after the handoff");
        return [{ beat: at, do: "fx.brake", deck: "out", label: "Brake outgoing deck" }];
    }

    // ── Validator ─────────────────────────────────────────────────────────

    // Returns [{rule, beat, deck, message}] for a move's steps.
    // opts.outgoingEnds (default true): the outgoing deck is silenced and
    //   tidied after the move, so its filter may end off-neutral.
    // opts.inAudibleFrom / opts.outSilentFrom: beats bounding audibility.
    //   Defaults: the incoming deck from its first `play`/`cutTo`, the
    //   outgoing until the first `slam`/`cutTo`/`transition`.
    // opts.dropAt: beat of a proven drop. The filter may open at once there.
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

        for (const s of list) {
            const deck = s.deck;
            const filterTo = s.do === "knob.filter" ? s.arg && s.arg.to
                : s.do === "lane.ramp" && s.arg && s.arg.lane === "filter" ? s.arg.to : undefined;
            if (filterTo !== undefined) {
                const beats = s.arg.beats ?? 4;
                const curve = s.arg.curve ?? "sCurve";
                const delta = Math.abs(filterTo - filter[deck]);
                // Full sound exactly on a drop is the point of the build.
                const onDrop = filterTo === NEUTRAL && s.beat + beats === opts.dropAt;
                if (delta >= 0.15 - 1e-9 && !onDrop && audible(deck, s.beat) && (beats < 1 || (beats < 2 && curve === "linear")))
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
        }
        for (const deck of ["in", "out"]) {
            if (deck === "out" && outgoingEnds) continue;
            if (Math.abs(filter[deck] - NEUTRAL) > 1e-9)
                out.push({ rule: "filter-off-neutral", beat: Infinity, deck, message: "Filter left at " + Math.round(filter[deck] * 100) + "%" });
        }
        return out;
    }

    const api = {
        hpfOut, lpfIn, filterRise, liftIntoDrop, lowpassIntro, breathe, brake, knobViolations
    };
    T.knobs = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
