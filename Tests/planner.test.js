const test = require("node:test"), a = require("node:assert/strict");
const P = require("../Mac/Planner.js");

test("Camelot conversion covers note names, sharps/flats and codes", () => {
    a.deepEqual(P.camelot("Am"), { n: 8, m: "A" });
    a.deepEqual(P.camelot("C"), { n: 8, m: "B" });
    a.deepEqual(P.camelot("C major"), { n: 8, m: "B" });
    a.deepEqual(P.camelot("F#m"), { n: 11, m: "A" });
    a.deepEqual(P.camelot("G♭m"), P.camelot("F#m"));
    a.deepEqual(P.camelot("08A"), { n: 8, m: "A" });
    a.deepEqual(P.camelot("12b"), { n: 12, m: "B" });
    for (const bad of ["", "H", "13A", "unknown", null]) a.equal(P.camelot(bad), null);
});

test("harmonic relations rank the classic DJ moves", () => {
    const s = (x, y) => P.keyRelation(x, y).score;
    a.equal(s("8A", "8A"), 1);
    a.ok(s("8A", "9A") > s("8A", "8B") && s("8A", "8B") > s("8A", "10A"));
    a.ok(s("12A", "1A") === s("8A", "9A"), "wraps around the wheel");
    a.ok(s("8A", "3A") > s("8A", "2B"), "semitone lift beats a clash");
    a.equal(P.keyRelation("8A", ""), null);
});

test("tempo relation names half and double time but never scores them as a match", () => {
    a.equal(P.tempoRelation(128, 128).score, 1);
    a.equal(P.tempoRelation(128, 64).kind, "double");
    a.equal(P.tempoRelation(128, 64).score, 0);
    a.equal(P.tempoRelation(87, 174).kind, "half");
    a.equal(P.tempoRelation(87, 174).syncable, false);
    a.ok(P.tempoRelation(128, 133).score < P.tempoRelation(128, 130).score);
    a.ok(P.tempoRelation(120, 140).score < 0.25);
    a.equal(P.tempoRelation(120, 140).syncable, false);
    a.equal(P.tempoRelation(0, 120), null);
    a.match(P.tempoRelation(128, 126).label, /−1\.6%/);
    a.equal(P.inTempoLane(128, 64), false);
    a.equal(P.inTempoLane(128, 120.3), false, "6 % slower is out");
    a.equal(P.inTempoLane(128, 135.6), true);
    a.equal(P.inTempoLane(128, 136), false);
});

test("energy prefers explicit ratings, then tempo and genre", () => {
    const e = P.estimateEnergy([{ energy: 10 }, { energy: 1 }, { bpm: 90, genre: "Ambient" }, { bpm: 140, genre: "Techno" }, {}]);
    a.equal(e[0].value, 1); a.equal(e[1].value, 0);
    a.ok(e[3].value > e[2].value);
    a.equal(e[4].source, "none");
});

test("energy targets follow the chosen set shape", () => {
    a.ok(P.energyTarget("lift", 1) > P.energyTarget("lift", 0) + 0.5);
    a.ok(P.energyTarget("arc", 0.72) > P.energyTarget("arc", 0) && P.energyTarget("arc", 0.72) > P.energyTarget("arc", 1));
    for (let p = 0; p <= 1; p += 0.05) for (const s of ["flow", "lift", "arc", "peak"]) {
        const v = P.energyTarget(s, p); a.ok(v >= 0 && v <= 1);
    }
});

const song = (title, artist, bpm, key, extra = {}) => ({ title, artist, bpm, key, seconds: 220, ...extra });

test("planned order is a permutation of unique, playable titles", () => {
    const songs = [song("a", "A", 124, "8A"), song("A ", "B", 124, "8A"), song("short", "C", 124, "8A", { seconds: 12 }),
        song("off", "D", 124, "8A", { disabled: true }), song("b", "E", 125, "9A"), song("c", "F", 126, "9B")];
    const r = P.planSet(songs, [], 10, "flow", 3);
    a.deepEqual([...r.order].sort(), [0, 4, 5]);
});

test("planner keeps harmonic, tempo-compatible neighbours together", () => {
    const songs = [song("x1", "A", 124, "8A"), song("x2", "B", 125, "9A"), song("y1", "C", 150, "3B"),
        song("x3", "D", 124, "8B"), song("y2", "E", 92, "2A")];
    for (let seed = 1; seed < 15; seed++) {
        const order = P.planSet(songs, [], 3, "flow", seed).order;
        const bpms = order.map(i => songs[i].bpm);
        for (let i = 1; i < bpms.length; i++) a.ok(Math.abs(bpms[i] / bpms[i - 1] - 1) < 0.05, "seed " + seed + " " + bpms);
    }
});

test("artists are never back to back when alternatives exist", () => {
    const songs = Array.from({ length: 12 }, (_, i) => song("t" + i, i < 6 ? "Same Artist" : "Other " + i, 124, "8A"));
    for (let seed = 1; seed < 10; seed++) {
        const order = P.planSet(songs, [], 12, "flow", seed).order;
        for (let i = 1; i < order.length; i++) {
            const both = [order[i], order[i - 1]].every(k => k < 6);
            if (both) a.ok(order.slice(i).every(k => k < 6), "only unavoidable repeats remain");
        }
    }
});

test("the set climbs slowly inside one tempo lane and opens near the style's start", () => {
    const bpms = [124, 125, 126, 127, 128, 129, 130, 131, 132, 133];
    const songs = bpms.map((b, i) => song("s" + i, "a" + i, b, ((i % 3) + 7) + "A")).reverse();
    for (const style of ["mainstage", "techno", "festival"]) {
        const r = P.planSet(songs, [], 8, "lift", 11, style);
        const order = r.order.map(i => songs[i].bpm);
        for (let i = 1; i < order.length; i++) a.ok(P.inTempoLane(order[i - 1], order[i]), style + " " + order);
        a.ok(order.at(-1) > order[0], style + " rises: " + order.join(","));
        const drops = order.slice(1).filter((b, i) => b < order[i]).length;
        a.ok(drops <= 1, style + " never slides down: " + order.join(","));
    }
    // Hypnotic opens near 122, mainstage near 126.
    const wide = [118, 122, 126, 130, 134].map((b, i) => song("w" + i, "b" + i, b, "8A"));
    a.equal(wide[P.planSet(wide, [], 1, "flow", 3, "hypnotic").order[0]].bpm, 122);
    a.equal(wide[P.planSet(wide, [], 1, "flow", 3, "mainstage").order[0]].bpm, 126);
});

test("the opener has proven followers even when most tempos are unknown", () => {
    // Set 10 opened on an unlisted 174 BPM song and found nothing to follow it.
    const real = [102, 106, 112, 116, 117, 118, 120, 122, 122, 123, 125, 125, 126, 127, 128, 128, 130, 132, 134, 138, 140, 140, 172, 174];
    const liked = ["x", "y", "z"].map(t => song(t, "a23", 0, ""));
    for (const known of [8, 12, 16, 20, 24]) for (const favorites of [[], liked]) for (let seed = 1; seed <= 24; seed++) {
        const songs = real.map((b, i) => song("t" + i, "a" + i, (i * 7 + seed) % 24 < known ? b : 0, ""));
        const bpm = songs[P.planSet(songs, favorites, 11, "flow", seed).order[0]].bpm;
        a.ok(bpm >= 112 && bpm <= 140, `known ${known} seed ${seed} opened at ${bpm}`);
        const next = songs.filter(t => t.bpm && t.bpm !== bpm && P.inTempoLane(bpm, t.bpm)).length;
        a.ok(next > 0, `known ${known} seed ${seed}: ${bpm} has no follower`);
    }
    // With no known tempo at all, any song may still open.
    const blind = [0, 0, 0].map((b, i) => song("n" + i, "m" + i, b, ""));
    a.equal(P.planSet(blind, [], 3, "flow", 1).order.length, 3);
});

test("half-time and out-of-lane neighbours are kept apart", () => {
    const songs = [song("a", "A", 128, "8A"), song("b", "B", 64, "8A"), song("c", "C", 129, "8A"), song("d", "D", 130, "8A"), song("e", "E", 140, "8A")];
    for (let seed = 1; seed < 8; seed++) {
        const order = P.planSet(songs, [], 3, "flow", seed).order.map(i => songs[i].bpm);
        for (let i = 1; i < order.length; i++) a.ok(P.inTempoLane(order[i - 1], order[i]), order.join(","));
    }
});

test("favourites influence picks without importing outside songs", () => {
    const songs = [song("one", "Liked", 124, "8A"), song("two", "Other", 124, "8A"), song("three", "Third", 124, "8A")];
    const fav = [song("elsewhere", "Liked", 124, "8A"), song("again", "Liked", 124, "8A")];
    let first = 0;
    for (let seed = 1; seed < 20; seed++) {
        const r = P.planSet(songs, fav, 3, "flow", seed);
        a.ok(r.order.every(i => i < 3));
        if (r.order[0] === 0) first++;
        a.equal(r.fit, 1);
    }
    a.ok(first >= 14, "liked artist usually opens: " + first);
});

test("large sources plan quickly and stay valid", () => {
    const songs = Array.from({ length: 240 }, (_, i) => song("T" + i, "A" + (i % 25), 110 + (i % 35), ((i * 7) % 12 + 1) + "A"));
    const before = JSON.stringify(songs), t0 = Date.now();
    const r = P.planSet(songs, [], 170, "arc", 42);
    a.ok(Date.now() - t0 < 4000);
    a.equal(r.order.length, 170); a.equal(new Set(r.order).size, 170);
    a.equal(JSON.stringify(songs), before);
});

test("invalid requests are rejected", () => {
    a.throws(() => P.planSet([], [], 0, "flow", 1));
    a.throws(() => P.planSet([], [], 5, "zigzag", 1));
    a.deepEqual(P.planSet([], [], 5, "flow", 1).order, []);
});

const caps = { eq: true, filter: true, loops: true, rolls: true, sync: true, step: true, native: true, quantize: true, drops: true, volume: true };
const move = (o = {}) => P.chooseMove({ bpm: 126, nextBpm: 126.5, key: "8A", nextKey: "8A", energy: 0.5, nextEnergy: 0.5, index: 0, caps, style: "mainstage", room: 240, ...o });

test("the fallback is a layered move that passes the validator", () => {
    for (const style of ["mainstage", "techno", "hypnotic", "festival", "auto", "edit", "latin", "cut"]) {
        const m = move({ style });
        a.ok(m.steps.length, style);
        a.deepEqual(P.validateMove({ steps: m.steps, lead: m.lead }, { caps }), [], style + " " + m.id);
        a.equal(m.steps.find(s => s.do === "play").beat, -4 * m.lead, style);
    }
    a.equal(move({ style: "native" }).id, "native");
});

test("the fallback refuses a half-time or much slower song", () => {
    for (const nextBpm of [63, 118, 140]) {
        const m = move({ nextBpm });
        a.equal(m.id, "refused", String(nextBpm));
        a.equal(m.steps.length, 0);
    }
});

test("fallback moves only use controls verified in this session", () => {
    const none = { step: true, quantize: true };
    for (const style of ["mainstage", "festival", "hypnotic", "techno"]) {
        const m = move({ style, caps: none });
        a.ok(m.steps.every(s => /^(xf\.(ramp|cut|slam)|play|pause|tempo\.(prepare|match|check|glide)|jog\.)/.test(s.do)), style + " " + m.steps.map(s => s.do));
        a.deepEqual(P.validateMove({ steps: m.steps, lead: m.lead }, { caps: none }), []);
    }
});

test("every library move starts the incoming deck once and pauses the outgoing deck after it", () => {
    for (const id of Object.keys(P.MOVES)) {
        const result = P.moveSteps(id, caps, { bpm: 128, nextBpm: 128, style: "mainstage" });
        const { steps } = result;
        if (P.MOVES[id].landingDrop || P.MOVES[id].dropCut) {
            a.equal(result.reason, "structure");
            a.deepEqual(steps, []);
            continue;
        }
        a.deepEqual(P.validateMove(result, { caps }), [], id);
        const starts = steps.filter(s => ["play", "cutTo", "transition"].includes(s.do));
        a.equal(starts.length, 1, id);
        const pause = steps.find(s => s.do === "pause");
        a.ok(pause && pause.deck === "out" && pause.beat > starts[0].beat, id);
        a.ok(steps.every(s => Number.isInteger(s.beat * 4)), id);
        a.ok(steps.every(s => !["loopHalf", "roll", "eqKill", "lowKill", "xfade", "fade", "filterStep"].includes(s.do)), id);
    }
});

test("the short-runway blend matches the flow budget: SYNC prep from −12, Play on 0, pause on +32", () => {
    const m = P.moveSteps("emergency", caps, { bpm: 128, nextBpm: 129 });
    a.equal(Math.min(...m.steps.map(s => s.beat)), -12);
    a.equal(m.steps.find(s => s.do === "play").beat, 0);
    a.equal(m.steps.find(s => s.do === "pause").beat, 32);
    a.ok(Math.max(...m.steps.map(s => s.beat)) <= 35);
    a.deepEqual(P.validateMove({ steps: m.steps, lead: 0 }, { caps }), []);
});

// ---- song structure and structure-aware transitions
const map = list => list.map(([name, bars]) => ({ name, bars }));
const techno = map([["Trim", 2], ["Intro", 17], ["Groove", 21], ["Break", 17], ["Groove", 42], ["Outro", 4], ["Outro", 12]]);
const edm = map([["Trim", 1], ["Intro", 4], ["Verse", 8], ["Chorus", 16], ["Drop", 8], ["Verse", 8], ["Chorus", 8], ["Buildup", 8], ["Chorus", 8], ["Outro", 8]]);
const allCaps = { eq: true, loops: true, rolls: true, fx: true, brake: true, sync: true, step: true, native: true };
const handoff = (o = {}) => P.planHandoff({
    out: { map: techno, index: 1, barsLeft: 9, bpm: 122.5, key: "Eb", energy: 0.6, ...(o.out || {}) },
    in: { map: edm, bpm: 125, key: "Bb", energy: 0.7, ...(o.in || {}) },
    window: o.window || { min: 4, max: 80, target: 28 }, caps: o.caps || allCaps, style: o.style || "auto", recent: o.recent || [] });

test("djay section names map to musical roles", () => {
    const want = { Drop: "peak", Chorus: "peak", Groove: "peak", Buildup: "build", "Pre-Chorus": "build", Break: "break",
                   Intro: "intro", Outro: "outro", Trim: "trim", Verse: "verse", "": "unknown" };
    for (const [name, role] of Object.entries(want)) a.equal(P.sectionRole(name), role, name);
});

test("song shape finds the first downbeat and a drop entered from lower energy", () => {
    const t = P.songShape(techno);
    a.equal(t.intro.name, "Intro");
    a.equal(t.drop.index, 2);
    a.equal(t.runUp.name, "Intro");
    const e = P.songShape(edm);
    a.equal(e.intro.index, 1);
    a.equal(e.drop.name, "Chorus");
    a.equal(e.runUp.name, "Verse");
    a.equal(P.songShape([]).drop, null);
});

test("boundaries ahead add up section lengths from the bar countdown", () => {
    const b = P.boundariesAhead(P.songShape(techno), 2, 5);
    a.deepEqual(b.slice(0, 3).map(x => x.bars), [5, 22, 64]);
    a.equal(b[0].from, "peak");
    a.equal(b[0].to, "break");
});

test("planned transitions land inside the window with room to cue the incoming deck", () => {
    const four = map([["Trim", 1], ["Intro", 16], ["Groove", 32], ["Breakdown", 16], ["Buildup", 8], ["Drop", 32], ["Outro", 16], ["Trim", 0]]);
    let planned = 0;
    for (const style of ["mainstage", "festival", "hypnotic", "techno", "edit"]) {
        for (let index = 1; index <= 3; index++) {
            for (const barsLeft of [3, 9, 15]) {
                const p = handoff({ style, out: { map: four, index, barsLeft: Math.min(barsLeft, four[index].bars - 1) }, in: { map: four },
                                    window: { min: 4, max: 90, target: 30 } });
                if (!p) continue;
                planned++;
                a.ok(p.bars >= 4 && p.bars <= 90, `${style} ${p.id} ${p.bars}`);
                a.ok(p.bars >= p.lead + 4, `${style} ${p.id} lead ${p.lead} bars ${p.bars}`);
                a.ok(Number.isInteger(p.entry) && four[p.entry], `${style} ${p.id} entry`);
                a.equal(p.steps.find(s => s.do === "play").beat + p.lead * 4, 0, `${style} ${p.id} starts lead bars early`);
                a.ok(p.steps.find(s => s.do === "pause").beat > 0, `${style} ${p.id} pauses after the key moment`);
            }
        }
    }
    a.ok(planned > 20, "plans found: " + planned);
});

test("unknown style names fall back to mainstage, native leaves it to djay", () => {
    a.equal(P.resolveStyle("whatever"), "mainstage");
    a.equal(P.resolveStyle(undefined), "mainstage");
    a.equal(P.resolveStyle("hard-techno"), "techno");
    a.equal(P.planHandoff({ style: "native", out: {}, in: {} }), null);
});

// The owner, 23 Dec: "youre still playing songs for a while".
test("pacing per style: about 45 s in the loud styles, hard techno under a minute, hypnotic long", () => {
    for (const style of ["mainstage", "auto", "festival", "edit", "cut"]) a.ok(P.trackShare(1800, 5, 240, style) <= 45, style);
    a.ok(P.trackShare(1800, 6, 400, "hypnotic") > P.trackShare(1800, 6, 400, "techno") + 30);
    a.ok(P.trackShare(1800, 6, 400, "hypnotic") <= 125);     // the owner: songs play too long
    for (const n of [3, 10, 30]) {
        const t = P.trackShare(1800, n, 400, "techno");
        a.ok(t >= 36 && t <= 60, "techno " + t);
    }
});

test("the fallback never repeats the previous move and respects the room left", () => {
    const first = move();
    a.notEqual(move({ recent: [first.id] }).id, first.id);
    const tight = move({ room: 40 });
    a.ok((tight.lead + tight.tail + 2) * 240 / 126 <= 40 + 6 || tight.id === "emergency", tight.id);
});

test("exit points land on phrase lines inside the song", () => {
    for (let elapsed = 0; elapsed < 150; elapsed += 7) {
        const e = P.exitPoint({ bpm: 128, duration: 210, elapsed, share: 120, moveBeats: 64 });
        if (!e) continue;
        a.ok(e.at > elapsed && e.at <= 210 - 30 - 8 + 1e-9, JSON.stringify([elapsed, e]));
        if (e.bars) a.ok(Math.abs((e.at / (e.bars * 4 * 60 / 128)) % 1) < 1e-9 || Math.abs((e.at / (e.bars * 4 * 60 / 128)) % 1 - 1) < 1e-9);
    }
    a.equal(P.exitPoint({ bpm: 128, duration: 0, elapsed: 0, share: 60, moveBeats: 16 }), null);
});

// ---- live check verdicts: only recorded measurements can pass
function goodCheck() {
    const clock = (live) => ({ live, before: [200, 150], after: live === 1 ? [199, 150] : live === 2 ? [200, 149] : [200, 150],
        playing: [live === 1, live === 2], moving: [live === 1, live === 2] });
    return {
        kind: "handoff", completed: true, finalPaused: true, assisted: false,
        loads: [1, 2, 1].map(deck => ({ deck, titleMatched: true, autoPlayed: true, paused: true, atStart: true })),
        handoffs: [
            { from: 1, to: 2, move: "blend", paths: [[0, .1, .3, .5], [.5, .7, .9, 1]], outgoingPaused: true, incomingPlaying: true },
            { from: 2, to: 1, move: "native", paths: [[0, .2, .4, .6, .8, 1]], outgoingPaused: true, incomingPlaying: true }],
        clocks: [clock(1), clock(2), clock(2), clock(1), clock(0)]
    };
}
test("a fully measured check passes, and an assisted one is marked", () => {
    a.equal(P.checkVerdict(goodCheck()), "PASS");
    a.equal(P.checkVerdict({ ...goodCheck(), assisted: true }), "ASSISTED");
});
test("incomplete, failed or unpaused checks fail", () => {
    for (const change of [{ completed: false }, { finalPaused: false }, { failure: "released" }]) a.equal(P.checkVerdict({ ...goodCheck(), ...change }), "FAILED");
    const r = goodCheck(); r.loads.pop(); a.equal(P.checkVerdict(r), "FAILED");
    const h = goodCheck(); h.handoffs.pop(); a.equal(P.checkVerdict(h), "FAILED");
});
test("jumps, both decks running or wrong deck order cannot pass", () => {
    const cases = [
        r => { r.handoffs[0].paths = [[0, 1]]; },                         // endpoint jump, no travel
        r => { r.handoffs[1].paths = [[0, .5, .2, 1]]; },                 // moved backwards
        r => { r.handoffs[0].outgoingPaused = false; },                   // outgoing deck kept playing
        r => { r.clocks[1].moving = [true, true]; },                      // both counters moving
        r => { r.clocks[4].playing = [true, false]; },                    // not paused at the end
        r => { r.loads[2].deck = 2; },                                    // idle deck not reused
        r => { r.loads[1].atStart = false; },                             // load not parked at the start
        r => { r.clocks.splice(2, 1); }];                                 // missing proof after reload
    for (const change of cases) { const r = goodCheck(); change(r); a.equal(P.checkVerdict(r), "INCONCLUSIVE", String(change)); }
});
test("SYNC must end as Relay found it, unless a playing deck would change speed", () => {
    const good = { ...goodCheck(), syncBefore: [false, false], syncAfter: [false, false], syncKept: [] };
    a.equal(P.checkVerdict(good), "PASS");
    a.equal(P.checkVerdict({ ...good, syncAfter: [true, false] }), "INCONCLUSIVE");    // left on
    a.equal(P.checkVerdict({ ...good, syncAfter: undefined }), "INCONCLUSIVE");        // never put back
    a.equal(P.checkVerdict({ ...good, syncBefore: [true, false], syncAfter: [true, false] }), "PASS");
    const set = { kind: "set", completed: true, handoffs: [{ outgoingPaused: true, incomingPlaying: true, paths: [[0, .5, 1]] }],
                  syncBefore: [false, false], syncAfter: [false, true], syncKept: [2] };
    a.equal(P.checkVerdict(set), "PASS");                                             // last song still playing
    a.equal(P.checkVerdict({ ...set, syncKept: [] }), "INCONCLUSIVE");
    a.equal(P.checkVerdict({ kind: "extras", completed: true, finalPaused: true, features: [{ control: "sync", outcome: "restored" }],
                             syncBefore: [false, false], syncAfter: [true, false], syncKept: [] }), "INCONCLUSIVE");
});
test("set and feature verdicts follow their own evidence", () => {
    const set = { kind: "set", completed: true, handoffs: [{ outgoingPaused: true, incomingPlaying: true, paths: [[0, .5, 1]] }] };
    a.equal(P.checkVerdict(set), "PASS");
    a.equal(P.checkVerdict({ ...set, handoffs: [{ ...set.handoffs[0], outgoingPaused: false }] }), "FAILED");
    a.equal(P.checkVerdict({ kind: "extras", completed: true, finalPaused: true, features: [{ control: "loop4", outcome: "on" }] }), "PASS");
    a.equal(P.checkVerdict({ kind: "extras", completed: true, finalPaused: true, features: [{ control: "echo", outcome: "failed" }] }), "INCONCLUSIVE");
});

test("next-song ranking keeps the tempo lane, prefers a small rise, spaces artists and honours taste", () => {
    const c = [{ title: "a", artist: "X", bpm: 128, key: "8A" }, { title: "b", artist: "Y", bpm: 0, key: "" }, { title: "c", artist: "Z", bpm: 140, key: "3B" },
               { title: "d", artist: "W", bpm: 126, key: "9A" }, { title: "e", artist: "V", bpm: 127.5, key: "8A" }, { title: "f", artist: "U", bpm: 63.5, key: "8A" },
               { title: "g", artist: "T", bpm: 119, key: "8A" }];
    const ranking = o => P.rankNext({ current: { bpm: 127, key: "8A", artist: "Q" }, candidates: c, progress: 0.5, shape: "flow", seed: 3, style: "mainstage", ...o });
    const rank = o => ranking(o).map(r => c[r.index].title);
    a.ok(["e", "a"].includes(rank({})[0]), rank({}).join(""));
    const tail = rank({}).slice(-3).sort().join("");
    a.equal(tail, "cfg", "half time, much slower and a jump rank last");
    for (const r of ranking({})) a.equal(r.suitable, !["c", "f", "g"].includes(c[r.index].title), c[r.index].title);
    a.notEqual(rank({ recentArtists: [["v"]] })[0], "e", "just-played artist pushed back");
    const fav = rank({ favoriteArtists: ["Y", "Y", "Y", "Y"], exclude: [4, 0, 3] });
    a.equal(fav[0], "b", "a favourite artist with unknown tempo beats out-of-lane songs");
});

test("auditions refuse half time and slower songs in every style", () => {
    for (const style of ["mainstage", "techno", "hypnotic", "festival", "edit", "cut", "latin", "auto", "native"]) {
        a.ok(P.auditionReason(style, 128, 64, "8A", "8A"), style + " half time");
        a.ok(P.auditionReason(style, 128, 120, "8A", "8A"), style + " 6 % slower");
        a.equal(P.auditionReason(style, 128, 128.5, "8A", "8A"), "", style + " a small rise");
    }
    a.ok(P.auditionReason("techno", 140, 145.9, "8A", "8A"), "hard techno takes at most 4 % up");
    a.ok(P.auditionReason("hypnotic", 124, 125, "8A", "2B"), "hypnotic wants keys that layer");
    a.equal(P.auditionReason("festival", 128, 128, "8A", "2B"), "");
});

test("short runway plans reserve three bars for SYNC or two for a manual match and alternate arrangements", () => {
    for (const sync of [true, false]) for (const eq of [true, false]) {
        const verified = { ...caps, sync, eq, xfCurve: true };
        const context = { bpm: 128, nextBpm: 129, style: "mainstage", barsLeft: sync ? 4 : 3, room: 31, incomingRoom: 22 };
        const first = P.chooseMove({ ...context, caps: verified });
        const next = P.chooseMove({ ...context, caps: verified, recent: [first.id] });
        a.equal(first.id, "emergency");
        a.equal(next.id, "quickTrade");
        a.notDeepEqual(next.steps, first.steps);
        a.deepEqual(P.moveSteps("emergency", verified, { ...context, recent: [first.id] }).steps, next.steps);
        for (const p of [first, next]) {
            a.equal(p.steps[0].beat, sync ? -12 : -8);
            a.ok(p.steps.at(-1).beat <= 32);
            a.equal(p.designedDrop, false);
            a.deepEqual(P.validateMove(p, { caps: verified }), []);
        }
    }
});

test("fallback refuses impossible runway, unsafe tempo and unavailable controls", () => {
    for (const override of [{ room: 10 }, { barsLeft: 2.99 }, { barsLeft: 40, room: 60 }, { incomingRoom: 12 },
        { nativeBpm: 63 }, { nextNativeBpm: 63 }, { caps: { ...caps, step: false } }, { caps: { ...caps, quantize: false } },
        { caps: { ...caps, sync: false }, barsLeft: 4, nextBpm: 130 }]) {
        const p = move(override);
        a.equal(p.id, "refused", JSON.stringify(override));
        a.deepEqual(p.steps, []);
    }
    for (const id of ["emergency", "native", "blend", "unknown"]) {
        a.equal(P.moveSteps(id, caps, { bpm: 126, nextBpm: 63 }).id, "refused");
    }
});

test("fallback checks the actual prep and pause against both clocks", () => {
    for (const style of Object.keys(P.STYLES)) for (const barsLeft of [3, 11, 12, 17, 24, 40, 96]) {
        const p = move({ style, barsLeft, room: 90, incomingRoom: 67 });
        if (p.id === "refused") { a.equal(p.reason, "runway"); continue; }
        a.ok(barsLeft >= 1 - p.steps[0].beat / 4);
        a.ok((barsLeft + p.tail + 2) * 240 / 126 + 3 <= 90);
        a.ok((p.lead + p.tail + 2) * 240 / 126 < 67);
        a.equal(p.designedDrop, false);
    }
});

test("spoken key names, tied BPMs and slow grids keep their own meaning", () => {
    a.equal(P.camelotLabel("e flat minor"), P.camelotLabel("D#m"));
    a.equal(P.keyRelation("F sharp", "G♭").score, 1);
    const energy = P.estimateEnergy([{ bpm: 70 }, { bpm: 92 }, { bpm: 92 }, { bpm: 142 }]);
    a.ok(energy[0].value < energy[1].value);
    a.equal(energy[1].value, energy[2].value);
    a.equal(P.tempoRelation(100, 94).syncable, false);
    a.equal(P.tempoRelation(100, 106).syncable, true);
});

test("the set ends before an isolated tempo group, even when the limit is larger", () => {
    const songs = [126, 127, 128, 64, 190].map((b, i) => song(String(i), String(i), b, "8A"));
    const set = P.planSet(songs, [], 5, "arc", 3);
    a.equal(set.order.length, 3);
    a.deepEqual(set.order.map(i => songs[i].bpm).sort(), [126, 127, 128]);
    const rows = P.rankNext({ current: { bpm: 128, nativeBpm: 64 }, candidates: [{ bpm: 128 }, { bpm: 256 }] });
    a.ok(rows.every(row => !row.suitable));
    a.ok(P.auditionReason("festival", 128, 128, "", "", { live: 64 }));
    for (const nextBpm of [undefined, null, NaN, 0]) {
        a.equal(P.chooseMove({ bpm: 128, nextBpm, caps }).reason, "tempo");
        a.ok(P.auditionReason("mainstage", 128, nextBpm, "", ""));
    }
});

test("the same arc breathes in intensity without folding the tempo", () => {
    const candidates = Array.from({ length: 10 }, (_, i) => ({ bpm: 128, key: "8A", energy: i + 1 }));
    const pick = (style, progress) => P.rankNext({ style, progress, shape: "arc", candidates,
        current: { bpm: 128, key: "8A" } })[0].index + 1;
    for (const style of ["edit", "festival", "hypnotic"]) {
        a.ok(pick(style, 0.3) > pick(style, 0.42));
        a.ok(pick(style, 0.72) > pick(style, 0.3));
        a.ok(pick(style, 0.72) > pick(style, 1));
    }
    a.ok(pick("techno", 0.42) > pick("edit", 0.42));
    a.ok(pick("festival", 0.72) > pick("hypnotic", 0.72));
});

test("version hints guide style picks without disclosing the title in ranking results", () => {
    const versions = { festival: "Festival Mix", mainstage: "Club Mix", hypnotic: "Dub Mix",
        latin: "Tribal Remix", techno: "Warehouse Mix", edit: "Piano Edit" };
    const candidates = Object.values(versions).map(v => ({ title: "Track (" + v + ")", bpm: 128, key: "8A" }));
    for (const [style, v] of Object.entries(versions)) {
        const ranked = P.rankNext({ candidates, style, current: { bpm: 128, key: "8A" } });
        a.ok(candidates[ranked[0].index].title.includes(v));
        a.ok(!JSON.stringify(ranked).includes("Track"));
    }
});
