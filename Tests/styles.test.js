const test = require("node:test"), a = require("node:assert/strict");
const P = require("../Mac/Planner.js");

const caps = { sync: true, eq: true, step: true, loops: true, rolls: true, filter: true, fx: true, brake: true, drops: true };
const styles = ["edit", "hypnotic", "techno", "latin"];
const map = (bars = 8) => ["Intro", "Groove", "Breakdown", "Buildup", "Drop", "Chorus", "Outro"]
    .map((name, i) => ({ name, bars: [bars, 40, 8, 8, 16, 16, 16][i] }));
const song = { map: map(), bpm: 126, key: "8A", energy: 0.6 };
function plan(style, opts = {}) {
    return P.planHandoff({
        style, out: { ...song, index: 1, barsLeft: 40, ...opts.out }, in: { ...song, ...opts.in },
        recent: opts.recent || [], window: opts.window || { min: 10, target: 40, max: 48 },
        caps: { ...caps, ...opts.caps }
    });
}
const actions = (p, action, deck) => p.steps.filter(s => s.do === action && (!deck || s.deck === deck));
const first = (p, action, deck) => actions(p, action, deck)[0];

test("Live edits previews a one-bar hook twice and releases into the fifth pass", () => {
    const p = plan("edit");
    a.equal(p.id, "hookReply");
    a.equal(p.entryName, "Chorus");
    a.equal(p.keyOffset, 0);
    a.equal(first(p, "loopSet").arg, 4);
    a.equal(first(p, "play").beat, -16);
    a.deepEqual(actions(p, "xfade").map(s => [s.beat, s.arg]), [[-14, 0.5], [-12, 0], [-8, 0.5], [-6, 0]]);
    a.equal(first(p, "slam").beat, 0);
    a.equal(first(p, "loopOff").beat, 1);
    const skip = plan("edit", { recent: [p.id] });
    a.equal(skip.id, "skipBeat");
    a.deepEqual(actions(skip, "roll").map(s => [s.beat, s.arg.size]), [[-14, 4], [-9, 3], [-6, 2]]);
    a.ok(first(skip, "fxOn").beat < 0 && first(skip, "fxOff").beat > 0);
    a.equal(plan("edit", { caps: { drops: false } }).entryName, "Intro");
});

test("Hypnotic trades the motif and hats, then uses a darker filter response", () => {
    const p = plan("hypnotic");
    a.equal(p.id, "spiral");
    a.equal(p.lead, 24);
    a.deepEqual(actions(p, "eqKill", "in").map(s => s.arg), ["low", "high", "mid"]);
    a.deepEqual(actions(p, "eqRestore", "in").map(s => s.arg), ["high", "mid", "low"]);
    const shadow = plan("hypnotic", { recent: [p.id] });
    a.equal(shadow.id, "shadow");
    a.deepEqual(actions(shadow, "filterStep", "in").map(s => s.arg), [-4, 2, -1, 1, 1, 1]);
    a.ok(first(shadow, "filterReset").beat < 0);
});

test("Driving techno layers up to 32 bars, trades one kick and leaves eight bars of hats", () => {
    const p = plan("techno");
    a.equal(p.id, "rollingLock");
    a.equal(p.lead, 32);
    a.equal(p.keyOffset, 8);
    a.deepEqual(actions(p, "fade").map(s => s.arg.to), [0.28, 0.5, 0.7, 0.94]);
    a.equal(first(p, "slam").beat, 32);
    a.equal(first(p, "pause").beat, 33);
    const response = plan("techno", { recent: [p.id] });
    a.equal(response.id, "pressure");
    a.equal(response.lead, 16);
    a.equal(first(response, "roll").beat, -3);
    a.equal(first(response, "slam").beat, 16);
    const short = plan("techno", { out: { barsLeft: 14 }, window: { min: 8, max: 16, target: 14 } });
    a.equal(short.id, "pressure");
    a.equal(short.lead, 8);
    a.equal(actions(short, "loopSet").length, 0);
});

test("Latin groove keeps the exchange short, with an offbeat answer and no FX", () => {
    const p = plan("latin");
    a.equal(p.id, "latinSwing");
    a.equal(p.lead, 8);
    a.equal(first(p, "eqRestore", "in").beat, -7.5);
    a.equal(first(p, "roll").arg.beats, 1);
    a.equal(first(p, "slam").beat, 16);
    a.equal(actions(p, "fxOn").length, 0);
    a.ok(P.trackShare(1800, 6, 400, "latin") < P.trackShare(1800, 6, 400, "techno"));
});

test("layered styles decline half time, clashes, wide tempos and drift without Sync", () => {
    for (const style of ["techno", "hypnotic", "latin"]) {
        for (const opts of [{ in: { bpm: 63 } }, { in: { bpm: 150 } }, { in: { key: "2B" } },
            { in: { bpm: 125 }, caps: { sync: false } }, { in: { bpm: 0 } }]) {
            const p = plan(style, opts);
            a.equal(p.lead, 0, style + " " + p.id);
            a.equal(actions(p, "sync").length, 0);
            const fallback = P.chooseMove({ style, bpm: 126, nextBpm: opts.in.bpm ?? 126, key: "8A",
                nextKey: opts.in.key ?? "8A", caps: { ...caps, ...opts.caps }, room: 160 });
            a.equal(actions(fallback, "fade").length, 0);
        }
        a.ok(plan(style, { caps: { sync: false } }).lead > 0);
    }
});

test("new signatures respect disabled controls including short intro loop extension", () => {
    const forbidden = { loops: /^loop/, eq: /^eq/, rolls: /^roll/, filter: /^filter/, fx: /^fx/, sync: /^sync/, step: /^fade$/ };
    for (const style of [...styles, "auto", "festival"]) {
        for (const [cap, rx] of Object.entries(forbidden)) {
            for (const bars of [4, 8, 16]) {
                const p = plan(style, { in: { map: map(bars) }, caps: { [cap]: false } });
                a.ok(p.steps.every(s => !rx.test(s.do)), style + " " + p.id + " used " + cap);
            }
        }
    }
});

test("styles rotate, but keep their own moves out of Auto and Festival", () => {
    for (const style of styles) {
        const recent = [];
        for (let i = 0; i < 8; i++) recent.push(plan(style, { recent }).id);
        a.ok(new Set(recent).size >= 3, style + " " + recent);
        a.ok(recent.every((id, i) => i < 2 || id !== recent[i - 1] || id !== recent[i - 2]));
    }
    for (const style of ["auto", "festival"]) a.ok(!signatures.has(plan(style).id));
});

const signatures = new Set(["hookReply", "skipBeat", "spiral", "shadow", "pressure", "rollingLock", "latinSwing"]);
test("all new schedules fit the bar budget, leave blocking fades clear and undo each control", () => {
    const exercised = new Set();
    for (const style of styles) for (const length of [4, 7, 8, 9, 12, 16, 17, 24, 32, 48]) {
        for (const left of [6, 11, 12, 15, 19, 24, 31, 35, 40]) {
            const recent = [];
            for (let i = 0; i < 3; i++) {
                const p = plan(style, { recent, in: { map: map(length) }, out: { barsLeft: left },
                    window: { min: 4, max: left, target: left } });
                recent.push(p.id);
                if (!signatures.has(p.id)) continue;
                exercised.add(p.id);
                const desc = [p.id, length, left].join("/");
                const steps = p.steps;
                a.ok(steps[0].beat >= -4 * left && steps.at(-1).beat < 4 * p.tail, desc);
                a.equal(actions(p, "play").length, 1);
                a.equal(first(p, "play", "in").beat + 4 * p.lead, 0);
                a.equal(actions(p, "pause").length, 1);
                a.ok(first(p, "pause", "out").beat > first(p, "slam").beat);
                const eq = new Set(), filters = new Set();
                let position = 0;
                for (const [j, s] of steps.entries()) {
                    if (["fade", "roll"].includes(s.do)) a.ok(s.beat + s.arg.beats < steps[j + 1].beat, desc + " " + s.do);
                    if (s.do === "fade") { a.equal(s.arg.from, position); position = s.arg.to; }
                    if (s.do === "xfade") position = s.arg;
                    if (s.do === "slam") position = 1;
                    if (s.do === "eqKill") { a.ok(!eq.has(s.deck + s.arg)); eq.add(s.deck + s.arg); }
                    if (s.do === "eqRestore") a.ok(eq.delete(s.deck + s.arg), desc);
                    if (s.do === "filterStep") filters.add(s.deck);
                    if (s.do === "filterReset") a.ok(filters.delete(s.deck));
                    if (s.do === "pause") a.equal(position, 1);
                }
                a.equal(eq.size + filters.size, 0, desc);
                if (p.lead) {
                    const bass = actions(p, "eqRestore", "in").find(s => s.arg === "low");
                    a.equal(bass.beat, 0);
                    a.ok(actions(p, "eqKill", "out").some(s => s.arg === "low" && s.beat < bass.beat));
                }
                const loop = first(p, "loopSet");
                if (loop) {
                    const off = first(p, "loopOff", "in");
                    const start = first(p, "play").beat;
                    a.ok(loop.beat < start && off.beat > start);
                    const repeats = Math.floor((off.beat - start) / loop.arg);
                    a.equal(-start - repeats * loop.arg, p.keyOffset * 4, desc);
                } else a.equal(p.lead, p.keyOffset);
            }
        }
    }
    a.deepEqual(exercised, signatures);
});

test("genre is a preference within the selected playlist, with live tempo and key protection", () => {
    const genres = ["UK Garage", "Minimal", "Techno", "Afro House"];
    const candidates = genres.map((genre, i) => ({ genre, title: "Track " + i, artist: "Artist " + i, bpm: 126, key: "8A", energy: 6 }));
    for (const [i, style] of styles.entries()) {
        const next = P.rankNext({ current: song, candidates, style, shape: "flow", seed: 9 });
        a.equal(next[0].index, i, style);
        a.equal(next.length, candidates.length);
        a.equal(P.planSet(candidates, [], 1, "flow", 9, style).order[0], i);
    }
    a.ok(P.auditionReason("techno", 126, 132, "8A", "8A"));
    a.equal(P.auditionReason("hypnotic", 126, 132, "8A", "8A"), "");
    a.ok(P.auditionReason("techno", 126, 63, "8A", "8A"));
    a.ok(P.auditionReason("latin", 126, 126, "8A", "2B"));
    a.equal(P.auditionReason("edit", 126, 90, "8A", "2B"), "");
    a.equal(P.auditionReason("techno", 126, 127, "", ""), "");
});
