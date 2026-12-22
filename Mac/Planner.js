"use strict";
// Relay set planner. Pure functions only: nothing here touches djay.
// Technique modules (Mac/techniques/*.js) register on globalThis.RelayTechniques:
// the app loads them before this file; under Node they are required here.
if (typeof module !== "undefined" && typeof require === "function" && !globalThis.RelayTechniques) require("./techniques/index.js");
// Song order inside one tempo lane, harmonic compatibility, the energy arc
// and the transition for each pair of songs. Every transition is built from
// the aspect modules' verbs and must pass validateMove (the owner's banned
// patterns, docs/aspects/CONTRACT.md §5) before it is returned.

function tech() {
    const t = globalThis.RelayTechniques;
    if (!t || !t.tempo || !t.phrase || !t.eq || !t.crossfader) throw new Error("Relay's technique modules are missing.");
    return t;
}

// ---------------------------------------------------------------- keys
// Camelot wheel: number 1–12, A = minor, B = major. Unknown labels → null.
function camelot(raw) {
    const v = String(raw || "").trim().replace(/♯|sharp/gi, "#").replace(/♭|flat/gi, "b");
    if (!v) return null;
    const code = /^0?(1[0-2]|[1-9])\s*([AB])$/i.exec(v);
    if (code) return { n: +code[1], m: code[2].toUpperCase() };
    const note = /^([A-G])\s*([#b]?)\s*(maj(?:or)?|min(?:or)?|m|-)?$/i.exec(v);
    if (!note) return null;
    const suffix = (note[3] || "").toLowerCase();
    const minor = suffix === "m" || suffix === "-" || suffix.startsWith("min");
    const pitch = ({ C: 0, D: 2, E: 4, F: 5, G: 7, A: 9, B: 11 })[note[1].toUpperCase()] +
        (note[2] === "#" ? 1 : note[2] === "b" ? -1 : 0);
    // Relative major pitch class for minor keys (A minor → C major).
    const major = ((pitch + (minor ? 3 : 0)) % 12 + 12) % 12;
    const n = [8, 3, 10, 5, 12, 7, 2, 9, 4, 11, 6, 1][major];
    return { n, m: minor ? "A" : "B" };
}
function camelotLabel(raw) {
    const k = camelot(raw);
    return k ? k.n + k.m : "";
}
// Compatibility from a → b. score 1 = perfect, 0 = clash. null when unknown.
function keyRelation(a, b) {
    const x = camelot(a), y = camelot(b);
    if (!x || !y) return null;
    const step = ((y.n - x.n) % 12 + 12) % 12;          // clockwise steps
    const same = x.m === y.m;
    if (step === 0 && same) return { score: 1, label: "Same key" };
    if (step === 0) return { score: 0.86, label: "Relative " + (y.m === "A" ? "minor" : "major") };
    if (same && (step === 1 || step === 11)) return { score: 0.9, label: step === 1 ? "Harmonic +1" : "Harmonic −1" };
    if (same && step === 2) return { score: 0.62, label: "Energy boost +2" };
    if (same && step === 7) return { score: 0.58, label: "Semitone lift" };
    if (!same && (step === 1 || step === 11)) return { score: 0.6, label: "Diagonal mix" };
    if (same && (step === 10 || step === 5)) return { score: 0.4, label: "Wide key move" };
    return { score: 0.12, label: "Key clash" };
}

// --------------------------------------------------------------- tempo
const validBpm = v => Number.isFinite(v) && v >= 40 && v <= 250;
// Any reading at all: a known tempo outside 40–250 is never in the lane.
const knownBpm = v => Number.isFinite(v) && v > 0;
// A display label for the pair. Half and double time are named so the board
// can say why a song was refused; they never count as a match.
function tempoRelation(a, b) {
    if (!validBpm(a) || !validBpm(b)) return null;
    let best = null;
    for (const [factor, kind] of [[1, "straight"], [2, "double"], [0.5, "half"]]) {
        const target = b * factor;
        const pct = Math.abs(target / a - 1);
        if (!best || pct < best.pct) best = { pct, kind, shift: a / target - 1 };
    }
    const lane = inTempoLane(a, b);
    const pct = best.pct;
    const score = best.kind !== "straight" ? 0 : pct <= 0.02 ? 1 : pct <= 0.06 ? 1 - (pct - 0.02) * 10 : Math.max(0, 0.6 - (pct - 0.06) * 12);
    const label = pct < 0.005 && best.kind === "straight" ? "Tempo match" :
        (best.kind !== "straight" ? (best.kind === "double" ? "Double time " : "Half time ") : "Tempo ") +
        (b * (best.kind === "double" ? 2 : best.kind === "half" ? 0.5 : 1) < a ? "−" : "+") + (pct * 100).toFixed(1) + "%";
    return { pct, kind: best.kind, score: lane ? score : 0, label, syncable: lane, lane };
}
// The owner's single tempo lane: never half/double time, nothing 6 % or more
// slower, nothing more than 6 % faster. Unknown tempos are left to the
// post-load check.
function inTempoLane(current, next) {
    const t = tech().tempo;
    if (!knownBpm(current) || !knownBpm(next)) return true;
    return t.gridRelation(current, next) === "straight" && t.inLane(current, next);
}

// -------------------------------------------------------------- energy
const genreEnergy = [
    [/\b(hard ?style|hardcore|drum ?(?:&|and|n) ?bass|dnb|dubstep|trap|big ?room|electro|edm|hard ?techno)\b/, 0.92],
    [/\b(techno|tech ?house|house|dance|club|trance|garage|bass|future|progressive)\b/, 0.74],
    [/\b(pop|hip.?hop|rap|r&b|funk|disco|latin|reggaeton|afro|rock|indie dance)\b/, 0.58],
    [/\b(indie|alternative|soul|reggae|world|electronic)\b/, 0.48],
    [/\b(ambient|chill|downtempo|lo.?fi|acoustic|classical|jazz|folk|singer|ballad|soundtrack|piano)\b/, 0.26]
];
// Energy per track on 0–1. Prefer an explicit 1–10 energy column, otherwise
// blend relative tempo inside this source with genre hints.
function estimateEnergy(tracks) {
    // Keep equal tempos together and never reinterpret a slow beat grid.
    const tempos = tracks.map(t => t.bpm).filter(validBpm).sort((a, b) => a - b);
    const ranks = new Map();
    for (let i = 0; i < tempos.length;) {
        let end = i + 1;
        while (end < tempos.length && tempos[i] === tempos[end]) end++;
        ranks.set(tempos[i], tempos.length < 2 ? 0.5 : (i + end - 1) / (2 * (tempos.length - 1)));
        i = end;
    }
    return tracks.map(t => {
        if (Number.isFinite(t.energy) && t.energy >= 1 && t.energy <= 10) return { value: (t.energy - 1) / 9, source: "energy" };
        const g = String(t.genre || "").toLowerCase();
        const hint = genreEnergy.find(([rx]) => rx.test(g));
        const r = ranks.get(t.bpm) ?? null;
        if (r === null && !hint) return { value: 0.5, source: "none" };
        if (r === null) return { value: hint[1], source: "genre" };
        if (!hint) return { value: 0.2 + 0.7 * r, source: "tempo" };
        return { value: 0.55 * hint[1] + 0.45 * (0.2 + 0.7 * r), source: "tempo+genre" };
    });
}
// Desired energy at progress p (0 → 1) through the set.
function energyTarget(shape, p) {
    const q = Math.max(0, Math.min(1, p));
    const smooth = x => x * x * (3 - 2 * x);
    switch (shape) {
        case "lift": return 0.28 + 0.66 * smooth(q);                    // steady rise
        case "peak": return 0.82 + 0.12 * Math.sin(q * Math.PI * 3);     // festival peak time
        case "arc": {                                                  // warm-up, breather, peak, release
            const pts = [[0, 0.3], [0.3, 0.6], [0.42, 0.48], [0.72, 0.96], [0.88, 0.85], [1, 0.58]];
            for (let i = 1; i < pts.length; i++) if (q <= pts[i][0]) {
                const [x0, y0] = pts[i - 1], [x1, y1] = pts[i];
                return y0 + (y1 - y0) * smooth((q - x0) / (x1 - x0));
            }
            return 0.58;
        }
        default: return 0.55 + 0.07 * Math.sin(q * Math.PI * 2);        // flow: gentle wave
    }
}

// ------------------------------------------------------------- artists
const cleanText = x => String(x || "").normalize("NFC").trim().replace(/[‘’]/g, "'").toLowerCase().replace(/\s+/g, " ");
function artistList(name) {
    return cleanText(name).split(/\s+(?:ft\.?|feat\.?|featuring|x|&|and|vs\.?|with)\s+|,\s*|\s*\/\s*/).map(x => x.trim()).filter(Boolean);
}

// --------------------------------------------------------------- styles
// `mainstage` is the default: Tomorrowland drops, hard-techno layers and
// hypnotic weaves chosen per section pair. Weights are preferences inside
// each style; `leads` are layer lengths in bars (first = preferred);
// `rise` is the move intensity at the start and end of the set (the energy
// arc); `pace` is seconds per song.
const STYLES = {
    mainstage: { name: "Mainstage techno", leads: [8, 16], rise: [0.5, 0.95], pace: [32, 44], curve: "mainstage",
        moves: { dropSwap: 3, doubleDrop: 2.6, switchUp: 2.8, tensionSwitch: 2.5, layerBlend: 2.6, filterBlend: 2.1, rollingSwap: 2.3, echoBlend: 1.9 },
        fallback: ["layerBlend", "echoBlend", "filterBlend", "rollingSwap", "phraseCut"] },
    techno: { name: "Hard techno", leads: [8, 16, 32], rise: [0.58, 0.88], pace: [36, 52], curve: "techno",
        moves: { rollingSwap: 3, percussionTrade: 2.45, pressureSwap: 2.8, drumLayer: 2.6, echoBlend: 2.4, tensionSwitch: 1.8, switchUp: 1.3 },
        fallback: ["rollingSwap", "pressureSwap", "drumLayer", "percussionTrade", "echoBlend"] },
    hypnotic: { name: "Hypnotic", leads: [32, 64, 16], rise: [0.3, 0.5], pace: [96, 124], curve: "hypnotic",
        moves: { hypnoticWeave: 3, pulseLayer: 2.6, breathingBlend: 2.8, filterBlend: 2.4, layerBlend: 1.9 },
        fallback: ["hypnoticWeave", "breathingBlend", "pulseLayer", "filterBlend", "layerBlend"] },
    festival: { name: "Festival", leads: [8, 16], rise: [0.56, 0.97], pace: [28, 40], curve: "festival",
        moves: { anthemRise: 2.4, dropSwap: 3, doubleDrop: 3, switchUp: 3, tensionSwitch: 2.6, echoBlend: 1.6, layerBlend: 1.4, filterBlend: 1, phraseCut: 1.5 },
        fallback: ["anthemRise", "echoBlend", "phraseCut", "filterBlend", "layerBlend"] },
    auto: { name: "Auto", leads: [8, 16], rise: [0.5, 0.94], pace: [32, 44], curve: "mainstage",
        moves: { anthemRise: 1.4, hookReveal: 1.6, drumAnswer: 1.6, callResponse: 1.6, percussionTrade: 1.8, dropSwap: 2.8, doubleDrop: 2.4, switchUp: 2.6, tensionSwitch: 2.2, layerBlend: 2, filterBlend: 1.7, rollingSwap: 2, echoBlend: 1.8, drumLayer: 1.4 },
        fallback: ["layerBlend", "echoBlend", "rollingSwap", "filterBlend", "phraseCut"] },
    edit: { name: "Live edits", leads: [8, 16], rise: [0.38, 0.88], pace: [30, 44], curve: "edit",
        moves: { hookReveal: 3, callResponse: 3, layerBlend: 1.9, switchUp: 3, echoBlend: 2.6, phraseCut: 2.4, dropSwap: 2.2, tensionSwitch: 1.8 },
        fallback: ["hookReveal", "callResponse", "phraseCut", "echoBlend", "layerBlend"] },
    latin: { name: "Latin groove", leads: [8, 16], rise: [0.45, 0.72], pace: [40, 56], curve: "latin",
        moves: { percussionTrade: 3, drumAnswer: 2.8, layerBlend: 2.4, drumLayer: 2.2, filterBlend: 2.4, echoBlend: 2.2, dropSwap: 1.6 },
        fallback: ["percussionTrade", "drumAnswer", "layerBlend", "drumLayer", "filterBlend", "echoBlend"] },
    cut: { name: "Cuts", leads: [8], rise: [0.75, 0.8], pace: [26, 36], curve: null,
        moves: { phraseCut: 3, switchUp: 2.6, callResponse: 1.8, echoBlend: 1, layerBlend: 1 },
        fallback: ["phraseCut", "callResponse", "echoBlend", "layerBlend"] },
    native: { name: "djay transitions", leads: [8], rise: [0.5, 0.5], pace: [45, 270], curve: null, moves: {}, fallback: ["native"] }
};
// What the new song plays when it takes over. A DJ set lives on its drops:
// the swap belongs on one, or on a chorus, not in a verse or an intro.
const DROPS_FIRST = { drop: 3.2, hook: 1.6, groove: 0, verse: -2.5, other: -1.5, build: -4, break: -4, intro: -5, outro: -6 };
const LANDINGS = {
    mainstage: DROPS_FIRST, festival: DROPS_FIRST, auto: DROPS_FIRST, edit: DROPS_FIRST, cut: DROPS_FIRST,
    techno: { ...DROPS_FIRST, drop: 2.6, hook: 0.6, groove: 0.8 }, latin: { ...DROPS_FIRST, drop: 1.6, hook: 1, groove: 0.8 }
};
// Bars of the new song that should still follow the swap. Less than this and
// the next mix has to be rushed.
const PLAY_ON = 52;
// Relay needs about 24 bars to load, check and mix in the next song, and a
// load that djay turns down costs a few more. A landing with less room than this
// is taken only when nothing else fits.
// Points lost per bar that a swap comes later than aimed.
const LATE = [0.32, 0.45];
const MIN_STAY = 42;
// Points lost for a swap onto the verse that follows the intro.
const FIRST_VERSE = 2.5;
// Every style except the hypnotic one leaves in four bars after an eight-bar
// layer: in, swap on the 1, out. A long double-play sounds like a crossfade.
const quickExit = (style, lead) => resolveStyle(style) !== "hypnotic" && lead <= 16;
const exitBeats = (id, style, lead) => MOVES[id].quick && quickExit(style, lead) ? 16 : MOVES[id].exit;
const STYLE_ALIAS = { "": "mainstage", default: "mainstage", hardtechno: "techno", "hard-techno": "techno", hard: "techno" };
function resolveStyle(style) {
    const s = String(style ?? "").toLowerCase();
    return Object.hasOwn(STYLES, s) ? s : Object.hasOwn(STYLE_ALIAS, s) ? STYLE_ALIAS[s] : "mainstage";
}
const STYLE_GENRE = {
    edit: /\b(garage|ukg|breaks?|breakbeat|electronica|dance pop|melodic house|vocal house|progressive house|trance)\b/i,
    hypnotic: /\b(minimal|melodic techno|progressive house|deep tech|hypnotic)\b/i,
    techno: /\b(techno|acid|industrial|hard groove|hardgroove)\b/i,
    mainstage: /\b(techno|big ?room|mainstage|peak time|melodic techno|progressive)\b/i,
    festival: /\b(big ?room|edm|electro|festival|future rave|progressive house)\b/i,
    latin: /\b(latin|afro|tribal|afrobeats?|afrohouse|organic house|reggaeton|dembow|salsa|baile funk)\b/i
};
// Mix annotations can distinguish versions of a track when the genre
// field is blank. They are a preference only, never evidence of a drop,
// vocals or grid. Keep the title out of every score and transition report.
const MIX_HINT = {
    festival: /\b(?:festival|mainstage|big room) (?:mix|edit|remix)\b/i,
    techno: /\b(?:hard techno|warehouse|industrial|rave|hardgroove) (?:mix|edit|remix)\b/i,
    hypnotic: /\b(?:dub|deep|hypnotic|minimal) (?:mix|edit|remix)\b/i,
    edit: /\b(?:live|vocal|piano|melodic) (?:mix|edit|remix)\b/i,
    latin: /\b(?:latin|tribal|afro|dembow) (?:mix|edit|remix)\b/i,
    mainstage: /\b(?:club|extended|peak time) (?:mix|edit|remix)\b/i
};
function genreFit(style, t) {
    const genre = Object.hasOwn(STYLE_GENRE, style) && STYLE_GENRE[style].test(t.genre || "") ? 2.4 : 0;
    const mix = Object.hasOwn(MIX_HINT, style) && MIX_HINT[style].test(t.title || "") ? 1.2 : 0;
    return genre + mix;
}
// Long layers need keys that sit together.
const longLayerStyle = style => ["hypnotic", "techno", "mainstage", "latin", "auto"].includes(style);
// The selected energy shape governs both the songs and the arrangements.
// Keep hard techno driving through the valleys and allow more contrast in
// festival and live edits. Only the arrangement breathes, never the tempo.
const ENERGY_RANGE = {
    techno: [0.54, 0.98], hypnotic: [0.32, 0.71], latin: [0.42, 0.84],
    festival: [0.35, 1], edit: [0.23, 0.96], mainstage: [0.37, 0.98]
};
function songTarget(style, shape, p) {
    const [low, high] = ENERGY_RANGE[style] || [0.25, 0.97];
    return low + (high - low) * energyTarget(shape, p);
}
function intensityTarget(style, progress, shape) {
    const [a, b] = STYLES[resolveStyle(style)].rise;
    const p = Number.isFinite(progress) ? Math.max(0, Math.min(1, progress)) : 0.5;
    const level = shape ? Math.max(0, Math.min(1, (energyTarget(shape, p) - 0.3) / 0.66)) : p;
    return a + (b - a) * level;
}

// Called only while the new track is parked on the silent deck. Every style
// keeps the tempo lane (no edit or cut exemption). Unknown keys don't
// disqualify a song; a long-layer style asks for a closer key when it can.
function auditionReason(style, bpm, nextBpm, key, nextKey, opts = {}) {
    const s = resolveStyle(style);
    const lane = tech().tempo.auditionReasonV2(laneStyle(s), opts.nativeBpm ?? bpm, nextBpm,
        { live: opts.live ?? bpm, progress: opts.progress, start: opts.start, requireKnown: true });
    if (lane) return lane;
    const harmony = keyRelation(key, nextKey);
    return longLayerStyle(s) && harmony && harmony.score < 0.4 ? "Keys too far apart for a long layer" : "";
}
// The tempo module's style lanes (start, peak and allowed change).
const laneStyle = style => {
    const s = resolveStyle(style);
    return s === "techno" ? "techno" : s === "hypnotic" ? "hypnotic" : ["festival", "edit", "cut"].includes(s) ? "festival" : "mainstage";
};

// --------------------------------------------------------------- order
// Beam search over the source. Cost combines the tempo lane (rising slowly,
// never out of lane), key, energy shape, artist spacing, taste and a
// little seeded variety.
function planSet(songs, favorites, limit, shape, seed, style = "mainstage") {
    if (!Array.isArray(songs) || !Array.isArray(favorites) || !Number.isInteger(limit) || limit < 1 || limit > 200 ||
        !["flow", "lift", "arc", "peak"].includes(shape)) throw new Error("Invalid set");
    const T = tech().tempo, lane = laneStyle(style), s = resolveStyle(style);
    const seen = new Set(), pool = [];
    for (const [i, t] of songs.entries()) {
        const title = cleanText(t.title);
        if (!title || seen.has(title) || (t.seconds > 0 && t.seconds < 28) || t.disabled) continue;
        if (knownBpm(t.bpm) && !validBpm(t.bpm)) continue;
        seen.add(title);
        pool.push({ ...t, i, title, artists: artistList(t.artist), bpm: validBpm(t.bpm) ? t.bpm : 0 });
    }
    const energies = estimateEnergy(pool);
    pool.forEach((t, k) => { t.e = energies[k].value; t.eSource = energies[k].source; });
    const fav = new Map();
    for (const f of favorites) for (const a of new Set(artistList(f.artist))) fav.set(a, 1 + (fav.get(a) || 0));
    const liked = new Set(favorites.map(f => cleanText(f.title) + "\t" + cleanText(f.artist)));
    const taste = t => {
        let x = 0;
        for (const a of t.artists) x = Math.max(x, Math.min(3, 1.4 * Math.log2(1 + (fav.get(a) || 0))));
        return x + (liked.has(t.title + "\t" + cleanText(t.artist)) ? 1.2 : 0);
    };
    let r = (seed >>> 0) || 1;
    const random = () => { r = (Math.imul(1664525, r) + 1013904223) >>> 0; return r / 4294967296; };
    const openerNoise = pool.map(() => random() * 1.2);
    const styleFit = pool.map(t => genreFit(s, t));
    const noise = pool.map(() => []);
    const jitter = (a, b) => (noise[a][b] ||= 0.001 + random() * 1.1);
    const count = Math.min(pool.length, limit);
    if (!count) return { order: [], mode: shape, notes: [], energySource: "none", tempos: 0, keys: 0, fit: 0 };
    const startBpm = T.styleLane(lane).start;
    const targets = Array.from({ length: count }, (_, i) => songTarget(s, shape, count > 1 ? i / (count - 1) : 0));
    // Songs with a known tempo that could follow each one as an opener. An
    // unknown tempo proves nothing: it may be the one 174 BPM song in the list.
    const followers = pool.map(t => !t.bpm ? 0 : pool.filter(o => o !== t && o.bpm && inTempoLane(t.bpm, o.bpm) &&
        !o.artists.some(a => t.artists.includes(a))).length);
    const connected = Math.min(3, Math.max(0, ...followers));
    const step = (prevIdx, idx, pos, history, firstIndex = history[0]) => {
        const t = pool[idx];
        const p = count > 1 ? pos / (count - 1) : 0;
        let cost = Math.abs(t.e - targets[pos]) * (shape === "flow" ? 5 : 8) - taste(t) * (pos === 0 ? 2 : 1.1) - styleFit[idx];
        if (prevIdx >= 0) {
            const prev = pool[prevIdx];
            if (prev.bpm && t.bpm) {
                if (!inTempoLane(prev.bpm, t.bpm)) return Infinity;
                else {
                    const first = pool[firstIndex].bpm;
                    cost += (1 - T.nextScore(lane, prev.bpm, t.bpm, { progress: p, start: first || undefined })) * 10;
                    if (t.bpm < prev.bpm) cost += 3.5 + (prev.bpm / t.bpm - 1) * 80;
                }
            } else cost += prev.bpm || t.bpm ? 3 : 1.2;
            const key = keyRelation(prev.key, t.key);
            cost += key ? (1 - key.score) * 7 : 1.6;
            cost += Math.max(0, Math.abs(t.e - prev.e) - 0.25) * 10;
            if (prev.genre && t.genre && cleanText(prev.genre) !== cleanText(t.genre)) cost += 0.8;
            cost += jitter(prevIdx, idx);
        } else {
            // Open near the style's starting tempo, leaving room to climb.
            if (t.bpm) cost += Math.abs(t.bpm / startBpm - 1) * 30 + (t.bpm > startBpm ? 2 : 0);
            cost += openerNoise[idx];
            if (count > 1) cost += Math.max(0, connected - followers[idx]) * 12;
            // Do not let several isolated openers exhaust the beam before
            // it reaches a playable pair elsewhere in the source.
            if (count > 1 && t.bpm && !pool.some(other => other !== t && (!other.bpm || inTempoLane(t.bpm, other.bpm))))
                cost += 100;
        }
        // Artist spacing: never back to back, avoid within four tracks.
        for (let back = 1; back <= Math.min(4, history.length); back++) {
            const other = pool[history[history.length - back]];
            if (other.artists.some(a => t.artists.includes(a))) cost += back === 1 ? 14 : 6 / back;
        }
        return cost;
    };
    const width = pool.length > 120 ? 4 : 6, branch = 10;
    let beams = [{ seq: [], cost: 0, used: new Set() }];
    for (let pos = 0; pos < count; pos++) {
        const next = [];
        for (const beam of beams) {
            const prevIdx = beam.seq.length ? beam.seq[beam.seq.length - 1] : -1;
            const options = [];
            for (let idx = 0; idx < pool.length; idx++) {
                if (beam.used.has(idx)) continue;
                const cost = step(prevIdx, idx, pos, beam.seq);
                if (Number.isFinite(cost)) options.push([cost, idx]);
            }
            options.sort((a, b) => a[0] - b[0]);
            for (const [c, idx] of options.slice(0, branch)) next.push({ beam, idx, cost: beam.cost + c });
        }
        next.sort((a, b) => a.cost - b.cost);
        const chosen = [], keys = new Set();
        for (const n of next) {
            const sig = n.beam.seq.slice(-2).join(",") + ">" + n.idx + "|" + n.beam.seq.length;
            if (keys.has(sig)) continue;
            keys.add(sig);
            const used = new Set(n.beam.used); used.add(n.idx);
            chosen.push({ seq: [...n.beam.seq, n.idx], cost: n.cost, used });
            if (chosen.length >= width) break;
        }
        // A disconnected source can run out of compatible neighbours.
        // Return a shorter lane rather than scheduling a half-time jump.
        if (!chosen.length) break;
        beams = chosen;
    }
    // Improve the whole order: reverse segments and relocate songs while the
    // full cost drops.
    let best = beams[0].seq.slice();
    // A relocation affects its own segment and at most four successors.
    // Changing the opener affects the tempo target for the entire set.
    const total = (seq, from, to) => {
        let cost = 0;
        for (let k = from; k < to && Number.isFinite(cost); k++)
            cost += step(k ? seq[k - 1] : -1, seq[k], k, seq.slice(Math.max(0, k - 4), k), seq[0]);
        return cost;
    };
    const improves = (trial, i, j) => {
        const from = Math.min(i, j), to = from ? Math.min(best.length, Math.max(i, j) + 5) : best.length;
        return total(trial, from, to) < total(best, from, to) - 1e-9;
    };
    const span = best.length <= 60 ? best.length : 10;
    for (let pass = 0; pass < (best.length <= 60 ? 6 : 2); pass++) {
        let improved = false;
        for (let i = 0; i < best.length - 1; i++) for (let j = i + 1; j < Math.min(best.length, i + span); j++) {
            const trial = best.slice(0, i).concat(best.slice(i, j + 1).reverse(), best.slice(j + 1));
            if (improves(trial, i, j)) { best = trial; improved = true; }
        }
        for (let i = 0; i < best.length; i++) for (let j = Math.max(0, i - span); j < Math.min(best.length, i + span + 1); j++) {
            if (i === j) continue;
            const trial = best.slice();
            const [moved] = trial.splice(i, 1);
            trial.splice(j, 0, moved);
            if (improves(trial, i, j)) { best = trial; improved = true; }
        }
        if (!improved) break;
    }
    const notes = best.map((idx, k) => {
        const t = pool[idx], prev = k ? pool[best[k - 1]] : null;
        const tempo = prev ? tempoRelation(prev.bpm, t.bpm) : null;
        const key = prev ? keyRelation(prev.key, t.key) : null;
        return { energy: Math.round(t.e * 100) / 100, key: camelotLabel(t.key), tempo: tempo ? tempo.label : "", harmony: key ? key.label : "" };
    });
    const sources = new Set(pool.map(t => t.eSource));
    return {
        order: best.map(idx => pool[idx].i), mode: shape, notes,
        energySource: sources.has("energy") ? "energy" : sources.has("tempo+genre") || sources.has("tempo") ? "tempo" : sources.has("genre") ? "genre" : "none",
        tempos: pool.filter(t => t.bpm).length,
        keys: best.filter(idx => camelot(pool[idx].key)).length,
        fit: pool.filter(t => t.artists.some(a => fav.has(a))).length
    };
}

// ------------------------------------------------------------ next pick
// Ranks the remaining songs against what is actually playing. Live BPM and
// key come from djay's deck after analysis; library rows may lack both until
// djay analyses them on load. Out-of-lane songs (half/double time, ≥ 6 %
// slower, > 6 % faster) are ranked last and marked unsuitable.
function rankNext(s) {
    const T = tech().tempo;
    const style = resolveStyle(s.style), lane = laneStyle(style);
    const cur = s.current || {};
    const pool = Array.isArray(s.candidates) ? s.candidates : [];
    const p = Number.isFinite(s.progress) ? Math.max(0, Math.min(1, s.progress)) : 0.5;
    const shape = ["flow", "lift", "arc", "peak"].includes(s.shape) ? s.shape : "flow";
    const target = songTarget(style, shape, p);
    const native = cur.nativeBpm || cur.bpm;
    const opts = { live: cur.bpm, progress: p, start: s.start };
    const energies = estimateEnergy(pool.concat([cur]));
    const curEnergy = energies.at(-1).value;
    const recent = (s.recentArtists || []).map(list => list.map(cleanText));
    const exclude = new Set(s.exclude || []);
    const liked = new Map();
    for (const a of (s.favoriteArtists || []).map(cleanText)) liked.set(a, 1 + (liked.get(a) || 0));
    let r = (s.seed >>> 0) || 7;
    const random = () => { r = (Math.imul(1664525, r) + 1013904223) >>> 0; return r / 4294967296; };
    const long = longLayerStyle(style) || style === "edit";
    const scored = [];
    pool.forEach((t, i) => {
        if (exclude.has(i)) return;
        const e = energies[i].value;
        const weight = energies[i].source === "energy" ? 9 : 5;
        let cost = Math.abs(e - target) * weight + random() * 0.45;
        // Follow a planned dip without taking a large unplanned step.
        cost += Math.max(0, Math.min(curEnergy, target) - e - 0.08) * 4 +
            Math.max(0, e - Math.max(curEnergy, target) - 0.12) * 3;
        const known = knownBpm(cur.bpm) && knownBpm(t.bpm);
        const reason = known ? T.auditionReasonV2(lane, native, t.bpm, { ...opts, requireKnown: true }) : "";
        if (known) cost += reason ? 60 : (1 - T.nextScore(lane, native, t.bpm, opts)) * 10;
        else cost += validBpm(t.bpm) || !validBpm(cur.bpm) ? 3 : 5;
        cost -= genreFit(style, t);
        const key = keyRelation(cur.key, t.key);
        cost += key ? (1 - key.score) * (long ? 9 : 6) : (long ? 2.4 : 1.4);
        const artists = artistList(t.artist);
        recent.forEach((list, k) => { if (list.some(a => artists.includes(a))) cost += k === recent.length - 1 ? 14 : 5; });
        let taste = 0;
        for (const a of artists) taste = Math.max(taste, Math.min(3, 1.4 * Math.log2(1 + (liked.get(a) || 0))));
        cost -= taste * 1.2;
        const tempo = tempoRelation(cur.bpm, t.bpm);
        scored.push({ index: i, cost, tempo: tempo ? tempo.label : "", harmony: key ? key.label : "", known, suitable: !reason });
    });
    scored.sort((a, b) => b.suitable - a.suitable || a.cost - b.cost);
    return scored;
}

// ------------------------------------------------------------- structure
// djay names each song's sections (Trim, Intro, Verse, Chorus, Drop, Buildup,
// Groove, Break, Outro…). Kept for the board and the fallback planner.
function sectionRole(name) {
    const n = cleanText(name);
    if (!n) return "unknown";
    if (/trim/.test(n)) return "trim";
    if (/intro/.test(n)) return "intro";
    if (/outro|ending/.test(n)) return "outro";
    if (/build|pre-?chorus|rise/.test(n)) return "build";
    if (/drop|chorus|hook|groove|main|climax|instrumental/.test(n)) return "peak";
    if (/break|bridge|interlude/.test(n)) return "break";
    if (/verse/.test(n)) return "verse";
    return "unknown";
}
function songShape(map) {
    const sections = [];
    let bar = 0;
    for (const [i, s] of (Array.isArray(map) ? map : []).entries()) {
        const bars = Math.max(0, Math.round(Number(s && s.bars) || 0));
        sections.push({ index: i, name: String((s && s.name) || ""), role: sectionRole(s && s.name), bars, start: bar });
        bar += bars;
    }
    const intro = sections.find(s => s.role !== "trim" && s.bars > 0) || null;
    const total = bar;
    const drops = sections.filter((s, i) => i > 0 && s.role === "peak" && s.bars >= 4 &&
        ["build", "break", "intro", "verse"].includes(sections[i - 1].role) && sections[i - 1].bars >= 2);
    const rank = s => (/drop/.test(cleanText(s.name)) ? 2 : 0) + (sections[s.index - 1].role === "build" ? 1 : 0) -
        (total ? s.start / total : 0) * 3;
    const drop = drops.slice().sort((a, b) => rank(b) - rank(a))[0] || null;
    return { sections, intro, drop, runUp: drop ? sections[drop.index - 1] : null, totalBars: total };
}
function boundariesAhead(shape, index, barsLeft) {
    const out = [];
    if (!shape || !shape.sections.length || !Number.isInteger(index) || index < 0 || !Number.isFinite(barsLeft)) return out;
    let bars = barsLeft;
    for (let i = index; i < shape.sections.length; i++) {
        if (i > index) bars += shape.sections[i].bars;
        const from = shape.sections[i], to = shape.sections[i + 1] || null;
        out.push({ section: i, bars, from: from.role, to: to ? to.role : "end", fromName: from.name, toName: to ? to.name : "end" });
    }
    return out;
}
// The section pair around beat 0 decides the move family.
//   breakdown: the outgoing song is in a break      → drop swap / double drop
//   build:     the outgoing song is building        → switch-up / tension build
//   groove:    anything else (intro, groove, drop…) → layered blends
function sectionContext(map, boundary) {
    const S = tech().structure;
    const name = Array.isArray(map) && map[boundary] ? map[boundary].name : "";
    const role = S ? S.role(name) : sectionRole(name);
    if (role === "build") return "build";
    if (role === "break") return "breakdown";
    return "groove";
}

// ----------------------------------------------------------------- moves
// exit: beats after the key moment when the crossfader reaches the incoming
// song (0 = slam or cut on the 1). intensity: 0 (weave) … 1 (double drop).
// contexts: how well the move fits each section pair. landingDrop: the
// incoming song must reach a labelled Drop on beat 0. dropCut: the incoming
// starts on its Drop at beat 0 (the only short-overlap exception). quick: the
// recipe also has a four-bar exit (`m.X` = 16) for an eight-bar layer.
const MOVES = {
    layerBlend:     { name: "Layered blend",     intensity: 0.5,  exit: 32, quick: true, leads: [16, 32, 8],  contexts: { groove: 2, breakdown: 0.8, build: 0.4 } },
    filterBlend:    { name: "Filter ride",       intensity: 0.42, exit: 32, quick: true, leads: [16, 32],     compact: true, contexts: { groove: 1.8, breakdown: 1, build: 0.2 } },
    rollingSwap:    { name: "Rolling bass swap", intensity: 0.66, exit: 32, quick: true, leads: [16, 32],     compact: true, contexts: { groove: 2, breakdown: 0.6, build: 0.6 } },
    pressureSwap:   { name: "Pressure swap",     intensity: 0.76, exit: 32, quick: true, leads: [16],         compact: true, contexts: { groove: 1.6, build: 1.2, breakdown: 0.4 } },
    drumLayer:      { name: "Drum layer",        intensity: 0.56, exit: 32, quick: true, leads: [32, 16],     contexts: { groove: 2, breakdown: 0.6, build: 0.4 } },
    echoBlend:      { name: "Echo exit",         intensity: 0.6,  exit: 32, quick: true, leads: [8, 16],      contexts: { groove: 1.6, breakdown: 1, build: 0.6 } },
    hypnoticWeave:  { name: "Hypnotic weave",    intensity: 0.3,  exit: 64, leads: [32, 64],     contexts: { groove: 2, breakdown: 1.5, build: 0.6 } },
    breathingBlend: { name: "Breathing blend",   intensity: 0.36, exit: 32, leads: [32, 16],     compact: true, contexts: { groove: 1.8, breakdown: 1.6, build: 0.5 } },
    dropSwap:       { name: "Drop swap",         intensity: 0.8,  exit: 0,  leads: [8, 16],      contexts: { breakdown: 3, groove: 0.6, build: 1 }, landingDrop: true },
    doubleDrop:     { name: "Double drop",       intensity: 0.95, exit: 32, leads: [8, 16],      contexts: { breakdown: 3, build: 2.4, groove: 0.5 }, landingDrop: true, outDrop: true },
    switchUp:       { name: "Switch-up",         intensity: 0.9,  exit: 0,  leads: [0],          contexts: { build: 3, groove: 0.5 }, dropCut: true },
    tensionSwitch:  { name: "Tension build",     intensity: 0.85, exit: 0,  leads: [8, 16],      contexts: { build: 2.8, breakdown: 1.2 }, landingDrop: true },
    anthemRise:     { name: "Anthem rise", intensity: 0.81, exit: 0, leads: [8, 16], contexts: { groove: 1.6, breakdown: 1.8, build: 2 } },
    hookReveal:     { name: "Hook reveal", intensity: 0.46, exit: 32, quick: true, leads: [16, 8], contexts: { groove: 1.9, breakdown: 2, build: 1 } },
    drumAnswer:     { name: "Drum response", intensity: 0.59, exit: 32, quick: true, leads: [8, 16], contexts: { groove: 2, breakdown: 1.6, build: 1.2 } },
    callResponse:   { name: "Call and response", intensity: 0.83, exit: 32, quick: true, leads: [8, 16], contexts: { groove: 2, breakdown: 1.5, build: 1.7 } },
    percussionTrade:{ name: "Percussion trade", intensity: 0.64, exit: 32, quick: true, leads: [16, 8], contexts: { groove: 2.4, breakdown: 1, build: 0.8 } },
    pulseLayer:     { name: "Pulsing layer", intensity: 0.4, exit: 32, leads: [32, 16], compact: true, contexts: { groove: 2, breakdown: 1.4, build: 0.8 } },
    phraseCut:      { name: "Phrase cut",        intensity: 0.7,  exit: 0,  leads: [8],          contexts: { groove: 1.5, build: 1.5, breakdown: 1 } },
    // Fixed moves: the live handoff check, the short-runway blend and djay's own.
    blend:          { name: "Bass-swap blend",   intensity: 0.5,  exit: 32, leads: [16], fixed: true },
    longBlend:      { name: "Hypnotic bass-swap blend", intensity: 0.3, exit: 64, leads: [32], fixed: true },
    emergency:      { name: "Eight-bar blend",   intensity: 0.5,  exit: 32, leads: [0], fixed: true },
    quickTrade:     { name: "Eight-bar drum trade", intensity: 0.56, exit: 32, leads: [0], fixed: true },
    native:         { name: "djay transition",   intensity: 0.5,  exit: 32, leads: [0], fixed: true }
};

// ------------------------------------------------------- move building
// Steps on one beat run in list order: the one sent furthest ahead goes first.
const sortSteps = steps => steps.map((s, i) => [s, i])
    .sort((a, b) => a[0].beat - b[0].beat || (b[0].lead || 0) - (a[0].lead || 0) || a[1] - b[1]).map(x => x[0]);
const playStep = (beat, label = "Start incoming") => ({ beat, do: "play", deck: "in", label, lead: 0.3 });
const pauseStep = beat => ({ beat, do: "pause", deck: "out", label: "Stop outgoing" });

// Tempo: SYNC (prepare, link, check) or a manual match, checks inside the
// layer while both decks play, and the glide home armed on the pause.
function tempoSteps(m, play, end) {
    const T = tech().tempo, plan = m.tempoPlan;
    if (!plan) return [];
    const span = Math.max(32, Math.ceil((end - play) / 4) * 4);
    const glideBpm = validBpm(m.glideBpm) ? m.glideBpm : undefined;
    // Back at its own speed within eight bars. Only Hypnotic takes sixteen.
    const glideBeats = m.style === "hypnotic" ? 64 : 32;
    let steps;
    // SYNC whenever it is verified, also for songs already at the same tempo.
    if (plan.mode === "sync" || (plan.mode === "none" && m.caps.sync === true)) steps = T.overlap({ at: play, beats: span, sync: true, change: plan.change || 0, glideBpm, glideBeats });
    else if (m.fixedMatch) {
        steps = [{ beat: play - 8, do: "tempo.match", deck: "mix", label: "Ride the tempo", arg: { beats: 4 } },
                 { beat: play - 1, do: "tempo.check", deck: "mix", label: "Check tempo", arg: { sync: 0 } },
                 ...T.glide({ at: end, beats: glideBeats, bpm: glideBpm })];
    } else steps = T.overlap({ at: play, beats: span, sync: false, change: plan.change || 0, matchBeats: plan.rideBeats || 4, glideBpm, glideBeats });
    return steps.filter(s => s.do !== "tempo.check" || s.beat < end).map(s => s.do === "tempo.glide" ? { ...s, beat: end } : s);
}

// Everything that happens while the incoming deck is still parked and
// masked, plus the channel-fader ride and jog watch of the layer.
function setupSteps(m, { pause, outFader = true } = {}) {
    const t = tech(), steps = [];
    if (!m.fixedMatch && m.caps.xfCurve === true && STYLES[m.style].curve) steps.push(...t.crossfader.curveFor(STYLES[m.style].curve, { at: m.P - 12 }));
    steps.push(...tempoSteps(m, m.P, pause));
    if (t.faders) {
        if (m.B >= 32 && m.B % 32 === 0) {
            const ride = t.faders.blend({ at: m.P, beats: m.B, caps: m.caps, key: m.key, nextKey: m.nextKey, level: 0.75 });
            steps.push(...ride.filter(s => outFader || s.deck !== "out"));
        } else steps.push(...t.faders.prepare({ at: m.P - 8, caps: m.caps, key: m.key, nextKey: m.nextKey }));
    }
    if (m.loop && m.caps.loops === true) steps.push(...t.loops.introExtension({ playAt: m.P, bars: m.loop.bars, passes: m.loop.passes }));
    const synced = m.tempoPlan && (m.tempoPlan.mode === "sync" || (m.tempoPlan.mode === "none" && m.caps.sync === true));
    if (t.jog && m.B >= 32 && !synced)
        steps.push(...t.jog.forLayer({ from: m.P, beats: m.B, sync: false, bpmA: m.bpm, bpmB: m.inBpm }));
    return steps;
}

// The incoming deck's bass parks on the floor (and its mids/highs duck)
// while it is masked, so only its hats ride in. Without EQ the incoming
// high-pass does the same job and the filters swap on the 1.
function bassPrep(m, { mid = "duck", high = null } = {}) {
    const E = tech().eq, steps = [];
    if (m.bass === "eq") {
        steps.push(...E.sweep({ at: m.P - 8, deck: "in", band: "low", to: "floor", beats: 4, curve: "easeOut" }));
        if (mid) steps.push(...E.sweep({ at: m.P - 8, deck: "in", band: "mid", to: mid, beats: 4, curve: "easeOut" }));
        if (high) steps.push(...E.sweep({ at: m.P - 8, deck: "in", band: "high", to: high, beats: 4, curve: "easeOut" }));
    } else if (m.bass === "filter") {
        steps.push({ beat: m.P - 4, do: "knob.filter", deck: "in", arg: { to: 0.65, beats: 2, curve: "sCurve" }, label: "Thin incoming bass" },
                   { beat: m.P - 1.5, do: "knob.confirm", deck: "in", arg: { to: 0.65 }, label: "Thin incoming bass" });
    }
    return steps;
}
function bassSwap(m, swap = "snap") {
    if (m.bass === "eq") return tech().eq.bassSwapOn1({ at: 0, prep: null, swap });
    if (m.bass === "filter") return [
        { beat: 0, do: "knob.filter", deck: "in", arg: { to: 0.5, beats: 1, curve: "sCurve" }, label: "Bass swap · filter" },
        { beat: 0, do: "knob.filter", deck: "out", arg: { to: 0.7, beats: 1, curve: "sCurve" }, label: "Bass swap · filter" },
        { beat: 1.5, do: "knob.confirm", deck: "in", arg: { to: 0.5 }, label: "Bass swap · filter" },
        { beat: 1.5, do: "knob.confirm", deck: "out", arg: { to: 0.7 }, label: "Bass swap · filter" }];
    return [];
}
const trade = (m, bands, at, beats) => m.bass === "eq" ? tech().eq.trade({ at, bands, beats, floor: "duck" }) : [];
// The outgoing filter is free unless the filter bass swap owns it.
const outFilter = m => m.caps.filter === true && m.bass !== "filter";
const inFilter = m => m.caps.filter === true && m.bass !== "filter";
const blendIn = (m, beats, to = 0.5) => tech().crossfader.blendIn({ at: m.P, beats, to });
// The old song thins out as it leaves: done by `at`, or by the end of a short exit.
const thinOut = (m, at, beats, to = 0.65) => tech().knobs.hpfOut(m.X < 32 ? { at: m.X, beats: 12, to } : { at, beats, to });
// Below centre the outgoing song keeps its weight until the swap.
const LAYER = 0.42;
// The new song lands on the 1. Leaving the crossfader at centre after the
// bass swap keeps both songs 3 dB down, which measured as a 5–7 LU hole on
// the drop. The old song stays under it as texture until the exit.
const pushOn1 = (at = 0) => tech().crossfader.ramp({ at, beats: 4, to: 0.75, curve: "easeOut" })
    .map(s => ({ ...s, label: "Push on the 1" }));
const exitRamp = (from, to, curve = "sCurve") => tech().crossfader.ramp({ at: from, beats: to - from, to: 1, curve });
// Fast loops (1, 1/2 and 1/4 beat) on the old song, let go exactly on the new
// song's drop or chorus. Never near the old song's end, and never into a song
// that is really slower: SYNC lands one up to 3 % below at the same speed.
const LOOP_TEMPO = 0.97;
const LOOP_LANDINGS = ["drop", "hook"];
function fastLoops(m, beats = 8) {
    if (!m.intoDrop || !outFilter(m) || m.caps.rolls !== true || m.caps.quantize !== true ||
        !(m.inBpm >= m.bpm * (m.caps.sync === true ? LOOP_TEMPO : 1))) return [];
    return tech().loops.rollBuild({ deck: "out", drop: 0, beats, intoDrop: true, outEndBeat: m.outEndBeat });
}
// The same under a layer that plays on after the 1: thin while it loops.
function thinLoops(m, beats = 4) {
    const loops = fastLoops(m, beats);
    return loops.length && outFilter(m) ? [...tech().knobs.liftIntoDrop({ beats, to: beats > 4 ? 0.65 : 0.6 }), ...loops] : loops;
}
// A short fill on the outgoing deck ending on the phrase line `end`: a pad
// stab (½-beat roll) or a loop fill, ≤ 1 beat, nothing else in the window.
function fill(m, end, kind = "pad") {
    const t = tech();
    if (m.caps.rolls !== true || m.caps.quantize !== true) return [];
    if (kind === "pad" && t.pads) return t.pads.stab({ at: end - 1, deck: "out", rolls: true });
    return t.loops.phraseFill({ deck: "out", end, size: 4, beats: 1 });
}
// The first idea that this deck can play, starting from this mix's turn, so
// that two mixes in a row don't use the same one.
function pick(m, ideas) {
    for (let i = 0; i < ideas.length; i++) {
        const steps = ideas[(m.turn + i) % ideas.length]();
        if (steps.length) return steps;
    }
    return [];
}
// The old song's last bars before the swap or cut on the 1.
const buildUps = {
    loops: m => fastLoops(m, 8),
    quickLoops: m => fastLoops(m, 4),
    // Chops from the FX tab, or with the crossfader when the keys keep up.
    gate: m => {
        const t = tech(), steps = t.songfx.gateBuild({ at: 0, beats: 8, wet: 0.9, caps: m.caps });
        if (steps.length || !m.B || !t.crossfader.stabFeasible(m.bpm, 0.5)) return steps;
        return t.crossfader.stabs({ at: -8, beats: 4, every: 0.5, gate: "out", bpm: m.bpm });
    },
    stab: m => fill(m, 0, "pad"),
    fill: m => fill(m, 0, "loop")
};
const buildUp = (m, ...names) => pick(m, names.map(name => () => buildUps[name](m)));
const rise = (m, beats = 16) => tech().songfx.flangerRise({ at: 0, beats, wet: 0.7, caps: m.caps });
// The old song stops on the 1 and its last two beats ring over the new song.
const throwOn1 = (m, rate = 1) => tech().songfx.echoOut({ at: 0, beats: 2, wet: 0.7, rate, caps: m.caps });
// How the old song leaves a blend by beat m.X (32, or 16 after a short
// layer): [beats the fader needs, effect]. An echo or chops need it still
// heard when they start, so the fader waits and closes underneath them.
const exits = {
    echo: [4, m => tech().songfx.echoOut({ at: m.X, beats: 6, wet: 0.7, rate: 1, caps: m.caps })],
    dotted: [4, m => tech().songfx.echoOut({ at: m.X, beats: 6, wet: 0.6, rate: 0.75, caps: m.caps })],
    chops: [8, m => tech().songfx.gateOut({ at: m.X, beats: 8, wet: 0.9, rate: 0.5, caps: m.caps })],
    // Sixteen beats of swirl need a long exit.
    swirl: [16, m => m.X < 32 ? [] : tech().songfx.swirl({ at: m.X, beats: 16, wet: 0.4, caps: m.caps })]
};
// `from`, `curve`: the plain fade, used when no effect is ready. `held`: where
// the crossfader stands before it.
function leave(m, names, { from = 16, curve = "sCurve", held = 0.75 } = {}) {
    const short = m.X < 32, begin = short ? Math.min(from, held < 0.75 ? 4 : 8) : from, rise = short ? 4 : 8;
    const steps = pick(m, names.map(name => () => {
        const [need, accent] = exits[name], effect = accent(m);
        if (!effect.length) return [];
        const open = held < 0.75 ? tech().crossfader.ramp({ at: begin, beats: rise, to: 0.75, curve: "easeOut" }) : [];
        return [...open, ...exitRamp(Math.max(open.length ? begin + rise + 1 : begin, m.X - need), m.X, name === "swirl" ? "easeIn" : "sCurve"), ...effect];
    }));
    return steps.length ? steps : exitRamp(begin, m.X, curve);
}
// Long hypnotic exits stay slow. The colour comes early, while the old song
// can still be heard: one long swirl, or a dotted echo of its percussion.
// Something happens on the old song as the new one comes in, eight bars
// before the swap: its last beats echo, chop or swirl, or its bass drops out
// for a bar and is back on the line. `steps` is the finished move. An effect
// that it uses later is taken, and a rule it would break rules it out.
const openers = {
    echo: m => tech().songfx.echoOut({ at: m.P, beats: 2, wet: 0.5, rate: 0.75, caps: m.caps }),
    chops: m => tech().songfx.gateOut({ at: m.P, beats: 4, wet: 0.6, rate: 0.5, caps: m.caps }),
    swirl: m => tech().songfx.swirl({ at: m.P + 8, beats: 16, wet: 0.45, caps: m.caps }),
    bass: m => m.bass !== "eq" ? [] : [
        ...tech().eq.sweep({ at: m.P - 8, deck: "out", band: "low", to: "deep", beats: 2, curve: "easeIn" }),
        ...tech().eq.restore({ at: m.P - 1, deck: "out", band: "low", beats: 1, curve: "easeIn" })]
};
const OPENERS = {
    hypnotic: ["swirl", "echo"], latin: ["echo", "swirl", "bass"], edit: ["echo", "swirl", "bass"],
    techno: ["bass", "chops", "echo", "swirl"], default: ["echo", "bass", "swirl", "chops"]
};
function opener(m, steps) {
    if (!m.L) return [];
    const used = new Set(steps.map(s => s.arg?.effect).filter(Boolean)), ideas = OPENERS[m.style] || OPENERS.default;
    // The bass is always free, also when the move needs every effect.
    const names = ideas.map((_, i) => ideas[(m.turn + i) % ideas.length]);
    const list = [...new Set([...names, "bass"])].map(name => openers[name](m));
    return list.filter(x => x.length && !x.some(s => used.has(s.arg?.effect)));
}
const drift = m => pick(m, [
    () => tech().songfx.swirl({ at: 32, beats: 32, wet: 0.35, caps: m.caps }),
    () => tech().songfx.echoOut({ at: 16, beats: 6, wet: 0.5, rate: 0.75, caps: m.caps })
]);
const gated = steps => steps.some(s => s.arg?.effect === "gate");

// Each builder returns the full step list for one move. m.P is the incoming
// Play beat (−4 × lead), m.B its distance to the key moment.
const BUILD = {
    // Groove → groove: hats first, mids trade, bass swap on the 1, the
    // outgoing thins out and leaves on the next phrase.
    layerBlend(m) {
        const t = tech(), pause = m.X + 1, s = [];
        s.push(...setupSteps(m, { pause, outFader: false }), ...bassPrep(m, { mid: "duck" }), playStep(m.P));
        s.push(...blendIn(m, Math.min(16, m.B / 2), LAYER));
        s.push(...trade(m, ["mid"], -Math.max(16, m.B / 4), Math.max(8, m.B / 8)));
        s.push(...thinLoops(m), ...bassSwap(m, "snap"));
        if (m.bass === "eq") s.push(...t.eq.sweep({ at: 4, deck: "out", band: "high", to: "duck", beats: 8, curve: "sCurve" }));
        if (outFilter(m)) s.push(...thinOut(m, 32, 16));
        s.push(...pushOn1(), ...leave(m, ["echo", "chops", "swirl"], { from: 16 }), pauseStep(pause));
        return s;
    },
    // Incoming opens out of a low-pass while the outgoing high-passes away.
    filterBlend(m) {
        const t = tech(), pause = m.X + 1, s = [];
        s.push(...setupSteps(m, { pause, outFader: false }), ...bassPrep(m, { mid: "duck" }));
        if (inFilter(m)) s.push(...t.knobs.lpfIn({ at: m.P + m.B / 2, beats: m.B / 2, from: 0.3 }));
        s.push(playStep(m.P), ...blendIn(m, 8, LAYER));
        s.push(...trade(m, ["mid"], -16, 8));
        if (outFilter(m)) s.push(...t.knobs.hpfOut({ at: 0, beats: 16, to: 0.65 }));
        s.push(...fastLoops(m, 4), ...bassSwap(m, "snap"), ...pushOn1());
        s.push(...leave(m, ["swirl", "echo"], { from: 8 }), pauseStep(pause));
        return s;
    },
    // Hard techno: drums in fast, highs then mids change hands, a roll on the
    // last beat (fast loops into a drop), kick swap on the 1, then an echo, a
    // dotted echo or gate chops take the old song out.
    rollingSwap(m) {
        const t = tech(), pause = m.X + 1, s = [], loops = thinLoops(m);
        s.push(...setupSteps(m, { pause, outFader: false }), ...bassPrep(m, { mid: "deep", high: "duck" }), playStep(m.P));
        s.push(...blendIn(m, 4, LAYER));
        if (m.bass === "eq") s.push(...trade(m, ["high"], m.P + (m.L === 8 ? 8 : 16), m.L === 8 ? 4 : 16));
        s.push(...trade(m, ["mid"], -16, 8));
        s.push(...(loops.length ? loops : fill(m, 0, "loop")), ...bassSwap(m, "snap"));
        if (outFilter(m)) s.push(...thinOut(m, 16, 12, 0.7));
        s.push(...pushOn1(), ...leave(m, ["echo", "chops", "dotted"], { from: 16 }), pauseStep(pause));
        return s;
    },
    // A high-pass squeeze and a flanger rise on the outgoing, crossfader chops
    // on the incoming in the last bars, then the kick swap releases it all.
    pressureSwap(m) {
        const t = tech(), pause = m.X + 1, s = [];
        const chops = t.crossfader.stabFeasible(m.bpm, 0.5) ? t.crossfader.stabs({ at: -8, beats: 4, every: 0.5, gate: "in", bpm: m.bpm }) : [];
        s.push(...setupSteps(m, { pause, outFader: false }), ...bassPrep(m, { mid: "duck" }), playStep(m.P));
        s.push(...blendIn(m, 8), ...trade(m, ["mid"], m.P + (m.L === 8 ? 8 : 16), m.L === 8 ? 8 : 16));
        if (outFilter(m)) s.push(...t.knobs.filterRise({ at: 0, beats: 16, to: 0.65 }));
        s.push(...rise(m), ...chops, ...fastLoops(m, 4), ...bassSwap(m, "snap"), ...pushOn1());
        s.push(...leave(m, ["echo", "chops"], { from: 16 }), pauseStep(pause));
        return s;
    },
    // A long drum layer: incoming percussion only, mids trade a phrase
    // early, the outgoing highs dim and the bass rolls over on the 1.
    drumLayer(m) {
        const t = tech(), pause = m.X + 1, s = [];
        s.push(...setupSteps(m, { pause, outFader: false }), ...bassPrep(m, { mid: "deep" }), playStep(m.P));
        s.push(...blendIn(m, 16, LAYER), ...trade(m, ["mid"], -32, 16));
        if (m.bass === "eq") s.push(...t.eq.sweep({ at: -16, deck: "out", band: "high", to: "whisper", beats: 8, curve: "sCurve" }));
        s.push(...thinLoops(m), ...bassSwap(m, "roll"));
        if (outFilter(m)) s.push(...thinOut(m, 32, 16));
        s.push(...pushOn1(), ...leave(m, ["chops", "dotted"], { from: 8 }), pauseStep(pause));
        return s;
    },
    // Layer, swap on the 1, then the outgoing rings out in an echo as the
    // crossfader takes it away. Without a free echo: a roll on the exit.
    echoBlend(m) {
        const t = tech(), s = [];
        const pause = m.X + 1;
        s.push(...setupSteps(m, { pause, outFader: false }), ...bassPrep(m, { mid: "duck" }), playStep(m.P));
        s.push(...blendIn(m, 8, LAYER), ...trade(m, ["mid"], -16, 8), ...thinLoops(m), ...bassSwap(m, "snap"));
        if (outFilter(m)) s.push(...thinOut(m, 24, 16));
        const exit = leave(m, ["echo", "dotted"], { from: 24, curve: "easeIn" });
        if (exit.length === 1 && m.X % 32 === 0) s.push(...fill(m, m.X, "loop"));
        s.push(...pushOn1(), ...exit, pauseStep(pause));
        return s;
    },
    // 32–64 bars: highs trade, then mids under a slow flanger swirl, the bass
    // glides over four beats on the 1, the outgoing breathes through a
    // high-pass and its percussion answers itself in a dotted echo.
    hypnoticWeave(m) {
        const t = tech(), pause = 65, s = [];
        s.push(...setupSteps(m, { pause }), ...bassPrep(m, { mid: "deep", high: "duck" }), playStep(m.P));
        s.push(...blendIn(m, 32));
        if (m.bass === "eq") {
            s.push(...trade(m, ["high"], m.P + m.B / 4, m.B / 4));
            s.push(...trade(m, ["mid"], m.P + m.B / 2, m.B / 4));
        }
        s.push(...t.songfx.swirl({ at: 0, beats: 32, wet: 0.35, caps: m.caps }), ...bassSwap(m, "glide"));
        s.push(...t.songfx.echoOut({ at: 48, beats: 6, wet: 0.5, rate: 0.75, caps: m.caps }));
        if (outFilter(m)) {
            s.push(...t.knobs.breathe({ at: 0, deck: "out", depth: 0.1, every: 8, beats: 32 }));
            s.push(...t.knobs.hpfOut({ at: 64, beats: 16, to: 0.65 }));
        }
        s.push(...exitRamp(32, 64), pauseStep(pause));
        return s;
    },
    // The incoming opens out of a low-pass over the whole layer while the
    // outgoing filter breathes, bass glides on the 1, a slow exit.
    breathingBlend(m) {
        const t = tech(), pause = 33, s = [];
        s.push(...setupSteps(m, { pause }), ...bassPrep(m, { mid: "duck" }));
        if (inFilter(m)) s.push(...t.knobs.lowpassIntro({ at: -16, beats: m.B - 16, from: 0.3 }));
        s.push(playStep(m.P), ...blendIn(m, 16), ...trade(m, ["mid"], m.L === 8 ? -24 : -32, 16));
        if (outFilter(m)) s.push(...t.knobs.breathe({ at: -16, deck: "out", depth: 0.1, every: 8, beats: 16 }));
        s.push(...bassSwap(m, "glide"));
        if (outFilter(m)) s.push(...t.knobs.hpfOut({ at: 32, beats: 16, to: 0.6 }));
        s.push(...drift(m), ...exitRamp(0, 32), pauseStep(pause));
        return s;
    },
    // Breakdown → drop: the incoming run-up rides under the outgoing
    // breakdown, the outgoing rises through a high-pass into fast loops or gate
    // chops, and the incoming drop slams in on the 1 with its bass while the
    // last loop rings out in an echo.
    dropSwap(m) {
        const t = tech(), pause = 1, s = [], build = buildUp(m, "loops", "gate", "quickLoops");
        s.push(...setupSteps(m, { pause, outFader: false }), ...bassPrep(m, { mid: "duck" }), playStep(m.P));
        s.push(...blendIn(m, 8), ...trade(m, ["mid"], -16, 8));
        if (outFilter(m)) s.push(...t.knobs.filterRise({ at: 0, beats: 16, to: 0.7 }));
        s.push(...(build.length ? build : fill(m, 0, "pad")), ...(gated(build) ? [] : throwOn1(m)));
        s.push(...bassSwap(m, "snap"), ...t.crossfader.slamOn1({ at: 0 }), pauseStep(pause));
        return s;
    },
    // Both drops on the 1 with one bassline: thin fast loops, full sound on
    // the drop, four bars at centre, then the outgoing leaves on the next phrase.
    doubleDrop(m) {
        const t = tech(), pause = 33, s = [], loops = thinLoops(m, m.turn % 2 ? 8 : 4);
        s.push(...setupSteps(m, { pause, outFader: false }), ...bassPrep(m, { mid: "duck" }), playStep(m.P));
        s.push(...blendIn(m, 8));
        if (m.bass === "eq") s.push(...t.eq.restore({ at: -16, deck: "in", band: "mid", beats: 8, curve: "sCurve" }));
        s.push(...(loops.length ? loops : fill(m, 0, "pad")), ...bassSwap(m, "snap"));
        if (outFilter(m)) s.push(...t.knobs.hpfOut({ at: 32, beats: 16, to: 0.65 }));
        // Two drops need their eight bars together, whatever the style.
        s.push(...leave({ ...m, X: 32 }, ["echo", "chops"], { from: 16, held: 0.5 }), pauseStep(pause));
        return s;
    },
    // Build → drop: the outgoing builds (filter and flanger rise, its bass
    // pulled for the last bar, fast loops or gate chops) and the incoming starts
    // on its own drop on the 1: cue drop via pads when available, else its
    // mapped cue. The last beats of the build ring over the drop.
    switchUp(m) {
        const t = tech(), pause = 1, s = [], build = buildUp(m, "loops", "gate", "quickLoops");
        const cue = m.caps.quantize === true && Number.isInteger(m.entry) ? t.pads.cueDrop({ at: 0, entry: m.entry, quantize: true, ready: 12 }) : [];
        s.push(...setupSteps(m, { pause }));
        s.push(...(cue.length ? cue : [playStep(0, "Cue drop")]));
        if (outFilter(m)) s.push(...t.knobs.filterRise({ at: 0, beats: 16, to: 0.7 }));
        if (m.caps.eq === true) s.push(...t.eq.sweep({ at: -4, deck: "out", band: "low", to: "deep", beats: 2, curve: "easeIn" }));
        s.push(...rise(m), ...(build.length ? build : fill(m, 0, "pad")), ...(gated(build) ? [] : throwOn1(m)));
        s.push(...t.crossfader.slamOn1({ at: 0 }), pauseStep(pause));
        return s;
    },
    // Build → drop, layered: the incoming run-up under the outgoing build,
    // gate chops (FX tab or crossfader) or fast loops over the last bars, then
    // the incoming drop and bass on the 1.
    tensionSwitch(m) {
        const t = tech(), pause = 1, s = [], build = buildUp(m, "gate", "loops");
        s.push(...setupSteps(m, { pause, outFader: false }), ...bassPrep(m, { mid: "duck" }), playStep(m.P));
        s.push(...blendIn(m, 8), ...trade(m, ["mid"], -16, 8));
        if (outFilter(m)) s.push(...t.knobs.filterRise({ at: 0, beats: 16, to: 0.7 }));
        s.push(...build, ...(gated(build) ? [] : throwOn1(m, 0.5)));
        s.push(...bassSwap(m, "snap"), ...t.crossfader.slamOn1({ at: 0 }), pauseStep(pause));
        return s;
    },
    // Festival on an ordinary phrase. An eight-bar crescendo with a flanger
    // rise and two distinct fader positions. Both songs are audible before the
    // cut, and the old one rings out over the new.
    anthemRise(m) {
        const t = tech(), pause = 1;
        const s = [...setupSteps(m, { pause, outFader: false }), ...bassPrep(m, { mid: "deep", high: "duck" }),
            playStep(m.P), ...blendIn(m, 8, 0.3), ...trade(m, ["high"], -24, 8),
            ...t.crossfader.ramp({ at: -16, beats: 8, to: 0.5, curve: "easeIn" }), ...trade(m, ["mid"], -8, 4)];
        if (outFilter(m)) s.push(...t.knobs.filterRise({ at: 0, beats: 12, to: 0.7 }));
        s.push(...rise(m), ...fastLoops(m, 4), ...throwOn1(m));
        s.push(...bassSwap(m), ...t.crossfader.cut({ at: 0 }), pauseStep(pause));
        return s;
    },
    // Leave the last lyric intact. Open the incoming melody in the final
    // two bars and let the previous backing dissolve under it.
    hookReveal(m) {
        const t = tech(), pause = m.X + 1;
        const s = [...setupSteps(m, { pause, outFader: false }), ...bassPrep(m, { mid: "deep" })];
        if (inFilter(m)) s.push(...t.knobs.lpfIn({ at: -8, beats: m.B - 8, from: 0.35 }));
        s.push(playStep(m.P), ...blendIn(m, 16, 0.34),
            ...t.crossfader.ramp({ at: -12, beats: 8, to: 0.5, curve: "sCurve" }),
            ...trade(m, ["mid"], -8, 6), ...bassSwap(m, "roll"));
        if (outFilter(m)) s.push(...thinOut(m, 20, 16));
        s.push(...leave(m, ["echo", "dotted"], { from: 4, curve: "easeOut", held: 0.5 }), pauseStep(pause));
        return s;
    },
    // Latin groove. Let the new drums answer the old ones over two
    // alternating two-bar swells. No stutter over the syncopation.
    drumAnswer(m) {
        const t = tech(), pause = m.X + 1;
        const s = [...setupSteps(m, { pause, outFader: false }), ...bassPrep(m, { mid: "deep", high: "duck" }),
            playStep(m.P), ...blendIn(m, 4, 0.38), ...trade(m, ["high"], -24, 4),
            ...t.crossfader.ramp({ at: -16, beats: 4, to: 0.5, curve: "easeOut" }),
            ...trade(m, ["mid"], -8, 4), ...bassSwap(m, "roll")];
        if (inFilter(m)) s.push(...t.knobs.breathe({ at: -16, deck: "in", depth: -0.1, every: 8, beats: 8 }));
        if (outFilter(m)) s.push(...t.knobs.breathe({ at: -8, deck: "out", depth: 0.1, every: 8, beats: 8 }),
            ...thinOut(m, 24, 16, 0.6));
        s.push(...pushOn1(), ...leave(m, ["dotted", "chops", "echo"], { from: 8 }), pauseStep(pause));
        return s;
    },
    // Live edits: tease the new hook, chop it for two beats over the old
    // groove, then answer with a quarter-beat roll (fast loops into a drop).
    callResponse(m) {
        const t = tech(), pause = m.X + 1;
        const s = [...setupSteps(m, { pause, outFader: false }), ...bassPrep(m), playStep(m.P),
            ...blendIn(m, 4), ...trade(m, ["mid"], -24, 4)];
        if (t.crossfader.stabFeasible(m.bpm, 0.5))
            s.push(...t.crossfader.stabs({ at: -12, beats: 2, every: 0.5, gate: "in", bpm: m.bpm }));
        if (outFilter(m)) s.push(...t.knobs.filterRise({ at: -4, beats: 4, to: 0.6 }));
        const loops = fastLoops(m, 4);
        if (loops.length) s.push(...loops);
        else if (m.caps.quantize === true && m.caps.rolls === true) s.push(...t.pads.juggle({ at: -1, deck: "out" }));
        s.push(...bassSwap(m), ...leave(m, ["dotted", "echo"], { from: 4, curve: "easeOut", held: 0.5 }), pauseStep(pause));
        return s;
    },
    // Latin / hard groove: hand the hats over before the mids, leave a
    // pocket for the outgoing percussion, then take the old drums away.
    percussionTrade(m) {
        const t = tech(), pause = m.X + 1;
        const s = [...setupSteps(m, { pause, outFader: false }), ...bassPrep(m, { mid: "deep", high: "whisper" }),
            playStep(m.P), ...blendIn(m, 8, 0.44), ...trade(m, ["high"], -24, 4),
            ...trade(m, ["mid"], -8, 4), ...thinLoops(m), ...bassSwap(m, "roll")];
        if (outFilter(m)) s.push(...t.knobs.breathe({ at: m.X < 32 ? -16 : 4, deck: "out", depth: 0.1, every: 4, beats: 8 }),
            ...thinOut(m, 28, 12));
        s.push(...pushOn1(), ...leave(m, ["chops", "echo", "swirl"], { from: 12 }), pauseStep(pause));
        return s;
    },
    // Hypnotic: two swells under a long mid exchange, then the top line
    // opens and a four-beat bass glide resolves into a slow exit.
    pulseLayer(m) {
        const t = tech(), pause = 33;
        const cycle = m.L === 8 ? 8 : 16;
        const s = [...setupSteps(m, { pause }), ...bassPrep(m, { mid: "deep", high: "duck" }),
            playStep(m.P), ...blendIn(m, 1.5 * cycle), ...trade(m, ["mid"], -3 * cycle, 1.5 * cycle),
            ...trade(m, ["high"], -cycle, cycle - 4)];
        if (inFilter(m)) s.push(...t.knobs.breathe({ at: -3 * cycle, deck: "in", depth: -0.1, every: cycle, beats: 2 * cycle }));
        s.push(...bassSwap(m, "glide"));
        if (outFilter(m)) s.push(...t.knobs.hpfOut({ at: 28, beats: 24, to: 0.6 }));
        s.push(...drift(m), ...exitRamp(4, 32), pauseStep(pause));
        return s;
    },
    // Eight bars layered, a pad stab (fast loops into a drop), then a hard cut
    // on the phrase line. The old song rings out in an echo.
    phraseCut(m) {
        const t = tech(), pause = 1, s = [], loops = thinLoops(m);
        s.push(...setupSteps(m, { pause, outFader: false }), ...bassPrep(m, { mid: "duck" }), playStep(m.P));
        s.push(...blendIn(m, 4), ...trade(m, ["mid"], -16, 8), ...(loops.length ? loops : fill(m, 0, "pad")));
        s.push(...throwOn1(m), ...bassSwap(m, "snap"));
        s.push(...t.crossfader.cut({ at: 0, to: 1 }), pauseStep(pause));
        return s;
    },
    // Short runway: Play on the phrase line, eight bars together, the bass
    // changes hands mid-phrase and the outgoing pauses on +32.
    quickTrade(m) { return BUILD.emergency(m, true); },
    emergency(m, tradeDrums = false) {
        const t = tech(), s = [];
        m.fixedMatch = true;
        s.push(...setupSteps(m, { pause: 32 }));
        s.push(...bassPrep(m, { mid: tradeDrums ? "deep" : null }));
        s.push(playStep(0), ...blendIn(m, tradeDrums ? 4 : 8, LAYER));
        if (tradeDrums) s.push(...trade(m, ["mid"], 8, 4));
        if (m.bass === "eq") {
            s.push(...t.eq.sweep({ at: 16, deck: "out", band: "low", to: "floor", beats: 2, curve: "sCurve" }));
            s.push(...t.eq.restore({ at: 16, deck: "in", band: "low", beats: 2, curve: "sCurve" }));
        } else if (m.bass === "filter") {
            s.push(...bassSwap(m).map(step => ({ ...step, beat: step.beat + 16 })));
        }
        s.push(...pushOn1(16), ...exitRamp(24, 32, tradeDrums ? "easeIn" : "sCurve"), pauseStep(32));
        return s;
    },
    native(m) {
        const s = [];
        if (m.caps.sync === true) s.push({ beat: -8, do: "sync", deck: "in", label: "Sync" });
        s.push({ beat: 0, do: "transition", deck: "mix", label: "djay transition" }, pauseStep(32));
        return s;
    }
};
BUILD.blend = BUILD.layerBlend;
BUILD.longBlend = BUILD.hypnoticWeave;

// A move context. Tempo comes from the tempo module (SYNC or a manual
// match), bass handling from the verified controls.
function moveContext(o) {
    const T = tech().tempo;
    const caps = o.caps?.fx === false ? { ...o.caps, echo: false, flanger: false, gate: false } : o.caps || {};
    const style = resolveStyle(o.style);
    const L = o.lead || 0;
    const m = {
        caps, style, L, P: L ? -4 * L : 0, B: 4 * L, X: quickExit(style, L) ? 16 : 32, key: o.key || "", nextKey: o.nextKey || "",
        bpm: validBpm(o.bpm) ? o.bpm : 0, inBpm: validBpm(o.inBpm) ? o.inBpm : 0,
        entry: o.entry, loop: o.loop || null, outEndBeat: o.outEndBeat,
        // A labelled drop or chorus of the new song on beat 0. `turn`: mixes so far.
        intoDrop: o.intoDrop === true, turn: Number.isSafeInteger(o.turn) && o.turn >= 0 ? o.turn : 0,
        bass: caps.eq === true ? "eq" : caps.filter === true ? "filter" : "none"
    };
    const outNative = validBpm(o.nativeBpm) ? o.nativeBpm : m.bpm, inNative = validBpm(o.inNativeBpm) ? o.inNativeBpm : m.inBpm;
    if (validBpm(outNative) && validBpm(inNative)) {
        const plan = T.syncPlan(outNative, inNative, { outLive: m.bpm || outNative, inLive: inNative, sync: caps.sync === true });
        m.tempoPlan = plan.ok ? plan : null;
        m.tempoRefused = !plan.ok;
    }
    if (validBpm(o.glideBpm)) m.glideBpm = o.glideBpm;
    else if (Number.isFinite(o.progress)) {
        const start = validBpm(o.setStart) ? o.setStart : undefined;
        const target = T.rampTarget(o.progress, start, undefined, laneStyle(style));
        // A set running ahead of its nominal curve should hold its speed.
        // It never outruns the songs that are left either.
        if (validBpm(target) && validBpm(inNative)) {
            const meet = m.tempoPlan?.meetBpm || 0;
            m.glideBpm = T.reachable(laneStyle(style), Math.max(target, m.bpm, meet), inNative, meet || m.bpm,
                { ...o.songs, progress: o.progress, start });
        }
    }
    return m;
}

// Jog checks are optional: drop any that would land within a beat of a cut,
// a bass swap or a tempo step (the jog module's own rule).
const JOG_CLEAR = new Set(["xf.slam", "xf.cut", "xf.stab", "slam", "fx.brake", "brake", "pad.prepare", "eq.swap"]);
function clearJog(steps) {
    const busy = steps.filter(s => JOG_CLEAR.has(s.do) || /^tempo\./.test(s.do)).map(s => s.beat);
    return steps.filter(s => !/^jog\./.test(s.do) || !busy.some(b => Math.abs(b - s.beat) < 1));
}
function buildSteps(id, m) {
    if (!Object.hasOwn(BUILD, id)) throw new Error("Unknown move " + id);
    return sortSteps(clearJog(BUILD[id](m)));
}
// The move with an opener, if one passes every rule and starts no earlier
// than the move itself: `check` returns the broken rules.
function withOpener(m, steps, check) {
    const first = steps[0].beat;
    for (const extra of opener(m, steps)) {
        const all = sortSteps([...steps, ...extra]);
        if (all[0].beat >= first && !check(all).length) return all;
    }
    return steps;
}

// Which verified controls a move relies on, for the handoff evidence.
function controlsUsed(steps) {
    const used = new Set();
    for (const s of steps) {
        const ns = s.do.includes(".") ? s.do.split(".")[0] : ({ play: "transport", pause: "transport", transition: "native", sync: "tempo" })[s.do] || s.do;
        used.add(ns);
    }
    return [...used].sort();
}

// ------------------------------------------------------------ validator
// validateMove(plan, ctx) checks one move against every rule in CONTRACT §5
// and the aspect validators. Returns [] when clean, otherwise
// [{rule, beat, message}]. plan = {steps, designedDrop, lead, boundary,
// entry, entryOffset, keyOffset}; ctx = {out: {map, bpm, nativeBpm, originBar}, in: {map,
// bpm, nativeBpm}, caps, intoDrop, outEndBeat}. Rules:
//   loop      1  loop halving below a beat or at a song's end; long or cascading rolls
//   tempo     2  half/double time, ≥ 6 % slower, > 6 % faster
//   overlap   3  under eight audible bars without a planned drop cut
//   eq        4  un-eased full kills, double bass, unrestored incoming bands
//   crossfader 5 jumps to a song that isn't audible (except the slam on the 1)
//   gap       6  any silence: outgoing stopped in the mix, fader toward a silent deck
//   plus transport, phrase, filter, fx, pads, faders, jog, lanes and caps.
// Only verbs with a timed, reversible transition handler are eligible.
const TIMED = new Set([
    "play", "pause", "transition", "sync", "xf.curve", "xf.ramp", "xf.cut", "xf.slam", "xf.stab",
    "eq.ramp", "eq.restore", "eq.swap", "eq.trade", "eq.carve", "eq.stab", "eq.release", "eq.check",
    "knob.filter", "knob.confirm", "knob.breathe", "fx.set", "fx.on", "fx.ramp", "fx.rate", "fx.off", "fx.brake",
    "loop.prep", "loop.extend", "loop.build", "loop.hold", "loop.halve", "loop.release", "loop.fill", "loop.roll", "loop.rollTo", "loop.rollOff",
    "pad.prepare", "pad.stab", "pad.juggle", "tempo.prepare", "tempo.sync", "tempo.match", "tempo.check", "tempo.glide",
    "fader.ramp", "fader.matchGain", "fader.restore", "fader.check", "key.match", "key.shift", "phrase.check",
    "jog.align", "jog.watch", "jog.check", "jog.bend"
]);
const ABRUPT = new Set(["loopHalf", "roll", "cutTo", "xfade", "eqKill", "lowKill", "filterReset"]);
const CUT_ACTIONS = new Set(["xf.slam", "xf.cut", "xf.stab", "slam", "fx.brake", "brake", "pad.prepare"]);
function capNeeded(s) {
    const a = s.do, arg = s.arg && typeof s.arg === "object" ? s.arg : {};
    if (/^eq\./.test(a) || ["eqKill", "eqRestore", "lowKill", "lowRestore"].includes(a)) return ["eq"];
    if (/^knob\./.test(a) || a === "filterStep" || a === "filterReset") return ["filter"];
    if (a === "lane.ramp") return [{ xf: "step", crossfader: "step", filter: "filter", volume: "volume", gain: "gain", tempo: "step" }[arg.lane] ||
        (String(arg.lane || "").startsWith("eq") ? "eq" : "step")];
    if (a === "fx.brake" || a === "brake") return ["brake"];
    if (/^fx\./.test(a)) return [arg.effect || "fx"];
    if (["loop.fill", "loop.roll", "loop.rollTo", "loop.rollOff", "roll", "pad.stab", "pad.juggle"].includes(a)) return ["rolls"];
    if (/^loop/.test(a)) return ["loops"];
    if (a === "tempo.sync" || a === "sync") return ["sync"];
    if (a === "fader.matchGain" || ((a === "fader.ramp" || a === "fader.restore" || a === "fader.check") && arg.lane === "gain")) return ["gain"];
    if (/^fader\./.test(a)) return ["volume"];
    if (a === "key.shift" || a === "key.restore") return ["keyShift", "keyRestoreSafe"];
    if (a === "key.match") return ["keyMatch", "keyRestoreSafe"];
    if (a === "xf.curve") return ["xfCurve"];
    if (a === "pad.prepare") return ["quantize"];
    if (a === "transition") return ["native"];
    if (a === "fade" || a === "xfade") return ["step"];
    return [];
}

// Simulates transport and the crossfader (0 = outgoing, 1 = incoming).
function simulateMix(sorted) {
    const issues = [];
    const path = [];
    let rampEnd = -Infinity;
    let outPlaying = true, inPlaying = false, inStart = null, audibleFrom = null, exitAt = null, pausedAt = null;
    // Keep the full trajectory. Gate checks happen after the simulation and
    // must see the curve and any isolation strokes active at that beat.
    const at = b => {
        for (let i = path.length - 1; i >= 0; --i) {
            const p = path[i];
            if (b < p.start) continue;
            if (b >= p.end) return p.to;
            const x = (b - p.start) / (p.end - p.start);
            let t = x;
            switch (p.curve) {
                case "sCurve": t = x * x * (3 - 2 * x); break;
                case "easeIn": t = x * x; break;
                case "easeOut": t = 1 - (1 - x) ** 2; break;
                case "sharp": case "exp": t = x ** 3; break;
                case "log": t = 1 - (1 - x) ** 3; break;
                case "constantPower": t = Math.sin(x * Math.PI / 2); break;
            }
            return p.from + (p.to - p.from) * t;
        }
        return 0;
    };
    // A monotone segment cannot dip below both ends. Also check jumps
    // inside the interval, including the short pulses between two stabs.
    const covered = (start, end) => inStart !== null && inStart <= start && at(start) >= 0.4 &&
        at(end) >= 0.4 && path.every(p => p.start < start || p.start > end || at(p.start) >= 0.4);
    const move = (s, to, beats) => {
        if (!Number.isFinite(to) || to < 0 || to > 1 || !Number.isFinite(beats) || beats < 0) {
            issues.push({ rule: "crossfader", beat: s.beat, message: "Invalid crossfader target or duration" });
            return;
        }
        const from = at(s.beat);
        if (to > 0 && !inPlaying) issues.push({ rule: "gap", beat: s.beat, message: "Crossfader moves toward the incoming before it plays" });
        if (to < 1 && !outPlaying) issues.push({ rule: "gap", beat: s.beat, message: "Crossfader moves back to a stopped deck" });
        if (exitAt !== null) issues.push({ rule: "crossfader", beat: s.beat, message: "Unexpected crossfader motion after the exit" });
        if (s.do === "xf.cut" && (from <= 0.01 || from >= 0.99)) issues.push({ rule: "crossfader", beat: s.beat, message: "Cut requires two audible decks" });
        rampEnd = s.beat + beats;
        path.push({ start: s.beat, end: rampEnd, from, to, curve: s.arg?.curve ?? "sCurve" });
        if (audibleFrom === null && inPlaying && to > 0.01) audibleFrom = s.beat;
        if (to === 0 && audibleFrom !== null) audibleFrom = null;
        if (to === 1 && exitAt === null) exitAt = rampEnd;
    };
    for (const s of sorted) {
        const a = s.arg && typeof s.arg === "object" ? s.arg : {};
        switch (s.do) {
            case "play": case "cutTo":
                if (s.deck === "out") { issues.push({ rule: "transport", beat: s.beat, message: "The outgoing deck is never restarted" }); break; }
                if (at(s.beat) > 0.005) issues.push({ rule: "crossfader", beat: s.beat, message: "The incoming starts with the crossfader open" });
                inPlaying = true; inStart = s.beat;
                if (s.do === "cutTo") move(s, 1, 0);
                break;
            case "transition":
                inPlaying = true; inStart = s.beat; move(s, 1, 32); audibleFrom = s.beat; break;
            case "xf.ramp": move(s, a.to, a.beats ?? 4); break;
            case "fade": move(s, a.to ?? 1, a.beats ?? 16); break;
            case "lane.ramp": if (["xf", "crossfader"].includes(a.lane)) move(s, a.to, a.beats ?? 4); break;
            case "xf.cut": move(s, a.to, 0); break;
            case "xf.slam": case "slam": move(s, 1, 0); break;
            case "xfade": move(s, typeof s.arg === "number" ? s.arg : 0.5, 0); break;
            case "xf.stab": {
                const every = a.every ?? 0.5, beats = a.beats ?? 4;
                if (![1, 0.5, 0.25].includes(every) || !Number.isInteger(beats / every) || beats < 1 || beats > 8 ||
                    !["in", "out"].includes(a.gate ?? "in") || !inPlaying || !outPlaying || exitAt !== null) {
                    issues.push({ rule: "crossfader", beat: s.beat, message: "Invalid stab pattern or stopped deck" });
                    break;
                }
                for (let b = s.beat; b < s.beat + beats; b += every) {
                    path.push({ start: b, end: b, to: a.gate === "out" ? 1 : 0 });
                    path.push({ start: b + every / 2, end: b + every / 2, to: 0.5 });
                }
                rampEnd = s.beat + beats;
                break;
            }
            case "pause": case "brake": case "fx.brake":
                if (s.deck !== "out") { issues.push({ rule: "gap", beat: s.beat, message: "The incoming deck stops" }); break; }
                if (!inPlaying || at(s.beat) < 0.995 || rampEnd > s.beat)
                    issues.push({ rule: "gap", beat: s.beat, message: "The outgoing deck stops while it is still in the mix" });
                outPlaying = false;
                if (s.do === "pause") pausedAt = s.beat;
                break;
        }
    }
    const end = at(Infinity);
    if (!inPlaying || outPlaying || pausedAt === null || end < 0.995) issues.push({ rule: "transport", beat: Infinity, message: "A move ends with only the incoming deck playing, fader across" });
    return { issues, inStart, audibleFrom, exitAt, pausedAt, positionAt: at, covered };
}

function validateMove(plan, ctx = {}) {
    const t = tech(), v = [];
    const add = (rule, beat, message) => v.push({ rule, beat, message });
    const steps = plan && Array.isArray(plan.steps) ? plan.steps : null;
    if (!steps || !steps.length || steps.length > 256) { add("transport", 0, "No bounded step list"); return v; }
    for (const s of steps) {
        if (!s || typeof s.do !== "string" || !["in", "out", "mix"].includes(s.deck) || !Number.isFinite(s.beat) ||
            !Number.isInteger(s.beat * 4) || Math.abs(s.beat) > 4096) { add("grid", s && s.beat, "Malformed or off-grid step"); }
    }
    if (v.length) return v;
    for (const s of steps) {
        const a = s.arg || {};
        if (s.lead !== undefined && (!Number.isFinite(s.lead) || Math.abs(s.lead) > 4) ||
            a.beats !== undefined && (!Number.isFinite(a.beats) || !Number.isInteger(4 * a.beats) || a.beats <= 0 || a.beats > 256) ||
            a.curve !== undefined && !["sCurve", "easeIn", "easeOut", "exp", "log", "linear", "constantPower", "sharp"].includes(a.curve) && s.do !== "xf.curve")
            add("grid", s.beat, "Invalid lead, duration or curve");
    }
    if (v.length) return v;
    const sorted = sortSteps(steps).map(s => {
        // Treat generic lanes as the control they actually write. Absolute
        // crossfader destinations require a known incoming deck direction.
        if (s.do !== "lane.ramp") return s;
        const a = s.arg || {}, lane = a.lane;
        if (a.wait) add("lanes", s.beat, "Blocking moves cannot run on the beat grid");
        if (["xf", "crossfader"].includes(lane)) {
            if (![0, 1].includes(ctx.incoming)) add("crossfader", s.beat, "Unknown direction of absolute crossfade");
            return { ...s, do: "xf.ramp", arg: { ...a, to: ctx.incoming === 0 ? 1 - a.to : a.to } };
        }
        if (/^(eq\.)?(low|mid|high)$/.test(lane)) return { ...s, do: "eq.ramp", arg: { ...a, band: lane.split(".").at(-1) } };
        if (lane === "filter") return { ...s, do: "knob.filter" };
        if (["volume", "gain"].includes(lane)) return { ...s, do: "fader.ramp" };
        add("lanes", s.beat, "Use a supported transition lane");
        return s;
    });
    const caps = ctx.caps || plan.caps || {};
    const designed = plan.designedDrop === true;
    const outgoing = t.phrase.sections(ctx.out?.map), incoming = t.phrase.sections(ctx.in?.map);
    const from = outgoing.find(section => section.index === plan.boundary);
    const cue = incoming.find(section => section.index === plan.entry);
    // The cue lies in its section, or `entryOffset` bars before it (a run-up).
    const back = plan.entryOffset ?? 0;
    const landing = incoming.find(section => section.start === cue?.start + plan.keyOffset);
    const endKnown = from && (ctx.out?.complete === true || t.structure.complete(ctx.out.map));
    const mappedEnd = endKnown ? (outgoing.at(-1).end - (plan.line ?? from.end)) * 4 : undefined;
    const outEndBeat = mappedEnd === undefined ? ctx.outEndBeat : Math.min(mappedEnd, ctx.outEndBeat ?? Infinity);
    const mappedDrop = landing?.role === "drop" && (plan.landing === undefined || landing.index === plan.landing);
    // Fast loops and bare chops may also lead into its chorus. A cut may not.
    const mappedPeak = mappedDrop || LOOP_LANDINGS.includes(landing && t.structure.role(landing.name)) && (plan.landing === undefined || landing.index === plan.landing);
    const intoDrop = Array.isArray(ctx.in?.map) ? mappedPeak && ctx.intoDrop !== false : ctx.intoDrop === true;
    ctx = { ...ctx, intoDrop, outEndBeat };
    const dropProof = mappedDrop && ["build", "peak", "drop"].includes(from?.role) &&
        plan.lead === 0 && plan.keyOffset === 0 && back === 0 && caps.drops !== false && caps.quantize === true && ctx.out?.provisional !== true;
    if (designed && (!dropProof || plan.line !== undefined)) add("phrase", 0, "A planned cut needs both measured phrase positions and a labelled Drop");
    if (caps.quantize === false) add("caps", 0, "Beat quantization is unavailable");

    // Capabilities: every step needs its verified control.
    for (const s of sorted) for (const c of capNeeded(s)) if (caps[c] !== true) add("caps", s.beat, s.do + " needs " + c);
    // Legacy abrupt actions are never planned any more.
    for (const s of sorted) {
        if (!TIMED.has(s.do)) add("transport", s.beat, "Unsupported transition action " + s.do);
        if (/^xf\.(ramp|stab|cut|slam)$/.test(s.do) && caps.step === false) add("caps", s.beat, "Crossfader controls unavailable");
        if (s.do === "loopHalf" || s.do === "loop.halve" && !(ctx.intoDrop === true)) add("loop", s.beat, "Loop halving outside a mid-song build into a drop");
        if (s.do === "xfade") add("crossfader", s.beat, "Crossfader jump");
        if (/^pad\./.test(s.do) && !["pad.prepare", "pad.stab", "pad.juggle"].includes(s.do)) add("pads", s.beat, "Temporary cue writes stay disabled");
    }

    // Transport.
    const starts = sorted.filter(s => ["play", "cutTo", "transition"].includes(s.do) && s.deck !== "out");
    const pauses = sorted.filter(s => s.do === "pause");
    if (sorted.some(s => s.do === "play" && s.deck !== "in" || s.do === "transition" && s.deck !== "mix"))
        add("transport", 0, "Invalid deck for incoming start");
    if (starts.length !== 1) add("transport", 0, "Exactly one incoming start");
    if (pauses.length !== 1 || pauses[0].deck !== "out") add("transport", 0, "Exactly one outgoing pause");
    const start = starts[0], pause = pauses[0];
    if (start && pause && pause.beat <= start.beat) add("transport", pause.beat, "The outgoing pauses before the incoming starts");

    // Banned 2: the tempo lane.
    const T = t.tempo, o = ctx.out || {}, n = ctx.in || {};
    const nextBpm = knownBpm(n.nativeBpm) ? n.nativeBpm : n.bpm;
    for (const ref of [o.nativeBpm, o.bpm]) {
        if (!knownBpm(ref) || !knownBpm(nextBpm)) continue;
        const g = T.gridRelation(ref, nextBpm) || (Math.abs(nextBpm / ref - 2) < 0.2 ? "double" : Math.abs(nextBpm / ref - 0.5) < 0.05 ? "half" : "");
        if (g === "half" || g === "double") add("tempo", 0, (g === "half" ? "Half" : "Double") + "-time switch");
        else if (nextBpm / ref - 1 <= -0.06 + 1e-10) add("tempo", 0, "Switch to a song 6 % or more slower");
        else if (!T.inLane(ref, nextBpm)) add("tempo", 0, "Tempo outside the lane");
    }
    if (knownBpm(o.bpm) && nextBpm < o.bpm * (sorted.some(s => s.do === "tempo.sync") ? LOOP_TEMPO : 1) && sorted.some(s => s.do === "loop.rollTo"))
        add("loop", 0, "No fast loops into a slower song");

    if (!inTempoLane(o.bpm, n.bpm)) add("tempo", 0, "Incoming playback tempo outside the lane");
    const tempo = sorted.filter(s => /^tempo\./.test(s.do));
    if (tempo.length) {
        const one = action => tempo.filter(s => s.do === action);
        const sync = one("tempo.sync"), prepare = one("tempo.prepare"), match = one("tempo.match"), glide = one("tempo.glide");
        const setup = prepare[0] || match[0];
        if (!start || !pause || prepare.length + match.length !== 1 || sync.length !== prepare.length ||
            setup.deck !== "mix" || !(setup.beat + setup.arg?.beats < (sync[0] ?? start).beat) ||
            sync.some(s => s.deck !== "in" || s.beat > start.beat - 6 ||
                one("tempo.check").some(check => check.deck === "mix" && check.beat < s.beat + 5)) ||
            !one("tempo.check").some(s => s.deck === "mix" && s.beat === start.beat - 1 && s.arg?.sync === sync.length) ||
            glide.length !== 1 || glide[0].deck !== "in" || glide[0].beat !== pause.beat)
            add("tempo", 0, "Allow a complete tempo meet, readiness check and glide");
    }

    // Banned 3 and 6: overlap and silence.
    const sim = simulateMix(sorted);
    for (const x of sim.issues) add(x.rule, x.beat, x.message);
    const native = start && start.do === "transition";
    if (native && (designed || sorted.some(s => !["sync", "transition", "pause"].includes(s.do)) ||
        start.beat !== 0 || sorted.filter(s => s.do === "sync").length > 1 || sorted.some(s => s.do === "sync" && (s.deck !== "in" || s.beat >= 0))))
        add("transport", 0, "The native mixer owns the complete handoff");
    const inAudibleAt = start ? start.beat : Infinity;
    const outSilentAt = sim.exitAt ?? (pause ? pause.beat : Infinity);
    if (start && !native) {
        const overlap = sim.exitAt === null || sim.audibleFrom === null ? 0 : sim.exitAt - sim.audibleFrom;
        const cut = designed && dropProof && start.beat === 0 && start.lead === 0.3 && sim.exitAt === 0 &&
            sorted.some(s => s.beat === 0 && s.do === "xf.slam" && s.deck === "mix");
        if (overlap < 32 && !cut) add("overlap", start.beat, "Less than eight audible bars without a planned drop cut");
        if (designed && !cut) add("overlap", start.beat, "A planned drop cut starts the incoming on the 1 and slams there");
    }
    if (pause && sim.exitAt !== null && pause.beat < sim.exitAt) add("gap", pause.beat, "Pause before the crossfader arrives");

    // Banned 5: the crossfader.
    for (const x of t.crossfader.xfViolations(sorted)) add("crossfader", x.beat, x.message);
    // Leave a beat of readback between crossfader moves.
    let xfFree = -Infinity;
    for (const s of sorted) {
        if (!/^xf\.(ramp|cut|slam|stab)$/.test(s.do)) continue;
        if (s.beat < xfFree) add("lanes", s.beat, "Crossfader move before the previous one settled");
        const a = s.arg || {};
        if (s.deck !== "mix" || (s.do === "xf.ramp" && (!(a.beats >= 1) || !Number.isSafeInteger(a.beats * 4) ||
            Math.abs(a.to * 50 - Math.round(a.to * 50)) > 1e-8)) ||
            (s.do === "xf.slam" && (s.beat !== 0 || (a.to ?? 1) !== 1)) ||
            (s.do === "xf.cut" && ![0, 1].includes(a.to)) ||
            (s.do === "xf.stab" && knownBpm(o.bpm) && !t.crossfader.stabFeasible(o.bpm, a.every ?? 0.5)))
            add("crossfader", s.beat, "Invalid crossfader step for the live deck");
        xfFree = s.beat + (s.do === "xf.ramp" ? (a.beats ?? 4) + 1 : s.do === "xf.stab" ? (a.beats ?? 4) + 1 : 0);
    }

    // Banned 4: EQ, plus the filter.
    for (const x of t.knobs.knobViolations(sorted, { inAudibleFrom: inAudibleAt, outSilentFrom: outSilentAt, dropAt: intoDrop ? 0 : undefined }))
        add("filter", x.beat, x.message);
    for (const s of sorted) if (ABRUPT.has(s.do) && s.do !== "roll" && s.do !== "loopHalf")
        add(s.do === "cutTo" || s.do === "xfade" ? "crossfader" : s.do === "filterReset" ? "filter" : "eq", s.beat, "Abrupt legacy step " + s.do);
    if (caps.eq && !native && !designed && !sorted.some(s => s.deck === "in" && s.do === "eq.ramp" && s.arg?.band === "low" &&
        s.arg.to < 0.4 && s.beat + s.arg.beats <= inAudibleAt))
        add("eq", inAudibleAt, "Incoming bass must be prepared before the overlap");
    // One owner per lane at a time.
    const busy = {}, ducked = new Map(), stabs = new Set(), filters = new Map();
    for (const s of sorted) {
        const a = s.arg && typeof s.arg === "object" ? s.arg : {};
        let keys = [], beats = a.beats ?? 4;
        const band = a.band ?? "low", lane = s.deck + ":eq:" + band;
        if (s.do === "knob.filter") {
            if (s.deck === "mix" || !Number.isInteger(a.to * 20) || a.to < 0.25 || a.to > 0.75)
                add("filter", s.beat, "Unsupported filter target");
            filters.set(s.deck, a.to);
        }
        if (s.do === "knob.confirm" && (filters.get(s.deck) !== a.to || !filters.has(s.deck) || s.beat <= busy[s.deck + ":filter"]))
            add("filter", s.beat, "Filter confirmation before arrival or for a different target");
        if (s.do === "eq.stab") {
            if (busy[lane] > s.beat || stabs.has(lane)) add("eq", s.beat, "Stab requires a settled band");
            stabs.add(lane);
            if (["low", "mid", "high"].every(b => stabs.has(s.deck + ":eq:" + b))) add("gap", s.beat, "All bands cut together");
        }
        if (s.do === "eq.release" && !stabs.delete(lane)) add("eq", s.beat, "Release without a stab");
        if (s.do === "eq.ramp" && !(Number.isFinite(a.to) && a.to >= 0 && a.to <= 1)) add("eq", s.beat, "Invalid EQ target");
        if (s.do === "eq.swap" && (s.deck !== "mix" || ducked.get(band) !== (a.floor ?? (band === "low" ? 0.05 : 0.3))))
            add("eq", s.beat, "Swap needs a matching incoming floor");
        if (s.deck === "in" && s.do === "eq.ramp") ducked.set(band, a.to);
        if (s.deck === "in" && s.do === "eq.restore" || s.do === "eq.swap") ducked.delete(band);
        if (s.do === "eq.trade") for (const b of String(a.bands ?? "").split(",")) {
            if (s.deck !== "mix" || !(ducked.get(b) < 0.5)) add("eq", s.beat, "Trade needs a ducked incoming band");
            ducked.delete(b);
        }
        if (["eq.ramp", "eq.restore", "eq.carve"].includes(s.do)) keys = [lane];
        else if (s.do === "eq.swap") { keys = ["in:eq:" + a.band, "out:eq:" + a.band]; beats = a.beats ?? 1; }
        else if (s.do === "eq.trade") keys = String(a.bands || "").split(/[,+ ]+/).filter(Boolean).flatMap(b => ["in:eq:" + b, "out:eq:" + b]);
        else if (s.do === "knob.filter") keys = [s.deck + ":filter"];
        else if (s.do === "knob.breathe") keys = [s.deck + ":filter"];
        else if (["fader.ramp", "fader.restore", "fader.matchGain"].includes(s.do)) keys = [s.deck + ":" + (a.lane || "gain")];
        else if (["tempo.prepare", "tempo.match"].includes(s.do)) keys = ["mix:tempo"];
        for (const k of keys) {
            if (stabs.has(k)) add("eq", s.beat, "Sweep over a held stab");
            if (s.beat < (busy[k] ?? -Infinity) - 1e-9) add("lanes", s.beat, "Overlapping moves on " + k.replace(/:/g, " "));
            busy[k] = s.beat + beats;
        }
    }

    if (ducked.size || stabs.size) add("eq", 0, "Return each incoming band to its saved setting");
    if (!v.some(x => x.rule === "eq") && sorted.some(s => /^eq\./.test(s.do)))
        for (const x of t.eq.eqViolations(sorted, { inAudibleAt, outSilentAt })) add("eq", x.beat ?? 0, x.message);

    // Banned 1: loops and rolls.
    if (t.loops) for (const x of t.loops.loopViolations(sorted, { intoDrop: ctx.intoDrop === true, outEndBeat: ctx.outEndBeat }))
        add("loop", x.beat, x.message);

    const extensions = sorted.filter(s => s.deck === "in" && s.do === "loop.extend");
    const repeated = extensions.reduce((sum, step) => sum + step.arg?.bars * (step.arg?.passes - 1), 0);
    if (plan.keyOffset !== undefined && plan.keyOffset - back !== plan.lead - repeated)
        add("loop", 0, "Incoming song position must exclude exactly the repeated passes");
    if (sorted.some(s => s.do === "loop.build" && (s.arg?.drop !== 0 || from && from.role !== "build")))
        add("loop", 0, "Only build on a measured build into the drop on the one");

    // Phrase lines and the overlap as the phrase module sees it.
    if (start && !native && t.phrase) {
        const pctx = { phraseBars: 8, lead: plan.lead, designedDrop: designed };
        if (ctx.out && Array.isArray(ctx.out.map) && ctx.in && Array.isArray(ctx.in.map) && Number.isInteger(plan.boundary) && Number.isInteger(plan.entry)) {
            Object.assign(pctx, { out: { map: ctx.out.map, originBar: ctx.out.originBar ?? 0 }, in: { map: ctx.in.map },
                boundary: plan.boundary, line: plan.line, entry: plan.entry, entryOffset: back, keyOffset: plan.keyOffset });
        }
        for (const x of t.phrase.phraseViolations(sorted, pctx)) add(x.rule === "overlap" ? "overlap" : "phrase", x.beat, x.message);
    }

    // Effects: one clean use each, off before the outgoing pauses. A gate needs
    // the incoming underneath, or the incoming's own drop right behind it.
    for (const x of t.songfx.fxViolations(sorted, { caps, pauseAt: pause?.beat, covered: sim.covered,
        intoDrop: intoDrop && sim.exitAt === 0 })) add("fx", x.beat, x.message);

    // Pads: only preparation and short fills (cue writes stay disabled).
    const fills = new Set(sorted.filter(s => ["loop.fill", "loop.roll", "roll"].includes(s.do)).map(s => s.beat + s.arg?.beats));
    const pads = sorted.filter(x => /^pad\./.test(x.do));
    if (pads.filter(s => s.do === "pad.prepare").length > 1) add("pads", 0, "One mapped cue per incoming deck");
    for (const s of pads) {
        const a = s.arg || {};
        if (s.do === "pad.prepare") {
            if (s.deck !== "in" || s.beat > -4 || s.beat % 4 || (start && s.beat >= start.beat)) add("pads", s.beat, "Prepare a pad on the masked incoming before Play");
            if (!cue || a.entry !== plan.entry || a.role !== "drop" || cue.role !== "drop" || sorted.some(x => x.deck === "in" && x.do === "loop.extend"))
                add("pads", s.beat, "Cue must match an unlooped, mapped incoming drop");
            if (a.required === 1 && !(dropProof && designed && start && start.beat === 0)) add("pads", s.beat, "A required cue drop belongs to a planned drop cut");
        } else {
            const juggle = s.do === "pad.juggle";
            if (s.deck === "mix" || s.beat >= 0 || (s.beat + 1) % 32 || a.beats !== (juggle ? 1 : 0.75) || a.size !== (juggle ? 3 : 4) || s.lead !== 0.12) add("pads", s.beat, "Pad fills are one beat at most and end on a phrase line");
            if (s.deck === "in" && (!start || s.beat < start.beat)) add("pads", s.beat, "Pad fill on a stopped deck");
            if (fills.has(s.beat + 1)) add("pads", s.beat, "One fill per phrase end");
            fills.add(s.beat + 1);
            if (sorted.some(x => x.deck === s.deck && x.do === "loop.rollTo")) add("pads", s.beat, "Fill during fast loops");
            if (sorted.some(x => x.deck === s.deck && ["loop.extend", "loop.hold", "loop.build"].includes(x.do) &&
                x.beat <= s.beat && !sorted.some(y => y.deck === s.deck && y.do === "loop.release" && y.beat > x.beat && y.arg?.at <= s.beat)))
                add("pads", s.beat, "Fill on an active loop");
            const next = sorted.find(x => x.beat > s.beat);
            if (next && next.beat < s.beat + (a.beats ?? 0.75)) add("pads", s.beat, "The next step would cut the fill short");
        }
    }

    // Channel faders, gain and key.
    let trimmed = false;
    for (const s of sorted.filter(x => /^(fader|key)\./.test(x.do))) {
        const a = s.arg || {};
        const lane = s.do === "fader.matchGain" ? "gain" : a.lane ?? "volume";
        const finish = s.beat + (a.beats ?? 4);
        if (s.do === "fader.ramp" && lane === "volume" && s.deck === "in") {
            if (trimmed || !start || finish >= start.beat || !(a.to >= 0.65 && a.to <= 1))
                add("faders", s.beat, "Trim once while paused and masked");
            trimmed = true;
        }
        if (s.do === "fader.restore") {
            if (!trimmed || lane !== "volume" || s.deck !== "in" || !start || s.beat <= start.beat || finish >= outSilentAt)
                add("faders", s.beat, "Open the trimmed incoming channel during the overlap");
            trimmed = false;
        }
        if (s.do === "fader.ramp" && s.deck === "out" && (finish >= outSilentAt || sim.positionAt(s.beat) <= 0.01))
            add("faders", s.beat, "Outgoing trim needs audible cover");
        if (s.deck === "mix" || !["volume", "gain"].includes(lane)) add("faders", s.beat, "Unknown fader lane or deck");
        if (/^key\./.test(s.do) && (s.deck !== "in" || !start || s.beat >= start.beat)) add("faders", s.beat, "Key changes only on the masked incoming");
        if (s.do === "fader.ramp" && a.lane === "volume" && !(a.to >= (s.deck === "out" ? 0.8 : 0.65) && a.to <= 1)) add("faders", s.beat, "Channel level too low");
        if (["fader.ramp", "fader.matchGain"].includes(s.do) && lane === "gain" && (s.deck !== "in" || !start || finish >= start.beat)) add("faders", s.beat, "Gain trims only on the masked incoming");
        if (s.do === "fader.ramp" && s.deck === "out" && (!start || s.beat < start.beat || (pause && s.beat >= pause.beat))) add("faders", s.beat, "Outgoing rides only while both decks play");
        if (["fader.ramp", "fader.restore", "fader.matchGain"].includes(s.do)) {
            const end = s.beat + (a.beats ?? 4) + 0.5;
            const hit = sorted.find(x => CUT_ACTIONS.has(x.do) && x.beat > s.beat && x.beat < end && !(x.do === "pad.prepare" && s.deck !== "in"));
            if (hit) add("faders", s.beat, "Keep cuts, stabs and cue jumps clear of channel rides");
        }
    }

    if (trimmed) add("faders", 0, "Incoming channel left trimmed");

    // Jog: never with SYNC, never next to cuts, swaps or tempo moves.
    const jogs = sorted.filter(s => /^jog\./.test(s.do));
    if (jogs.length) {
        if (sorted.some(s => s.do === "tempo.sync" || s.do === "sync")) add("jog", jogs[0].beat, "No jog corrections on a synced layer");
        for (const j of jogs) {
            if (j.deck === "mix" || (j.deck === "in" && (!start || j.beat < start.beat))) add("jog", j.beat, "Jog only a playing deck");
            if (sorted.some(s => s !== j && (CUT_ACTIONS.has(s.do) || s.do === "eq.swap" || /^tempo\./.test(s.do)) && Math.abs(s.beat - j.beat) < 1))
                add("jog", j.beat, "Keep jog checks clear of cuts, swaps and tempo changes");
        }
    }
    return v;
}

// ------------------------------------------------------------- planning
function laneOf(s) {
    const out = s.out || {}, inc = s.in || {};
    const outLive = knownBpm(out.bpm) ? out.bpm : knownBpm(out.nativeBpm) ? out.nativeBpm : 0;
    const outNative = knownBpm(out.nativeBpm) ? out.nativeBpm : outLive;
    const inNative = knownBpm(inc.nativeBpm) ? inc.nativeBpm : knownBpm(inc.bpm) ? inc.bpm : 0;
    // Unknown library tempos may be auditioned silently. A playback plan
    // needs both song tempos, including any supplied native measurements.
    const ok = validBpm(outLive) && validBpm(inNative) && validBpm(outNative) &&
        [out.nativeBpm, inc.nativeBpm].every(v => v === undefined || validBpm(v)) &&
        inTempoLane(outLive, inNative) && inTempoLane(outNative, inNative) && inTempoLane(outLive, inc.bpm);
    return { ok, outLive, outNative, inNative };
}

function variety(recent, id) {
    const r = Array.isArray(recent) ? recent : [];
    let cost = 0;
    if (r.slice(-3).includes(id)) cost += 2.4;
    cost += r.slice(-8).filter(x => x === id).length * 0.65;
    return cost;
}

// Half-open intervals, aligned at the exchange. An intro loop only
// repeats a non-vocal section. All later voices move by the repeated bars.
// Stop at the actual mute, excluding post-fade pause and cleanup.
function vocalOverlap(outVocals, inVocals, pair, exitBars) {
    let bars = 0;
    for (const a of outVocals) for (const b of inVocals) {
        if (b.end <= pair.entryBar) continue;
        const start = Math.max(-pair.lead, a.start - pair.outBar, b.start - pair.inBar);
        const end = Math.min(exitBars, a.end - pair.outBar, b.end - pair.inBar);
        bars += Math.max(0, end - start);
    }
    return bars;
}

function contrastScore(style, recent, id, want) {
    if (!["mainstage", "festival", "edit", "auto"].includes(style)) return 0;
    const strong = move => Object.hasOwn(MOVES, move) && MOVES[move].intensity >= 0.8;
    const last = recent.at(-1);
    if (strong(last) && strong(id)) return strong(recent.at(-2)) ? -5 : -1;
    if (strong(last) && MOVES[id].intensity <= 0.6) return 0.8;
    if (want < 0.6 && strong(id)) return -2;
    return 0;
}

// Listen for the new bass across the whole first phrase. Section names
// are hints, never a level measurement. Count contiguous strong sections
// together and give no credit for bars beyond the known prefix.
function landingScore(profile, bar) {
    let strong = 0, quiet = 0;
    for (const s of profile) {
        if (s.start >= bar + 8) break;
        const bars = Math.min(s.end, bar + 8) - Math.max(s.start, bar);
        if (bars <= 0) continue;
        if (["drop", "groove", "hook"].includes(s.role)) strong += bars;
        if (["intro", "build", "break", "outro"].includes(s.role)) quiet += bars;
    }
    return strong / 8 - quiet / 2;
}

// Every eight bars is a phrase line, also inside a long section. Splitting
// the outgoing song's long sections there lets the next song come in on time
// instead of waiting for the section to end. A build always runs to its end.
// Returns the finer map, where each part came from, and the live position.
const PART = 8;
function phraseParts(map, index, barsLeft) {
    const role = tech().phrase.role, parts = [], from = [];
    let at = { index, barsLeft };
    for (const [i, x] of map.entries()) {
        const split = Number.isSafeInteger(x?.bars) && x.bars >= 2 * PART && !["trim", "build", "outro"].includes(role(x.name)) && !/^trim$/i.test(x.name);
        const lengths = split ? Array.from({ length: Math.ceil(x.bars / PART) }, (_, k) => Math.min(PART, x.bars - k * PART)) : [x?.bars];
        // An odd rest belongs to the last whole phrase.
        if (split && lengths.at(-1) < PART) lengths.splice(-2, 2, lengths.at(-2) + lengths.at(-1));
        let left = x?.bars;
        for (const [k, bars] of lengths.entries()) {
            if (i === index && Number.isFinite(barsLeft) && barsLeft <= left && barsLeft > left - bars) at = { index: parts.length, barsLeft: barsLeft - (left - bars) };
            else if (i === index && k === 0) at = { index: parts.length, barsLeft };
            left -= bars;
            parts.push({ ...x, bars });
            from.push({ index: i, inside: k < lengths.length - 1 });
        }
    }
    return { map: parts, from, at };
}

// Plans one transition from both songs' structure. s = {
//   out: {map, index, barsLeft, bpm, nativeBpm, key, energy, complete, originBar, provisional},
//   in: {map, bpm, nativeBpm, key, energy},
//   window: {min, max, target} (bars from now for the key moment),
//   caps, style, recent, index, progress, setStart }
// options.only forces one move (tests). Returns null when nothing fits.
function planHandoff(s, options = {}) {
    const t = tech();
    const style = resolveStyle(s.style);
    if (style === "native") return null;
    const S = STYLES[style];
    const caps = s.caps || {};
    const out = s.out || {}, inc = s.in || {};
    if (caps.step === false || !Array.isArray(out.map) || !Array.isArray(inc.map)) return null;
    const lane = laneOf(s);
    if (!lane.ok) return null;
    const recent = Array.isArray(s.recent) ? s.recent : [];
    const turn = recent.length;
    const progress = Number.isFinite(s.progress) ? s.progress : null;
    const want = intensityTarget(style, progress ?? 0.5, s.shape);
    const key = keyRelation(out.key, inc.key);
    const dE = (Number.isFinite(inc.energy) ? inc.energy : 0.5) - (Number.isFinite(out.energy) ? out.energy : 0.5);
    const fine = out.partial ? { map: out.map, from: out.map.map((_, index) => ({ index, inside: false })), at: { index: out.index, barsLeft: out.barsLeft } }
        : phraseParts(out.map, out.index, out.barsLeft);
    const base = {
        out: { map: fine.map, index: fine.at.index, barsLeft: fine.at.barsLeft, originBar: out.originBar ?? 0, provisional: out.provisional === true, bpm: lane.outLive || undefined },
        in: { map: inc.map, bpm: lane.inNative || undefined },
        window: s.window || {}, caps, style: style === "techno" ? "hard techno" : style
    };
    const outSections = t.phrase.sections(fine.map);
    const outVocals = t.structure.vocalSections(out.map);
    const inVocals = t.structure.vocalSections(inc.map);
    const inProfile = t.structure.profile(inc.map);
    const inComplete = inc.complete === true || t.structure.complete(inc.map);
    const lastEnd = outSections.length ? outSections[outSections.length - 1].end : 0;
    const complete = out.complete === true || (t.structure && t.structure.complete(out.map));
    const ids = options.only ? [options.only] : Object.keys(S.moves);
    const cache = new Map();
    const pairs = (opts) => {
        const k = JSON.stringify(opts);
        if (!cache.has(k)) cache.set(k, t.phrase.candidates(base, opts));
        return cache.get(k);
    };
    const proto = moveContext({ caps, style, lead: 16, bpm: lane.outLive, inBpm: lane.inNative, nativeBpm: lane.outNative, inNativeBpm: lane.inNative });
    if (proto.tempoRefused) return null;
    // Use the real tempo builder. Even with SYNC a large gap can need
    // more than two bars of preparation before Play.
    const matchLead = -tempoSteps(proto, 0, 32)[0].beat;
    const options2 = [];
    for (const id of ids) {
        const mv = MOVES[id];
        if (!mv || mv.fixed || !Object.hasOwn(BUILD, id)) continue;
        if (!options.only && recent.at(-1) === id) continue;                      // never the same move twice in a row
        if ((mv.landingDrop || mv.dropCut) && caps.drops === false) continue;
        if (mv.dropCut && caps.quantize !== true) continue;
        const prepBars = Math.ceil((Math.max(mv.dropCut ? 20 : 12, matchLead) + 4) / 4);
        const leads = mv.dropCut ? [0] : mv.leads.filter(l => S.leads.includes(l) || options.only);
        // A close, mapped boundary has the same eight-bar options as the
        // grid fallback. Use only recipes with a compact trade sequence.
        const compact = !mv.dropCut && !leads.includes(8) && (mv.compact || mv.leads.includes(8));
        if (compact) leads.push(8);
        for (const lead of leads) {
            const leave = exitBeats(id, style, lead) / 4, tail = leave + 2;
            const loops = !mv.dropCut && !mv.landingDrop && caps.loops === true && caps.quantize === true && lead >= 16 ? [null, { bars: 8, passes: 2 }] : [null];
            for (const loop of loops) {
                // The parked song is cued after planning, which takes a moment.
                const slot = { tail, prepBars, delaySeconds: s.cueSeconds || 0 };
                const list = pairs(mv.dropCut ? { ...slot, dropCut: true } : loop ? { ...slot, lead, loop } : { ...slot, lead });
                for (const pair of list.slice(0, 24)) {
                    if (compact && lead === 8 && pair.bars >= prepBars + 16) continue;
                    const inside = fine.from[pair.boundary].inside;
                    // A cut from drop to drop needs a real section line.
                    if (inside && mv.dropCut) continue;
                    const context = sectionContext(fine.map, pair.boundary);
                    const fit = mv.contexts[context];
                    if (fit === undefined) continue;
                    // Null inside a long section. Only a plain "Drop" label can
                    // carry a slam; the finer roles below only weigh the choice.
                    const lands = inc.map[pair.landing]?.name;
                    const landing = lands === undefined ? null : t.structure.role(lands);
                    if (mv.landingDrop && t.phrase.role(lands) !== "drop") continue;
                    const nextOut = outSections.find(x => x.start === pair.outBar);
                    if (mv.outDrop && (nextOut?.role !== "drop" || (key && key.score < 0.85))) continue;
                    let score = pair.score * 0.6 + (S.moves[id] || 0) + fit - Math.abs(mv.intensity - want) * 4 - variety(recent, id);
                    if (lead === S.leads[0]) score += 0.6;
                    // The end of a section is still the better place to leave it.
                    if (inside) score -= 1.2;
                    if (mv.outDrop && key && key.score >= 0.85 && want >= 0.7) score += 0.9;
                    // A build can carry a cue cut without a layered lead.
                    // Its phrase scorer gets no 8/16-bar lead bonus.
                    if (mv.dropCut && context === "build" && style === "festival") score += 1.8;
                    if (style === "techno" && lead < 16 && context === "groove") score -= 1.5;
                    if (loop) {
                        const risk = t.structure.vocalRisk(pair.entryName);
                        if (risk === "labelled" || risk === "possible") continue;
                        score -= 0.4;
                    }
                    const arrival = inProfile.find(x => x.start <= pair.inBar && x.end > pair.inBar);
                    // A strong next phrase matters more than a label on the
                    // exact swap. Keep enough of the tune left to play it.
                    score += landingScore(inProfile, pair.inBar);
                    const taste = LANDINGS[style];
                    if (taste) score += landing ? taste[landing] ?? taste.other : arrival ? (taste[arrival.role] ?? taste.other) / 2 - 1 : 0;
                    // The verse right after an intro is often one voice over
                    // very little: set 31 lost 16 dB for half a minute there.
                    if (arrival?.role === "verse" && inProfile[inProfile.indexOf(arrival) - 1]?.role === "intro") score -= FIRST_VERSE;
                    const barsRemaining = (inProfile.at(-1)?.end ?? 0) - pair.inBar;
                    if (inComplete) {
                        score -= Math.max(0, MIN_STAY - barsRemaining) * 0.6;
                        score -= taste ? Math.max(0, (PLAY_ON - barsRemaining) / 5) : Math.max(0, (40 - barsRemaining) / 4);
                    }
                    // A drop an entire section late must not crowd out an
                    // on-time answer. Give the first four bars room to breathe.
                    const target = base.window.target;
                    if (Number.isFinite(target)) {
                        score -= Math.max(0, pair.bars - target - 4) * LATE[style === "hypnotic" ? 0 : 1];
                    }
                    const clash = vocalOverlap(outVocals, inVocals, pair, leave);
                    if (clash && mv.outDrop) continue;
                    // Favour one clear lead, especially when revealing a hook.
                    if (clash) score -= 6 + Math.min(4, clash / 4);
                    if (arrival?.role === "outro") score -= 5;
                    if (style === "edit" && arrival?.likelyVocal && !clash)
                        score += id === "hookReveal" ? 3 : id === "callResponse" ? 1.8 : 0;
                    if (["techno", "hypnotic", "latin"].includes(style)) {
                        if (arrival?.role === "groove") score += 1.5;
                        if (arrival?.role === "break" && style === "techno") score -= 2;
                        if (arrival?.likelyVocal && style === "hypnotic") score -= 2;
                    }
                    if (key && mv.exit > 0 && lead >= 16) score += key.score >= 0.85 ? 0.5 : -2.5;
                    if (key && key.score < 0.4 && (mv.dropCut || mv.exit === 0)) score += 0.8;
                    if (dE > 0.05 && mv.intensity >= 0.75) score += 0.6;
                    if (dE < -0.1 && mv.intensity <= 0.5) score += 0.6;
                    // Give the floor space after a large drop. A different
                    // drop recipe is still the same dramatic gesture.
                    score += contrastScore(style, recent, id, want);
                    if (landing === "drop" && ["festival", "mainstage"].includes(style)) {
                        if (id === "anthemRise") score -= 1.5;
                        if (want >= 0.8) score += mv.landingDrop || mv.dropCut ? 1.5 : 0;
                    }
                    if (s.shape === "arc" && progress >= 0.35 && progress <= 0.49 && arrival?.role === "break" && style !== "techno")
                        score += 2;
                    options2.push({ id, lead, pair, context, score, loop, landing });
                }
            }
        }
    }
    options2.sort((a, b) => b.score - a.score || a.pair.bars - b.pair.bars);
    const vctx = { out: { map: fine.map, complete, bpm: lane.outLive, nativeBpm: lane.outNative, originBar: out.originBar ?? 0 },
                   in: { map: inc.map, bpm: lane.inNative, nativeBpm: lane.inNative }, caps };
    // Every candidate has the same tempos, so the tempo after the mix is the same too.
    const tempos = { bpm: lane.outLive, inBpm: lane.inNative, nativeBpm: lane.outNative, inNativeBpm: lane.inNative };
    const { glideBpm } = moveContext({ caps, style, ...tempos, progress: progress ?? undefined, setStart: s.setStart, songs: s.songs });
    for (const c of options2.slice(0, 60)) {
        const outEndBeat = complete ? (lastEnd - c.pair.outBar) * 4 : undefined;
        const m = moveContext({ caps, style, lead: c.lead, ...tempos, glideBpm,
            key: out.key, nextKey: inc.key, entry: c.pair.entry, loop: c.loop, outEndBeat, progress: progress ?? undefined,
            intoDrop: LOOP_LANDINGS.includes(c.landing), turn });
        let steps;
        try { steps = buildSteps(c.id, m); } catch (e) { if (options.debug) options.debug.push({ id: c.id, errors: [{ rule: "build", message: e.message }] }); continue; }
        const designedDrop = MOVES[c.id].dropCut === true;
        const plan = { id: c.id, steps, designedDrop, lead: c.lead, boundary: c.pair.boundary, entry: c.pair.entry, entryOffset: c.pair.entryOffset,
            landing: c.pair.landing, keyOffset: c.pair.keyOffset };
        const check = list => validateMove({ ...plan, steps: list }, { ...vctx, outEndBeat });
        const errors = check(steps);
        if (errors.length) { if (options.debug) options.debug.push({ id: c.id, errors }); continue; }
        steps = withOpener(m, steps, check);
        const last = Math.max(...steps.map(x => x.beat));
        const tail = Math.max(1, Math.ceil(last / 4));
        // Incoming time is read before cueing. Spend its actual source
        // position, excluding every repeated pass, plus the exit reserve.
        if (!fitsRunway({ ...s, barsLeft: c.pair.bars, bpm: lane.outLive },
            { steps, lead: c.pair.inBar, tail })) continue;
        return {
            id: c.id, name: MOVES[c.id].name, persona: style, style, context: c.context,
            // `line`: the bar of the swap when it lies inside a section.
            boundary: fine.from[c.pair.boundary].index, ...(fine.from[c.pair.boundary].inside ? { line: c.pair.outBar } : {}), bars: c.pair.bars, lead: c.lead, tail,
            entry: c.pair.entry, entryOffset: c.pair.entryOffset, entryName: c.pair.entryName, exitFrom: c.pair.exitFrom, exitTo: c.pair.exitTo,
            keyOffset: c.pair.keyOffset, designedDrop, landing: c.pair.landing,
            tempo: (tempoRelation(lane.outLive, lane.inNative) || {}).label || "", harmony: key ? key.label : "",
            score: Math.round(c.score * 100) / 100, controls: controlsUsed(steps), steps
        };
    }
    return null;
}

// Use the same first step, tail rounding and margins as FlowPolicy.fits.
// Without a known section boundary, test the earliest feasible phrase.
// The engine rechecks the actual boundary and both clocks after cueing.
function fitsRunway(s, plan) {
    const bar = 240 / (validBpm(s.bpm) ? s.bpm : 124);
    const prep = Math.max(0, -plan.steps[0].beat / 4) + 1;
    const left = s.barsLeft ?? prep;
    return Number.isFinite(left) && left >= prep && (s.room === undefined || (left + plan.tail + 2) * bar + 3 <= s.room) &&
        (s.incomingRoom === undefined || (plan.lead + plan.tail + 2) * bar < s.incomingRoom);
}

function refused(reason) {
    const names = { tempo: "Outside the tempo lane", quantize: "Beat quantization unavailable",
        runway: "No safe overlap fits", structure: "A mapped drop is required", controls: "Move unavailable" };
    return { id: "refused", name: names[reason], reason, steps: [] };
}

// Fixed and unmapped moves share the same validation. Only planHandoff
// can prove a drop landing. Never turn a missing recipe into a blind cut.
function fixedMove(id, lead, caps, s) {
    const mv = MOVES[id];
    const m = moveContext({ caps, style: s.style, lead, bpm: s.bpm, inBpm: s.nextBpm, nativeBpm: s.nativeBpm,
        inNativeBpm: s.nextNativeBpm, key: s.key, nextKey: s.nextKey, progress: s.progress, setStart: s.setStart, songs: s.songs,
        turn: Array.isArray(s.recent) ? s.recent.length : 0 });
    const ctx = { caps, out: { bpm: s.bpm, nativeBpm: s.nativeBpm }, in: { bpm: s.nextBpm, nativeBpm: s.nextNativeBpm } };
    if (!laneOf(ctx).ok || m.tempoRefused) return refused("tempo");
    if (caps.quantize === false) return refused("quantize");
    if (caps.step === false && id !== "native") return refused("controls");
    if (mv.landingDrop || mv.dropCut) return refused("structure");
    const urgent = id === "emergency" || id === "quickTrade";
    if (urgent && !caps.sync && m.tempoPlan?.rideBeats > 4) return refused("runway");
    let steps = buildSteps(id, m);
    if (!urgent) steps = withOpener(m, steps, list => validateMove({ id, steps: list, lead, keyOffset: lead, designedDrop: false }, ctx));
    const plan = { id, name: mv.name, steps, lead, tail: Math.max(1, Math.ceil(steps.at(-1).beat / 4)), keyOffset: lead,
        designedDrop: false, controls: controlsUsed(steps) };
    if (validateMove(plan, ctx).length) return refused("controls");
    if (!fitsRunway(s, plan)) return refused("runway");
    return plan;
}

function moveSteps(id, caps = {}, context = {}) {
    if (!Object.hasOwn(MOVES, id)) return refused("controls");
    if (id === "emergency" && context.recent?.at(-1) === "emergency") id = "quickTrade";
    return fixedMove(id, MOVES[id].leads[0], caps, context);
}

// Without a verified pair, rotate through the style's layered moves.
// Prefer the style's phrase length, then try every shorter option before
// resorting to the two distinct eight-bar emergency arrangements.
function chooseMove(s) {
    const caps = s.caps || {}, style = resolveStyle(s.style), profile = STYLES[style];
    const recent = Array.isArray(s.recent) ? s.recent : [];
    const target = intensityTarget(style, s.progress, s.shape);
    const key = keyRelation(s.key, s.nextKey);
    const cost = id => variety(recent, id) + Math.abs(MOVES[id].intensity - target) * 4 +
        profile.fallback.indexOf(id) * 0.25 - contrastScore(style, recent, id, target) +
        (key && key.score < 0.58 && MOVES[id].exit > 0 ? 1.5 : 0);
    const order = profile.fallback.filter(id => id !== recent.at(-1)).sort((a, b) => cost(a) - cost(b));
    const base = { tempo: tempoRelation(s.bpm, s.nextBpm)?.label ?? "", harmony: keyRelation(s.key, s.nextKey)?.label ?? "", persona: style };
    let refusal = refused("runway");
    for (const id of [...order, "emergency", "quickTrade"]) {
        if (id === recent.at(-1) || id === "native" && !caps.native) continue;
        const leads = MOVES[id].leads;
        const lengths = [...new Set([...profile.leads.filter(l => leads.includes(l)), ...leads])];
        // The short version compresses the trades into an eight-bar
        // entry. It never shortens the actual overlap or fader exit.
        if (MOVES[id].compact) lengths.push(8);
        if (key && key.score < 0.58) lengths.sort((a, b) => a - b);
        for (const lead of lengths) {
            const p = fixedMove(id, lead, caps, s);
            if (p.id !== "refused" || p.reason === "tempo" || p.reason === "quantize") return { ...base, ...p };
            refusal = p;
        }
    }
    return { ...base, ...refusal };
}

// Where to leave the outgoing track when its structure is unknown: a phrase
// line inside its planned share of the set, keeping room for the move.
function exitPoint(s) {
    const { bpm, duration, elapsed, share, moveBeats } = s;
    if (![duration, elapsed, share].every(Number.isFinite) || duration <= 0 || share <= 0) return null;
    const beat = validBpm(bpm) ? 60 / bpm : 0;
    const moveSeconds = beat ? moveBeats * beat : 8;
    const latest = duration - moveSeconds - 8;
    const wanted = Math.min(latest, Math.max(elapsed + 12, share));
    if (!beat) return { at: Math.max(elapsed + 4, wanted), bars: 0 };
    for (const bars of [16, 8, 4]) {
        const phrase = bars * 4 * beat;
        const line = Math.floor(wanted / phrase) * phrase;
        if (line > elapsed + 6 && line <= latest) return { at: line, bars };
    }
    return { at: Math.max(elapsed + 4, Math.min(latest, wanted)), bars: 0 };
}
// Estimate the pool of songs before a tempo is known. The actual exchange
// is chosen in bars once the live deck has a clock and a measured tempo.
function trackShare(totalSeconds, trackCount, duration, style) {
    const even = totalSeconds / Math.max(1, trackCount);
    const cap = Number.isFinite(duration) && duration > 0 ? duration * 0.82 : 240;
    const pace = STYLES[resolveStyle(style)].pace;
    return Math.max(pace[0], Math.min(cap, even, pace[1]));
}

// Times are measured from the last confirmed Play, including the incoming
// layer. An opening deserves its own shape, even in a long set. Later turns
// alternate a shorter answer with room to hear a new hook after a big drop.
function turnSeconds(total, count, duration, style, bpm, index, progress, shape, recent = []) {
    const s = resolveStyle(style), even = trackShare(total, count, duration, s);
    if (!validBpm(bpm) || s === "native") return even;
    const bar = 240 / bpm;
    const opening = { mainstage: 24, auto: 24, festival: 24, edit: 24, techno: 32, hypnotic: 48, latin: 32, cut: 24 };
    const target = Math.round(even / (8 * bar)) * 8;
    const last = MOVES[recent.at(-1)];
    // Only the long styles let a song run on after a big moment. The others
    // answer it with the next one.
    const breathe = ["hypnotic", "latin", "techno"].includes(s) && last && last.intensity >= 0.8;
    const push = !breathe && (intensityTarget(s, progress, shape) >= 0.78 || index % 3 === 0);
    const floor = { hypnotic: 48, techno: 24, latin: 24 }[s] ?? 20;
    const bars = index <= 1 ? Math.min(opening[s], target)
        : Math.max(floor, target + (breathe ? 8 : push ? -8 : 0));
    const durationCap = Number.isFinite(duration) && duration > 0 ? duration * 0.82 : Infinity;
    return Math.min(durationCap, STYLES[s].pace[1] + (breathe ? bar * 4 : 0), Math.max(16, bars) * bar);
}

// Constrain the exchange to a nearby phrase. If preparation ran late, leave
// a fresh compact layer and its full tempo setup. A retry can widen by four
// bars for odd section lengths, never to the entire rest of the song.
function turnWindow(share, lived, bar, latest) {
    if (![share, lived, bar, latest].every(Number.isFinite) || bar <= 0 || latest < 2) return null;
    // Tempo set-up, the cue and an eight-bar layer take about fourteen bars.
    const target = Math.min(latest, Math.max(14, (share - lived) / bar));
    const min = Math.max(2, target - 8);
    // A mapped swap a phrase later beats a blind one on the bar count.
    return { min, target, max: Math.min(latest, target + 8), retry: Math.min(latest, target + 12), wide: Math.min(latest, target + 20) };
}

// ------------------------------------------------------------- verdict
// A live handoff check passes only on recorded measurements: three loads in
// deck order 1, 2, 1, each parked paused at the start; two handoffs whose
// crossfader readings travel gradually from one end to the other; counters
// proving one deck at a time; and both decks still at the end.
function gradual(paths) {
    const all = (paths || []).flat().filter(Number.isFinite);
    if (all.length < 4 || all[0] > 0.05 || all.at(-1) < 0.985) return false;
    for (let i = 1; i < all.length; i++) if (all[i] < all[i - 1] - 0.03) return false;
    const middle = all.filter(v => v > 0.08 && v < 0.92);
    return middle.length >= 2;
}
function clockOK(c, live) {
    if (!c || !Array.isArray(c.moving) || c.moving.length !== 2 || !Array.isArray(c.playing)) return false;
    if (live === 0) return !c.moving[0] && !c.moving[1] && !c.playing[0] && !c.playing[1];
    const i = live - 1;
    return c.live === live && c.moving[i] === true && c.playing[i] === true && c.moving[1 - i] === false && c.playing[1 - i] === false;
}
function checkVerdict(r) {
    if (r && r.schemaVersion >= 2) {
        const evidence = typeof module !== "undefined" ? require("./techniques/evidence.js") : globalThis.RelayTechniques.evidence;
        return evidence.verdict(r);
    }
    if (r && r.kind === "set") return setVerdict(r);
    if (!r || r.kind !== "handoff") return r && r.kind === "extras" ? extrasVerdict(r) : "FAILED";
    if (!r.completed || r.failure || !r.finalPaused || !Array.isArray(r.loads) || r.loads.length !== 3 ||
        !Array.isArray(r.handoffs) || r.handoffs.length !== 2) return "FAILED";
    if (r.loads.map(l => l.deck).join(",") !== "1,2,1" || !r.loads.every(l => l.titleMatched && l.paused && l.atStart)) return "INCONCLUSIVE";
    const [a, b] = r.handoffs;
    if (a.from !== 1 || a.to !== 2 || b.from !== 2 || b.to !== 1) return "INCONCLUSIVE";
    if (!r.handoffs.every(h => h.outgoingPaused === true && h.incomingPlaying === true && gradual(h.paths))) return "INCONCLUSIVE";
    const lives = (r.clocks || []).map(c => c.live);
    // Expected proof order: deck 1 alone, deck 2 alone (after handoff 1),
    // deck 2 alone (after reloading deck 1), deck 1 alone (after handoff 2), none.
    const want = [1, 2, 2, 1, 0];
    if (lives.join(",") !== want.join(",") || !(r.clocks.every((c, i) => clockOK(c, want[i])))) return "INCONCLUSIVE";
    if (!syncRestored(r)) return "INCONCLUSIVE";
    return r.assisted ? "ASSISTED" : "PASS";
}
// SYNC must end the way Relay found it, except on a deck that is still playing
// and would change speed if switched off (listed in syncKept).
function syncRestored(r) {
    if (!Array.isArray(r.syncBefore)) return true;            // SYNC not visible, or an older report
    if (!Array.isArray(r.syncAfter)) return false;
    const kept = Array.isArray(r.syncKept) ? r.syncKept : [];
    return r.syncBefore.every((s, i) => s === r.syncAfter[i] || kept.includes(i + 1));
}
// A set run passes when every handoff ended with the incoming deck alone and
// the outgoing deck paused, and every fade travelled across the crossfader.
function setVerdict(r) {
    if (!r.completed || r.failure || !Array.isArray(r.handoffs) || !r.handoffs.length) return r.failure ? "FAILED" : "INCONCLUSIVE";
    for (const h of r.handoffs) {
        if (h.outgoingPaused !== true || h.incomingPlaying !== true) return "FAILED";
        const all = (h.paths || []).flat();
        if (!all.length || all.at(-1) < 0.985) return "INCONCLUSIVE";
    }
    if (!syncRestored(r)) return "INCONCLUSIVE";
    return r.assisted ? "ASSISTED" : "PASS";
}
function extrasVerdict(r) {
    if (!r.completed || !r.finalPaused) return "FAILED";
    const f = r.features || [];
    if (f.some(x => x.outcome === "failed") || !syncRestored(r)) return "INCONCLUSIVE";
    return f.length ? "PASS" : "INCONCLUSIVE";
}

if (typeof module !== "undefined") module.exports = { camelot, camelotLabel, keyRelation, tempoRelation, inTempoLane, estimateEnergy, energyTarget, artistList, planSet, chooseMove, moveSteps, exitPoint, trackShare, turnSeconds, turnWindow, MOVES, STYLES, resolveStyle, intensityTarget, checkVerdict, gradual, rankNext, sectionRole, songShape, boundariesAhead, sectionContext, planHandoff, auditionReason, validateMove, buildSteps, moveContext, simulateMix };
