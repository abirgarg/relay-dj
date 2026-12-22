"use strict";
// Loops: intro/outro extension, a held groove, release on the phrase, short
// fills, and fast loops (held rolls) into a drop.
// Pure functions only: nothing here touches djay.
// Steps follow docs/aspects/CONTRACT.md: {beat, do: "loop.<action>", deck, arg, label?, lead?}.
//
// Timing model (shared with Aspects/Loops.swift and the validator below):
// - A loop's passes start where it begins to play: the engage beat on a playing
//   deck, or the deck's `play` beat when it was engaged on a paused deck.
// - Turning a loop off never jumps: the playhead runs on to the end of the
//   current pass and leaves the loop there. So the audible release ("exit") is
//   the end of the pass that contains the release press. The press is sent
//   inside the final pass, well away from both of its edges, and the exit is a
//   phrase line. A press on the wrap itself could add or drop a whole pass.
// - A halving keeps the loop's start, so it is sent just after a wrap
//   (lead -0.1 beat); the shorter loop's passes start on that wrap.
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const BAR = 4, PHRASE = 32, MAX_BEATS = 64;
    const HOLD_BARS = Object.freeze([4, 8, 16]);
    const FILL_SIZES = Object.freeze({ 3: "1/4", 4: "1/2", 5: "1" });     // ⌃3…5 / ⌃8…0; 1/16 and 1/8 stutters are banned
    const ENGAGE_LEAD = 0.3, HALVE_LEAD = -0.1, FILL_LEAD = 0.12, ROLL_OFF_LEAD = 0.05;

    const onGrid = (b, n) => Number.isFinite(b) && Number.isInteger(b / n);
    const isBar = b => onGrid(b, BAR) && Math.abs(b) <= 4096;
    const isPhrase = b => isBar(b) && onGrid(b, PHRASE);
    const pow2 = n => Number.isInteger(n) && Number.isInteger(Math.log2(n));
    const barsLabel = bars => bars === 1 ? "1 bar" : bars + " bars";

    // The beat on which to send a release so that the loop exits on `at`:
    // one bar before the exit for loops of two bars or more (a bar line in the
    // middle of the final pass), half a pass before it for shorter loops.
    function releaseSendBeat(at, beats) { return at - (beats >= 8 ? BAR : beats / 2); }

    const validDeck = deck => deck === "in" || deck === "out";
    const safeBuild = (intoDrop, end, drop) => intoDrop === true && Number.isFinite(end) && end - drop > 64;

    // A timed checkpoint only. Swift prepares all sizes before the runner starts.
    function prep(deck, beat, beats) {
        if (!validDeck(deck) || !isBar(beat)) throw new RangeError("Invalid loop preparation.");
        return { beat, do: "loop.prep", deck, arg: { beats }, label: `Confirm loop size of ${beats >= 4 ? barsLabel(beats / 4) : beats + " beats"}` };
    }

    /// Releases a loop so the song leaves it exactly on `at` (a phrase line).
    /// `start` is where its passes begin (engage beat, or play beat for a loop
    /// set on a paused deck) and `beats` its length when released.
    function loopReleaseOn({ deck = "in", start, beats, at, label } = {}) {
        if (!validDeck(deck) || !isPhrase(at)) throw new RangeError("A loop must exit on a phrase line.");
        if (!(beats >= 1) || !pow2(beats) || beats > MAX_BEATS) throw new RangeError("Loop length must be 1…64 beats, a power of two.");
        if (!isBar(start) || at <= start || !onGrid(at - start, beats) || releaseSendBeat(at, beats) < -4096)
            throw new RangeError("The release must fall on the end of a loop pass.");
        return [{ beat: releaseSendBeat(at, beats), do: "loop.release", deck, arg: { at, beats }, label: label || "Release on the phrase" }];
    }

    /// Extends an intro (or any section) by whole bars: loops its first `bars`
    /// bars for `passes` passes, then lets the song run on from bar `bars`.
    /// paused (default): engaged on the paused incoming deck before `playAt`,
    /// so its passes start with Play. Otherwise engaged on the bar `at` of a
    /// playing deck (an outro extension), with the length set a bar earlier.
    /// The section lasts (passes - 1) × bars more bars than it would.
    function introExtension({ deck = "in", playAt, at, bars = 4, passes = 2, paused = true } = {}) {
        if (!HOLD_BARS.includes(bars)) throw new RangeError("Intro extensions loop 4, 8 or 16 bars.");
        if (!Number.isInteger(passes) || passes < 2) throw new RangeError("An extension needs at least two passes.");
        const beats = bars * BAR;
        const start = paused ? playAt : at;
        if (!isBar(start)) throw new RangeError("Extensions start on a bar line.");
        const engage = paused ? start - BAR : start;
        const steps = [
            prep(deck, engage - BAR, beats),
            Object.assign({ beat: engage, do: "loop.extend", deck, arg: { bars, passes }, label: `Loop ${barsLabel(bars)} ×${passes}` },
                paused ? {} : { lead: ENGAGE_LEAD })
        ];
        return steps.concat(loopReleaseOn({ deck, start, beats, at: start + passes * beats, label: "Release intro loop on the phrase" }));
    }

    /// Holds the outgoing song's groove phrase: a `bars`-bar loop engaged on
    /// the phrase line `at` keeps playing while the incoming layers in, and
    /// the song leaves it on `releaseAt` (default the key moment, beat 0).
    function outroHold({ deck = "out", at, bars = 8, releaseAt = 0 } = {}) {
        if (!HOLD_BARS.includes(bars)) throw new RangeError("Holds loop 4, 8 or 16 bars.");
        if (!isBar(at)) throw new RangeError("A hold starts on a bar line (a phrase line is best).");
        const beats = bars * BAR;
        const passes = (releaseAt - at) / beats;
        if (!Number.isInteger(passes) || passes < 2)
            throw new RangeError("A hold must run whole passes, at least two, up to its release.");
        return [
            prep(deck, at - 2 * BAR, beats),
            { beat: at, do: "loop.hold", deck, arg: { bars }, label: `Hold groove ${barsLabel(bars)}`, lead: ENGAGE_LEAD },
            ...loopReleaseOn({ deck, start: at, beats, at: releaseAt, label: "Release the groove on the 1" })
        ];
    }

    /// One short roll that ends on the phrase line `end`: `beats` (≤ 1) long,
    /// roll size 3 = 1/4, 4 = 1/2 (default), 5 = 1 beat.
    function phraseFill({ deck = "out", end = 0, size = 4, beats = 1 } = {}) {
        if (!validDeck(deck) || !isPhrase(end) || end <= -4096) throw new RangeError("A fill ends on a phrase line.");
        if (!Number.isInteger(size) || !FILL_SIZES[size]) throw new RangeError("Fill rolls are 1/4, 1/2 or 1 beat (sizes 3…5).");
        if (beats > 1 || beats <= 0 || !onGrid(beats, 2 ** (size - 5))) throw new RangeError("Fill whole roll cycles within one beat.");
        return [{ beat: end - beats, do: "loop.fill", deck, arg: { size, beats }, label: `Roll fill ${FILL_SIZES[size]}`, lead: FILL_LEAD }];
    }

    /// Fast loops into a drop: held rolls of 1, 1/2 and 1/4 beat (`beats` 8), or
    /// just 1/2 and 1/4 (`beats` 4), let go exactly on the drop. The song runs on
    /// silently underneath a roll, so nothing shifts. `intoDrop` must be a proven
    /// drop with more than 16 bars of the song left after it: never an ending.
    function rollBuild({ deck = "out", drop = 0, beats = 8, intoDrop = false, outEndBeat } = {}) {
        if (!safeBuild(intoDrop, outEndBeat, drop)) return [];
        if (deck !== "out" || !isBar(drop)) throw new RangeError("Roll the outgoing deck into a bar line.");
        const plan = { 8: [[8, 5], [4, 4], [2, 3]], 4: [[4, 4], [2, 3]] }[beats];
        if (!plan) throw new RangeError("A roll build lasts 8 or 4 beats.");
        return [...plan.map(([before, size]) => ({ beat: drop - before, do: "loop.rollTo", deck, arg: { size, drop },
                    label: `Fast loop ${FILL_SIZES[size]} beat`, lead: FILL_LEAD })),
                { beat: drop, do: "loop.rollOff", deck, arg: { drop }, label: "Let go on the drop", lead: ROLL_OFF_LEAD }];
    }

    /// A loop build on the outgoing that ends on the incoming's drop (beat
    /// `drop`). Only inside a real build into the incoming's drop: with
    /// `intoDrop` false it returns no steps. Starts on a `from`-beat loop
    /// (4 or 2) and halves at most twice, never below one beat:
    ///   from 4: 0 halvings → 1-bar loop for 2 bars; 1 → 4|2 over 4 bars; 2 → 4|2|1 over 4 bars
    ///   from 2: 0 → 2-beat loop for 2 bars; 1 → 2|1 over 2 bars
    function buildIntoDrop({ deck = "out", drop = 0, from = 4, halvings = 1, intoDrop = false, outEndBeat } = {}) {
        if (!safeBuild(intoDrop, outEndBeat, drop)) return [];
        if (![4, 2].includes(from)) throw new RangeError("Builds start on a 4- or 2-beat loop.");
        if (!isPhrase(drop) || deck !== "out") throw new RangeError("Build on the outgoing deck into a phrase line.");
        const max = Math.log2(from);                   // never below one beat
        if (!Number.isInteger(halvings) || halvings < 0 || halvings > max) throw new RangeError("Never halve below one beat.");
        const h = halvings;
        // Beats before the drop where each stage starts.
        const plan = from === 4 ? [[8], [16, 8], [16, 8, 4]][h] : [[8], [8, 4]][h];
        const steps = [
            prep(deck, drop - plan[0] - BAR, from),
            { beat: drop - plan[0], do: "loop.build", deck, arg: { from, halvings: h, min: 1, drop }, label: `Loop build ${from} beats`, lead: ENGAGE_LEAD }
        ];
        let beats = from;
        for (const b of plan.slice(1)) {
            beats /= 2;
            steps.push({ beat: drop - b, do: "loop.halve", deck, arg: { min: 1 }, label: `Loop ÷2 → ${beats} beat${beats === 1 ? "" : "s"}`, lead: HALVE_LEAD });
        }
        return steps.concat(loopReleaseOn({ deck, start: drop - plan.at(-1), beats, at: drop, label: "Release into the drop" }));
    }

    // ---- Validator ------------------------------------------------------

    // Validate the merged timeline, including transport and legacy moves.
    // outEndBeat is measured from the same key moment as the steps. Unknown
    // runway never permits shortening, even when there is a real drop.
    function loopViolations(steps, ctx = {}) {
        const out = [];
        const flag = (s, rule, message) => out.push({ beat: s.beat, deck: s.deck, rule, message });
        const ordered = (steps || []).filter(Boolean).slice().sort((a, b) => a.beat - b.beat);
        const state = { out: { playing: true }, in: { playing: false } };
        const fills = new Set();
        const checkLength = (s, beats) => {
            if (beats < 1) flag(s, "halfBeat", "Loops are never shorter than one beat.");
            if (!pow2(beats) || beats > MAX_BEATS) flag(s, "lengthRange", "Use powers of two from 1 to 64 beats.");
        };
        for (const [i, s] of ordered.entries()) {
            const d = validDeck(s.deck) && state[s.deck];
            if (d && ["play", "cutTo"].includes(s.do)) {
                if (d.loop && d.loop.start === null) {
                    d.loop.start = s.beat;
                    if (!isBar(s.beat)) flag(s, "engageBar", "Start the paused loop on a bar line.");
                }
                d.playing = true;
                continue;
            }
            if (d && ["pause", "brake"].includes(s.do)) {
                if (d.loop || d.roll || s.beat < d.exit) flag(s, "earlyStop", "Play through the final loop pass.");
                d.playing = false;
                continue;
            }
            if (!/^loop(?:\.|$|Set$|Half$|Off$)/.test(s.do) && s.do !== "roll") continue;
            if (!d) { flag(s, "deck", "Choose one deck for a loop."); continue; }
            if (!onGrid(s.beat, 0.25) || Math.abs(s.beat) > 4096) {
                flag(s, "grid", "Use the quarter-beat grid.");
                continue;
            }
            const a = s.arg || {};
            const L = d.loop;
            switch (s.do) {
                case "loop.prep":
                    if (L || d.prep || s.beat < d.exit) flag(s, "prepActive", "Do not resize an active loop.");
                    checkLength(s, a.beats);
                    d.prep = s;
                    break;
                case "loop": case "loopSet": case "loop.extend": case "loop.hold": case "loop.build": {
                    if (L || d.roll || s.beat < d.exit) { flag(s, "doubleEngage", "A loop is still playing."); break; }
                    const legacy = !s.do.includes(".");
                    const build = s.do === "loop.build";
                    const beats = legacy ? (s.arg ?? 4) : build ? a.from : a.bars * BAR;
                    checkLength(s, beats);
                    if (build) {
                        if (![4, 2].includes(beats)) flag(s, "buildFrom", "Builds start on a 4- or 2-beat loop.");
                        if (!Number.isInteger(a.halvings) || a.halvings < 0 || beats / 2 ** a.halvings < 1)
                            flag(s, "buildHalvings", "A build halves at most twice, down to one beat.");
                        if (s.deck !== "out" || !safeBuild(ctx.intoDrop, ctx.outEndBeat, a.drop ?? 0))
                            flag(s, "endBuild", "Build only into a drop with more than 16 bars left.");
                    } else if (!legacy && !HOLD_BARS.includes(a.bars)) {
                        flag(s, "lengthRange", "Extend only 4, 8 or 16 bars.");
                    }
                    if (s.do === "loop.extend" && (!Number.isInteger(a.passes) || a.passes < 2))
                        flag(s, "passes", "An extension needs two or more whole passes.");
                    if (!d.playing && (build || s.do === "loop.hold")) flag(s, "paused", "Hold a playing groove.");
                    if (!legacy && d.playing && s.lead !== ENGAGE_LEAD) flag(s, "engageLead", "Send a playing loop 0.3 beats early.");
                    if (d.playing && !isBar(s.beat)) flag(s, "engageBar", "Engage on a bar line.");
                    if (!legacy && (!d.prep || d.prep.arg?.beats !== beats || s.beat - d.prep.beat < 2))
                        flag(s, "noPrep", "Confirm the prepared loop length before engaging.");
                    if (d.shortened || (d.length !== undefined && d.length !== beats))
                        flag(s, "resize", "A timed step cannot change the preset.");
                    d.prep = null;
                    d.length = beats;
                    d.loop = { step: s, start: d.playing ? s.beat : null, beats, halvings: 0, build, legacy };
                    break;
                }
                case "loopHalf": case "loop.halve": {
                    if (!L) { flag(s, "halveNoLoop", "Nothing is looping to halve."); break; }
                    if (!L.build && !L.legacy) flag(s, "halveHold", "Do not shorten an extension.");
                    if (L.beats / 2 < 1) flag(s, "halfBeat", "Never shorten below one beat.");
                    if (s.deck !== "out" || !safeBuild(ctx.intoDrop, ctx.outEndBeat, Math.max(s.beat, L.step.arg?.drop ?? 0)))
                        flag(s, "endBuild", "No halving near a song ending or outside a build into a drop.");
                    if (++L.halvings > 2) flag(s, "buildHalvings", "A build halves at most twice.");
                    if (s.do === "loop.halve" && s.lead !== HALVE_LEAD) flag(s, "halveLead", "Halve just after the wrap.");
                    if (L.start === null || s.beat <= L.start || !onGrid(s.beat - L.start, L.beats))
                        flag(s, "offBar", "Halve just after a complete pass.");
                    L.start = s.beat;
                    d.shortened = true;
                    L.beats /= 2;
                    d.length = L.beats;
                    break;
                }
                case "loopOff": case "loop.release": {
                    if (!L) { flag(s, "releaseNoLoop", "No owned loop to release."); break; }
                    d.loop = null;
                    if (L.start === null || !d.playing) { flag(s, "paused", "No playing pass to release."); break; }
                    const into = s.beat - L.start;
                    const passes = Math.ceil(into / L.beats);
                    const exit = L.start + passes * L.beats;
                    if (into <= 0 || onGrid(into, L.beats) || exit - s.beat < 0.25 || !isPhrase(exit))
                        flag(s, "offBar", "Send the release inside a pass that ends on a phrase line.");
                    if (s.do === "loop.release" && (s.lead !== undefined && s.lead !== 0 || a.at !== exit || a.beats !== L.beats || s.beat !== releaseSendBeat(exit, L.beats)))
                        flag(s, "releaseMismatch", "The press, loop size and intended phrase exit must agree.");
                    if (L.build && (L.step.arg?.halvings !== L.halvings || (L.step.arg?.drop ?? 0) !== exit))
                        flag(s, "buildMismatch", "The planned build must land on its declared drop.");
                    if (L.halvings && !safeBuild(ctx.intoDrop, ctx.outEndBeat, exit))
                        flag(s, "endBuild", "Leave more than 16 bars of runway after shortening.");
                    if (!L.build && !L.legacy && (passes < 2 || (L.step.do === "loop.extend" && passes !== L.step.arg?.passes)))
                        flag(s, "passes", "Release after all planned passes.");
                    d.exit = exit;
                    break;
                }
                case "loop.rollTo": {
                    const drop = a.drop, last = d.roll;
                    if (s.deck !== "out" || !isBar(drop) || !safeBuild(ctx.intoDrop, ctx.outEndBeat, drop))
                        flag(s, "endBuild", "Fast loops only lead into a drop with more than 16 bars left.");
                    if (!Number.isInteger(a.size) || !FILL_SIZES[a.size]) flag(s, "rollStutter", "Use roll sizes 3, 4 or 5.");
                    else if (!onGrid(drop - s.beat, 2 ** (a.size - 5))) flag(s, "rollCycle", "Use whole roll cycles.");
                    if (!(s.beat < drop && s.beat >= drop - 8) || (a.size === 3 && s.beat < drop - 2))
                        flag(s, "rollLong", "Roll for two bars at most, the fastest for two beats.");
                    if (last && (last.arg.drop !== drop || a.size >= last.arg.size)) flag(s, "rollOrder", "Fast loops only get faster.");
                    if (s.lead !== FILL_LEAD) flag(s, "fillLead", "Use the roll send-ahead.");
                    if (!d.playing) flag(s, "paused", "Roll only on a playing deck.");
                    if (L || s.beat < d.exit) flag(s, "fillOnLoop", "Do not roll over a loop.");
                    d.roll = s;
                    break;
                }
                case "loop.rollOff":
                    if (!d.roll || d.roll.arg.drop !== s.beat || a.drop !== s.beat || s.lead !== ROLL_OFF_LEAD)
                        flag(s, "rollOff", "Let the fast loop go exactly on its drop.");
                    d.roll = null;
                    break;
                case "roll": case "loop.fill": case "loop.roll": {
                    const beats = a.beats ?? (s.do === "roll" ? 2 : 1);
                    const size = a.size ?? (s.do === "roll" ? 3 : 4);
                    if (!Number.isFinite(beats) || beats <= 0 || beats > 1) flag(s, "rollLong", "Fills last at most one beat.");
                    if (!Number.isInteger(size) || !FILL_SIZES[size]) flag(s, "rollStutter", "Use roll sizes 3, 4 or 5.");
                    else if (!onGrid(beats, 2 ** (size - 5))) flag(s, "rollCycle", "Use whole roll cycles.");
                    const end = s.beat + beats;
                    if (s.do !== "roll" && s.lead !== FILL_LEAD) flag(s, "fillLead", "Use the roll send-ahead.");
                    if (!isPhrase(end)) flag(s, "fillBar", "A fill ends on a phrase line.");
                    if (fills.has(end)) flag(s, "fillCascade", "Use only one fill per phrase end.");
                    fills.add(end);
                    if (!d.playing) flag(s, "paused", "Roll only on a playing deck.");
                    if (L || d.roll || s.beat < d.exit) flag(s, "fillOnLoop", "Do not roll over a loop.");
                    if (ordered[i + 1]?.beat < end) flag(s, "fillCut", "The next step would cut the fill short.");
                    break;
                }
                default: flag(s, "unknownLoop", "Unknown loop action.");
            }
        }
        for (const d of Object.values(state)) {
            if (d.loop) flag(d.loop.step, "leftLooping", "A loop is never released.");
            if (d.roll) flag(d.roll, "leftLooping", "A fast loop is never let go.");
            if (d.prep) flag(d.prep, "unusedPrep", "Unused loop preparation.");
        }
        return out.sort((x, y) => x.beat - y.beat);
    }

    // ---- Replacements for Planner.js's loop moves -----------------------

    /// Drop-in loop steps for today's moves (see docs/aspects/loops.md).
    const recipes = {
        /// "Loop build into drop": a 4 → 2 build into the incoming's drop on
        /// beat 0 and a half-beat roll on the last beat is NOT added (the
        /// build is the fill). Without a real build into a drop: no steps;
        /// pick a layered move instead.
        loopBuild: ({ intoDrop = false, outEndBeat, halvings = 1 } = {}) => buildIntoDrop({ drop: 0, from: 4, halvings, intoDrop, outEndBeat }),
        /// "Roll into drop": one 1/2-beat roll on the last beat before the 1.
        rollCut: () => phraseFill({ end: 0, size: 4, beats: 1 }),
        /// The incoming intro loop of layerBlend / beginLayer: loop
        /// {bars, passes} from planner's layerLead, play at beat -L.
        introLoop: ({ playAt, loop }) => loop ? introExtension({ playAt, bars: loop.bars, passes: loop.passes }) : []
    };

    const api = {
        introExtension, outroHold, phraseFill, rollBuild, buildIntoDrop, loopReleaseOn,
        loopViolations, releaseSendBeat, recipes,
        FILL_SIZES, HOLD_BARS, MAX_BEATS, PHRASE
    };
    T.loops = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
