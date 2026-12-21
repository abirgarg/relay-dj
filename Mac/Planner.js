"use strict";
// Relay set planner. Pure functions only: nothing here touches djay.
// Technique modules (Mac/techniques/*.js) register on globalThis.RelayTechniques:
// the app loads them before this file; under Node they are required here.
if (typeof module !== "undefined" && typeof require === "function" && !globalThis.RelayTechniques) require("./techniques/index.js");
// Song order, harmonic and tempo compatibility, energy shaping and the
// choice of transition technique for each pair of tracks.

// ---------------------------------------------------------------- keys
// Camelot wheel: number 1–12, A = minor, B = major. Unknown labels → null.
function camelot(raw) {
    const v = String(raw || "").trim().replace(/♯/g, "#").replace(/♭/g, "b");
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
const validBpm = v => Number.isFinite(v) && v >= 60 && v <= 200;
// Ratio needed to bring b to a, allowing half/double time.
function tempoRelation(a, b) {
    if (!validBpm(a) || !validBpm(b)) return null;
    let best = null;
    for (const [factor, kind] of [[1, "straight"], [2, "double"], [0.5, "half"]]) {
        const target = b * factor;
        const pct = Math.abs(target / a - 1);
        if (!best || pct < best.pct) best = { pct, kind, shift: a / target - 1 };
    }
    // ±2% is inaudible with key lock, ±6% is a stretch, beyond 9% clashes.
    const pct = best.pct;
    const score = pct <= 0.02 ? 1 : pct <= 0.06 ? 1 - (pct - 0.02) * 10 : pct <= 0.09 ? 0.6 - (pct - 0.06) * 12 : Math.max(0, 0.24 - (pct - 0.09) * 2);
    const label = pct < 0.005 ? "Tempo match" : (best.kind !== "straight" ? (best.kind === "double" ? "Double time " : "Half time ") : "Tempo ") +
        (b * (best.kind === "double" ? 2 : best.kind === "half" ? 0.5 : 1) < a ? "−" : "+") + (pct * 100).toFixed(1) + "%";
    return { pct, kind: best.kind, score, label, syncable: pct <= 0.08 };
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
    const tempos = tracks.map(t => validBpm(t.bpm) ? (t.bpm < 90 && t.bpm * 2 <= 180 ? t.bpm * 2 * 0.82 : t.bpm) : 0).filter(Boolean).sort((a, b) => a - b);
    const rank = v => {
        if (!tempos.length || !v) return null;
        let i = 0; while (i < tempos.length && tempos[i] < v) i++;
        return tempos.length === 1 ? 0.5 : i / (tempos.length - 1);
    };
    return tracks.map(t => {
        if (Number.isFinite(t.energy) && t.energy >= 1 && t.energy <= 10) return { value: (t.energy - 1) / 9, source: "energy" };
        const g = String(t.genre || "").toLowerCase();
        const hint = genreEnergy.find(([rx]) => rx.test(g));
        const bpm = validBpm(t.bpm) ? (t.bpm < 90 ? t.bpm * 2 * 0.82 : t.bpm) : 0;
        const r = rank(bpm);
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
// Small preferences, never genre exclusions. The Apple Music table often
// has no analysis yet, so the live deck gets the last word on compatibility.
const STYLE_GENRE = {
    edit: /\b(garage|ukg|breaks?|breakbeat|electronica|dance pop)\b/i,
    hypnotic: /\b(minimal|melodic techno|progressive house|deep tech)\b/i,
    techno: /\b(techno|acid|industrial|hard groove|hardgroove)\b/i,
    latin: /\b(latin|afro|tribal|afrobeat|afrohouse|organic house)\b/i
};
const layerStyle = style => ["hypnotic", "techno", "latin"].includes(style);
const genreFit = (style, t) => Object.hasOwn(STYLE_GENRE, style) && STYLE_GENRE[style].test(t.genre || "") ? 2.4 : 0;
const layerMatch = (style, tempo, sync) => tempo && tempo.kind === "straight" &&
    (sync ? tempo.pct <= (style === "techno" ? 0.04 : 0.05) : tempo.pct < 0.0005);

// Called only while the new track is parked on the silent deck. Unknown
// keys don't disqualify it. Short edit transitions can bridge a tempo gap.
function auditionReason(style, bpm, nextBpm, key, nextKey) {
    if (style === "edit" || style === "cut") return "";
    const tempo = tempoRelation(bpm, nextBpm);
    if (tempo && (layerStyle(style) ? !layerMatch(style, tempo, true) : tempo.pct > 0.06))
        return tempo.kind !== "straight" ? "Different beat grids" : "Tempo gap of " + (tempo.pct * 100).toFixed(1) + "%";
    const harmony = keyRelation(key, nextKey);
    return layerStyle(style) && harmony && harmony.score < 0.58 ? "Keys too far apart for a long layer" : "";
}

// --------------------------------------------------------------- order
// Beam search over the source. Cost combines key, tempo, energy shape,
// artist spacing, taste and a little seeded variety.
function planSet(songs, favorites, limit, shape, seed, style = "auto") {
    if (!Array.isArray(songs) || !Array.isArray(favorites) || !Number.isInteger(limit) || limit < 1 || limit > 200 ||
        !["flow", "lift", "arc", "peak"].includes(shape)) throw new Error("Invalid set");
    const seen = new Set(), pool = [];
    for (const [i, t] of songs.entries()) {
        const title = cleanText(t.title);
        if (!title || seen.has(title) || (t.seconds > 0 && t.seconds < 28) || t.disabled) continue;
        seen.add(title);
        pool.push({ ...t, i, title, artists: artistList(t.artist), bpm: validBpm(t.bpm) ? t.bpm : 0 });
    }
    const energies = estimateEnergy(pool);
    pool.forEach((t, k) => { t.e = energies[k].value; t.eSource = energies[k].source; });
    const fav = new Map();
    for (const f of favorites) for (const a of new Set(artistList(f.artist))) fav.set(a, 1 + (fav.get(a) || 0));
    const liked = new Set(favorites.map(f => cleanText(f.title) + "\t" + cleanText(f.artist)));
    const taste = t => {
        let s = 0;
        for (const a of t.artists) s = Math.max(s, Math.min(3, 1.4 * Math.log2(1 + (fav.get(a) || 0))));
        return s + (liked.has(t.title + "\t" + cleanText(t.artist)) ? 1.2 : 0);
    };
    let r = (seed >>> 0) || 1;
    const random = () => { r = (Math.imul(1664525, r) + 1013904223) >>> 0; return r / 4294967296; };
    const noise = pool.map(() => pool.map(() => 0));
    const jitter = (a, b) => (noise[a][b] ||= 0.001 + random() * 1.1);
    const count = Math.min(pool.length, limit);
    if (!count) return { order: [], mode: shape, notes: [], energySource: "none", tempos: 0, keys: 0, fit: 0 };
    const step = (prevIdx, idx, pos, history) => {
        const t = pool[idx];
        const p = count > 1 ? pos / (count - 1) : 0;
        let cost = Math.abs(t.e - energyTarget(shape, p)) * (shape === "flow" ? 7 : 11) - taste(t) * (pos === 0 ? 2 : 1.1) - genreFit(style, t);
        if (prevIdx >= 0) {
            const prev = pool[prevIdx];
            const tempo = tempoRelation(prev.bpm, t.bpm);
            cost += tempo ? (1 - tempo.score) * 14 : (prev.bpm || t.bpm ? 2.5 : 1.2);
            const key = keyRelation(prev.key, t.key);
            cost += key ? (1 - key.score) * 7 : 1.6;
            cost += Math.max(0, Math.abs(t.e - prev.e) - 0.25) * 10;
            if (prev.genre && t.genre && cleanText(prev.genre) !== cleanText(t.genre)) cost += 0.8;
            cost += jitter(prevIdx, idx);
        } else {
            cost += random() * 2.2;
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
                options.push([step(prevIdx, idx, pos, beam.seq), idx]);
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
        beams = chosen;
    }
    // Improve the whole order: reverse segments while the full cost drops.
    // The beam sees only a few steps ahead; this repairs shapes like a rise
    // that would otherwise start mid-tempo and fall back at the end.
    const total = seq => {
        let c = 0;
        for (let k = 0; k < seq.length; k++) c += step(k ? seq[k - 1] : -1, seq[k], k, seq.slice(Math.max(0, k - 4), k));
        return c;
    };
    let best = beams[0].seq.slice(), bestCost = total(best);
    const span = best.length <= 60 ? best.length : 10;
    for (let pass = 0; pass < (best.length <= 60 ? 6 : 2); pass++) {
        let improved = false;
        for (let i = 0; i < best.length - 1; i++) for (let j = i + 1; j < Math.min(best.length, i + span); j++) {
            const trial = best.slice(0, i).concat(best.slice(i, j + 1).reverse(), best.slice(j + 1));
            const c = total(trial);
            if (c < bestCost - 1e-9) { best = trial; bestCost = c; improved = true; }
        }
        // Relocate single tracks, e.g. a slow opener stranded at the end.
        for (let i = 0; i < best.length; i++) for (let j = Math.max(0, i - span); j < Math.min(best.length, i + span + 1); j++) {
            if (i === j) continue;
            const trial = best.slice();
            const [moved] = trial.splice(i, 1);
            trial.splice(j, 0, moved);
            const c = total(trial);
            if (c < bestCost - 1e-9) { best = trial; bestCost = c; improved = true; }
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
// djay analyses them on load, so unknown values cost a little, not a lot.
function rankNext(s) {
    const cur = s.current || {};
    const pool = Array.isArray(s.candidates) ? s.candidates : [];
    const p = Number.isFinite(s.progress) ? Math.max(0, Math.min(1, s.progress)) : 0.5;
    const target = energyTarget(["flow", "lift", "arc", "peak"].includes(s.shape) ? s.shape : "flow", p);
    const energies = estimateEnergy(pool.concat([cur]));
    const curEnergy = Number.isFinite(cur.energy) ? cur.energy : energies.at(-1).value;
    const recent = (s.recentArtists || []).map(list => list.map(cleanText));
    const exclude = new Set(s.exclude || []);
    const liked = new Map();
    for (const a of (s.favoriteArtists || []).map(cleanText)) liked.set(a, 1 + (liked.get(a) || 0));
    let r = (s.seed >>> 0) || 7;
    const random = () => { r = (Math.imul(1664525, r) + 1013904223) >>> 0; return r / 4294967296; };
    const scored = [];
    pool.forEach((t, i) => {
        if (exclude.has(i)) return;
        const e = energies[i].value;
        let cost = Math.abs(e - target) * 6 + Math.max(0, Math.abs(e - curEnergy) - 0.25) * 6 + random() * 0.8;
        const tempo = tempoRelation(cur.bpm, t.bpm);
        // Layered styles need tempos within a few percent: an unanalysed song is a gamble.
        const layer = layerStyle(s.style);
        cost -= genreFit(s.style, t);
        cost += tempo ? (1 - tempo.score) * 14 : (validBpm(t.bpm) || layer ? 6 : 3.2);
        if (layer && tempo) cost += tempo.kind === "straight" ? tempo.pct * 36 : 8;
        const key = keyRelation(cur.key, t.key);
        cost += key ? (1 - key.score) * (layer ? 9 : 6) : (layer ? 2.4 : 1.4);
        if (s.style === "techno" && p < 0.85) cost += Math.max(0, curEnergy - e - 0.08) * 5;
        const artists = artistList(t.artist);
        recent.forEach((list, k) => { if (list.some(a => artists.includes(a))) cost += k === recent.length - 1 ? 14 : 5; });
        let taste = 0;
        for (const a of artists) taste = Math.max(taste, Math.min(3, 1.4 * Math.log2(1 + (liked.get(a) || 0))));
        cost -= taste * 1.2;
        const suitable = !auditionReason(s.style, cur.bpm, t.bpm, cur.key, t.key);
        scored.push({ index: i, cost, tempo: tempo ? tempo.label : "", harmony: key ? key.label : "", known: !!tempo, suitable });
    });
    scored.sort((a, b) => a.cost - b.cost);
    return scored;
}

// ---------------------------------------------------------- techniques
// A move is a list of timed steps measured in beats from the start of the
// transition. The engine executes each step only if the matching djay control
// was verified in this session (caps), and records what actually happened.
//   hypnotic: long bass-swapped blends with patient EQ work (minimal techno)
//   festival: loop-shortening build-ups that land on a drop swap (big room)
//   edit:     quick cuts, rolls and echo/brake exits on phrase lines (live edits)
// ------------------------------------------------------------- structure
// djay names each song's sections (Trim, Intro, Verse, Chorus, Drop, Buildup,
// Groove, Break, Outro…). Their roles decide where a transition lands: drops
// replace a breakdown, builds lead into drops, intros layer under a groove.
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
// Sections with start bars and roles, the first downbeat, and the drop a
// transition should aim for: a peak entered from lower energy, preferably one
// djay calls Drop, early enough to leave the song room to play.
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
// Section boundaries ahead on the playing deck, with the bars until each.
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

// ----------------------------------------------------------------- moves
// lead: bars the incoming deck plays before the key moment. tail: bars the
// outgoing deck keeps playing after it.
const MOVES = {
    hookReply:   { name: "Hook call & response", persona: "edit", tail: 1 },
    skipBeat:    { name: "Broken-beat exit", persona: "edit", tail: 1 },
    spiral:      { name: "Minimal spiral", persona: "hypnotic", tail: 9 },
    shadow:      { name: "Shadow blend", persona: "hypnotic", tail: 5 },
    rollingLock: { name: "Rolling percussion", persona: "techno", tail: 9 },
    pressure:    { name: "Pressure release", persona: "techno", tail: 5 },
    latinSwing:  { name: "Percussion exchange", persona: "latin", tail: 5 },
    dropSwap:    { name: "Drop swap", persona: "festival", tail: 1 },
    switchUp:    { name: "Switch-up", persona: "festival", tail: 1 },
    doubleDrop:  { name: "Double drop", persona: "festival", tail: 9 },
    layerBlend:  { name: "Drum layer blend", persona: "hypnotic", tail: 9 },
    filterBlend: { name: "Filter blend", persona: "hypnotic", tail: 5 },
    loopBuild:   { name: "Loop build into drop", persona: "festival", tail: 1 },
    rollCut:     { name: "Roll into drop", persona: "edit", tail: 1 },
    echoOut:     { name: "Echo out", persona: "edit", tail: 1 },
    brakeDrop:   { name: "Brake and drop", persona: "edit", tail: 1 },
    cut:         { name: "Phrase cut", persona: "edit", tail: 1 },
    // Gradual moves kept for the live handoff check and plain djay use.
    longBlend:   { name: "Hypnotic bass-swap blend", persona: "hypnotic", tail: 33, gradual: true },
    blend:       { name: "Bass-swap blend", persona: "hypnotic", tail: 17, gradual: true },
    native:      { name: "djay transition", persona: "any", tail: 9, gradual: true }
};
const STYLE_WEIGHT = {
    auto:     { dropSwap: 2.2, switchUp: 2, doubleDrop: 1.6, layerBlend: 2.2, filterBlend: 1.5, loopBuild: 1.6, rollCut: 1.5, echoOut: 1, brakeDrop: 0.8, cut: 0.3 },
    festival: { dropSwap: 3, switchUp: 2.8, doubleDrop: 3.2, layerBlend: 1, filterBlend: 0.6, loopBuild: 2.6, rollCut: 2.2, echoOut: 1.2, brakeDrop: 1, cut: 0.4 },
    hypnotic: { spiral: 6.5, shadow: 6, layerBlend: 3.4, filterBlend: 3.2, echoOut: 1.4, cut: 0.6 },
    techno:   { rollingLock: 7, pressure: 6.5, layerBlend: 3.5, filterBlend: 2.8, cut: 1.5, echoOut: 0.4 },
    latin:    { latinSwing: 6, filterBlend: 2.6, layerBlend: 2, echoOut: 1.6, cut: 1.2 },
    edit:     { hookReply: 6, skipBeat: 5, switchUp: 2.2, rollCut: 2, echoOut: 2.5, brakeDrop: 1.6, cut: 1.4 }
};

// Plans one transition from the playing deck's structure and the next
// song's: which move, which section boundary it lands on and where the
// incoming deck starts. s = {
//   out: {map, index, barsLeft, bpm, key, energy}, in: {map, bpm, key, energy},
//   window: {min, max, target} (bars from now for the key moment),
//   caps, style, recent, index }
function planHandoff(s) {
    const caps = s.caps || {};
    if (s.style === "native" || s.style === "cut") return null;
    const style = Object.hasOwn(STYLE_WEIGHT, s.style) ? s.style : "auto";
    const out = s.out || {}, inc = s.in || {};
    const outShape = songShape(out.map), inShape = songShape(inc.map);
    const tempo = tempoRelation(out.bpm, inc.bpm);
    const key = keyRelation(out.key, inc.key);
    const matched = layerMatch(style, tempo, caps.sync);
    const syncable = layerStyle(style) ? matched : tempo && tempo.pct <= (caps.sync ? 0.06 : 0.02);
    const harmonic = key ? key.score >= 0.58 : true;
    const clash = key ? key.score < 0.3 : false;
    const dE = (Number.isFinite(inc.energy) ? inc.energy : 0.5) - (Number.isFinite(out.energy) ? out.energy : 0.5);
    const rising = dE > 0.04, falling = dE < -0.1;
    const recent = Array.isArray(s.recent) ? s.recent : [];
    const win = s.window || {};
    const lo = Number.isFinite(win.min) ? win.min : 4, hi = Number.isFinite(win.max) ? win.max : 96;
    const target = Number.isFinite(win.target) ? win.target : (lo + hi) / 2;
    const ahead = boundariesAhead(outShape, out.index, out.barsLeft);
    const remaining = ahead.length ? ahead[ahead.length - 1].bars : 0;
    const intro = inShape.intro, drop = inShape.drop, runUp = inShape.runUp;
    const hasRoom = x => x && inShape.totalBars - x.start >= 12;
    const peakEntry = caps.drops === false ? intro : hasRoom(drop) ? drop :
        inShape.sections.find(x => x.role === "peak" && x.bars >= 4 && hasRoom(x)) || intro;
    const hook = inShape.sections.find(x => /hook|chorus/i.test(x.name) && x.role === "peak" && x.bars >= 4 && inShape.totalBars - x.start >= 12)
        || inShape.sections.find(x => x.role === "verse" && x.bars >= 4) || peakEntry;

    // Lead-in for intro layers: the intro itself, stretched with a 4-bar loop
    // when it is short, so the incoming's main part starts on the key moment.
    const layerLead = max => {
        if (!intro || intro.bars < 4) return null;
        if (intro.bars >= 12 && intro.bars <= max) return { lead: intro.bars, loop: null };
        if (intro.bars > max) return null;
        if (!caps.loops) return null;
        const loopBars = 4, extra = Math.ceil((12 - intro.bars) / loopBars) * loopBars;
        return { lead: intro.bars + extra, loop: { bars: loopBars, passes: extra / loopBars + 1 } };
    };
    const candidates = [];
    const consider = (id, b, extra) => {
        const move = MOVES[id];
        if (!Object.hasOwn(STYLE_WEIGHT[style], id)) return;
        const lead = extra.lead || 0;
        if (b.bars < lo || b.bars > hi) return;
        if (b.bars < lead + 3) return;                               // time to cue and prepare
        if (b.bars + move.tail > remaining - 1) return;              // outgoing keeps playing through the tail
        const offset = extra.keyOffset ?? (extra.loop ? extra.introBars : lead);
        if (inShape.totalBars - inShape.sections[extra.entry].start - offset < move.tail + 4) return;
        let score = STYLE_WEIGHT[style][id] || 0;
        const fit = {
            hookReply: ["verse", "break", "outro"].includes(b.to) ? 1.3 : 0,
            skipBeat: b.from === "build" || rising ? 1.4 : 0,
            spiral: b.from === "peak" && b.to !== "peak" ? 1.5 : 0,
            shadow: falling || b.from === "break" ? 1.6 : 0,
            rollingLock: b.from === "peak" ? 1.6 : 0,
            pressure: b.to === "peak" || rising ? 1.7 : 0,
            latinSwing: b.from === "peak" || b.to === "outro" ? 1.5 : 0,
            dropSwap: (b.from === "peak" && ["break", "outro"].includes(b.to)) ? 2 : (["verse", "intro"].includes(b.to) ? 0.8 : 0),
            switchUp: (b.from === "build" && b.to === "peak") ? 3 : (b.from === "peak" && ["break", "outro"].includes(b.to)) ? 1 : 0,
            doubleDrop: 2.2,
            layerBlend: (["peak", "verse"].includes(b.from) && ["break", "outro", "verse"].includes(b.to)) ? 2 : 0,
            filterBlend: (["peak", "verse"].includes(b.from) && ["break", "outro"].includes(b.to)) ? 2 : 0.4,
            loopBuild: (b.from === "peak" && ["break", "outro"].includes(b.to)) ? 1.5 : (b.from === "build" ? 1 : 0),
            rollCut: (b.from === "build" && b.to === "peak") ? 1.8 : (b.from === "peak" ? 1 : 0.3),
            echoOut: ["break", "outro"].includes(b.to) ? 1.2 : 0.3,
            brakeDrop: (b.from === "peak" && ["break", "outro"].includes(b.to)) ? 1 : 0.3,
            cut: 0.5
        }[id] || 0;
        score += fit + (extra.fit || 0);
        if (rising) score += { dropSwap: 1.5, switchUp: 1.5, doubleDrop: 1.2, loopBuild: 1.2, rollCut: 0.6 }[id] || 0;
        if (falling) score += { filterBlend: 1.5, echoOut: 1.2, layerBlend: 0.6 }[id] || 0;
        const layered = ["dropSwap", "doubleDrop", "layerBlend", "filterBlend"].includes(id);
        if (layered && key) score += harmonic ? 1 : -2.5;
        if (!layered && clash) score += 1;
        score -= Math.abs(b.bars - target) / 24;
        if (recent.at(-1) === id) score -= 3;
        else if (recent.slice(-3).includes(id)) score -= 1.2;
        if (recent.slice(-4).filter(move => move === id).length >= 2) score -= 2.5;
        candidates.push({ id, b, score, ...extra });
    };
    // Use real cueable boundaries. A loop can extend a short section by
    // whole passes. keyOffset must count only the bars actually traversed.
    const layer = (id, b, min, wanted, max) => {
        if (style !== MOVES[id].persona || !matched || !harmonic || !caps.eq || !caps.step) return;
        if (id === "shadow" && caps.filter === false) return;
        for (const x of inShape.sections) {
            // Give the minimal motif at least eight distinct bars. For
            // shorter intros keep the existing hats-first drum blend.
            if (x.bars < (style === "hypnotic" ? 8 : 4) || x.start > 32 || x.start > inShape.totalBars * 0.4) continue;
            const drums = x.role === "intro" || /groove|instrumental|drums?|percussion/i.test(x.name);
            const intoPeak = inShape.sections[x.index + 1]?.role === "peak";
            const build = ["build", "break"].includes(x.role) && intoPeak;
            if (!drums && !(build && ["pressure", "shadow"].includes(id))) continue;
            if (caps.drops === false && x !== intro) continue;
            const room = Math.min(max, Math.floor(b.bars - 3));
            let lead = Math.min(x.bars, room), loop = null;
            // Inside a long groove, exchange bass on a four-bar line.
            if (lead < x.bars) lead -= lead % 4;
            if (caps.loops && drums && x.bars < wanted && x.bars % 4 === 0) {
                const extra = Math.floor((Math.min(wanted, room) - x.bars) / 4);
                if (extra > 0) {
                    lead = x.bars + extra * 4;
                    loop = { bars: 4, passes: extra + 1 };
                }
            }
            if (lead < min) continue;
            const fit = (lead >= wanted ? 0.6 : 0) + (intoPeak && lead >= x.bars ? 0.8 : 0) - x.start / 48;
            consider(id, b, { entry: x.index, lead, loop, introBars: x.bars, fit });
        }
    };
    for (const b of ahead) {
        if (["end", "trim"].includes(b.to)) continue;
        if (style === "edit" && peakEntry && b.bars >= 6) {
            const reply = caps.drops === false ? intro : hook;
            if (matched && harmonic && caps.loops && caps.eq && reply?.bars >= 4 && inShape.totalBars - reply.start >= 12)
                consider("hookReply", b, { entry: reply.index, lead: 4, keyOffset: 0 });
            if (caps.rolls) consider("skipBeat", b, { entry: peakEntry.index, lead: 0 });
        }
        layer("spiral", b, 16, rising ? 16 : 24, 32);
        layer("shadow", b, 8, 12, 16);
        layer("rollingLock", b, 16, rising ? 24 : 32, 32);
        layer("pressure", b, 8, 16, 16);
        layer("latinSwing", b, 8, 8, 8);
        if (caps.drops !== false && drop && runUp && syncable && runUp.bars <= 32 && !["build"].includes(b.from))
            consider("dropSwap", b, { entry: runUp.index, lead: runUp.bars });
        if (caps.drops !== false && drop) consider("switchUp", b, { entry: drop.index, lead: 0 });
        if (caps.drops !== false && drop && runUp && syncable && harmonic && ["build", "break"].includes(b.from) && b.to === "peak" &&
            runUp.bars <= b.bars - 2 && (outShape.sections[b.section + 1] || {}).bars >= 8)
            consider("doubleDrop", b, { entry: runUp.index, lead: runUp.bars });
        const canLayer = syncable && (!layerStyle(style) || (harmonic && caps.eq));
        if (canLayer && caps.eq) {
            const l = layerLead(style === "hypnotic" ? 32 : 24);
            if (l) consider("layerBlend", b, { entry: intro.index, lead: l.lead, loop: l.loop, introBars: intro.bars });
        }
        if (canLayer && caps.filter !== false && intro && intro.bars >= 8 && intro.bars <= (style === "hypnotic" ? 32 : 24))
            consider("filterBlend", b, { entry: intro.index, lead: intro.bars });
        if (peakEntry) {
            if (caps.loops) consider("loopBuild", b, { entry: peakEntry.index, lead: 0 });
            if (caps.rolls) consider("rollCut", b, { entry: peakEntry.index, lead: 0 });
            if (caps.fx) consider("echoOut", b, { entry: peakEntry.index, lead: 0 });
            if (caps.brake) consider("brakeDrop", b, { entry: peakEntry.index, lead: 0 });
            consider("cut", b, { entry: peakEntry.index, lead: 0 });
        }
    }
    candidates.sort((x, y) => y.score - x.score || x.b.bars - y.b.bars);
    const pick = candidates[0];
    if (!pick) return null;
    const entrySection = inShape.sections[pick.entry];
    const plan = moveSteps(pick.id, {
        lead: pick.lead, sync: !!caps.sync && !!syncable && (pick.lead > 0 || tempo.pct > 0.001), eq: !!caps.eq, fx: !!caps.fx, filter: caps.filter,
        rolls: !!caps.rolls, harmonic, loop: pick.loop || null, introBars: pick.introBars || 0
    });
    return {
        id: pick.id, name: MOVES[pick.id].name, persona: MOVES[pick.id].persona,
        boundary: pick.b.section, bars: pick.b.bars, lead: pick.lead, tail: MOVES[pick.id].tail,
        entry: pick.entry, entryName: entrySection ? entrySection.name : "", exitFrom: pick.b.fromName, exitTo: pick.b.toName,
        keyOffset: pick.keyOffset ?? (pick.loop ? pick.introBars : pick.lead),
        tempo: tempo ? tempo.label : "", harmony: key ? key.label : "", score: Math.round(pick.score * 100) / 100,
        steps: plan.steps
    };
}

// Fallback when a song has no readable structure: the move lands on the end
// of the playing deck's current section and the incoming deck starts there.
function chooseMove(s) {
    const caps = s.caps || {};
    const tempo = tempoRelation(s.bpm, s.nextBpm);
    const key = keyRelation(s.key, s.nextKey);
    const rising = Number.isFinite(s.energy) && Number.isFinite(s.nextEnergy) && s.nextEnergy - s.energy > 0.08;
    const falling = Number.isFinite(s.energy) && Number.isFinite(s.nextEnergy) && s.energy - s.nextEnergy > 0.12;
    const compatible = layerStyle(s.style) ? layerMatch(s.style, tempo, caps.sync) :
        tempo && tempo.pct <= (caps.sync ? 0.08 : 0.03);
    const harmonic = key ? key.score >= 0.58 : true;
    const recent = Array.isArray(s.recent) ? s.recent.slice(-3) : [];
    const style = s.style || "auto";
    const room = Number.isFinite(s.room) ? s.room : 999;
    const beat = validBpm(s.bpm) ? 60 / s.bpm : 0.5;
    const fits = id => (MOVES[id].tail + 1) * 4 * beat + 6 <= room;
    const ok = id => {
        if (!fits(id)) return false;
        switch (id) {
            case "longBlend": case "blend": return compatible && !!caps.step && (layerStyle(style) ? harmonic && caps.eq : harmonic || caps.eq);
            case "native": return !!caps.native;
            case "loopBuild": return !!caps.loops && validBpm(s.bpm);
            case "rollCut": return !!caps.rolls && validBpm(s.bpm);
            case "skipBeat": return !!caps.rolls && validBpm(s.bpm) && room >= 16;
            case "brakeDrop": return !!caps.brake;
            case "echoOut": return !!caps.fx;
            case "cut": return true;
        }
        return false;
    };
    let order;
    if (style === "hypnotic") order = ["longBlend", "blend", "echoOut", "cut"];
    else if (style === "techno") order = ["blend", "longBlend", "cut"];
    else if (style === "latin") order = ["blend", "echoOut", "cut"];
    else if (style === "festival") order = rising || s.index % 2 === 0 ? ["loopBuild", "rollCut", "blend", "echoOut", "cut"] : ["rollCut", "loopBuild", "blend", "cut"];
    else if (style === "edit") order = ["skipBeat", "echoOut", "rollCut", "cut", "brakeDrop"];
    else if (style === "native") order = ["native", "cut"];
    else if (style === "cut") order = ["cut"];
    else {
        if (!compatible || (key && key.score < 0.3)) order = falling ? ["echoOut", "brakeDrop", "cut"] : ["rollCut", "cut", "echoOut", "brakeDrop"];
        else if (rising) order = ["loopBuild", "rollCut", "blend", "native", "cut"];
        else if (falling) order = ["longBlend", "echoOut", "blend", "native", "cut"];
        else order = s.index % 3 === 2 ? ["loopBuild", "blend", "longBlend", "native", "cut"] : ["longBlend", "blend", "rollCut", "native", "cut"];
        const repeated = recent.length >= 2 && recent.at(-1) === recent.at(-2) ? recent.at(-1) : null;
        if (repeated) order = order.filter(id => id !== repeated).concat(repeated);
    }
    const avoid = style === "edit" ? recent.slice(-3) : (style === "festival" || layerStyle(style)) ? recent.slice(-1) : [];
    if (avoid.length) {
        const fresh = order.filter(id => !avoid.includes(id) && ok(id));
        if (fresh.length) order = fresh.concat(order.filter(id => !fresh.includes(id)));
    }
    const id = order.find(ok) || "cut";
    const plan = moveSteps(id, { sync: !!caps.sync && compatible && (layerStyle(style) || tempo.pct > 0.002), eq: !!caps.eq, fx: !!caps.fx, step: !!caps.step, rolls: !!caps.rolls });
    return { id, name: MOVES[id].name, persona: MOVES[id].persona, lead: 0, tail: MOVES[id].tail,
             tempo: tempo ? tempo.label : "", harmony: key ? key.label : "", ...plan };
}

// Steps: {beat, do, deck: "out"|"in"|"mix", arg}. Beat 0 is the key moment:
// the section boundary of the outgoing song where the drop, bass swap or cut
// lands. Negative beats happen before it. The incoming deck starts at `lead`
// bars before the key moment, on the section it was cued to.
function moveSteps(id, o) {
    const steps = [];
    const add = (beat, action, deck, arg) => {
        if (o.filter === false && (action === "filterStep" || action === "filterReset")) return;
        steps.push(arg === undefined ? { beat, do: action, deck } : { beat, do: action, deck, arg });
    };
    // n filter steps (5 % each, + = high-pass on the way up) spread over [from, to).
    const sweep = (deck, from, to, n, dir) => {
        for (let i = 0; i < n; i++) add(from + (to - from) * i / n, "filterStep", deck, dir);
    };
    const defaultLead = { spiral: 24, shadow: 12, rollingLock: 32, pressure: 16, latinSwing: 8 };
    const L = Math.round((o.lead || defaultLead[id] || 0) * 4);
    const fade = (beat, beats, from, to) => add(beat, "fade", "mix", { from, to, beats });
    const cutBand = (beat, deck, band) => { if (o.eq) add(beat, "eqKill", deck, band); };
    const restore = (beat, deck, band) => { if (o.eq) add(beat, "eqRestore", deck, band); };
    // Fades block the Swift runner. Leave a clear slot six beats into the
    // final loop pass, well before it wraps, even on a four-bar intro.
    const beginLayer = (band, level) => {
        if (o.sync) add(-L - 8, "sync", "in");
        cutBand(-L - 6, "in", "low");
        if (band) cutBand(-L - 5, "in", band);
        if (o.loop) add(-L - 3, "loopSet", "in", o.loop.bars * 4);
        add(-L, "play", "in");
        fade(-L + 2, 8, 0, level);
        if (o.loop) add(-4 * o.introBars + 6, "loopOff", "in");
    };
    const finishLayer = (beat, band) => {
        add(beat, "slam", "mix");
        add(beat + 1, "pause", "out");
        restore(beat + 2, "out", "low");
        if (band) restore(beat + 3, "out", band);
    };
    switch (id) {
        case "hookReply":
            // Quantized one-bar teaser. Two windows of the incoming hook
            // alternate with the original song, then its fifth pass plays on.
            if (o.sync) add(-24, "sync", "in");
            cutBand(-22, "in", "low");
            add(-20, "loopSet", "in", 4);
            add(-16, "play", "in");
            add(-14, "xfade", "mix", 0.5);
            add(-12, "xfade", "mix", 0);
            if (o.rolls) add(-11, "roll", "out", { size: 4, beats: 2 });
            add(-8, "xfade", "mix", 0.5);
            add(-6, "xfade", "mix", 0);
            if (o.rolls) add(-5, "roll", "out", { size: 3, beats: 1 });
            cutBand(-1, "out", "low");
            restore(0, "in", "low");
            add(0, "slam", "mix");
            add(1, "loopOff", "in");
            add(2, "pause", "out");
            restore(3, "out", "low");
            break;
        case "skipBeat":
            // Leave holes between the answers. No roll runs into the next
            // command, and the last two beats are clear for the pickup.
            if (o.sync) add(-20, "sync", "in");
            if (o.rolls) {
                add(-14, "roll", "out", { size: 4, beats: 2 });
                add(-9, "roll", "out", { size: 3, beats: 1 });
                add(-6, "roll", "out", { size: 2, beats: 1 });
            }
            if (o.fx) add(-4, "fxOn", "out");
            cutBand(-2, "out", "low");
            add(0, "play", "in");
            add(0, "slam", "mix");
            add(1, "pause", "out");
            if (o.fx) add(2, "fxOff", "out");
            restore(3, "out", "low");
            break;
        case "spiral":
            // Float the incoming motif alone, tuck it away, then bring it
            // back in place of the old mids. Trade hats after the bass.
            beginLayer("high", 0.24);
            restore(-L + 15, "in", "high");
            cutBand(-L + 16, "in", "mid");
            fade(-36, 7, 0.24, 0.5);
            cutBand(-16, "out", "mid");
            restore(-15, "in", "mid");
            cutBand(-1, "out", "low");
            restore(0, "in", "low");
            fade(4, 10, 0.5, 0.74);
            sweep("out", 16, 30, 5, 1);
            finishLayer(32, "mid");
            add(34, "filterReset", "out");
            break;
        case "shadow":
            // A darker response: tease a low-passed line, close it briefly
            // and open it for the downbeat. Ease the old highs out last.
            add(-L - 4, "filterStep", "in", -4);
            beginLayer(null, 0.3);
            add(-20, "filterStep", "in", 2);
            fade(-18, 5, 0.3, 0.5);
            add(-8, "filterStep", "in", -1);
            sweep("in", -6, -3, 3, 1);
            add(-2, "filterReset", "in");
            cutBand(-1, "out", "low");
            restore(0, "in", "low");
            cutBand(4, "out", "high");
            fade(6, 8, 0.5, 0.9);
            finishLayer(16, "high");
            break;
        case "rollingLock":
            // Hold one kick under two sets of hats. Move the top end to the
            // new track first, swap mids, then exchange the low end on one.
            beginLayer("mid", 0.28);
            cutBand(-L + 16, "out", "high");
            fade(-36, 7, 0.28, 0.5);
            cutBand(-16, "out", "mid");
            restore(-15, "in", "mid");
            restore(-8, "out", "high");
            cutBand(-0.5, "out", "low");
            restore(0, "in", "low");
            // Keep the old hats rolling over the new kick for eight bars.
            fade(4, 10, 0.5, 0.7);
            fade(18, 12, 0.7, 0.94);
            finishLayer(32, "mid");
            break;
        case "pressure":
            // A shorter build. Keep the outgoing pulse until the last bar,
            // narrow it to a short roll, then release the incoming bass.
            beginLayer("mid", 0.34);
            fade(-20, 6, 0.34, 0.5);
            cutBand(-12, "out", "mid");
            restore(-11, "in", "mid");
            sweep("out", -8, -4, 4, 1);
            cutBand(-4, "out", "low");
            if (o.rolls) add(-3, "roll", "out", { size: 4, beats: 2 });
            restore(0, "in", "low");
            fade(4, 10, 0.5, 0.9);
            finishLayer(16, "mid");
            add(18, "filterReset", "out");
            break;
        case "latinSwing":
            // Short percussion exchange with an offbeat answer and no FX.
            beginLayer("mid", 0.32);
            fade(-20, 6, 0.32, 0.5);
            cutBand(-8, "out", "mid");
            restore(-7.5, "in", "mid");
            if (o.rolls) add(-3, "roll", "out", { size: 4, beats: 1 });
            cutBand(-0.5, "out", "low");
            restore(0, "in", "low");
            fade(2, 12, 0.5, 0.94);
            finishLayer(16, "mid");
            break;
        case "dropSwap": {
            // The next song's build plays under the last phrase, both basses out
            // for the last bars while the outgoing filters up, then the drop
            // slams in on the 1.
            if (o.sync) add(-L - 8, "sync", "in");
            if (o.eq) add(-L - 6, "eqKill", "in", "low");
            add(-L, "play", "in");
            const layer = Math.min(L, (o.harmonic ? 8 : 4) * 4);
            add(-layer, "xfade", "mix", 0.5);
            if (o.eq) add(-Math.min(16, layer), "eqKill", "out", "low");
            sweep("out", -16, -1, 7, 1);
            if (o.rolls) add(-2, "roll", "out", { size: 3, beats: 2 });
            if (o.eq) add(0, "eqRestore", "in", "low");
            add(0, "slam", "mix");
            add(1, "pause", "out");
            add(2, "filterReset", "out");
            if (o.eq) add(2, "eqRestore", "out", "low");
            break;
        }
        case "switchUp":
            // The outgoing song builds, the new song's drop lands instead of its own.
            if (o.sync) add(-16, "sync", "in");
            sweep("out", -16, -2, 6, 1);
            if (o.rolls) { add(-4, "roll", "out", { size: 4, beats: 2 }); add(-2, "roll", "out", { size: 3, beats: 2 }); }
            else if (o.fx) add(-4, "fxOn", "out");
            add(0, "play", "in");
            add(0, "slam", "mix");
            add(1, "pause", "out");
            add(2, "filterReset", "out");
            if (!o.rolls && o.fx) add(2, "fxOff", "out");
            break;
        case "doubleDrop":
            // Both drops hit together, bass from the new song, then the new song alone.
            if (o.sync) add(-L - 8, "sync", "in");
            if (o.eq) add(-L - 6, "eqKill", "in", "low");
            add(-L, "play", "in");
            add(-8, "xfade", "mix", 0.5);
            if (o.eq) { add(0, "eqKill", "out", "low"); add(0, "eqRestore", "in", "low"); }
            add(32, "slam", "mix");
            add(33, "pause", "out");
            if (o.eq) add(34, "eqRestore", "out", "low");
            break;
        case "layerBlend": {
            // Drums first: the new song's hats and percussion ride under the
            // groove, its mids join halfway, the basses swap on the 1, and the
            // old song leaves on the next phrase. A short intro is looped and
            // released on the bar so the new song's main part lands on the 1.
            if (o.sync) add(-L - 8, "sync", "in");
            if (o.eq) { add(-L - 7, "eqKill", "in", "low"); add(-L - 6, "eqKill", "in", "mid"); }
            if (o.loop) add(-L - 4, "loopSet", "in", o.loop.bars * 4);
            add(-L, "play", "in");
            add(-L, "xfade", "mix", 0.5);
            if (o.loop) add(-L + (o.loop.passes - 1) * o.loop.bars * 4 + o.loop.bars * 2, "loopOff", "in");
            if (o.eq) add(-Math.round(L / 8) * 4, "eqRestore", "in", "mid");
            if (o.eq) { add(0, "eqKill", "out", "low"); add(0, "eqRestore", "in", "low"); }
            sweep("out", 8, 28, 5, 1);
            add(32, "slam", "mix");
            add(33, "pause", "out");
            add(34, "filterReset", "out");
            if (o.eq) add(34, "eqRestore", "out", "low");
            break;
        }
        case "filterBlend":
            // The new song opens up from a low-pass while the old one thins to a
            // high-pass; basses swap on the 1.
            if (o.sync) add(-L - 8, "sync", "in");
            add(-L - 7, "filterStep", "in", -6);
            if (o.eq) add(-L - 6, "eqKill", "in", "low");
            add(-L, "play", "in");
            add(-L, "xfade", "mix", 0.5);
            sweep("in", -L, -4, 6, 1);
            add(-2, "filterReset", "in");
            sweep("out", -Math.round(L / 8) * 4, 0, 6, 1);
            if (o.eq) { add(0, "eqKill", "out", "low"); add(0, "eqRestore", "in", "low"); }
            add(16, "slam", "mix");
            add(17, "pause", "out");
            add(18, "filterReset", "out");
            if (o.eq) add(18, "eqRestore", "out", "low");
            break;
        case "loopBuild":
            // The outgoing's last four bars loop and halve into the new drop.
            if (o.sync) add(-16, "sync", "in");
            add(-16, "loopSet", "out", 4);
            add(-8, "loopHalf", "out");
            add(-4, "loopHalf", "out");
            add(-2, "loopHalf", "out");
            add(0, "play", "in");
            add(0, "slam", "mix");
            add(0.5, "loopOff", "out");
            add(1, "pause", "out");
            break;
        case "rollCut":
            if (o.sync) add(-16, "sync", "in");
            add(-8, "roll", "out", { size: 4, beats: 4 });     // 1/2-beat roll for a bar
            add(-4, "roll", "out", { size: 3, beats: 2 });     // 1/4-beat for half a bar
            add(-2, "roll", "out", { size: 2, beats: 2 });     // 1/8-beat into the drop
            add(0, "play", "in");
            add(0, "slam", "mix");
            add(1, "pause", "out");
            break;
        case "echoOut":
            if (o.sync) add(-16, "sync", "in");
            add(-4, "fxOn", "out");
            add(0, "play", "in");
            add(0, "slam", "mix");
            add(1, "pause", "out");
            add(2, "fxOff", "out");
            break;
        case "brakeDrop":
            if (o.sync) add(-16, "sync", "in");
            add(-2, "brake", "out");
            add(0, "play", "in");
            add(0, "slam", "mix");
            add(1, "pause", "out");
            break;
        case "longBlend":
        case "blend": {
            const n = id === "longBlend" ? 128 : 64;
            if (o.sync) add(-8, "sync", "in");
            if (o.eq) add(-4, "lowKill", "in");
            add(0, "play", "in");
            add(0, "fade", "mix", { from: 0, to: 0.5, beats: n * 0.45 });
            if (o.eq) { add(n * 0.5, "lowKill", "out"); add(n * 0.5, "lowRestore", "in"); }
            add(n * 0.5, "fade", "mix", { from: 0.5, to: 1, beats: n * 0.45 });
            add(n, "pause", "out");
            if (o.eq) add(n + 1, "lowRestore", "out");
            break;
        }
        case "native":
            if (o.sync) add(-8, "sync", "in");
            add(0, "transition", "mix");
            add(32, "pause", "out");
            break;
        default:
            if (o.sync) add(-16, "sync", "in");
            add(0, "play", "in");
            add(0, "slam", "mix");
            add(1, "pause", "out");
    }
    return { steps: steps.sort((a, b) => a.beat - b.beat) };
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
// Seconds each song gets: festival and edit sets move fast like a main-stage
// set, hypnotic sets let songs breathe.
function trackShare(totalSeconds, trackCount, duration, style) {
    const even = totalSeconds / Math.max(1, trackCount);
    const cap = Number.isFinite(duration) && duration > 0 ? duration * 0.82 : 240;
    const pace = { festival: [55, 110], edit: [45, 90], hypnotic: [120, 300], techno: [100, 210], latin: [75, 145], auto: [70, 170] }[style] || [45, 270];
    return Math.max(pace[0], Math.min(cap, even, pace[1]));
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

if (typeof module !== "undefined") module.exports = { camelot, camelotLabel, keyRelation, tempoRelation, estimateEnergy, energyTarget, artistList, planSet, chooseMove, moveSteps, exitPoint, trackShare, MOVES, checkVerdict, gradual, rankNext, sectionRole, songShape, boundariesAhead, planHandoff, auditionReason };
