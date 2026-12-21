"use strict";
// Schema 2 ties each transition to the load before it and the clock sample
// after it. Schema 3 additionally requires incoming motion before Pause,
// measured lane timing and the full duration of a timed set.
(function (root) {
    const pair = a => Array.isArray(a) && a.length === 2;
    const time = n => Number.isFinite(n) && n >= 0;
    const deck = d => d === 1 || d === 2;
    function clock(c) {
        if (!c || !(c.live === 0 || deck(c.live)) || !time(c.capturedSeconds) ||
            ![c.playing, c.moving, c.before, c.after].every(pair)) return false;
        return [0, 1].every(i => {
            const active = i === c.live - 1;
            if (c.playing[i] !== active || c.moving[i] !== active) return false;
            const start = c.before[i], end = c.after[i];
            // -1 marks an empty deck only on the opening clock sample.
            if (!active && c.live && start === -1 && end === -1) return true;
            if (!time(start) || !time(end)) return false;
            return active ? start - end >= 0.9 : Math.abs(start - end) < 0.9;
        });
    }
    // Stabs are deliberate departures from centre and returns to centre.
    // Match the number, direction and readbacks, never just the action name.
    function stab(p, step) {
        if (!step || !step.arg || !step.options) return false;
        const cuts = step.arg.beats / step.arg.every;
        const side = step.options.gate === "in" ? 0 : step.options.gate === "out" ? 1 : NaN;
        return Number.isInteger(cuts) && cuts >= 1 && cuts <= 32 && p.length === 2 * cuts + 1 &&
            p.every((v, i) => Math.abs(v - (i % 2 ? side : 0.5)) < 0.011);
    }
    function path(h, strict = true) {
        if (!Array.isArray(h.paths) || !h.paths.length) return false;
        const all = [];
        const schedule = Array.isArray(h.schedule) ? h.schedule : [];
        const stabs = schedule.filter(s => s && s.do === "xf.stab");
        for (const p of h.paths) {
            if (!Array.isArray(p) || !p.length || !p.every(x => time(x) && x <= 1)) return false;
            if (all.length && Math.abs(p[0] - all[all.length - 1]) > 0.025) return false;
            if (strict) {
                if (stab(p, stabs[0])) { stabs.shift(); continue; }
                // Swift records both directions relative to the incoming side.
                // Reject a reversal even if it ends on the correct deck.
                if (p.length < 2 || p[0] >= p[p.length - 1] || p.some((v, i) => i && v < p[i - 1])) return false;
                if (all.length && p[0] < all[all.length - 1] - 0.011) return false;
            }
            for (const v of p) all.push(v);
        }
        if (!all.length || all[0] > 0.01 || all[all.length - 1] < 0.99) return false;
        if (strict) {
            if (h.designedDrop === true && schedule.some(s => s && s.do === "xf.slam" && s.beat === 0)) return true;
            // Two different intermediate 2% steps, not repeated centre samples.
            const first = all.find(v => v > 0.08 && v < 0.92);
            return all.some(v => v < 0.92 && v - first >= 0.019);
        }
        return h.designedDrop === true || new Set(all.filter(v => v > 0.08 && v < 0.92)).size >= 2;
    }
    function syncOK(r) {
        if (r.syncBefore === undefined && r.syncAfter === undefined) return true;
        if (!pair(r.syncBefore) || !pair(r.syncAfter)) return false;
        return r.syncBefore.every((v, i) => typeof v === "boolean" && typeof r.syncAfter[i] === "boolean" &&
            (v === r.syncAfter[i] || (!r.finalPaused && r.clocks[r.clocks.length - 1].live === i + 1 &&
                Array.isArray(r.syncKept) && r.syncKept.includes(i + 1))));
    }
    function timeline(r) {
        if (![r.loads, r.clocks, r.handoffs, r.features].every(Array.isArray)) return false;
        if (!r.clocks.length || !r.clocks.every(clock) ||
            r.clocks.some((c, i) => i && c.capturedSeconds <= r.clocks[i - 1].capturedSeconds)) return false;
        if (!r.loads.every((l,i) => l && deck(l.deck) && l.titleMatched === true && l.paused === true &&
            l.atStart === true && time(l.capturedSeconds) && (!i || l.capturedSeconds > r.loads[i-1].capturedSeconds))) return false;
        if (r.finalPaused !== (r.clocks[r.clocks.length - 1].live === 0)) return false;
        if (!syncOK(r) || !r.lanes || r.lanes.failed !== 0) return false;
        return !r.features.some(f => !f || typeof f.outcome !== "string" || /fail|unverified|mismatch/i.test(f.outcome));
    }
    function opening(r) {
        const c = r.clocks[0], first = r.adoptedDeck || 1;
        if (!deck(first) || c.live !== first || !time(r.timeToMusicSeconds) || !time(r.bothDecksReadySeconds) ||
            (r.schemaVersion === 2 && r.bothDecksReadySeconds < c.capturedSeconds) || !pair(r.openingSectionCounts) ||
            !r.openingSectionCounts.every(n => Number.isInteger(n) && n > 0)) return false;
        return (r.adoptedDeck || r.loads.some(l => l.deck === first && l.capturedSeconds <= r.timeToMusicSeconds)) &&
            r.loads.some(l => l.deck === 3 - first && l.capturedSeconds <= r.bothDecksReadySeconds);
    }
    function motion(h) {
        return [h.incomingClockBefore, h.incomingClockAfter, h.incomingMotionSeconds].every(v => time(v) && v > 0) &&
            h.incomingClockBefore - h.incomingClockAfter >= 0.9 &&
            h.incomingStartSeconds < h.incomingMotionSeconds && h.incomingMotionSeconds <= h.outgoingPauseSeconds;
    }
    function sequence(r) {
        const strict = r.schemaVersion === 3;
        let loaded = 0, clockIndex = 1;
        let prior = r.clocks[0];
        if (!deck(prior.live)) return false;
        if (!r.adoptedDeck && !r.loads.some(l => l.deck === prior.live && l.capturedSeconds <= prior.capturedSeconds)) return false;
        let lastPaused = -1, lastMove = "";
        for (const h of r.handoffs) {
            if (!h || h.from !== prior.live || h.to !== 3 - prior.live || !h.move || h.move === lastMove ||
                h.incomingPlaying !== true || h.outgoingPaused !== true || !path(h, strict) || (strict && !motion(h)) ||
                ![h.incomingStartSeconds, h.keySeconds, h.outgoingPauseSeconds].every(time) ||
                h.incomingStartSeconds < prior.capturedSeconds || h.outgoingPauseSeconds < h.incomingStartSeconds ||
                h.keySeconds < prior.capturedSeconds || h.keySeconds > h.outgoingPauseSeconds + 0.3) return false;
            const previousLoads = r.loads.filter(l => l.capturedSeconds <= h.incomingStartSeconds);
            if (previousLoads.length !== h.loadCount || !previousLoads.some(l =>
                l.deck === h.to && l.capturedSeconds > lastPaused)) return false;
            const next = r.clocks.find(c => c.capturedSeconds >= h.outgoingPauseSeconds);
            if (!next || next.live !== h.to || next.before.some(x => x < 0)) return false;
            if (strict) {
                // Consume every load and every clock in order. Auditions are
                // allowed only on the masked side after the previous handoff.
                if (next !== r.clocks[clockIndex++] || next.capturedSeconds <= h.outgoingPauseSeconds) return false;
                const batch = previousLoads.slice(loaded);
                if (!batch.length || batch.some(l => l.capturedSeconds >= h.incomingStartSeconds)) return false;
                if (!loaded) {
                    const ready = r.kind === "handoff" ? prior.capturedSeconds : r.bothDecksReadySeconds;
                    if (ready >= h.incomingStartSeconds || batch.some(l => l.capturedSeconds > ready)) return false;
                } else {
                    if (batch.some(l => l.deck !== h.to || l.capturedSeconds <= lastPaused)) return false;
                    if (r.kind === "handoff" && batch.some(l => l.capturedSeconds >= prior.capturedSeconds)) return false;
                }
                loaded = h.loadCount;
            }
            lastPaused = next.capturedSeconds;
            lastMove = h.move;
            prior = next;
            // Only the playback check takes another live clock after the reload.
            if (strict && r.kind === "handoff" && clockIndex === 2) {
                prior = r.clocks[clockIndex++];
                if (!prior || prior.live !== h.to) return false;
            }
        }
        if (!strict) return true;
        if (loaded !== r.loads.length) return false;
        if (r.kind === "handoff") return clockIndex === r.clocks.length - 1;
        const final = r.clocks[clockIndex++];
        return final && final.live === prior.live && clockIndex === r.clocks.length - Number(r.finalPaused) &&
            time(r.requestedSeconds) && r.requestedSeconds > 0 &&
            final.capturedSeconds >= r.musicStartSeconds + r.requestedSeconds && final.capturedSeconds <= r.musicEndSeconds;
    }
    function ticks(r) {
        // Only the active-ramp histogram measures this. Wake lateness measures
        // a different interval. Bins are rounded to 0.1 ms, max is not.
        const t = r.tickJitterMs;
        return t && Number.isSafeInteger(r.lanes.finished) && r.lanes.finished > 0 &&
            Number.isSafeInteger(t.samples) && t.samples > 0 &&
            [t.p50, t.p90, t.p99, t.max].every(v => time(v) && v >= 1) &&
            t.p50 <= t.p90 && t.p90 <= t.p99 && t.p99 <= t.max + 0.05 &&
            (t.samples >= 100 || t.max <= t.p99 + 0.05) &&
            (r.kind !== "set" || t.p99 < 15);
    }
    function effects(r) {
        // Swift reports unavailable assignments directly in features, outside
        // the list of attempted checks. Discovery alone cannot verify a ride.
        if (!pair(r.songFXCapabilities)) return false;
        return [1, 2].every(d => {
            const caps = r.songFXCapabilities[d - 1];
            function observed(steps) {
                let index = 0;
                return r.features.some(f => {
                    const [control, outcome] = steps[index];
                    if (f.deck === d && f.control === control && f.outcome === outcome) index++;
                    return index === steps.length;
                });
            }
            return caps && ["echo", "flanger", "gate"].every(name => observed([[name, "on"], [name, "restored"]])) &&
                ["Gate", "Echo", "Reverb"].every(name => {
                    const key = "fxtab." + name.toLowerCase();
                    return caps["songFX" + name] === true && observed([
                        [key, "on"], [key + ".wetDry", "two steps confirmed"], [key + ".parameter", "two steps confirmed"],
                        [key, "off"], [key, "assignment, switch, beat and levels restored"]
                    ]);
                });
        });
    }
    function proof(r) {
        const first = r.clocks[0], last = r.clocks[r.clocks.length - 1];
        if (!time(r.elapsedSeconds) || last.capturedSeconds > r.elapsedSeconds ||
            r.loads.some(l => l.capturedSeconds >= last.capturedSeconds) ||
            r.clocks.some((c, i) => c.before.some((v, j) => v < 0 && (i || r.loads.some(l =>
                l.deck === j + 1 && l.capturedSeconds <= c.capturedSeconds)))) ||
            r.fadersRestored !== true || r.jumpSizeUnrestored !== 0 || typeof r.assisted !== "boolean" ||
            r.features.some(f => /restore pending|cleanup deferred|operator changed|unconfirmed|not confirmed/i.test(f.outcome))) return false;
        if (r.kind !== "startup" && !ticks(r)) return false;
        if (r.kind === "extras") {
            return !r.handoffs.length && r.clocks.length === 1 && r.loads.some(l => l.deck === 1) &&
                r.loads.some(l => l.deck === 2) && effects(r);
        }
        if (r.kind === "handoff") return !r.adoptedDeck;
        if (![r.musicStartSeconds, r.confirmedMotionSeconds, r.musicEndSeconds].every(time) ||
            r.musicStartSeconds > first.capturedSeconds || first.capturedSeconds > r.confirmedMotionSeconds ||
            r.confirmedMotionSeconds > r.musicEndSeconds || r.bothDecksReadySeconds > r.musicEndSeconds ||
            r.musicEndSeconds > r.elapsedSeconds || (r.finalPaused && r.musicEndSeconds >= last.capturedSeconds)) return false;
        if (r.adoptedDeck ? r.timeToMusicSeconds !== 0 : r.timeToMusicSeconds !== r.musicStartSeconds) return false;
        if (r.loads.some(l => l.deck === first.live && l.capturedSeconds > r.musicStartSeconds &&
            l.capturedSeconds <= r.bothDecksReadySeconds)) return false;
        if (r.bothDecksReadySeconds < first.capturedSeconds &&
            r.loads.some(l => l.capturedSeconds > r.musicStartSeconds && l.capturedSeconds <= r.bothDecksReadySeconds)) return false;
        if (r.kind === "startup") return r.clocks.length === 2 && r.bothDecksReadySeconds <= 15 &&
            r.loads.every(l => l.capturedSeconds <= r.bothDecksReadySeconds);
        // Only operator sessions can adopt a deck or leave the final song playing.
        return !r.runID || (r.finalPaused && !r.adoptedDeck);
    }
    function verdict(r) {
        if (!r || ![2, 3].includes(r.schemaVersion) || r.completed !== true || r.failure) return "FAILED";
        if (!timeline(r) || !r.loads.length || (r.schemaVersion === 3 && !proof(r))) return "INCONCLUSIVE";
        const h = r.handoffs;
        if (r.kind === "startup") {
            if (r.adoptedDeck || h.length || !r.finalPaused || !opening(r) || r.timeToMusicSeconds > 15 ||
                r.hiddenWindow !== true || r.background !== true || r.clocks.length < 2) return "INCONCLUSIVE";
        } else if (r.kind === "set" || r.kind === "handoff") {
            if (h.some(m => !m || m.incomingPlaying !== true || m.outgoingPaused !== true)) return "FAILED";
            // A set has to demonstrate reuse of the outgoing deck too.
            if (h.length < 2 || !sequence(r)) return "INCONCLUSIVE";
            if (r.kind === "set" && !opening(r)) return "INCONCLUSIVE";
            if (r.kind === "handoff" && (h.length !== 2 || !r.finalPaused ||
                r.clocks.map(c => c.live).join(",") !== "1,2,2,1,0" || h.some(m => m.designedDrop))) return "INCONCLUSIVE";
        } else if (r.kind === "extras") {
            if (!r.finalPaused || r.loads.length < 2 || !Array.isArray(r.checks) || !r.checks.length ||
                !r.checks.every(x => x && x.result === "verified") || !r.features.length ||
                r.features.some(f => /skipped|unavailable|locked|not free/i.test(f.outcome))) return "INCONCLUSIVE";
            if (h.length && !sequence(r)) return "INCONCLUSIVE";
        } else return "FAILED";
        return r.assisted ? "ASSISTED" : "PASS";
    }
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    T.evidence = { verdict, clock, path };
    if (typeof module !== "undefined") module.exports = T.evidence;
})(globalThis);
