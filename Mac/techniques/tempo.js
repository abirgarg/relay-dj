"use strict";
// All ratios use the actual beat grid. A matched SYNC display is not the
// candidate's analysed BPM. Filter on the latter before ranking or audition.
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const valid = bpm => Number.isFinite(bpm) && bpm >= 40 && bpm <= 250;

    function inLane(current, next, limit = 0.06) {
        if (!valid(current) || !valid(next) || !Number.isFinite(limit) || limit < 0) return false;
        const change = next / current - 1;
        // Tolerate floating point error at the inclusive upper edge only.
        return change > -0.06 + 1e-10 && Math.abs(change) <= Math.min(limit, 0.06) + 1e-10;
    }

    // Prefer a modest lift. Start with room to climb, then level off near
    // the end. A valid but slower track should lose to a close uphill match.
    function laneScore(current, next, progress = 0) {
        if (!inLane(current, next)) return 0;
        const p = Number.isFinite(progress) ? Math.max(0, Math.min(1, progress)) : 0;
        const lift = 0.005 + 0.005 * Math.sin(Math.PI * p);
        const change = next / current - 1;
        const cost = Math.abs(change - lift) * 12 + Math.max(0, -change) * 5;
        return Math.max(0.01, 1 - cost);
    }

    function step(beat, action, deck, label, arg) {
        if (!Number.isFinite(beat) || !Number.isInteger(beat * 4)) throw new RangeError("Off-grid tempo step");
        return { beat, do: "tempo." + action, deck, label, arg };
    }

    // Add to a move with play at 'at' and pause before the glide. The
    // pre-roll is silent on the incoming side. SYNC gets its own beat
    // before the readiness check so no asynchronous wait can delay play.
    function overlap({ at = -32, beats = 32, sync = true } = {}) {
        if (!Number.isInteger(beats) || beats < 32 || beats % 4) throw new RangeError("Allow at least eight bars");
        const steps = [step(at - 8, "prepare", "mix", "Meet the tempo", { beats: 5 })];
        if (sync) steps.push(step(at - 2, "sync", "in", "Link beats", {}));
        steps.push(step(at - 1, "check", "mix", "Check tempo", { sync: +sync }),
                   step(at + Math.floor(beats / 8) * 4, "check", "mix", "Check the layer", { sync: +sync }),
                   ...glide({ at: at + beats }));
        return steps;
    }

    function glide({ at = 0, beats = 64 } = {}) {
        if (!Number.isFinite(beats) || beats < 8 || beats > 256 || beats % 4) throw new RangeError("Invalid glide length");
        return [step(at, "glide", "in", "Glide home", { beats })];
    }

    // Standalone solo adjustment, e.g. moving a paused deck into range.
    function ramp({ at = -32, deck = "in", to, beats = 16 } = {}) {
        if (!["in", "out"].includes(deck) || !Number.isFinite(to) || to <= -0.0595 || to > 0.06 ||
            !Number.isFinite(beats) || beats < 4 || beats > 256 || beats % 4) throw new RangeError("Invalid tempo ramp");
        return [step(at, "ramp", deck, "Ease tempo", { to, beats }),
                step(at + beats + 1, "check", deck, "Check tempo", {})];
    }

    const api = { inLane, laneScore, overlap, glide, ramp };
    T.tempo = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
