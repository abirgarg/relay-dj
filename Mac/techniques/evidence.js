"use strict";
// Schema 2 ties each transition to the load before it and the clock sample
// after it. A shortcut sent or a planned curve alone cannot prove playback.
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
    function path(h) {
        if (!Array.isArray(h.paths) || !h.paths.length) return false;
        const all = [];
        for (const p of h.paths) {
            if (!Array.isArray(p) || !p.length || !p.every(x => time(x) && x <= 1)) return false;
            if (all.length && Math.abs(p[0] - all[all.length - 1]) > 0.025) return false;
            all.push(...p);
        }
        if (all[0] > 0.01 || all[all.length - 1] < 0.99) return false;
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
            r.bothDecksReadySeconds < c.capturedSeconds || !pair(r.openingSectionCounts) ||
            !r.openingSectionCounts.every(n => Number.isInteger(n) && n > 0)) return false;
        return (r.adoptedDeck || r.loads.some(l => l.deck === first && l.capturedSeconds <= r.timeToMusicSeconds)) &&
            r.loads.some(l => l.deck === 3 - first && l.capturedSeconds <= r.bothDecksReadySeconds);
    }
    function sequence(r) {
        let prior = r.clocks[0];
        if (!deck(prior.live)) return false;
        if (!r.adoptedDeck && !r.loads.some(l => l.deck === prior.live && l.capturedSeconds <= prior.capturedSeconds)) return false;
        let lastPaused = -1, lastMove = "";
        for (const h of r.handoffs) {
            if (!h || h.from !== prior.live || h.to !== 3 - prior.live || !h.move || h.move === lastMove ||
                h.incomingPlaying !== true || h.outgoingPaused !== true || !path(h) ||
                ![h.incomingStartSeconds, h.keySeconds, h.outgoingPauseSeconds].every(time) ||
                h.incomingStartSeconds < prior.capturedSeconds || h.outgoingPauseSeconds < h.incomingStartSeconds ||
                h.keySeconds < prior.capturedSeconds || h.keySeconds > h.outgoingPauseSeconds + 0.3) return false;
            const previousLoads = r.loads.filter(l => l.capturedSeconds <= h.incomingStartSeconds);
            if (previousLoads.length !== h.loadCount || !previousLoads.some(l =>
                l.deck === h.to && l.capturedSeconds > lastPaused)) return false;
            const next = r.clocks.find(c => c.capturedSeconds >= h.outgoingPauseSeconds);
            if (!next || next.live !== h.to || next.before.some(x => x < 0)) return false;
            lastPaused = next.capturedSeconds;
            lastMove = h.move;
            prior = next;
        }
        return true;
    }
    function verdict(r) {
        if (!r || r.schemaVersion !== 2 || r.completed !== true || r.failure) return "FAILED";
        if (!timeline(r) || !r.loads.length) return "INCONCLUSIVE";
        const h = r.handoffs;
        if (r.kind === "startup") {
            if (r.adoptedDeck || h.length || !r.finalPaused || !opening(r) || r.timeToMusicSeconds > 15 ||
                !r.hiddenWindow || !r.background || r.clocks.length < 2) return "INCONCLUSIVE";
        } else if (r.kind === "set" || r.kind === "handoff") {
            if (h.some(m => !m || m.incomingPlaying !== true || m.outgoingPaused !== true)) return "FAILED";
            // A set has to demonstrate reuse of the outgoing deck too.
            if (h.length < 2 || !sequence(r)) return "INCONCLUSIVE";
            if (r.kind === "set" && !opening(r)) return "INCONCLUSIVE";
            if (r.kind === "handoff" && (h.length !== 2 || !r.finalPaused ||
                r.clocks.map(c => c.live).join(",") !== "1,2,2,1,0" || h.some(m => m.designedDrop))) return "INCONCLUSIVE";
        } else if (r.kind === "extras") {
            if (!r.finalPaused || r.loads.length < 2 || !Array.isArray(r.checks) || !r.checks.length ||
                !r.checks.every(x => x && x.result === "verified") || !r.features.length) return "INCONCLUSIVE";
            if (h.length && !sequence(r)) return "INCONCLUSIVE";
        } else return "FAILED";
        return r.assisted ? "ASSISTED" : "PASS";
    }
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    T.evidence = { verdict, clock, path };
    if (typeof module !== "undefined") module.exports = T.evidence;
})(globalThis);
