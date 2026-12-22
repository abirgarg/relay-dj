"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const phrase = require("../Mac/techniques/phrase");

const map = (...pairs) => pairs.map(([name, bars]) => ({ name, bars }));
function context() {
    return {
        out: {
            map: map(["Trim", 3], ["Groove", 32], ["Buildup", 16], ["Drop", 32], ["Outro", 8]),
            index: 1, barsLeft: 24.25, bpm: 144
        },
        in: { map: map(["Trim", 1], ["Groove", 16], ["Drop", 32], ["Outro", 8]) },
        window: { min: 6, target: 40, max: 52 }, caps: { loops: true, drops: true }
    };
}

test("phrase pairs a build and drop on two musical downbeats, excluding leading trims", () => {
    const ctx = context(), before = JSON.stringify(ctx);
    const p = phrase.alignEntry(ctx);
    assert.equal(p.boundary, 2);
    assert.equal(p.entry, 1);
    assert.equal(p.landing, 2);
    assert.equal(p.outBar, 48);
    assert.equal(p.inBar, 16);
    assert.equal(p.bars, 40.25);
    assert.equal(p.lead, 16);
    assert.equal(p.keyOffset, 16);
    assert.equal(JSON.stringify(ctx), before);
    assert.equal(globalThis.RelayTechniques.phrase, phrase);
});

test("every available layer is a whole 8, 16 or 32 bars on each deck", () => {
    const ctx = context();
    ctx.in.map = map(["Intro", 32], ["Drop", 32]);
    const plans = phrase.candidates(ctx);
    assert.deepEqual(new Set(plans.map(p => p.lead)), new Set([8, 16, 32]));
    for (const p of plans) {
        assert.equal((p.outBar - p.lead) % 8, 0);
        assert.equal((p.inBar - p.keyOffset) % 8, 0);
        assert.equal(p.inBar % 8, 0);
        assert.equal(p.outBar % 8, 0);
        assert.ok(p.bars >= p.lead + 3);
    }
    for (const lead of [0, 1, 4, 7, 12, 24, 32.5, NaN]) assert.equal(phrase.alignEntry(ctx, { lead }), null);
});

test("known tempo mismatches cannot be rescued by a phrase or drop match", () => {
    const ctx = context();
    for (const ratio of [0.5, 0.94, 1.07, 2]) {
        ctx.in.bpm = ctx.out.bpm * ratio;
        assert.deepEqual(phrase.candidates(ctx), []);
        assert.equal(phrase.alignEntry(ctx, { dropCut: true }), null);
    }
    ctx.in.bpm = ctx.out.bpm * 1.02;
    assert.ok(phrase.alignEntry(ctx));
});

test("pre-roll, cue delay, target window and tail each reserve actual runway", () => {
    const ctx = context(), opts = { boundary: 1, entry: 1, lead: 16, prepBars: 3, preRollBeats: 16 };
    assert.ok(phrase.alignEntry(ctx, { ...opts, delaySeconds: 2 }));
    assert.equal(phrase.alignEntry(ctx, { ...opts, delaySeconds: 2.1 }), null);
    assert.equal(phrase.alignEntry(ctx, { ...opts, tail: 37 }), null);
    ctx.window.max = 24;
    assert.equal(phrase.alignEntry(ctx, opts), null);
    ctx.window = { min: 100, max: 130 };
    assert.deepEqual(phrase.candidates(ctx), []);
});

test("explicit drop cuts require a known drop cue and a build or peak exit", () => {
    const ctx = context(), opts = { dropCut: true };
    const p = phrase.alignEntry(ctx, opts);
    assert.equal(p.entry, 2);
    assert.equal(p.lead, 0);
    assert.equal(p.boundary, 2);
    assert.equal(phrase.alignEntry(ctx, { ...opts, boundary: 1 }), null);
    for (const label of ["Break / Drop", "Hook", "Dropout", "", "Pre-Drop"]) {
        ctx.in.map[2].name = label;
        assert.equal(phrase.alignEntry(ctx, opts), null, label);
    }
    ctx.in.map[2].name = "Drop 2";
    ctx.caps.drops = false;
    assert.equal(phrase.alignEntry(ctx, opts), null);
});

test("repeated labels stay distinct and unknown lengths cannot move downstream cues", () => {
    const ctx = context();
    ctx.in.map = map(["Groove", 8], ["Groove", 8], ["Drop", 16]);
    const opts = { entry: 1, lead: 8 };
    assert.equal(phrase.alignEntry(ctx, opts).inBar, 16);
    // A short first section moves the later ones, and they stay phrase lines.
    ctx.in.map[0].bars = 5;
    assert.equal(phrase.alignEntry(ctx, opts).inBar, 13);
    for (const bars of [0, -1, 7.95, undefined, Infinity, "8"]) {
        ctx.in.map[0].bars = bars;
        assert.equal(phrase.alignEntry(ctx, opts), null);
    }
    ctx.out.index = -1;
    assert.deepEqual(phrase.candidates(ctx), []);
    assert.equal(phrase.alignEntry({}), null);
});

test("looped lead counts only bars traversed, and respects permissions and whole passes", () => {
    const ctx = context(), opts = { lead: 32, entry: 1, loop: { bars: 8, passes: 3 } };
    const p = phrase.alignEntry(ctx, opts);
    assert.equal(p.lead, 32);
    assert.equal(p.inBar, 16);
    assert.equal(p.keyOffset, 16);
    for (const loop of [{ bars: 2, passes: 9 }, { bars: 8, passes: 1.5 }, { bars: 16, passes: 3 }])
        assert.equal(phrase.alignEntry(ctx, { ...opts, loop }), null);
    ctx.caps.loops = false;
    assert.equal(phrase.alignEntry(ctx, opts), null);
});

test("phrase check is read-only, has no send-ahead and stays on the quarter-beat grid", () => {
    assert.deepEqual(phrase.check().map(s => [s.do, s.deck, s.beat, s.lead]), [["phrase.check", "mix", -4, 0]]);
    assert.equal(phrase.check({ at: -8.25 })[0].beat, -8.25);
    assert.deepEqual(phrase.check({ at: 1.2 }), []);
});

test("a section starts a phrase whatever its bar number, and phrases count from there", () => {
    const list = phrase.sections(map(["Trim", 2], ["Groove", 18], ["Buildup", 16], ["Drop", 25], ["Outro", 0], ["Drop", 8]));
    const lines = unit => [...Array(70).keys()].filter(bar => phrase.isLine(list, bar, unit));
    // Groove 0–18, Buildup 18–34, Drop 34–59. Nothing beyond the bad length.
    assert.deepEqual(lines(), [0, 8, 16, 18, 26, 34, 42, 50, 58, 59]);
    assert.deepEqual(lines(16), [0, 16, 18, 34, 50, 59]);
    for (const bar of [-8, 0.5, NaN, undefined]) assert.equal(phrase.isLine(list, bar), false);
    assert.equal(phrase.isLine([], 0), false);
});

// Lengths as djay reports them: only 9 of 40 measured sections start on a
// multiple of eight bars.
const real = () => ({
    style: "techno", caps: { drops: true, loops: true }, window: { min: 10, target: 40, max: 90 },
    out: { map: map(["Intro", 16], ["Groove", 18], ["Buildup", 16], ["Drop", 25], ["Breakdown", 11], ["Buildup", 33], ["Drop", 17], ["Outro", 17]),
        index: 1, barsLeft: 10, bpm: 140 },
    in: { map: map(["Intro", 17], ["Groove", 18], ["Break", 6], ["Buildup", 16], ["Drop", 25], ["Outro", 17]), bpm: 141 }
});

test("odd section lengths still give drop landings, and changes that miss the other song cost points", () => {
    const plans = phrase.candidates(real());
    assert.ok(plans.length >= 12);
    const drop = plans.find(p => p.exitFrom === "Buildup" && real().in.map[p.landing]?.name === "Drop");
    assert.ok(drop && drop.outBar === 50 && drop.inBar === 57);
    const clean = plans.filter(p => p.clashes === 0), rough = plans.filter(p => p.clashes > 0);
    assert.ok(clean.length && rough.length);
    assert.ok(Math.max(...rough.map(p => p.confidence)) < 1 && clean.some(p => p.confidence === 1));
    const move = p => [{ beat: -4 * p.lead, do: "play", deck: "in" }, { beat: 0, do: "eq.swap", deck: "mix" },
        { beat: 16, do: "xf.ramp", deck: "mix", arg: { to: 1, beats: 16 } }, { beat: 33, do: "pause", deck: "out" }];
    for (const p of plans) assert.deepEqual(phrase.phraseViolations(move(p), { ...real(), ...p }), [], JSON.stringify(p));
});

test("a run-up starts whole phrases before the song's own drop, only where djay can be parked there", () => {
    const early = ctx => phrase.candidates(ctx).filter(p => p.entryOffset);
    assert.deepEqual(early(real()), []);
    const ctx = real();
    ctx.caps.earlyCue = true;
    const plans = early(ctx);
    assert.ok(plans.length >= 6);
    for (const p of plans) {
        const target = ctx.in.map[p.entry];
        assert.ok(["Drop", "Groove"].includes(target.name));
        assert.deepEqual([p.entryOffset, p.keyOffset, p.landing], [-p.lead, 0, p.entry]);
        assert.equal(p.entryBar + p.lead, p.inBar);
        assert.ok(p.entryBar > 0 && p.bars >= p.lead + 7);
        const move = [{ beat: -4 * p.lead, do: "play", deck: "in" }, { beat: 0, do: "eq.swap", deck: "mix" },
            { beat: 16, do: "xf.ramp", deck: "mix", arg: { to: 1, beats: 16 } }, { beat: 33, do: "pause", deck: "out" }];
        const broken = change => phrase.phraseViolations(move, { ...ctx, ...p, ...change }).some(v => v.rule === "phrase");
        assert.equal(broken({}), false);
        for (const change of [{ entryOffset: -p.lead + 1 }, { entryOffset: p.lead }, { entryOffset: 0 }, { entryBar: p.entryBar + 1 }, { keyOffset: 8 }])
            assert.ok(broken(change), JSON.stringify(change));
    }
    // The song's own 16-bar build is the better way in. Where the build has an
    // odd length, only a run-up lands the drop on the change.
    const best = phrase.candidates(ctx)[0];
    assert.deepEqual([best.exitFrom, ctx.in.map[best.landing].name, best.entryOffset], ["Buildup", "Drop", 0]);
    ctx.in.map[3].bars = 13;
    const odd = phrase.candidates(ctx)[0];
    assert.deepEqual([odd.exitFrom, ctx.in.map[odd.landing].name], ["Buildup", "Drop"]);
    assert.ok(odd.entryOffset < 0);
    ctx.caps.earlyCue = false;
    assert.ok(phrase.candidates(ctx).every(p => ctx.in.map[p.landing]?.name !== "Drop"));
    ctx.caps.earlyCue = true;
    // djay jumps back 128 beats at most, so never 64 bars.
    const long = { ...ctx, style: "hypnotic", window: { min: 10, target: 90, max: 100 }, in: { ...ctx.in, map: map(["Intro", 16], ["Groove", 64], ["Buildup", 8], ["Drop", 40], ["Outro", 16]) } };
    assert.ok(phrase.candidates(long).some(p => p.lead === 64));
    assert.ok(early(long).length && early(long).every(p => p.lead <= 32));
    // Never for a drop cut, a loop, an intro, or a cue where a section starts anyway.
    assert.ok(phrase.candidates(ctx, { dropCut: true }).every(p => !p.entryOffset));
    assert.ok(phrase.candidates(ctx, { loop: { bars: 8, passes: 2 }, lead: 16 }).every(p => !p.entryOffset));
    ctx.in.map = map(["Intro", 16], ["Buildup", 16], ["Drop", 40]);
    assert.ok(early(ctx).every(p => p.lead === 8));
});

test("an adopted partial section uses the observed boundary as phrase origin", () => {
    const ctx = context();
    ctx.out = { map: map(["Groove", 5], ["Buildup", 16], ["Drop", 32]), index: 0,
        barsLeft: 4.25, bpm: 144, partial: true, originBar: 5 };
    const pair = phrase.alignEntry(ctx, { entry: 1, lead: 16 });
    assert.equal(pair.outBar, 21);
    assert.equal(pair.inBar, 16);
    assert.equal(pair.startBeat, -64);
    assert.equal(pair.bars, 20.25);
    assert.equal(pair.offsetBars, -5);
    const list = phrase.sections(ctx.out.map);
    assert.deepEqual([...Array(54).keys()].filter(bar => phrase.isLine(list, bar)), [0, 5, 13, 21, 29, 37, 45, 53]);
    assert.deepEqual(phrase.phraseViolations(phrase.layer({ ...pair, caps: { quantize: true } }), { ...ctx, ...pair }), []);
    ctx.out.provisional = true;
    assert.equal(phrase.alignEntry(ctx), null);
    ctx.out.provisional = false;
    ctx.out.originBar = 4;
    assert.equal(phrase.alignEntry(ctx), null);
});

test("style scores, loop releases and uncertainty respect the phrase grid", () => {
    assert.equal(phrase.phraseRules("Hypnotic").preferred, 32);
    assert.equal(phrase.phraseRules("festival").preferred, 8);
    const ctx = context();
    assert.equal(phrase.alignEntry(ctx, { lead: 32, loop: { bars: 4, passes: 5 } }), null);
    assert.equal(phrase.alignEntry(ctx, { gridErrorMs: 220 }), null);
    const best = phrase.alignEntry(ctx);
    assert.ok(best.confidence > phrase.alignEntry(ctx, { gridErrorMs: 50 }).confidence);
    ctx.out.map = map(["Groove", 32], ["Groove", 29], ["Build", 3], ["Drop", 16]);
    ctx.out.index = 0;
    ctx.window.max = 64;
    // The build starts three bars before the change: a flaw, not a refusal.
    const rough = phrase.alignEntry(ctx, { boundary: 2, lead: 16 });
    ctx.out.map = map(["Groove", 32], ["Groove", 24], ["Build", 8], ["Drop", 16]);
    const clean = phrase.alignEntry(ctx, { boundary: 2, lead: 16 });
    assert.deepEqual([rough.clashes, clean.clashes], [1, 0]);
    assert.ok(rough.score < clean.score && rough.confidence < clean.confidence);
});

test("signed phase offset preserves a whole beat slip and rejects unknown clocks", () => {
    assert.equal(phrase.phaseOffset({ outBar: 17, inBar: 8.75, bpm: 120 }), 500);
    assert.equal(phrase.phaseOffset({ outBar: 8.75, inBar: 17, bpm: 120 }), -500);
    assert.equal(phrase.phaseOffset({ outBar: 8.5, inBar: 17, bpm: 120 }), 1000);
    assert.equal(phrase.phaseOffset({ outBar: 17, inBar: 8.5, bpm: 120 }), -1000);
    assert.equal(phrase.phaseOffset({ outBar: 16, inBar: 32, bpm: 150 }), 0);
    for (const bpm of [0, undefined, Infinity, "120"]) assert.equal(phrase.phaseOffset({ outBar: 0, inBar: 0, bpm }), null);
    assert.equal(phrase.phaseOffset({ outBar: NaN, inBar: 0, bpm: 120 }), null);
});

test("layer only uses early Play with verified Beat Quantize and separate cue capability", () => {
    for (const quantize of [false, 1, null, undefined]) {
        const caps = { quantize, quantizeCues: true };
        assert.deepEqual(phrase.quantizePolicy(caps), { beat: false, cues: false, playLead: null });
        assert.deepEqual(phrase.layer({ lead: 8, caps }), []);
    }
    const caps = { quantize: true };
    assert.equal(phrase.quantizePolicy(caps).cues, false);
    assert.equal(phrase.quantizePolicy({ ...caps, quantizeCues: true }).cues, true);
    assert.deepEqual(phrase.layer({ lead: 8, caps }).map(s => [s.do, s.deck, s.beat, s.lead]), [["play", "in", -32, 0.3]]);
    assert.deepEqual(phrase.layer({ lead: 4, caps }), []);
});

test("phrase validator checks step grid, mapped cues, both layer boundaries and earlier mutes", () => {
    const ctx = context(), pair = phrase.alignEntry(ctx);
    const move = [{ beat: -64, do: "play", deck: "in" }, { beat: 0, do: "eq.swap", deck: "mix" },
        { beat: 0, do: "xf.ramp", deck: "mix", arg: { to: 1, beats: 32 } }, { beat: 33, do: "pause", deck: "out" }];
    const rules = (steps, opts = {}) => phrase.phraseViolations(steps, opts).map(v => v.rule);
    assert.deepEqual(rules(move, { ...ctx, ...pair }), []);
    for (const change of [{ outBar: 40 }, { inBar: 8 }, { entryBar: 3 }, { entry: -1 }, { boundary: 0 }, { keyOffset: 9 }])
        assert.ok(rules(move, { ...ctx, ...pair, ...change }).includes("phrase"));
    assert.ok(rules([{ beat: 1.1 }]).includes("grid"));
    assert.ok(rules([{ beat: -34, layer: true }]).includes("bar"));
    assert.ok(rules([{ beat: 4, do: "eq.swap" }]).includes("keyMoment"));
    assert.ok(rules([{ ...move[0], beat: -12 }]).includes("overlap"));
    assert.ok(rules([move[0], { ...move[2], arg: { to: 1, beats: 12 } }, move[3]]).includes("overlap"));
    const drop = [{ beat: 0, do: "play", deck: "in" }, { beat: 0, do: "xf.slam", deck: "mix" }];
    assert.ok(rules(drop).includes("overlap"));
    assert.deepEqual(rules(drop, { designedDrop: true }), []);
    const cut = phrase.alignEntry(ctx, { dropCut: true });
    assert.deepEqual(rules(drop, { ...ctx, ...cut }), []);
    assert.ok(rules(drop, { ...ctx, ...cut, entry: 1, entryBar: 0, inBar: 0 }).includes("phrase"));
    ctx.caps.quantize = false;
    assert.equal(phrase.alignEntry(ctx), null);
    assert.ok(rules([{ ...move[0], beat: -8 }, drop[1]], { designedDrop: true }).includes("overlap"));
});

// Exercise the production Swift estimator directly with a virtual clock.
// No app, deck, wall-clock sleeps or audio input are involved.
test("BarGrid fits delayed countdowns, rejects stale fits and bounds drift decisions", {
    skip: process.platform !== "darwin" && "macOS Swift simulation"
}, () => {
    const fs = require("node:fs"), path = require("node:path");
    const { execFileSync } = require("node:child_process");
    const dir = fs.mkdtempSync(path.join(require("node:os").tmpdir(), "relay-phrase-"));
    try {
        const main = path.join(dir, "main.swift"), exe = path.join(dir, "grid");
        fs.writeFileSync(main, String.raw`
import Foundation
let origin = ContinuousClock.now
let now = origin.advanced(by: .seconds(61))
func simulate(_ bpm: Double, offset: Double, error: Double = 0, dropped: Bool = false,
              delay: Double = 0.155, rounding: Double = 0) -> BarGrid {
    let period = 240 / bpm
    var grid = BarGrid(anchor: origin.advanced(by: .seconds(offset + error)), bar: 0, period: 240 / (bpm + rounding))
    for i in 0...6100 {
        let t = Double(i) / 100
        if dropped && (i % 1235 < 55 || i > 4100 && i < 4600) { continue }
        let sec = Int(t), settled = floor(t - delay)
        let count = 16 - ((Int(floor((settled - offset) / period)) + 16) % 16)
        let value = String(format:"−%02d:%02d", (240-sec) / 60, (240-sec) % 60)
        let shift = grid.sample(clock: value, count: count, at: origin.advanced(by: .seconds(t)))
        precondition(abs(shift) <= 0.025001)
    }
    return grid
}
for bpm in [123.4, 128, 132, 145] {
    for error in [-0.45, 0.45] {
        let g = simulate(bpm, offset: 0.165, error: error, dropped: true, rounding: -0.05)
        precondition(abs(g.bar(at: now) * 240 / bpm - (61 - 0.165)) < 0.050)
        precondition(g.corrections > 0 && g.observations <= 48)
    }
}
// Flow observed only the last seven bars of the opening section.
// The initial reading can be almost a full display second old.
func adopted(_ bpm: Double, start: Double, known: Bool = true, delay: Double = 0.155) -> BarGrid {
    let period = 240 / bpm
    var g = BarGrid(anchor: origin, bar: 0.5, period: period, provisional: true)
    for i in 0...6100 {
        let time = Double(i) / 100
        let whole = Int(floor(start + floor(time - delay) / period))
        let end = whole < 7 ? 7 : 7 + 16 * ((whole - 7) / 16 + 1)
        let at = origin.advanced(by: .seconds(time))
        let shift = g.sample(clock: String(Int(time)), count: end - whole, at: at,
                             sectionEnd: known ? Double(end) : nil)
        if g.corrections > 1 { precondition(abs(shift) <= 0.025001) }
    }
    return g
}
for bpm in [128.0, 132.0, 145.0] {
    for start in [0.03, 0.95, 1.20] {
        let g = adopted(bpm, start: start)
        precondition(!g.provisional && abs(g.bar(at: now) - (start + 61 * bpm / 240)) < 0.05)
    }
}
for g in [adopted(120, start: 0.3), adopted(132, start: 0.25, known: false),
          adopted(132, start: 0.25, delay: 0.4)] {
    precondition(g.provisional && g.corrections == 0 && g.confidence(at: now) == 0)
}
var left = simulate(121, offset: 0.165)
let right = simulate(121, offset: 0.250)
let drift = left.drift(to: right, at: now)!
precondition(drift.canCorrect && abs(drift.offsetMs - 85) < 1)
precondition(right.drift(to: left, at: now)!.offsetMs < 0)
precondition(left.phaseOffset(to: right, at: now) == drift.offsetMs)
var missing = left
let later = now.advanced(by: .milliseconds(10))
missing.sample(clock: "-02:59", count: nil, at: later)
precondition(missing.phaseOffset(to: right, at: later) == nil)
precondition(!left.drift(to: left, at: now)!.canCorrect)
precondition(left.drift(to: right, at: now.advanced(by: .seconds(2))) == nil)
let alias = simulate(120, offset: 0.165, error: 0.2)
precondition(alias.corrections == 0 && alias.confidence(at: now) == 0)
let late = simulate(132, offset: 0.2, delay: 0.4)
precondition(late.corrections == 0 && late.confidence(at: now) == 0)
let pivot = left.bar(at: now)
left.retime(1.8, at: now)
precondition(left.bar(at: now) == pivot)
precondition(abs(left.bar(at: left.time(ofBar: pivot + 8)) - pivot - 8) < 1e-9)
precondition(!left.drift(to: right, at: now)!.canCorrect)
let seek = now.advanced(by: .milliseconds(10))
left.sample(clock: "-00:17", count: 7, at: seek)
precondition(left.observations == 0 && left.drift(to: right, at: seek) == nil)
`);
        execFileSync("swiftc", [path.resolve(__dirname, "../Mac/BarGrid.swift"), main, "-o", exe], { cwd: dir });
        execFileSync(exe, [], { cwd: dir });
    } finally {
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

test("Swift Quantize policy verifies pairs, rolls back partial work and stops on lost control", {
    skip: process.platform !== "darwin" && "macOS Swift simulation"
}, () => {
    const fs = require("node:fs"), path = require("node:path");
    const { execFileSync } = require("node:child_process");
    const dir = fs.mkdtempSync(path.join(require("node:os").tmpdir(), "relay-quantize-"));
    try {
        const main = path.join(dir, "main.swift"), exe = path.join(dir, "quantize");
        // Use the production methods against an in-memory menu and a guard
        // that can withdraw control. No Accessibility or AppKit linkage.
        const source = fs.readFileSync(path.resolve(__dirname, "../Mac/Aspects/Phrase.swift"), "utf8");
        const end = source.indexOf("    func barPeriod(");
        assert.ok(end > 0);
        fs.writeFileSync(main, source.slice(0, end) + "}\n" + String.raw`
final class Engine {
    var phraseState = PhraseState()
    var flowState = Flow()
    var initialQuantize: [Bool?] = [nil, nil]
    var caps = [String: Bool]()
    var evidence: Evidence? = Evidence()
    var link: Link? = Link()
    var djay: Menu? = Menu()
}
struct Flow { var hasControl = true }
struct Evidence {
    var extra = [String: Any]()
    func feature(_ name: String, _ deck: Int, _ message: String) {}
}
struct Link {
    var cancelled = false
    func ensureControl() throws { if cancelled { throw CancellationError() } }
    func wait(_ t: Double) async throws {}
}
final class Menu {
    var marks: [Bool?] = [false, true]
    var beat = ["Beat", "Beat"]
    var cue = [true, true]
    var writes = [Int]()
    var refuse: Int?
    func deckName(_ name: String, _ deck: Int) -> String { String(deck) }
    func value(_ name: String) -> String? { beat[Int(name)!] }
    func toggleState(_ name: String, _ deck: Int) -> Bool? { cue[deck] }
    func index(_ path: [String]) -> Int {
        precondition(path == ["Deck 1", "Quantize"] || path == ["Deck 2", "Quantize"])
        return path.first == "Deck 1" ? 0 : 1
    }
    func menuChecked(_ path: [String]) -> Bool? { marks[index(path)] }
    func menu(_ path: [String]) throws {
        let deck = index(path)
        precondition(marks[deck] != nil)
        if refuse == deck { throw CancellationError() }
        writes.append(deck)
        marks[deck]!.toggle()
    }
}
let e = Engine()
let menu = e.djay!
menu.marks = [false, nil]
await e.quantizeOn()
precondition(menu.writes.isEmpty && e.caps["quantize"] == false)
menu.marks = [false, false]
menu.beat[1] = "Bar"
await e.quantizeOn()
precondition(menu.writes.isEmpty && e.caps["quantize"] == false)
menu.beat[1] = "Beat"
menu.refuse = 1
await e.quantizeOn()
precondition(menu.writes == [0, 0] && menu.marks == [false, false] && e.phraseState.changed.isEmpty)
menu.writes = []
menu.refuse = nil
menu.marks = [true, false]
menu.cue[0] = false
await e.quantizeOn()
await e.quantizeOn()
precondition(menu.writes == [1] && e.caps["quantize"] == true && e.caps["quantizeCues"] == false)
menu.cue[0] = true
precondition(e.quantizeReady() && e.caps["quantizeCues"] == true)
e.flowState.hasControl = false
await e.restoreQuantize()
precondition(menu.writes == [1] && e.phraseState.changed == [1])
e.flowState.hasControl = true
menu.marks[1] = nil
await e.restoreQuantize()
precondition(menu.writes == [1] && (e.evidence?.extra["quantizeRestorePending"] as? [Int]) == [2])
menu.marks[1] = true
await e.restoreQuantize()
await e.restoreQuantize()
precondition(menu.writes == [1, 1] && menu.marks == [true, false] && e.phraseState.changed.isEmpty)
`);
        execFileSync("swiftc", [main, "-o", exe], { cwd: dir });
        execFileSync(exe, [], { cwd: dir });
    } finally {
        fs.rmSync(dir, { recursive: true, force: true });
    }
});
