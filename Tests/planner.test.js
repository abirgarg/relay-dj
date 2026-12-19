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

test("tempo relation allows half and double time and grades stretch", () => {
    a.equal(P.tempoRelation(128, 128).score, 1);
    a.equal(P.tempoRelation(128, 64).kind, "double");
    a.equal(P.tempoRelation(87, 174).kind, "half");
    a.ok(P.tempoRelation(128, 133).score < P.tempoRelation(128, 130).score);
    a.ok(P.tempoRelation(120, 140).score < 0.25);
    a.equal(P.tempoRelation(120, 140).syncable, false);
    a.equal(P.tempoRelation(0, 120), null);
    a.match(P.tempoRelation(128, 126).label, /−1\.6%/);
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

test("rise shape trends upward in tempo-derived energy", () => {
    const songs = [96, 104, 112, 118, 122, 126, 128, 132].map((b, i) => song("s" + i, "a" + i, b, ((i % 3) + 7) + "A"));
    const r = P.planSet(songs, [], 8, "lift", 11);
    const bpm = r.order.map(i => songs[i].bpm);
    a.ok(bpm.slice(-3).reduce((x, y) => x + y) > bpm.slice(0, 3).reduce((x, y) => x + y), bpm.join(","));
    a.ok(bpm.at(-1) >= 126 && bpm[0] <= 112, "rises from the slow end to the fast end: " + bpm.join(","));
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

const caps = { eq: true, loops: true, rolls: true, fx: true, brake: true, sync: true, step: true, native: true };
const move = (o = {}) => P.chooseMove({ bpm: 126, nextBpm: 126, key: "8A", nextKey: "8A", energy: 0.5, nextEnergy: 0.5, index: 0, caps, style: "auto", room: 240, ...o });

test("auto mode blends compatible pairs and edits clashes", () => {
    a.equal(move().persona, "hypnotic");
    a.equal(move({ nextBpm: 150 }).persona, "edit");
    a.equal(move({ nextKey: "2B", nextBpm: 126 }).persona, "edit");
    a.equal(move({ nextEnergy: 0.8 }).id, "loopBuild");
});

test("moves only use controls verified in this session", () => {
    const none = { native: false, eq: false, loops: false, rolls: false, fx: false, brake: false, sync: false, step: false };
    a.equal(move({ caps: none }).id, "cut");
    a.equal(move({ caps: { ...none, native: true } }).id, "native");
    const blend = move({ caps: { ...none, step: true } });
    a.ok(["longBlend", "blend"].includes(blend.id));
    a.ok(blend.steps.every(s => !["lowKill", "lowRestore", "sync"].includes(s.do)), "no EQ or sync without verified controls");
    for (const style of ["festival", "edit", "hypnotic", "auto"]) {
        const m = move({ style, caps: none });
        a.ok(m.steps.every(s => ["cutTo", "pause", "play", "fade", "slam"].includes(s.do)), style + " " + m.id);
    }
});

test("every move starts the incoming deck once and pauses the outgoing deck after it", () => {
    for (const id of Object.keys(P.MOVES)) {
        const { steps } = P.moveSteps(id, { sync: true, eq: true, fx: true, step: true });
        const starts = steps.filter(s => s.do === "play" || s.do === "cutTo" || s.do === "transition");
        a.equal(starts.length, 1, id);
        const pause = steps.find(s => s.do === "pause");
        a.ok(pause && pause.deck === "out" && pause.beat > starts[0].beat, id);
        a.ok(steps.every(s => Number.isFinite(s.beat)), id);
    }
});

test("loop build halves 4 → 2 → 1 → ½ into the drop", () => {
    const { steps } = P.moveSteps("loopBuild", {});
    a.deepEqual(steps.filter(s => s.deck === "out" && /loop/.test(s.do)).map(s => s.do), ["loopSet", "loopHalf", "loopHalf", "loopHalf", "loopOff"]);
    const drop = steps.find(s => s.do === "slam").beat;
    a.equal(drop, 0);
    a.ok(steps.filter(s => s.do === "loopHalf").every(s => s.beat < drop));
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
    for (const style of ["auto", "festival", "hypnotic", "edit"]) {
        for (let index = 1; index <= 4; index++) {
            for (const barsLeft of [3, 9, 16]) {
                const p = handoff({ style, out: { index, barsLeft }, window: { min: 4, max: 90, target: 30 } });
                if (!p) continue;
                a.ok(p.bars >= 4 && p.bars <= 90, `${style} ${p.id} ${p.bars}`);
                a.ok(p.bars >= p.lead + 3, `${style} ${p.id} lead ${p.lead} bars ${p.bars}`);
                a.ok(Number.isInteger(p.entry) && edm[p.entry], `${style} ${p.id} entry`);
                const play = p.steps.find(s => s.do === "play");
                a.equal(play.beat + p.lead * 4, 0, `${style} ${p.id} starts lead bars early`);
                a.ok(p.steps.some(s => s.do === "slam"), `${style} ${p.id} ends across`);
                a.ok(p.steps.find(s => s.do === "pause").beat > 0, `${style} ${p.id} pauses after the key moment`);
            }
        }
    }
});

test("styles have their own signatures and rotate", () => {
    a.ok(["layerBlend", "filterBlend"].includes(handoff({ style: "hypnotic", out: { index: 2, barsLeft: 16 } }).id));
    a.ok(["dropSwap", "doubleDrop", "switchUp", "loopBuild"].includes(handoff({ style: "festival" }).id));
    const first = handoff({ style: "festival" });
    a.notEqual(handoff({ style: "festival", recent: [first.id] }).id, first.id);
});

test("drop swap: build under the groove, both basses out, slam and bass on the 1", () => {
    const p = P.moveSteps("dropSwap", { lead: 8, sync: true, eq: true, harmonic: true, rolls: false });
    const at = (action, deck) => p.steps.filter(s => s.do === action && (!deck || s.deck === deck)).map(s => s.beat);
    a.deepEqual(at("play", "in"), [-32]);
    a.deepEqual(at("slam"), [0]);
    a.ok(at("eqKill", "out").every(b => b < 0) && at("eqKill", "out").length === 1);
    a.ok(p.steps.some(s => s.do === "eqRestore" && s.deck === "in" && s.beat === 0));
    a.ok(at("filterStep", "out").every(b => b < 0 && b >= -16));
    a.ok(at("sync", "in")[0] < -32);
});

test("drum layer: a short intro is looped and released so its main part lands on the 1", () => {
    const p = handoff({ style: "hypnotic", out: { index: 2, barsLeft: 16 } });
    a.equal(p.id, "layerBlend");
    const steps = p.steps;
    const play = steps.find(s => s.do === "play").beat;
    const set = steps.find(s => s.do === "loopSet");
    const off = steps.find(s => s.do === "loopOff" && s.deck === "in");
    a.ok(set && off && set.beat < play && off.beat > play && off.beat < 0);
    const loopBeats = set.arg, intro = 4 * 4;
    // Passes played before release, then the rest of the intro from bar 5.
    const passes = Math.floor((off.beat - play) / loopBeats) + 1;
    a.equal(play + passes * loopBeats + (intro - loopBeats), 0);
    a.ok(steps.some(s => s.do === "eqKill" && s.arg === "mid" && s.deck === "in" && s.beat < play));
    a.ok(steps.some(s => s.do === "eqRestore" && s.arg === "low" && s.deck === "in" && s.beat === 0));
});

test("without EQ, sync or effects only verified controls are planned", () => {
    const none = { eq: false, loops: false, rolls: false, fx: false, brake: false, sync: false, step: false, native: false };
    for (const style of ["auto", "festival", "hypnotic", "edit"]) {
        const p = handoff({ style, caps: none });
        a.ok(p, style);
        a.ok(p.steps.every(s => ["play", "slam", "pause", "filterStep", "filterReset", "xfade"].includes(s.do)), `${style} ${p.id}`);
    }
});

test("sets move faster in festival and edit styles than in hypnotic", () => {
    a.ok(P.trackShare(600, 5, 240, "festival") <= 110);
    a.ok(P.trackShare(600, 5, 240, "edit") <= 95);
    a.ok(P.trackShare(1800, 6, 400, "hypnotic") >= 120);
});

test("auto mode avoids three identical moves in a row", () => {
    const m = move({ recent: ["longBlend", "longBlend"] });
    a.notEqual(m.id, "longBlend");
});

test("long moves are skipped when the outgoing song has no room", () => {
    a.notEqual(move({ room: 30 }).id, "longBlend");
    a.equal(move({ room: 5 }).id, "cut");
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

test("next-song ranking prefers live-compatible tempo and key, spaces artists and honours taste", () => {
    const c = [{ title: "a", artist: "X", bpm: 128, key: "8A" }, { title: "b", artist: "Y", bpm: 0, key: "" }, { title: "c", artist: "Z", bpm: 140, key: "3B" },
               { title: "d", artist: "W", bpm: 126, key: "9A" }, { title: "e", artist: "V", bpm: 127, key: "8A" }];
    const rank = o => P.rankNext({ current: { bpm: 127, key: "8A", artist: "Q" }, candidates: c, progress: 0.5, shape: "flow", seed: 3, ...o }).map(r => c[r.index].title);
    a.equal(rank({})[0], "e");
    a.notEqual(rank({ recentArtists: [["v"]] })[0], "e", "just-played artist pushed back");
    a.equal(rank({}).at(-1), "c", "tempo and key clash last");
    a.equal(rank({ exclude: [4, 0] })[0], "d");
    const fav = rank({ favoriteArtists: ["Y", "Y", "Y", "Y"], exclude: [4, 0, 3] });
    a.equal(fav[0], "b", "a favourite artist with unknown tempo beats a clash");
});

test("named styles rotate their moves instead of repeating one", () => {
    const seq = (style, n = 6) => {
        const recent = [];
        for (let i = 0; i < n; i++) recent.push(move({ style, index: i, recent: [...recent] }).id);
        return recent;
    };
    const edits = seq("edit");
    for (let i = 1; i < edits.length; i++) a.notEqual(edits[i], edits[i - 1], edits.join(","));
    a.ok(new Set(edits).size >= 3, "edit uses at least three different moves: " + edits.join(","));
    const fest = seq("festival");
    for (let i = 1; i < fest.length; i++) a.notEqual(fest[i], fest[i - 1], fest.join(","));
    a.deepEqual([...new Set(seq("cut"))], ["cut"]);
    a.deepEqual([...new Set(seq("native"))], ["native"]);
});
