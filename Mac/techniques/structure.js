"use strict";
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const clean = name => String(name || "").toLowerCase().replace(/[-_]+/g, " ").trim();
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
            const rule = roles.find(([key]) => key === kind);
            sections.push({ index, name: s.name, role: kind, bars: s.bars, start, end,
                vocal: vocalRisk(s.name), energy: rule ? rule[2] : null });
            start = end;
        }
        return sections;
    }

    const drops = map => profile(map).filter(s => s.role === "drop");
    const breakdowns = map => profile(map).filter(s => s.role === "break");
    const vocalSections = map => profile(map).filter(s => ["labelled", "possible"].includes(s.vocal));
    // Half-open bar intervals. A vocal ending exactly at the swap won't
    // collide with one that begins on the incoming downbeat.
    function vocalClash(outMap, outBar, inMap, inBar, bars) {
        if (![outBar, inBar, bars].every(Number.isFinite) || bars <= 0) return false;
        const incoming = vocalSections(inMap);
        return vocalSections(outMap).some(a => incoming.some(b =>
            Math.max(0, a.start - outBar, b.start - inBar) < Math.min(bars, a.end - outBar, b.end - inBar)));
    }

    const api = { role, vocalRisk, profile, drops, breakdowns, vocalSections, vocalClash };
    T.structure = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
