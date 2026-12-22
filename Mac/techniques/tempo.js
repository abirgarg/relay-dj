"use strict";
// One tempo lane (owner's rule, 20 Dec 2026): each next song within ±4–6 %
// of the live tempo, the set's tempo ramps up slowly, and never a half- or
// double-time switch. All ratios use the actual beat grid. A matched SYNC
// display is not the candidate's analysed BPM: filter on the latter, against
// both the outgoing song's own BPM and its live BPM.
// Swift mirrors: TempoState.inLane / meeting / match / glideHome.
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const valid = bpm => typeof bpm === "number" && Number.isFinite(bpm) && bpm >= 40 && bpm <= 250;
    const clamp = (x, lo, hi) => Math.min(hi, Math.max(lo, x));
    const round1 = x => Math.round(x * 10) / 10;
    const quantize = p => clamp(Math.sign(p) * Math.round(Math.abs(p) * 1000) / 1000, -0.059, 0.06);

    function inLane(current, next, limit = 0.06) {
        if (!valid(current) || !valid(next) || !Number.isFinite(limit) || limit < 0) return false;
        const change = next / current - 1;
        // Tolerate floating point error at the inclusive upper edge only.
        return change > -0.06 + 1e-10 && Math.abs(change) <= Math.min(limit, 0.06) + 1e-10;
    }

    // ------------------------------------------------------------ styles
    // start → peak is the set's tempo plan; up / down are the largest
    // single-transition changes the style accepts (down is always tighter:
    // the room must never hear the set slow down).
    const LANES = {
        hardtechno: { name: "Hard techno", start: 135, peak: 145, up: 0.04, down: 0.02 },
        hypnotic:   { name: "Hypnotic",    start: 122, peak: 126, up: 0.04, down: 0.02 },
        mainstage:  { name: "Mainstage",   start: 126, peak: 132, up: 0.05, down: 0.03 },
        festival:   { name: "Festival",    start: 126, peak: 130, up: 0.06, down: 0.03 }
    };
    const ALIAS = { techno: "hardtechno", "hard-techno": "hardtechno", hard: "hardtechno", auto: "mainstage" };

    // The lane for a style name. Unknown styles (latin, edit, native, cut…)
    // get the mainstage plan with the full ±6 % allowance upwards.
    function styleLane(style) {
        const key = String(style || "auto").toLowerCase();
        const id = Object.hasOwn(LANES, key) ? key : Object.hasOwn(ALIAS, key) ? ALIAS[key] : null;
        if (id) return { id, ...LANES[id] };
        return { id: "mainstage", ...LANES.mainstage, up: 0.06, down: 0.03 };
    }

    // The planned set tempo at `progress` (0…1 of the set). A smoothstep
    // from start to peak that arrives at 85 % and holds, so the closing
    // songs never fall back. Missing values come from the style. The plan
    // never descends: an opener faster than the style's peak holds its own
    // tempo instead.
    function rampTarget(progress, startBpm, peakBpm, style) {
        const lane = styleLane(style);
        const start = valid(startBpm) ? startBpm : lane.start;
        const peak = Math.max(start, valid(peakBpm) ? peakBpm : lane.peak);
        const p = Number.isFinite(progress) ? clamp(progress, 0, 1) : 0;
        const q = Math.min(1, p / 0.85);
        return round1(start + (peak - start) * q * q * (3 - 2 * q));
    }

    // Acceptable BPM for the next song, and the ideal one. `live` is the
    // live tempo now. The ideal is one small step (≤ +2 %, ≥ −0.5 %)
    // towards the plan. After the opening 10 %, anything more than 5 %
    // under the plan is refused too.
    function laneWindow(style, progress, live, { start, peak, native } = {}) {
        if (!valid(live)) return null;
        const lane = styleLane(style);
        const plan = rampTarget(progress, valid(start) ? start : undefined, peak, style);
        const p = Number.isFinite(progress) ? clamp(progress, 0, 1) : 0;
        let min = live * (1 - lane.down), max = live * (1 + lane.up);
        if (valid(native)) { min = Math.max(min, native * 0.94); max = Math.min(max, native * 1.06); }
        if (p > 0.1) min = Math.max(min, Math.min(plan * 0.95, live));
        const ideal = clamp(live + clamp(plan - live, -0.005 * live, 0.02 * live), min, max);
        return { min, max, ideal, plan, lane: lane.id };
    }

    // How half/double-time a pair looks: "straight", "half", "double" or "".
    function gridRelation(current, next) {
        if (!valid(current) || !valid(next)) return "";
        if (Math.abs(next / current - 1) < 0.08) return "straight";
        if (Math.abs((next * 2) / current - 1) < 0.08) return "half";
        if (Math.abs(next / (current * 2) - 1) < 0.08) return "double";
        return "";
    }

    // Stricter audition rule for every style (no edit/cut exemption).
    // Returns "" when the next song may follow, otherwise a short reason.
    // opts: { live, progress, start, peak, requireKnown }.
    //   current = outgoing song's analysed BPM, live = its playing BPM.
    // Unknown next BPM passes unless requireKnown: Relay rechecks after the
    // song loads (validateTempoLane) and rejects it there.
    function auditionReasonV2(style, current, next, opts = {}) {
        const live = opts.live === undefined ? current : opts.live;
        if (!valid(next)) return opts.requireKnown ? "Tempo unknown" : "";
        if (!valid(live) || !valid(current)) return opts.requireKnown || opts.live !== undefined ? "Tempo unknown" : "";
        for (const ref of [current, live]) {
            const g = gridRelation(ref, next);
            if (g === "half") return "Half-time song";
            if (g === "double") return "Double-time song";
        }
        if (!inLane(current, next) || !inLane(live, next) ||
            (opts.inLive !== undefined && !inLane(live, opts.inLive))) return "Outside the tempo lane";
        const w = laneWindow(style, opts.progress, live, { start: opts.start, peak: opts.peak, native: current });
        const change = next / live - 1;
        const pct = (Math.abs(change) * 100).toFixed(1) + "%";
        if (next < w.min - 1e-9) {
            if (change > -0.0005 || next >= live * (1 - styleLane(style).down) - 1e-9) return "Below the set's tempo plan";
            return "Slower by " + pct;
        }
        if (next > w.max + 1e-9) return "Tempo jump of +" + pct;
        return "";
    }

    // The rules that no shortage of songs relaxes (Swift: FlowPolicy.bansTempo).
    const banned = reason => /^(Slower by|Half-time|Double-time|Outside the tempo lane|Tempo unknown)/.test(reason);

    // Speed up only as far as the playlist can follow. A live Techno set rode
    // to 139 BPM in a playlist that ends at 134, and nothing was left to play.
    // The tempo nearest `want` that three unplayed songs may follow, else the
    // one with the most; `again` lists songs that could be played once more.
    // Never below what the glide may do: 1 % under the live tempo.
    function reachable(style, want, native, live, { fresh = [], again = [], progress, start } = {}) {
        const songs = [fresh, again].map(list => (Array.isArray(list) ? list : []).filter(valid));
        if (!valid(want) || !valid(native) || !valid(live) || !songs[0].length && !songs[1].length) return want;
        const low = Math.max(live * 0.99, native * 0.96);
        // djay can ignore a press or two of the ride: 0.3 BPM of margin.
        const follow = (list, bpm) => list.filter(n => !banned(auditionReasonV2(style, native, n, { live: bpm + 0.3, progress, start }))).length;
        let best = want, most = -1;
        for (let bpm = Math.min(want, live * 1.04, native * 1.04); bpm > low - 1e-9; bpm -= 0.1) {
            const n = Math.min(3, follow(songs[0], bpm)) + Math.min(9, follow(songs[1], bpm)) / 10;
            if (n > most + 1e-9) { most = n; best = bpm; }
            if (n >= 3) break;
        }
        if (most > 0) return round1(best);
        // None can follow yet. Stay as near as allowed to the slower ones, so
        // that the next mix or the last resort can reach them.
        return songs.flat().some(n => n < live && n > live * 0.9) ? Math.min(want, Math.ceil(low * 10) / 10) : want;
    }

    // Preference inside the window: 1 at the ideal, falling off by
    // distance, slower songs cost double. 0 outside the window.
    function nextScore(style, current, next, opts = {}) {
        if (auditionReasonV2(style, current, next, { ...opts, requireKnown: true })) return 0;
        const live = opts.live === undefined ? current : opts.live;
        const w = laneWindow(style, opts.progress, live, { start: opts.start, peak: opts.peak, native: current });
        const off = (next - w.ideal) / w.ideal;
        return Math.max(0.01, 1 - Math.abs(off) * 15 - Math.max(0, -off) * 15);
    }

    // Prefer a modest lift. Start with room to climb, then level off near
    // the end. A valid but slower track should lose to a close uphill match.
    // Kept for the current planner; new code should use nextScore.
    function laneScore(current, next, progress = 0) {
        if (!inLane(current, next)) return 0;
        const p = Number.isFinite(progress) ? Math.max(0, Math.min(1, progress)) : 0;
        const lift = 0.005 + 0.005 * Math.sin(Math.PI * p);
        const change = next / current - 1;
        const cost = Math.abs(change - lift) * 12 + Math.max(0, -change) * 5;
        return Math.max(0.01, 1 - cost);
    }

    // The opener: the song whose BPM sits closest to the style's start
    // (ties go to the slower one, which leaves room to climb).
    function pickOpener(bpms, style) {
        const lane = styleLane(style);
        let best = -1;
        (bpms || []).forEach((b, i) => {
            if (!valid(b)) return;
            const d = Math.abs(b - lane.start), bd = best < 0 ? Infinity : Math.abs(bpms[best] - lane.start);
            if (d < bd - 1e-9 || (Math.abs(d - bd) < 1e-9 && b < bpms[best])) best = i;
        });
        return best;
    }

    // How the two decks meet. outBpm/inBpm are analysed BPM; outLive the
    // outgoing deck's playing BPM (defaults to outBpm).
    //   mode "none"  — already within 0.05 %;
    //   mode "sync"  — prepare (both meet, out lifts ≤ 0.4 %) then SYNC; the
    //                  incoming deck glides after the handoff;
    //   mode "match" — no SYNC: a faster incoming plays at its own tempo and
    //                  the live deck rides up to it; a slower one is lifted
    //                  to the live tempo. Nothing slows down.
    // Pitches are fractions rounded to djay's 0.1 % display.
    function syncPlan(outBpm, inBpm, { outLive = outBpm, inLive = inBpm, sync = true, style } = {}) {
        const live = outLive;
        const reason = auditionReasonV2(style, outBpm, inBpm, { live, inLive, requireKnown: true });
        if (!inLane(live, inBpm) || !inLane(outBpm, inBpm) || !inLane(live, inLive) || (style && reason))
            return { ok: false, reason: reason || "Outside the tempo lane", mode: "refuse" };
        const change = inBpm / live - 1;
        let outPitch, inPitch, mode;
        if (Math.abs(change) < 0.0005) {
            mode = "none"; outPitch = quantize(live / outBpm - 1); inPitch = quantize(live / inBpm - 1);
        } else if (sync) {
            mode = "sync";
            const preferred = live + Math.min(live * 0.004, Math.max(0, inBpm - live) / 2);
            const bpm = Math.min(Math.min(outBpm, inBpm) * 1.06, Math.max(Math.max(outBpm, inBpm) * 0.941, preferred));
            outPitch = quantize(bpm / outBpm - 1); inPitch = quantize(bpm / inBpm - 1);
        } else {
            mode = "match";
            if (inBpm >= live * 0.9995) { outPitch = quantize(inBpm / outBpm - 1); inPitch = 0; }
            else if (live / inBpm - 1 <= 0.06) { outPitch = quantize(live / outBpm - 1); inPitch = quantize(live / inBpm - 1); }
            else { outPitch = quantize(inBpm * 1.06 / outBpm - 1); inPitch = 0.06; }
        }
        const meetBpm = round1(inBpm * (1 + inPitch));
        const ride = Math.abs(outPitch - (live / outBpm - 1));
        if (!inLane(live, outBpm * (1 + outPitch)) || !inLane(live, inBpm * (1 + inPitch)))
            return { ok: false, reason: "Rounded pitch leaves the tempo lane", mode: "refuse" };
        return { ok: true, reason: "", mode, change, outPitch, inPitch, meetBpm, rideBeats: rideBeats(ride) };
    }

    // Beats an audible ride of this pitch change needs (0.25 %/beat, whole
    // bars, at least one bar). Mirrors TempoState.rideBeats.
    function rideBeats(change, atLeast = 4) {
        const need = Math.ceil(Math.abs(change) / 0.0025 - 1e-9);
        return Math.ceil(Math.max(atLeast, need, 4) / 4) * 4;
    }

    // Where the live deck settles after a handoff (pitch fraction). Mirrors
    // TempoState.glideHome: aim at the plan (or the song's own tempo +
    // manual offset), at most 1 % below and 4 % above the live tempo, and
    // within ±4 % of the song's own tempo.
    function glideTarget(native, live, { manual = 0, planned } = {}) {
        if (!valid(native) || !valid(live)) return 0;
        let bpm = valid(planned) ? planned : native * (1 + (Number.isFinite(manual) ? manual : 0));
        bpm = clamp(bpm, live * 0.99, live * 1.04);
        bpm = clamp(bpm, native * 0.96, native * 1.04);
        const lo = Math.ceil((live * 0.99 / native - 1) * 1000 - 1e-9) / 1000;
        const hi = Math.floor((live * 1.04 / native - 1) * 1000 + 1e-9) / 1000;
        return quantize(clamp(bpm / native - 1, lo, hi));
    }

    // ---------------------------------------------------------- builders
    function step(beat, action, deck, label, arg) {
        if (!Number.isFinite(beat) || !Number.isInteger(beat * 4)) throw new RangeError("Off-grid tempo step");
        return { beat, do: "tempo." + action, deck, label, arg };
    }

    // Add to a move with play at 'at' and pause before the glide. The
    // pre-roll is silent on the incoming side. Reserve five beats between SYNC and
    // readiness for a full AX redraw even at 250 BPM. No blocking at Play.
    // Without SYNC, tempo.match rides the live deck before the entry; pass
    // `change` (inBpm / liveBpm − 1, or syncPlan's rideBeats) to size it.
    // `glideBpm` (e.g. the next rampTarget) aims the exit glide at the plan.
    function overlap({ at = -32, beats = 32, sync = true, change, matchBeats, glideBpm, glideBeats = 64 } = {}) {
        if (typeof sync !== "boolean" || !Number.isInteger(beats) || beats < 32 || beats % 4) throw new RangeError("Allow at least eight bars");
        const steps = [];
        if (sync) {
            // The live deck rides at most 0.25 % per beat: give the meeting
            // enough beats for the actual gap before SYNC links the decks.
            const pb = Number.isFinite(change) ? rideBeats(change, 4) : 4;
            if (pb > 64) throw new RangeError("Tempo meeting too long");
            steps.push(step(at - pb - 8, "prepare", "mix", "Meet the tempo", { beats: pb }),
                       step(at - 6, "sync", "in", "Link beats", {}));
        } else {
            if (matchBeats !== undefined && (!Number.isInteger(matchBeats) || matchBeats < 4 || matchBeats % 4))
                throw new RangeError("Invalid match length");
            const mb = rideBeats(Number.isFinite(change) ? change : 0, matchBeats ?? (Number.isFinite(change) ? 16 : 32));
            if (mb > 128) throw new RangeError("Tempo match too long");
            steps.push(step(at - mb - 4, "match", "mix", "Ride the tempo", { beats: mb }));
        }
        steps.push(step(at - 1, "check", "mix", "Check tempo", { sync: +sync }),
                   step(at + Math.floor(beats / 8) * 4, "check", "mix", "Check the layer", { sync: +sync }),
                   ...glide({ at: at + beats, beats: glideBeats, bpm: glideBpm }));
        return steps;
    }

    function glide({ at = 0, beats = 64, bpm } = {}) {
        if (!Number.isFinite(beats) || beats < 8 || beats > 256 || beats % 4) throw new RangeError("Invalid glide length");
        if (bpm !== undefined && !valid(bpm)) throw new RangeError("Invalid glide tempo");
        return [step(at, "glide", "in", "Glide home", valid(bpm) ? { beats, bpm: round1(bpm) } : { beats })];
    }

    // Standalone solo adjustment, e.g. moving a paused deck into range. On
    // an audible deck Relay stretches the ride to ≥ 1 beat per 0.25 %.
    function ramp({ at = -32, deck = "in", to, beats = 16 } = {}) {
        if (!["in", "out"].includes(deck) || !Number.isFinite(to) || to <= -0.0595 || to > 0.06 ||
            !Number.isFinite(beats) || beats < 4 || beats > 256 || beats % 4) throw new RangeError("Invalid tempo ramp");
        return [step(at, "ramp", deck, "Ease tempo", { to, beats }),
                step(at + beats + 1, "check", deck, "Check tempo", {})];
    }

    // Release SYNC on one deck without a jump (never while both play).
    function unsync({ at = 0, deck = "in" } = {}) {
        if (!["in", "out"].includes(deck)) throw new RangeError("Invalid deck");
        return [step(at, "unsync", deck, "Release sync", {})];
    }

    // Key Lock on for both decks (Relay restores what it switched on).
    function lock({ at = -32 } = {}) {
        return [step(at, "lock", "mix", "Key lock", {})];
    }

    const api = {
        inLane, laneScore, styleLane, rampTarget, laneWindow, gridRelation, auditionReasonV2, reachable, nextScore,
        pickOpener, syncPlan, rideBeats, glideTarget, overlap, glide, ramp, unsync, lock, LANES
    };
    T.tempo = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
