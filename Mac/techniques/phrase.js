"use strict";
// Beats and phrasing (part 5). Pure functions only: nothing here touches djay.
// All bar numbers are relative to the first musical downbeat (after djay's
// leading Trim). Keep the original section indices so a plan can be cued
// with djay's phrase jumps.
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const UNIT = 8;                       // a phrase line: every 8 bars
    const nonnegative = n => Number.isFinite(n) && n >= 0;
    const onLine = (bar, unit = UNIT) => Number.isSafeInteger(bar) && bar % unit === 0;
    const quarter = beat => Number.isFinite(beat) && Number.isSafeInteger(beat * 4);

    // A combined "Break / Drop" label cannot authorize a slam.
    function role(name) {
        const base = String(name ?? "").toLowerCase().replace(/\s*#?\d+$/, "").trim();
        if (base === "drop") return "drop";
        if (/^build(?:[ -]?up)?$/.test(base)) return "build";
        if (["peak", "chorus", "hook"].includes(base)) return "peak";
        if (["break", "breakdown"].includes(base)) return "break";
        if (["intro", "groove", "drum", "drums", "instrumental", "percussion"].includes(base)) return "groove";
        if (base === "outro") return "outro";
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
            if (!Number.isSafeInteger(s?.bars) || s.bars < 1 || s.bars > 10000 || !Number.isSafeInteger(start + s.bars)) break;
            result.push({ index, name, role: role(name), start, end: start + s.bars });
            start += s.bars;
        }
        return result;
    }

    // The first observed section of an adopted deck is a suffix. Only
    // its end is a known downbeat. Keep coordinates in original map bars.
    const validOrigin = (list, origin) => origin === 0 || (list.length > 0 && origin === list[0].end);

    // Phrase lines of one song: every section boundary plus every 8-bar line
    // inside a section, and the end of the measured map. `level` is the
    // largest of 64/32/16/8 dividing the bar (0 when off the 8-bar grid), so
    // a 32-bar hypnotic phrase is level >= 32. `aligned` = on the 8-bar grid.
    function phraseLines(map, { unit = UNIT, originBar = 0 } = {}) {
        const list = sections(map);
        if (!list.length || ![8, 16, 32, 64].includes(unit) || !validOrigin(list, originBar)) return [];
        const level = bar => [64, 32, 16, 8].find(n => onLine(bar - originBar, n)) || 0;
        const lines = [];
        for (const s of list) {
            lines.push({ bar: s.start, level: level(s.start), aligned: onLine(s.start - originBar, unit), boundary: true,
                index: s.index, name: s.name, role: s.role });
            for (let bar = originBar + Math.ceil((s.start + 1 - originBar) / unit) * unit; bar < s.end; bar += unit)
                lines.push({ bar, level: level(bar), aligned: true, boundary: false, index: s.index, name: s.name, role: s.role });
        }
        const end = list[list.length - 1].end;
        lines.push({ bar: end, level: level(end), aligned: onLine(end - originBar, unit), boundary: true, index: null, name: "end", role: "end" });
        return lines;
    }

    // Per-style phrase lengths for the transition designer. `leads` are the
    // allowed layer lengths in bars (first = preferred); `keyLine` is the
    // phrase level a key moment should prefer on the outgoing song.
    function phraseRules(style) {
        const s = String(style ?? "").toLowerCase();
        if (/hypnotic/.test(s)) return { unit: UNIT, leads: [32, 64, 16], preferred: 32, keyLine: 32 };
        if (/techno|hard/.test(s)) return { unit: UNIT, leads: [16, 32, 8], preferred: 16, keyLine: 16 };
        if (/festival|edit/.test(s)) return { unit: UNIT, leads: [8, 16], preferred: 8, keyLine: 16 };
        return { unit: UNIT, leads: [16, 8, 32], preferred: 16, keyLine: 16 };
    }

    // How good a key moment is, from phrase structure alone. `from`/`to` are
    // the outgoing sections either side of beat 0, `landing` the incoming
    // section starting there (null inside one long groove), `cue` the
    // incoming section the deck starts from. Higher is better.
    function scoreKeyMoment({ from, to, landing = null, cue = null, lead = 0, outBar = 0, bars = 0,
        target = bars, style = "" } = {}) {
        if (!from || !Number.isFinite(lead) || !Number.isFinite(bars)) return -Infinity;
        const rules = phraseRules(style);
        const drop = landing?.role === "drop";
        let score = landing ? 2 : 0;
        if (lead === rules.preferred) score += 1;
        else if (rules.leads.includes(lead)) score += 0.4;
        if (onLine(outBar, rules.keyLine)) score += 0.5;
        if (drop && ["build", "break", "peak", "drop"].includes(from.role)) score += 3;
        if (drop && to?.role === "drop") score += 1;
        if (cue?.role === "groove" && lead >= 16) score += 1;
        // Bringing a song in over the other's breakdown or into its outro
        // hides the entry; landing a groove on a drop wastes the drop.
        if (to?.role === "outro" && lead >= 16) score += 0.5;
        if (!landing && from.role === "build") score -= 1;
        score -= Math.abs(bars - target) / 8 + (cue?.start ?? 0) / 64;
        return score;
    }

    // Section boundaries inside the overlap must fall on the other song's
    // 4-bar lines. Returns {clashes, halfLines}; both songs' entry lines are
    // already on the 8-bar grid, so the bar difference stays constant.
    function overlapFit(a, b, { outBar, inBar, lead, tail, cueStart, originBar }) {
        let clashes = 0, halfLines = 0;
        const check = bar => { if (bar % 4) clashes++; else if (bar % UNIT) halfLines++; };
        for (const s of a) if (s.start > outBar - lead && s.start <= outBar + tail) check(s.start - originBar);
        for (const s of b) if (s.start > cueStart && s.start <= inBar + tail) check(s.start);
        return { clashes, halfLines };
    }

    // ctx has the same shape as Planner.planHandoff. A restriction (section
    // index, loop, lead) is binding, never silently replaced by another cue.
    function candidates(ctx, options = {}) {
        const out = ctx?.out, inc = ctx?.in, window = ctx?.window || {};
        const a = sections(out?.map), b = sections(inc?.map);
        const current = a.find(s => s.index === out?.index);
        if (!current || !b.length || !nonnegative(out.barsLeft) || out.barsLeft > current.end - current.start) return [];
        const originBar = out.originBar ?? 0;
        if (!validOrigin(a, originBar) || out.provisional === true || ctx.caps?.quantize === false) return [];
        // The tempo module owns the style-specific lane. Reject a known
        // out-of-lane pair here too, even if asked for a drop cut.
        if (Number.isFinite(out.bpm) && out.bpm > 0 && Number.isFinite(inc.bpm) && inc.bpm > 0 &&
            (inc.bpm <= 0.94 * out.bpm || inc.bpm > 1.06 * out.bpm)) return [];
        const { boundary, entry, lead, tail = 0, prepBars = 3, preRollBeats = 0,
            delaySeconds = 0, dropCut = false, loop = null, strict = true, gridErrorMs = 0 } = options;
        const { min = 0, max = 96, target = (min + max) / 2 } = window;
        if (![min, max, target, prepBars, preRollBeats, delaySeconds, tail, gridErrorMs].every(nonnegative) || min > max) return [];
        if (delaySeconds && !(Number.isFinite(out.bpm) && out.bpm > 0)) return [];
        const prep = prepBars + preRollBeats / 4 + (delaySeconds ? delaySeconds * out.bpm / 240 : 0);
        if (typeof dropCut !== "boolean" || typeof strict !== "boolean" || !quarter(preRollBeats)) return [];
        if (dropCut && (ctx.caps?.drops === false || loop || (lead !== undefined && lead !== 0))) return [];
        if (loop && (ctx.caps?.loops === false || ![4, 8, 16].includes(loop.bars) ||
            !Number.isSafeInteger(loop.passes) || loop.passes < 2 || !onLine(loop.passes * loop.bars))) return [];
        const repeated = loop ? loop.bars * (loop.passes - 1) : 0;
        // 64-bar layers are a hypnotic device only.
        const lengths = phraseRules(ctx.style).leads.includes(64) ? [8, 16, 32, 64] : [8, 16, 32];
        const choices = dropCut ? [0] : lengths.filter(n => lead === undefined || n === lead);
        const now = current.end - out.barsLeft, plans = [];
        if (gridErrorMs && !(Number.isFinite(out.bpm) && out.bpm > 0)) return [];
        const gridTrust = gridErrorMs ? 1 - gridErrorMs * out.bpm / 30000 : 1;
        if (gridTrust <= 0) return [];
        for (let i = 0; i + 1 < a.length; i++) {
            const from = a[i], to = a[i + 1], outBar = from.end, bars = outBar - now;
            if (boundary !== undefined && boundary !== from.index) continue;
            if (!onLine(outBar - originBar) || bars < min || bars > max || a[a.length - 1].end - outBar < tail + 1) continue;
            if (dropCut && !["build", "peak", "drop"].includes(from.role)) continue;
            for (const cue of b) {
                if (entry !== undefined && entry !== cue.index) continue;
                if (ctx.caps?.drops === false && cue !== b[0]) continue;
                if (!onLine(cue.start) || (dropCut && cue.role !== "drop")) continue;
                if (loop && (cue.end - cue.start < loop.bars || cue.role !== "groove")) continue;
                for (const n of choices) {
                    const keyOffset = n - repeated, inBar = cue.start + keyOffset;
                    if (bars < prep + n || (loop && keyOffset < loop.bars) || !onLine(inBar)) continue;
                    if (b[b.length - 1].end - inBar < tail + 4) continue;
                    const landing = b.find(s => s.start === inBar);
                    // A phrase inside one long groove is valid. Avoid a
                    // mid-section landing after crossing an unrelated section.
                    if (!landing && !(cue.role === "groove" && inBar < cue.end)) continue;
                    const fit = overlapFit(a, b, { outBar, inBar, lead: n, tail, cueStart: cue.start, originBar });
                    if (strict && fit.clashes) continue;
                    let score = scoreKeyMoment({ from, to, landing, cue, lead: n, outBar: outBar - originBar, bars, target, style: ctx.style });
                    score -= 2 * fit.clashes + 0.25 * fit.halfLines;
                    let confidence = (landing ? 1 : 0.85) * (loop ? 0.9 : 1) * Math.pow(0.95, fit.halfLines) *
                        Math.pow(0.5, fit.clashes) * (from.role === "unknown" ? 0.9 : 1) *
                        (out.partial ? 0.8 : 1) * (inc.partial ? 0.8 : 1) * gridTrust;
                    confidence = Math.round(confidence * 1000) / 1000;
                    plans.push({ boundary: from.index, bars, entry: cue.index, entryName: cue.name,
                        lead: n, keyOffset, outBar, originBar, inBar, entryBar: cue.start, exitFrom: from.name, exitTo: to.name,
                        landing: landing?.index ?? null, designedDrop: dropCut, score,
                        // incoming bar = outgoing bar + offsetBars across the
                        // whole overlap after any loop release.
                        offsetBars: inBar - outBar, startBeat: -4 * n, clashes: fit.clashes, confidence });
                }
            }
        }
        return plans.sort((x, y) => y.score - x.score || x.bars - y.bars || x.entry - y.entry);
    }

    function alignEntry(ctx, options) { return candidates(ctx, options)[0] || null; }

    // Signed milliseconds to the nearest bar at the same observation
    // instant. Preserve whole beat slips. Only Swift can authorize a jog.
    function phaseOffset({ outBar, inBar, bpm } = {}) {
        if (![outBar, inBar, bpm].every(Number.isFinite) || bpm < 40 || bpm > 250) return null;
        const delta = outBar - inBar;
        if (!Number.isSafeInteger(Math.trunc(delta))) return null;
        const nearest = Math.sign(delta) * Math.round(Math.abs(delta));
        return (delta - nearest) * 240000 / bpm;
    }

    function quantizePolicy(caps = {}) {
        const beat = caps?.quantize === true;
        return { beat, cues: beat && caps.quantizeCues === true, playLead: beat ? 0.3 : null };
    }

    // A planned layer. The runtime must recheck the menu before scheduling.
    function layer({ lead, caps } = {}) {
        const policy = quantizePolicy(caps);
        if (!policy.beat || ![8, 16, 32, 64].includes(lead)) return [];
        return [{ beat: -4 * lead, do: "play", deck: "in", label: "Start incoming", lead: policy.playLead }];
    }

    function check({ at = -4 } = {}) {
        if (!quarter(at)) return [];
        return [{ beat: at, do: "phrase.check", deck: "mix", label: "Check beat alignment", lead: 0 }];
    }

    // ------------------------------------------------------------ violations
    const LAYER_START = new Set(["play", "cutTo", "pad.drop", "pad.play"]);
    const KEY_MOMENT = new Set(["slam", "cutTo", "xf.slam", "xf.cut", "eq.swap"]);
    const isLayerStart = s => s.layer === true || (LAYER_START.has(s.do) && s.deck !== "out");
    const isKeyMoment = s => s.key === true || KEY_MOMENT.has(s.do) ||
        (s.deck === "in" && (s.do === "lowRestore" || (s.do === "eqRestore" && s.arg === "low")));
    const isExit = s => ["slam", "cutTo", "xf.slam"].includes(s.do) ||
        (s.do === "xf.cut" && (s.arg?.to ?? 1) === 1) || (s.do === "pause" && s.deck === "out");

    // If both map and explicit positions exist, require agreement.
    function positions(ctx) {
        let { outBar, inBar, entryBar } = ctx;
        const a = sections(ctx.out?.map), b = sections(ctx.in?.map);
        const origin = ctx.out?.originBar ?? ctx.originBar ?? 0;
        let invalid = !nonnegative(origin) || !Number.isSafeInteger(origin) ||
            (ctx.out?.map !== undefined && !validOrigin(a, origin)) ||
            (ctx.originBar !== undefined && ctx.originBar !== origin);
        if (ctx.boundary !== undefined && ctx.out?.map !== undefined) {
            const end = a.find(s => s.index === ctx.boundary)?.end;
            if (end === undefined || (outBar !== undefined && end !== outBar)) invalid = true;
            outBar = end;
        }
        if (ctx.entry !== undefined && ctx.in?.map !== undefined) {
            const start = b.find(s => s.index === ctx.entry)?.start;
            if (start === undefined || (entryBar !== undefined && start !== entryBar)) invalid = true;
            entryBar = start;
        }
        if (ctx.keyOffset !== undefined) {
            if (!nonnegative(ctx.keyOffset) || !Number.isSafeInteger(ctx.keyOffset)) invalid = true;
            else if (entryBar !== undefined) {
                const end = entryBar + ctx.keyOffset;
                if (inBar !== undefined && inBar !== end) invalid = true;
                inBar = end;
            }
        }
        if (ctx.designedDrop === true) {
            if (ctx.caps?.drops === false || (ctx.keyOffset !== undefined && ctx.keyOffset !== 0)) invalid = true;
            if (ctx.out?.map !== undefined && !["build", "peak", "drop"].includes(a.find(s => s.end === outBar)?.role)) invalid = true;
            if (ctx.in?.map !== undefined && b.find(s => s.start === entryBar)?.role !== "drop") invalid = true;
        }
        return { outBar, inBar, entryBar, origin, invalid };
    }

    // Phrase rules every move must keep. Returns [] when clean, otherwise
    // [{rule, beat, do, deck, message}]. Rules:
    //  grid      - every step on the quarter-beat grid
    //  bar       - every layer start (incoming play, cutTo, step.layer) on a bar line
    //  keyMoment - slams, cuts, bass swaps (and step.key) on a phrase line
    //  phrase    - beat 0 on both songs' phrase lines; the incoming cue on its own
    //  overlap   - the overlap opens on an outgoing phrase line and the
    //              outgoing exits on an incoming phrase line (never mid-phrase)
    // ctx = {phraseBars = 8, outBar, inBar, entryBar} or the maps with
    // boundary/entry/keyOffset. Unknown positions skip the "phrase" rule.
    function phraseViolations(steps, ctx = {}) {
        const unit = ctx.phraseBars ?? UNIT;
        const v = [];
        if (![8, 16, 32, 64].includes(unit)) return [{ rule: "phrase", beat: 0, do: "", deck: "", message: "Invalid phrase length" }];
        const line = 4 * unit;
        const add = (rule, s, message) => v.push({ rule, beat: s?.beat ?? 0, do: s?.do ?? "", deck: s?.deck ?? "", message });
        if (!Array.isArray(steps) || !steps.length) return [{ rule: "grid", beat: 0, do: "", deck: "", message: "No steps" }];
        for (const s of steps) {
            if (!quarter(s?.beat)) { add("grid", s, `Step off the beat grid at beat ${s?.beat}`); continue; }
            if (isLayerStart(s) && s.beat % 4) add("bar", s, `Layer starts off a bar line at beat ${s.beat}`);
            if (isKeyMoment(s) && s.beat % line) add("keyMoment", s, `Key moment off a ${unit}-bar phrase line at beat ${s.beat}`);
        }
        const valid = steps.filter(s => quarter(s?.beat));
        const { outBar, inBar, entryBar, origin, invalid } = positions(ctx);
        if (invalid) add("phrase", null, "Plan positions disagree with measured sections");
        if (outBar !== undefined && (!nonnegative(outBar) || !onLine(outBar - origin, unit))) add("phrase", null, `Beat 0 is bar ${outBar} of the outgoing song, off its phrase grid`);
        if (inBar !== undefined && (!nonnegative(inBar) || !onLine(inBar, unit))) add("phrase", null, `Beat 0 is bar ${inBar} of the incoming song, off its phrase grid`);
        if (entryBar !== undefined && (!nonnegative(entryBar) || !onLine(entryBar, unit))) add("phrase", null, `The incoming cue at bar ${entryBar} is off its phrase grid`);
        const starts = valid.filter(isLayerStart).sort((x, y) => x.beat - y.beat);
        for (const s of starts) {
            if (s.beat % line) add("overlap", s, "Incoming layer starts mid-phrase");
        }
        const start = starts[0];
        if (start) {
            if (ctx.lead !== undefined && start.beat !== -4 * ctx.lead) add("overlap", start, "Start differs from planned lead");
            const exits = valid.filter(isExit);
            // An end-of-ramp mute can precede the housekeeping Pause.
            for (const s of valid) {
                if (s.do === "xf.ramp" && s.arg?.to === 1 && quarter(s.arg.beats))
                    exits.push({ ...s, beat: s.beat + s.arg.beats });
            }
            const exit = exits.sort((x, y) => x.beat - y.beat)[0];
            if (exit) {
                if (exit.beat % line) add("overlap", exit, "Outgoing layer ends mid-phrase");
                const designed = ctx.designedDrop === true && start.beat === 0 && exit.beat === 0 &&
                    ["cutTo", "slam", "xf.slam", "xf.cut"].includes(exit.do);
                if (!designed && exit.beat - start.beat < 4 * UNIT)
                    add("overlap", exit, "Less than eight bars without a planned drop cut");
            }
        }
        return v;
    }

    const api = { role, sections, phraseLines, phraseRules, scoreKeyMoment, alignEntry, candidates, phaseOffset, quantizePolicy, layer, check, phraseViolations };
    T.phrase = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
