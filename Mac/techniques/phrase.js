"use strict";
// All bar numbers are relative to the first musical downbeat. Keep the
// original section indices so a plan can be cued with djay's phrase jumps.
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const lengths = [8, 16, 32];
    const nonnegative = n => Number.isFinite(n) && n >= 0;
    const line = bar => Number.isSafeInteger(bar) && bar % 8 === 0;

    // A combined "Break / Drop" label cannot authorize a slam.
    function role(name) {
        const base = name.toLowerCase().replace(/\s*#?\d+$/, "").trim();
        if (base === "drop") return "drop";
        if (/^build(?:[ -]?up)?$/.test(base)) return "build";
        if (["peak", "chorus", "hook"].includes(base)) return "peak";
        if (["break", "breakdown"].includes(base)) return "break";
        if (["intro", "groove", "drum", "drums", "instrumental", "percussion"].includes(base)) return "groove";
        return "unknown";
    }

    function sections(map) {
        if (!Array.isArray(map)) return [];
        const result = [];
        let start = 0;
        for (const [index, s] of map.entries()) {
            const name = typeof s?.name === "string" ? s.name.trim() : "";
            if (/^trim$/i.test(name)) {
                if (result.length) break;
                continue;
            }
            // No rounding or skipping holes. One bad length shifts every
            // downbeat beyond it, even if the next section has a known name.
            if (!Number.isSafeInteger(s?.bars) || s.bars < 1 || !Number.isSafeInteger(start + s.bars)) break;
            result.push({ index, name, role: role(name), start, end: start + s.bars });
            start += s.bars;
        }
        return result;
    }

    // ctx has the same shape as Planner.planHandoff. A restriction (section
    // index, loop, lead) is binding, never silently replaced by another cue.
    function candidates(ctx, options = {}) {
        const out = ctx?.out, inc = ctx?.in, window = ctx?.window || {};
        const a = sections(out?.map), b = sections(inc?.map);
        const current = a.find(s => s.index === out?.index);
        if (!current || !b.length || !nonnegative(out.barsLeft) || out.barsLeft > current.end - current.start) return [];
        // The tempo module owns the style-specific lane. Reject a known
        // out-of-lane pair here too, even if asked for a drop cut.
        if (Number.isFinite(out.bpm) && out.bpm > 0 && Number.isFinite(inc.bpm) && inc.bpm > 0 &&
            (inc.bpm <= 0.94 * out.bpm || inc.bpm > 1.06 * out.bpm)) return [];
        const { boundary, entry, lead, tail = 0, prepBars = 3, preRollBeats = 0,
            delaySeconds = 0, dropCut = false, loop = null } = options;
        const { min = 0, max = 96, target = (min + max) / 2 } = window;
        if (![min, max, target, prepBars, preRollBeats, delaySeconds, tail].every(nonnegative) || min > max) return [];
        if (delaySeconds && !(Number.isFinite(out.bpm) && out.bpm > 0)) return [];
        const prep = prepBars + preRollBeats / 4 + (delaySeconds ? delaySeconds * out.bpm / 240 : 0);
        if (typeof dropCut !== "boolean") return [];
        if (dropCut && (ctx.caps?.drops === false || loop || (lead !== undefined && lead !== 0))) return [];
        if (loop && (ctx.caps?.loops === false || ![4, 8, 16].includes(loop.bars) ||
            !Number.isSafeInteger(loop.passes) || loop.passes < 2)) return [];
        const repeated = loop ? loop.bars * (loop.passes - 1) : 0;
        const choices = dropCut ? [0] : lengths.filter(n => lead === undefined || n === lead);
        const now = current.end - out.barsLeft, plans = [];
        const preferred = /hypnotic/.test(ctx.style) ? 32 : 16;
        for (let i = 0; i + 1 < a.length; i++) {
            const from = a[i], to = a[i + 1], outBar = from.end, bars = outBar - now;
            if (boundary !== undefined && boundary !== from.index) continue;
            if (!line(outBar) || bars < min || bars > max || a[a.length - 1].end - outBar < tail + 1) continue;
            if (dropCut && !["build", "peak", "drop"].includes(from.role)) continue;
            for (const cue of b) {
                if (entry !== undefined && entry !== cue.index) continue;
                if (ctx.caps?.drops === false && cue !== b[0]) continue;
                if (!line(cue.start) || (dropCut && cue.role !== "drop")) continue;
                if (loop && (cue.end - cue.start < loop.bars || cue.role !== "groove")) continue;
                for (const n of choices) {
                    const keyOffset = n - repeated, inBar = cue.start + keyOffset;
                    if (bars < prep + n || (loop && keyOffset < loop.bars) || !line(inBar)) continue;
                    if (b[b.length - 1].end - inBar < tail + 4) continue;
                    const landing = b.find(s => s.start === inBar);
                    // A phrase inside one long groove is valid. Avoid a
                    // mid-section landing after crossing an unrelated section.
                    if (!landing && !(cue.role === "groove" && inBar < cue.end)) continue;
                    const drop = landing?.role === "drop";
                    let score = (landing ? 2 : 0) + (n === preferred ? 1 : 0);
                    if (drop && ["build", "break", "peak", "drop"].includes(from.role)) score += 3;
                    if (drop && to.role === "drop") score += 1;
                    if (cue.role === "groove" && n >= 16) score += 1;
                    score -= Math.abs(bars - target) / 8 + cue.start / 64;
                    plans.push({ boundary: from.index, bars, entry: cue.index, entryName: cue.name,
                        lead: n, keyOffset, outBar, inBar, exitFrom: from.name, exitTo: to.name,
                        landing: landing?.index ?? null, score });
                }
            }
        }
        return plans.sort((x, y) => y.score - x.score || x.bars - y.bars || x.entry - y.entry);
    }

    function alignEntry(ctx, options) { return candidates(ctx, options)[0] || null; }

    function check({ at = -4 } = {}) {
        if (!Number.isSafeInteger(at * 4) || !Number.isFinite(at)) return [];
        return [{ beat: at, do: "phrase.check", deck: "mix", label: "Check beat alignment", lead: 0 }];
    }

    const api = { alignEntry, candidates, check };
    T.phrase = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
