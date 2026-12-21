"use strict";
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const clean = name => String(name || "").toLowerCase().replace(/[-_]+/g, " ").trim();
    // Order matters: the first match wins. Energy is a role estimate from
    // djay's label (0 … 1), never a measured level. `SectionRole` in
    // Mac/Aspects/Structure.swift mirrors this table; a test keeps them equal.
    const roles = [
        ["trim", /\btrim\b/, 0],
        ["build", /\b(build(?:up)?|pre ?chorus|rise|riser)\b/, 0.68],
        ["break", /\b(break(?:down)?|bridge|interlude)\b/, 0.28],
        ["drop", /\b(drop|climax)\b/, 1],
        ["intro", /\b(intro|opening)\b/, 0.38],
        ["outro", /\b(outro|ending)\b/, 0.3],
        ["hook", /\b(chorus|hook|refrain)\b/, 0.85],
        ["verse", /\b(verse|rap|vocals?)\b/, 0.56],
        ["groove", /\b(groove|instrumental|main|drums?)\b/, 0.76]
    ];
    const energyOf = Object.fromEntries(roles.map(([key, , energy]) => [key, energy]));
    const role = name => (roles.find(([, pattern]) => pattern.test(clean(name))) || ["unknown"])[0];

    // Labels hint at vocals. A groove or a breakdown does not prove an
    // instrumental, and a chorus can be a synth lead.
    function vocalRisk(name) {
        const n = clean(name);
        if (/\b(instrumental|no vocals?|non ?vocal|trim)\b/.test(n)) return "low";
        if (/\b(vocals?|rap|acapella|a cappella)\b/.test(n)) return "labelled";
        if (/\b(verse|chorus|hook|refrain|prechorus|postchorus)\b/.test(n)) return "possible";
        return "unknown";
    }
    const likely = risk => risk === "labelled" || risk === "possible";

    // Preserve the raw indices used by cueSection. An incomplete map is
    // a prefix. Never infer any boundary past an invalid count.
    function profile(map) {
        const sections = [];
        let start = 0;
        if (!Array.isArray(map)) return sections;
        for (const [index, s] of map.entries()) {
            if (!s || typeof s.name !== "string" || !s.name.trim()) break;
            const kind = role(s.name);
            if (kind === "trim") {
                if (sections.length) break;
                continue;
            }
            if (!Number.isInteger(s.bars) || s.bars <= 0 || s.bars > 4096) break;
            const end = start + s.bars;
            const vocal = vocalRisk(s.name);
            const energy = kind in energyOf ? energyOf[kind] : null;
            sections.push({ index, name: s.name, role: kind, bars: s.bars, start, end,
                vocal, likelyVocal: likely(vocal), energy,
                // A build rises through its length; everything else is flat.
                energyIn: kind === "build" ? 0.4 : energy, energyOut: kind === "build" ? 1 : energy });
            start = end;
        }
        return sections;
    }

    // A map is complete only when djay's closing Trim was reached after at
    // least one real section. Anything else is a prefix: its last section
    // may continue and nothing is known after it.
    function complete(map) {
        if (!Array.isArray(map)) return false;
        const p = profile(map);
        if (!p.length) return false;
        const last = p[p.length - 1].index + 1;
        const after = map[last];
        return last === map.length - 1 && !!after && typeof after.name === "string" &&
            role(after.name) === "trim" && Number.isInteger(after.bars) && after.bars >= 0 && after.bars <= 4096;
    }

    const drops = map => profile(map).filter(s => s.role === "drop");
    const breakdowns = map => profile(map).filter(s => s.role === "break");
    const vocalSections = map => profile(map).filter(s => s.likelyVocal);

    // Section containing song bar `bar` (bar 0 = first downbeat after Trim).
    function sectionAt(map, bar) {
        if (!Number.isFinite(bar)) return null;
        return profile(map).find(s => s.start <= bar && bar < s.end) || null;
    }
    function energyAt(map, bar) {
        const s = sectionAt(map, bar);
        if (!s || s.energy === null) return null;
        return s.energyIn + (s.energyOut - s.energyIn) * (bar - s.start) / s.bars;
    }

    // The next explicit drop starting at or after `from`. Prefers one that a
    // build or breakdown sets up (the tension a festival drop needs); a
    // chorus alone never counts. `minBars` skips one-bar stabs labelled drop.
    function findDrop(map, opts) {
        const { from = 0, minBars = 4, setUp = false } = opts || {};
        const p = profile(map);
        const candidates = p.map((s, i) => ({ ...s, before: i > 0 ? p[i - 1].role : null }))
            .filter(s => s.role === "drop" && s.start >= from && s.bars >= minBars);
        const primed = candidates.find(s => s.before === "build" || s.before === "break");
        if (primed) return primed;
        return setUp ? null : candidates[0] || null;
    }

    // The next breakdown at or after `from` that lasts at least `minBars`.
    // `instrumental` excludes breakdowns labelled or likely to carry vocals.
    function findBreakdown(map, opts) {
        const { from = 0, minBars = 8, instrumental = false } = opts || {};
        return profile(map).find(s => s.role === "break" && s.start >= from && s.bars >= minBars &&
            !(instrumental && s.likelyVocal)) || null;
    }

    // Low-energy, non-vocal roles a DJ can lay under or over another song.
    const layerable = new Set(["intro", "outro", "groove", "break", "build"]);
    const mixable = s => layerable.has(s.role) && !s.likelyVocal;
    const phraseFloor = bars => bars - bars % 8;

    // The run of layerable sections from bar 0. `bars` is the usable,
    // phrase-rounded (multiple of 8) length; null when shorter than minBars.
    // A build counts only after an intro or groove and ends the run.
    function mixableIntro(map, opts) {
        const { minBars = 8 } = opts || {};
        const run = [];
        for (const s of profile(map)) {
            if (!mixable(s) || (s.role === "build" && !run.length)) break;
            run.push(s);
            if (s.role === "build") break;
        }
        const bars = phraseFloor(run.length ? run[run.length - 1].end : 0);
        if (!bars || bars < minBars) return null;
        return { start: 0, end: bars, bars, sections: run.filter(s => s.start < bars).map(s => s.index),
            endsInBuild: run.some(s => s.role === "build" && s.start < bars) };
    }

    // The trailing run of layerable sections, only on a complete map: a
    // prefix says nothing about how the song ends. `start` is phrase-aligned
    // from the song's end, so the exit lands on the closing boundary.
    function mixableOutro(map, opts) {
        const { minBars = 8 } = opts || {};
        if (!complete(map)) return null;
        const p = profile(map);
        const run = [];
        for (let i = p.length - 1; i >= 0; i--) {
            if (!mixable(p[i]) || p[i].role === "build") break;
            run.unshift(p[i]);
        }
        if (!run.length) return null;
        const end = p[p.length - 1].end;
        const bars = phraseFloor(end - run[0].start);
        if (!bars || bars < minBars) return null;
        return { start: end - bars, end, bars, sections: run.filter(s => s.end > end - bars).map(s => s.index) };
    }

    // Half-open bar intervals. A vocal ending exactly at the swap won't
    // collide with one that begins on the incoming downbeat.
    function vocalClash(outMap, outBar, inMap, inBar, bars) {
        if (![outBar, inBar, bars].every(Number.isFinite) || bars <= 0) return false;
        const incoming = vocalSections(inMap);
        return vocalSections(outMap).some(a => incoming.some(b =>
            Math.max(0, a.start - outBar, b.start - inBar) < Math.min(bars, a.end - outBar, b.end - inBar)));
    }

    // One object a planner can log or score: counts, bars and role letters,
    // never song names.
    const letter = { intro: "I", build: "B", break: "K", drop: "D", hook: "H", verse: "V", groove: "G", outro: "O", unknown: "?" };
    function structureSummary(map) {
        const p = profile(map);
        const brk = findBreakdown(map, { minBars: 1 });
        const intro = mixableIntro(map, { minBars: 1 });
        const outro = mixableOutro(map, { minBars: 1 });
        const known = p.filter(s => s.energy !== null);
        const knownBars = known.reduce((n, s) => n + s.bars, 0);
        const weighted = known.reduce((sum, s) => sum + s.bars * (s.energyIn + s.energyOut) / 2, 0);
        return {
            sections: p.length,
            bars: p.length ? p[p.length - 1].end : 0,
            complete: complete(map),
            drops: p.filter(s => s.role === "drop").length,
            firstDrop: p.find(s => s.role === "drop")?.start ?? null,
            breakdowns: p.filter(s => s.role === "break").length,
            firstBreakdown: brk ? brk.start : null,
            vocalBars: p.filter(s => s.likelyVocal).reduce((n, s) => n + s.bars, 0),
            introBars: intro ? intro.bars : 0,
            outroBars: outro ? outro.bars : 0,
            energy: knownBars ? Math.round(100 * weighted / knownBars) / 100 : null,
            shape: p.map(s => letter[s.role] + s.bars).join(" ")
        };
    }

    const api = { role, roles: roles.map(([key, , energy]) => [key, energy]), vocalRisk, profile, complete,
        drops, breakdowns, vocalSections, sectionAt, energyAt, findDrop, findBreakdown,
        mixableIntro, mixableOutro, vocalClash, structureSummary };
    T.structure = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
