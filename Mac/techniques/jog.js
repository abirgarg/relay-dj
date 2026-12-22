"use strict";
// Jog and nudges: phase correction and pitch bend.
// Pure functions only: nothing here touches djay.
// Steps follow docs/aspects/CONTRACT.md: {beat, do: "jog.<action>", deck, arg, label?, lead?}.
//
// Sign convention (same as BarGrid.drift / Engine.phraseDrift): a positive
// offset means the incoming deck is LATE, so the incoming deck is bent
// faster (dir +1) or the outgoing deck slower (dir -1).
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});

    const NUDGE_BPM = 0.2;          // a live pulse is two presses of 0.1 BPM each
    const TOLERANCE_MS = 15;        // a kick flam starts to be audible around here
    const SLIP_FRACTION = 0.45;     // never "nudge" away half a beat: that's a grid problem
    const RESIDUAL_PCT = 0.05;      // what a tempo display rounded to 0.1 % can hide
    const WARMUP_BEATS = 32;        // a fresh incoming grid is trusted after ~14 s of display seconds

    const finite = x => typeof x === "number" && Number.isFinite(x);
    const positive = x => finite(x) && x > 0;
    const snap = b => Math.round(b * 4) / 4;

    /// Offline estimate. The live fallback always uses a single step.
    /// offsetMs: measured phase offset (positive = incoming late).
    /// bpm: live tempo, only used to refuse beat slips.
    /// bendPct: tempo change per pulse in percent (by default the two-press nudge).
    /// maxMs: the longest the bend may be held (from the step's hold limit).
    /// Returns {fix, dir, presses, pct, holdMs, correctedMs, residualMs, reason}.
    function phaseFix({ offsetMs, bpm, bendPct = 100 * NUDGE_BPM / bpm, maxMs = 1500, maxPresses = 1,
                        minHoldMs = 120, toleranceMs = TOLERANCE_MS } = {}) {
        const none = reason => ({ fix: false, dir: 0, presses: 0, pct: 0, holdMs: 0, correctedMs: 0,
                                  residualMs: finite(offsetMs) ? Math.abs(offsetMs) : 0, reason });
        if (!finite(offsetMs) || !positive(bpm) || !positive(bendPct) || !positive(maxMs) ||
            !finite(maxPresses) || maxPresses < 1 || !finite(minHoldMs) || minHoldMs < 0 ||
            !finite(toleranceMs) || toleranceMs < 0) return none("invalid");
        const size = Math.abs(offsetMs);
        if (size <= toleranceMs) return none("in phase");
        if (size >= SLIP_FRACTION * 60000 / bpm) return none("beat slip");
        const perMs = bendPct / 100;              // ms of phase gained per ms held, per press
        const cap = Math.floor(maxPresses);
        // The gentlest bend that fits in maxMs …
        let presses = Math.min(cap, Math.max(1, Math.ceil(size / (perMs * maxMs))));
        // … but don't hold a big bend for a few milliseconds either.
        if (size / (presses * perMs) < minHoldMs) presses = Math.max(1, Math.floor(size / (perMs * minHoldMs)));
        let holdMs = size / (presses * perMs);
        if (holdMs > maxMs) holdMs = maxMs;
        holdMs = Math.round(holdMs);
        const correctedMs = Math.min(size, presses * perMs * holdMs);
        const residualMs = Math.round((size - correctedMs) * 10) / 10;
        return { fix: true, dir: offsetMs > 0 ? 1 : -1, presses, pct: Math.round(presses * bendPct * 1000) / 1000,
                 holdMs, correctedMs: Math.round(correctedMs * 10) / 10, residualMs,
                 reason: residualMs > 0 ? "partial" : "full" };
    }

    /// Phase drift of the incoming deck per bar of the outgoing deck, in ms.
    /// Positive = the incoming deck falls further behind each bar.
    function driftPerBar({ bpmA, bpmB } = {}) {
        if (!positive(bpmA) || !positive(bpmB)) return NaN;
        return (240000 / bpmA) * (1 - bpmB / bpmA);
    }

    /// Does an unsynced layer of `overlapBars` need a per-bar watch?
    /// Counts the measured tempo difference plus the 0.05 % that 0.1 % tempo
    /// steps can leave. SYNC locks phase, so a synced layer never needs one.
    function needsWatch({ sync, bpmA, bpmB, overlapBars, toleranceMs = TOLERANCE_MS } = {}) {
        if (sync) return false;
        if (!positive(overlapBars)) return false;
        if (!positive(bpmA) || !positive(bpmB)) return overlapBars >= 2;   // unknown drift
        const bar = 240000 / bpmA;
        const worst = (Math.abs(driftPerBar({ bpmA, bpmB })) + bar * RESIDUAL_PCT / 100) * overlapBars;
        return worst >= toleranceMs;
    }

    // ---- step builders -------------------------------------------------

    function deckOf(deck) { return deck === "out" ? "out" : "in"; }

    /// One measure-and-correct step: kicks back in phase before they flam.
    function align({ at = -28, deck = "in", toleranceMs = TOLERANCE_MS, label = "Nudge into phase" } = {}) {
        return [{ beat: snap(at), do: "jog.align", deck: deckOf(deck), arg: { toleranceMs }, label }];
    }

    /// The live drift must support this direction. One 0.1% pulse maximum.
    function bend({ at = 0, deck = "in", dir = 1, ms = 1500, label } = {}) {
        if (!finite(at) || !finite(dir) || !dir || !positive(ms)) return [];
        const arg = { dir: Math.sign(dir), ms: Math.min(1500, Math.round(ms)) };
        return [{ beat: snap(at), do: "jog.bend", deck: deckOf(deck), arg, label: label || (arg.dir > 0 ? "Push ahead" : "Hold back") }];
    }

    /// Ride the jog through an unsynced layer: arm at `from`, then one check
    /// on beat 2 of every `everyBars` bar (off the bar line, so it never
    /// collides with swaps, slams or cue drops placed on the one).
    function watch({ from = -32, beats = 32, toleranceMs = TOLERANCE_MS, everyBars = 1, deck = "in" } = {}) {
        if (!finite(from) || !positive(beats) || beats < 4 || beats > 4096 || !positive(everyBars)) return [];
        const start = snap(from), length = Math.floor(beats / 4) * 4;
        const every = Math.max(1, Math.round(everyBars)) * 4;
        const steps = [{ beat: start, do: "jog.watch", deck: deckOf(deck), arg: { beats: length, toleranceMs }, label: "Ride the jog" }];
        for (let b = every; b < length; b += every) {
            steps.push({ beat: start + b + 1, do: "jog.check", deck: deckOf(deck), arg: { toleranceMs } });
        }
        return steps;
    }

    /// Everything a layer needs from the jog. Nothing when SYNC holds the
    /// phase. Otherwise the incoming deck's grid needs about 14 s of djay's
    /// once-a-second display (WARMUP_BEATS at techno tempos) before its
    /// phase can be trusted. Start looking in bar 9;
    /// a long or drifting layer gets a per-bar watch from there.
    function forLayer({ from, beats, sync, bpmA, bpmB, toleranceMs = TOLERANCE_MS } = {}) {
        if (sync || !finite(from) || !positive(beats)) return [];
        const rest = Math.floor((beats - WARMUP_BEATS) / 4) * 4;
        if (rest < 4) return [];
        if (needsWatch({ sync, bpmA, bpmB, overlapBars: Math.floor(beats / 4), toleranceMs })) {
            return watch({ from: from + WARMUP_BEATS, beats: rest, toleranceMs });
        }
        return align({ at: from + WARMUP_BEATS + 1, toleranceMs });
    }

    const api = { NUDGE_BPM, TOLERANCE_MS, WARMUP_BEATS, phaseFix, driftPerBar, needsWatch, align, bend, watch, forLayer };
    T.jog = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
