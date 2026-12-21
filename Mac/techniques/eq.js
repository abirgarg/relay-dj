"use strict";
// EQ techniques: eased sweeps, the bass swap on the 1, mid/high trades,
// vocal carves, pumps and deliberate stabs. Pure step builders plus the
// eqViolations validator. See docs/aspects/eq.md.
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const curves = ["linear", "easeIn", "easeOut", "sCurve", "exp", "log"];
    const BANDS = ["low", "mid", "high"];
    const NEUTRAL = 0.5;

    // Musically named knob levels (djay reads 50 % neutral, 0 % killed, 5 % steps).
    const LEVELS = Object.freeze({
        open: 0.5,      // neutral, the owner's setting
        whisper: 0.4,   // barely thinned
        duck: 0.3,      // clearly behind the other deck (trade floor)
        deep: 0.15,     // nearly gone, still a texture
        floor: 0.05     // bass parked for a swap: present on meters, inaudible in the mix
    });
    // Carve depths: share of the band removed under a vocal or lead.
    const CARVES = Object.freeze({nick: 0.25, carve: 0.45, scoop: 0.65});
    // Swap lengths in beats. All start exactly on the 1.
    const SWAPS = Object.freeze({snap: 1, roll: 2, glide: 4});
    // Pump depths for sidechain-style bass breathing.
    const PUMPS = Object.freeze({breathe: 0.35, pump: 0.2, gate: 0.1});

    function level(v, table = LEVELS, what = "level") {
        const x = typeof v === "string" ? table[v] : v;
        if (!Number.isFinite(x)) throw new RangeError("Unknown EQ " + what + " " + v);
        return x;
    }

    function onGrid(x) { return typeof x === "number" && Number.isSafeInteger(x * 4); }

    function validate(at, deck, band, beats) {
        if (!onGrid(at) || !onGrid(beats) || beats <= 0 ||
            !["in", "out"].includes(deck) || !BANDS.includes(band))
            throw new RangeError("Expected a quarter-beat position, positive duration, deck and EQ band");
    }

    // Allow a tick and AX refresh before checking either endpoint.
    function check(at, deck, band, label) {
        return {beat: at + 0.25, do: "eq.check", deck, arg: {band}, label};
    }

    function sweep({at = 0, deck = "out", band = "low", to, beats = 8, curve = "sCurve"}) {
        validate(at, deck, band, beats);
        to = level(to);
        if (to < 0 || to > 1 || !curves.includes(curve) ||
            (to <= 0.01 && (beats < 1 || curve === "linear")))
            throw new RangeError("Invalid EQ sweep or abrupt full cut");
        const label = "Sweep " + (deck === "out" ? "outgoing " : "incoming ") + band + " EQ";
        return [{beat: at, do: "eq.ramp", deck, arg: {band, to, beats, curve}, label},
                check(at + beats, deck, band, label)];
    }

    // Eased return to the owner's setting (also lets go of a held stab first).
    function restore({at = 0, deck = "in", band = "low", beats = 8, curve = "sCurve"} = {}) {
        validate(at, deck, band, beats);
        if (!curves.includes(curve) || beats < 0.5 || (curve === "linear" && beats < 4))
            throw new RangeError("An EQ restore must be eased");
        const label = "Open " + (deck === "out" ? "outgoing " : "incoming ") + band + "s";
        return [{beat: at, do: "eq.restore", deck, arg: {band, beats, curve}, label},
                check(at + beats, deck, band, label)];
    }

    // Dip one band by a share of its level: incoming mids under an outgoing vocal.
    function carve({at = -32, deck = "in", band = "mid", depth = "carve", beats = 4, curve = "sCurve"} = {}) {
        validate(at, deck, band, beats);
        const d = level(depth, CARVES, "carve depth");
        if (d < 0.1 || d > 0.8 || beats < 1 || !curves.includes(curve))
            throw new RangeError("A carve dips 10–80 % over at least a beat");
        const label = "Carve " + (deck === "out" ? "outgoing " : "incoming ") + band + "s";
        return [{beat: at, do: "eq.carve", deck, arg: {band, depth: d, beats, curve}, label},
                check(at + beats, deck, band, label)];
    }

    function exchange(at, beats, prep, band, floor, label) {
        validate(at, "in", band, beats);
        if (!Number.isFinite(floor) || floor < 0.05 || floor >= 0.5)
            throw new RangeError("Invalid exchange floor");
        if (prep !== null && prep + 4.25 >= at)
            throw new RangeError("Leave room to duck the incoming band before the trade");
        return [
            ...(prep === null ? [] : sweep({at: prep, deck: "in", band, to: floor, beats: 4, curve: "easeOut"})),
            {beat: at, do: "eq.swap", deck: "mix", arg: {band, beats, floor}, label},
            check(at + beats, "mix", band, label)
        ];
    }

    function bassSwap({at = 0, beats = 1, prep = at - 32} = {}) {
        if (at % 4 !== 0 || beats < 1) throw new RangeError("Bass swaps start on the one and last at least a beat");
        return exchange(at, beats, prep, "low", LEVELS.floor, "Bass swap");
    }

    // One paired step: outgoing bands sink to the floor while incoming ones open.
    function trade({at = -16, band, bands, prep, beats = 8, floor = "duck", curve = "sCurve"} = {}) {
        const list = bands ? [...bands] : [band || "mid"];
        const f = level(floor);
        if (!list.length || list.some(b => !["mid", "high"].includes(b)) || new Set(list).size !== list.length)
            throw new RangeError("Trade mids or highs; the bass changes hands with a swap on the 1");
        validate(at, "in", list[0], beats);
        if (beats < 1 || f < 0.05 || f >= 0.5 || !curves.includes(curve) || curve === "linear")
            throw new RangeError("Trades are eased over at least a beat");
        // The original one-band form includes preparation. Multi-band
        // eq.trade is paired with the entry's previously scheduled carves.
        if (prep != null) {
            if (list.length !== 1) throw new RangeError("Prepare one band per exchange");
            return exchange(at, beats, prep, list[0], f, "Trade " + list[0]);
        }
        const label = "Trade " + list.join(" + ");
        return [{beat: at, do: "eq.trade", deck: "mix", arg: {bands: list.join(","), beats, floor: f, curve}, label},
                ...list.map(b => check(at + beats, "mix", b, label))];
    }

    function stab({at = -0.5, deck = "out", band = "mid", beats = 0.5} = {}) {
        validate(at, deck, band, beats);
        if (beats > 1) throw new RangeError("An EQ stab lasts at most one beat");
        return [{beat: at, do: "eq.stab", deck, arg: {band}, label: "Stab " + band + " EQ"},
                {beat: at + beats, do: "eq.release", deck, arg: {band}, label: "Release " + band + " EQ"}];
    }

    // ── Designer builders ────────────────────────────────────────────────

    // Hats first: before the incoming deck is audible its lows park at the
    // floor and mids duck; the highs ride in alone at `entry`, the mids open
    // over `midBeats`, and the bass changes hands on the 1 at `swapAt`.
    function highsFirstEntry({entry = -32, swapAt = 0, mids = "duck", midBeats = 16, swap = "snap"} = {}) {
        if (!onGrid(entry) || entry % 4 !== 0 || swapAt % 4 !== 0 || entry + midBeats + 4 > swapAt)
            throw new RangeError("Enter on a bar, open the mids, then swap the bass on a later 1");
        const prep = entry - 8;
        return [
            ...sweep({at: prep, deck: "in", band: "low", to: LEVELS.floor, beats: 4, curve: "easeOut"}),
            ...sweep({at: prep, deck: "in", band: "mid", to: level(mids), beats: 4, curve: "easeOut"}),
            ...restore({at: entry + 4, deck: "in", band: "mid", beats: midBeats, curve: "sCurve"}),
            ...bassSwapOn1({at: swapAt, prep: null, swap})
        ];
    }

    // The bass changes hands exactly on the 1: snap (1 beat), roll (2) or glide (4).
    function bassSwapOn1({at = 0, prep = at - 32, swap = "snap"} = {}) {
        return bassSwap({at, prep, beats: level(swap, SWAPS, "swap")});
    }

    // The incoming melody takes over: mids trade over a phrase.
    function midTrade({at = -16, beats = 8, floor = "duck", withHighs = false} = {}) {
        return trade({at, bands: withHighs ? ["mid", "high"] : ["mid"], beats, floor});
    }

    // Sidechain-style bass breathing: dip on every kick, swell back by the next.
    // Default: the outgoing bass pumps for the two bars before a swap on 0,
    // while the incoming bass is parked, and ends at full a bar before the 1.
    function pumpBass({at = -12, bars = 2, deck = "out", depth = "pump"} = {}) {
        const d = level(depth, PUMPS, "pump depth");
        if (d < 0.05 || d >= 0.5 || !onGrid(at) || at % 4 !== 0 || !Number.isInteger(bars) || bars < 1 || bars > 8 || !["in", "out"].includes(deck))
            throw new RangeError("Pump the bass from a bar line for 1–8 bars");
        const steps = [];
        for (let b = 0; b < bars * 4; b++) {
            steps.push({beat: at + b, do: "eq.ramp", deck, arg: {band: "low", to: d, beats: 0.25, curve: "easeOut"}, label: "Pump bass"});
            steps.push({beat: at + b + 0.25, do: "eq.restore", deck, arg: {band: "low", beats: 0.75, curve: "easeIn"}, label: "Pump bass"});
        }
        steps.push(check(at + bars * 4, deck, "low", "Pump bass"));
        return steps;
    }

    // Thin the outgoing deck away: mids sink first, highs follow, nothing hard.
    function eqFadeOut({at = -16, beats = 16, to = "deep"} = {}) {
        const t = level(to);
        if (!onGrid(beats) || beats < 4) throw new RangeError("An EQ fade-out lasts at least a bar");
        const half = Math.round(beats * 2) / 4;
        return [
            ...sweep({at, deck: "out", band: "mid", to: t, beats: half, curve: "sCurve"}),
            ...sweep({at: at + half, deck: "out", band: "high", to: t, beats: beats - half, curve: "easeIn"})
        ];
    }

    // Long hypnotic weave: highs trade, then mids, then the bass glides on the 1.
    function hypnoticWeave({at = 0, bars = 16, swap = "glide"} = {}) {
        if (at % 4 !== 0 || ![8,16,32].includes(bars))
            throw new RangeError("A weave spans 8–32 bars ending on a 1");
        const span = bars * 4, entry = at - span, third = Math.floor(span / 12) * 4;
        return [
            ...sweep({at: entry - 8, deck: "in", band: "low", to: LEVELS.floor, beats: 4, curve: "easeOut"}),
            ...sweep({at: entry - 8, deck: "in", band: "mid", to: LEVELS.deep, beats: 4, curve: "easeOut"}),
            ...sweep({at: entry - 8, deck: "in", band: "high", to: LEVELS.duck, beats: 4, curve: "easeOut"}),
            ...trade({at: entry + 4, bands: ["high"], beats: third, floor: "duck"}),
            ...trade({at: entry + 4 + third, bands: ["mid"], beats: third, floor: "duck"}),
            ...bassSwapOn1({at, prep: null, swap})
        ];
    }

    // ── Validator ────────────────────────────────────────────────────────

    const ease = {
        linear: x => x, easeIn: x => x * x, easeOut: x => 1 - (1 - x) * (1 - x),
        sCurve: x => x * x * (3 - 2 * x), exp: x => x * x * x, log: x => 1 - Math.pow(1 - x, 3),
        constantPower: x => Math.sin(x * Math.PI / 2)
    };
    const AUDIBLE_IN = new Set(["play", "slam", "xfade", "fade", "cutTo", "transition"]);

    // ctx: {inAudibleAt, outSilentAt, outEndsSilent = true, filtered: {in: [a, b], out: [a, b]}}
    // Returns [{beat, deck, band, rule, message}] — empty when the EQ plan is clean.
    function eqViolations(steps, ctx = {}) {
        if (!Array.isArray(steps) || steps.length > 256 || steps.some(s => !s || !onGrid(s.beat) || Math.abs(s.beat) > 4096 ||
            (s.arg && typeof s.arg === "object" && s.arg.beats !== undefined &&
                (!Number.isFinite(s.arg.beats) || Math.abs(s.arg.beats) > 4096))))
            return [{rule:"invalid", message:"Invalid timing in EQ schedule"}];
        const list = steps.slice().sort((a, b) => a.beat - b.beat);
        const out = [];
        const flag = (beat, deck, band, rule, message) => out.push({beat, deck, band, rule, message});
        const argBand = s => (s.arg && typeof s.arg === "object" ? s.arg.band : s.arg) || "low";
        if (!list.length) return out;

        let inAudible = ctx.inAudibleAt;
        if (!Number.isFinite(inAudible)) {
            const p = list.find(s => s.deck !== "out" && (AUDIBLE_IN.has(s.do) || /^(xf|fader)\./.test(s.do)));
            const firstIn = list.find(s => s.deck === "in" && /^eq\./.test(s.do));
            inAudible = p ? p.beat : firstIn && firstIn.do === "eq.ramp" ? firstIn.beat + firstIn.arg.beats : list[0].beat;
        }
        const outSilent = Number.isFinite(ctx.outSilentAt) ? ctx.outSilentAt : Infinity;
        const audible = (deck, beat) => deck === "in" ? beat >= inAudible : beat < outSilent;

        // Piecewise value of each knob: segments {start, end, from, to, curve}.
        const lanes = {};
        const lane = (deck, band) => lanes[deck + band] || (lanes[deck + band] = {deck, band, segs: [], stab: null});
        const valueAt = (L, beat) => {
            let v = NEUTRAL;
            for (const s of L.segs) {
                if (beat < s.start) break;
                const t = s.end > s.start ? Math.min(1, (beat - s.start) / (s.end - s.start)) : 1;
                v = s.from + (s.to - s.from) * (ease[s.curve] || ease.sCurve)(t);
            }
            return v;
        };
        const move = (deck, band, start, to, beats, curve, kind) => {
            const L = lane(deck, band);
            const from = valueAt(L, start);
            L.segs = L.segs.filter(s => s.start < start);
            if (L.segs.length) { const last = L.segs[L.segs.length - 1]; if (last.end > start) { last.to = from; last.end = start; last.curve = "linear"; } }
            L.segs.push({start, end: start + Math.max(0, beats), from, to, curve: curve || "sCurve"});
            const full = (to <= 0.01 || from <= 0.01) && Math.abs(to - from) >= 0.2;
            if (full && kind !== "swap" && (beats < 1 || curve === "linear") && audible(deck, start))
                flag(start, deck, band, "abruptKill", "Un-eased full " + band + " cut on an audible deck");
        };

        for (const s of list) {
            const a = s.arg && typeof s.arg === "object" ? s.arg : {};
            const band = argBand(s);
            switch (s.do) {
            case "eq.ramp": move(s.deck, band, s.beat, a.to, a.beats ?? 4, a.curve); break;
            case "eq.restore": {
                const L = lane(s.deck, band);
                if (L.stab !== null) {
                    if (s.beat - L.stab > 1) flag(L.stab, s.deck, band, "longStab", "A stab is released within one beat");
                    L.stab = null;
                }
                if (!(a.beats >= 0.5) || (a.curve === "linear" && a.beats < 4))
                    flag(s.beat, s.deck, band, "abruptKill", "Un-eased " + band + " restore");
                move(s.deck, band, s.beat, NEUTRAL, a.beats ?? 4, a.curve, "restore");
                break;
            }
            case "eq.carve":
                if (!(a.depth >= 0.1 && a.depth <= 0.8)) flag(s.beat, s.deck, band, "carveDepth", "A carve dips 10–80 %");
                move(s.deck, band, s.beat, NEUTRAL * (1 - (a.depth ?? 0.4)), a.beats ?? 4, a.curve);
                break;
            case "eq.swap": {
                const floor = a.floor ?? (band === "low" ? 0.05 : 0.3);
                if (band === "low" && (s.beat !== 0 || (a.beats ?? 1) < 1)) flag(s.beat, "mix", band, "abruptKill", "Bass swap off the 1");
                move("out", band, s.beat, floor, a.beats ?? 1, a.curve, "swap");
                move("in", band, s.beat, NEUTRAL, a.beats ?? 1, a.curve, "swap");
                break;
            }
            case "eq.trade":
                for (const b of String(a.bands || a.band || "mid").split(/[,+ ]+/).filter(Boolean)) {
                    if (b === "low") flag(s.beat, "mix", b, "bassTrade", "Bass changes hands with a swap on the 1, not a trade");
                    move("out", b, s.beat, a.floor ?? 0.3, a.beats ?? 8, a.curve);
                    move("in", b, s.beat, NEUTRAL, a.beats ?? 8, a.curve);
                }
                break;
            case "eq.stab": {
                const L = lane(s.deck, band);
                if (L.stab !== null) flag(s.beat, s.deck, band, "longStab", "A second stab needs the first release");
                L.stab = s.beat;
                L.segs.push({start: s.beat, end: s.beat, from: 0, to: 0, curve: "linear", stab: valueAt(L, s.beat)});
                break;
            }
            case "eq.release": {
                const L = lane(s.deck, band);
                if (L.stab === null) break;
                if (s.beat - L.stab > 1) flag(L.stab, s.deck, band, "longStab", "A stab is released within one beat");
                const back = [...L.segs].reverse().find(x => x.stab !== undefined).stab;
                L.segs.push({start: s.beat, end: s.beat, from: back, to: back, curve: "linear"});
                L.stab = null;
                break;
            }
            case "eqKill": case "lowKill": case "eqRestore": case "lowRestore": {
                const b = s.do.startsWith("low") ? "low" : band, kill = s.do.endsWith("Kill");
                const other = s.deck === "out" ? "in" : "out";
                const swapPair = b === "low" && s.beat === 0 && list.some(x => x !== s && x.beat === s.beat &&
                    x.deck === other && (x.do.endsWith(kill ? "Restore" : "Kill")) && (x.do.startsWith("low") || argBand(x) === "low"));
                if (audible(s.deck, s.beat) && !swapPair)
                    flag(s.beat, s.deck, b, "abruptKill", "Hard " + b + (kill ? " kill" : " un-kill") + " on an audible deck");
                const L = lane(s.deck, b);
                L.segs.push({start: s.beat, end: s.beat, from: kill ? 0 : NEUTRAL, to: kill ? 0 : NEUTRAL, curve: "linear"});
                break;
            }
            }
        }

        // Unreleased stabs.
        for (const L of Object.values(lanes))
            if (L.stab !== null) flag(L.stab, L.deck, L.band, "longStab", "A stab was never released");

        // Two full basses together for more than one beat.
        const filtered = (deck, beat) => {
            const w = ctx.filtered && ctx.filtered[deck];
            return Array.isArray(w) && beat >= w[0] && beat < w[1];
        };
        const lo = lane("in", "low"), lo2 = lane("out", "low");
        const end = Math.max(...list.map(s => s.beat + ((s.arg && s.arg.beats) || 0)));
        let run = 0, runStart = null;
        for (let b = Math.max(list[0].beat, inAudible); b <= Math.min(end, outSilent); b += 0.25) {
            const both = audible("in", b) && audible("out", b) && !filtered("in", b) && !filtered("out", b) &&
                valueAt(lo, b) >= 0.4 && valueAt(lo2, b) >= 0.4;
            if (both) { if (runStart === null) runStart = b; run += 0.25; } else { run = 0; runStart = null; }
            if (run > 1) { flag(runStart, "mix", "low", "doubleBass", "Two full basses together for more than a beat"); break; }
        }

        // Nothing left non-neutral at the end (the outgoing deck may stay ducked
        // when it goes silent: tidy restores it exactly).
        for (const L of Object.values(lanes)) {
            if (L.deck === "out" && ctx.outEndsSilent !== false) continue;
            const v = valueAt(L, Infinity);
            if (Math.abs(v - NEUTRAL) > 0.01)
                flag(end, L.deck, L.band, "leftOpen", "The " + (L.deck === "in" ? "incoming " : "outgoing ") + L.band + "s end at " + Math.round(v * 100) + "%");
        }
        return out;
    }

    const api = {
        LEVELS, CARVES, SWAPS, PUMPS,
        sweep, restore, carve, bassSwap, trade, stab,
        highsFirstEntry, bassSwapOn1, midTrade, pumpBass, eqFadeOut, hypnoticWeave,
        eqViolations
    };
    T.eq = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
