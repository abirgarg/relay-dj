"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs"), os = require("node:os"), path = require("node:path");
const { execFileSync } = require("node:child_process");
const L = require("../Mac/techniques/loops");
const runway = { intoDrop: true, outEndBeat: 96 };
const rules = (steps, ctx) => L.loopViolations(steps, ctx).map(v => v.rule);
const step = (beat, action, arg, deck = "out") => ({ beat, do: action, deck, arg });
const intro = bars => {
    const playAt = -8 * bars;
    return [...L.introExtension({ bars, playAt }), step(playAt, "play", null, "in")].sort((a,b) => a.beat - b.beat);
};
const outro = bars => L.outroHold({ bars, at: -8 * bars });

test("intro extensions start with Play, holds start at engage and both exit on the phrase", () => {
    assert.equal(require("../Mac/techniques").loops, L);
    for (const bars of [4, 8, 16]) {
        for (const steps of [intro(bars), outro(bars)]) {
            const copy = JSON.stringify(steps);
            assert.deepEqual(L.loopViolations(steps.slice().reverse()), []);
            assert.equal(JSON.stringify(steps), copy);
            const release = steps.at(-1);
            assert.equal(steps[0].arg.beats, 4 * bars);
            assert.equal(release.beat, -4);
            assert.deepEqual(release.arg, { at: 0, beats: 4 * bars });
            assert.equal(steps[1].deck === "out" ? steps[1].beat : steps[2].beat, -8 * bars);
        }
    }
    assert.deepEqual(rules(L.introExtension({ deck: "out", paused: false, at: -32 })), []);
    assert.deepEqual(L.recipes.introLoop({ playAt: -32, loop: null }), []);
});

test("builders refuse partial passes, off-phrase exits, malformed lengths and impossible decks", () => {
    for (const bars of [1, 2, 3, 32, NaN]) {
        assert.throws(() => intro(bars), RangeError);
        assert.throws(() => outro(bars), RangeError);
    }
    for (const opt of [{ at: -36 }, { at: -32, bars: 4, releaseAt: 16 }, { at: -64, deck: "mix" }])
        assert.throws(() => L.outroHold(opt), RangeError);
    for (const opt of [{ start: -12 }, { start: -16, at: 16 }, { beats: 0.5 }, { beats: 128 }])
        assert.throws(() => L.loopReleaseOn({ start: -32, at: 0, beats: 16, ...opt }), RangeError);
});

test("a real drop and more than 16 bars of confirmed runway are both necessary", () => {
    const build = L.buildIntoDrop({ ...runway, halvings: 2 });
    assert.deepEqual(build.map(s => s.beat), [-20, -16, -8, -4, -0.5]);
    assert.equal(build.at(-1).arg.beats, 1);
    assert.deepEqual(rules(build, runway), []);
    for (const ctx of [{}, { outEndBeat: 96 }, ...[undefined, null, NaN, Infinity, 0, 64].map(outEndBeat => ({ intoDrop: true, outEndBeat }))]) {
        assert.deepEqual(L.recipes.loopBuild(ctx), []);
        assert.ok(rules(build, ctx).includes("endBuild"));
    }
    for (const opts of [{ halvings: 3 }, { from: 2, halvings: 2 }, { halvings: -1 }, { drop: 4 }])
        assert.throws(() => L.buildIntoDrop({ ...runway, ...opts }), RangeError);
    for (const from of [2, 4]) for (let halvings = 0; halvings <= Math.log2(from); halvings++)
        assert.deepEqual(rules(L.buildIntoDrop({ ...runway, from, halvings }), runway), []);
});

test("classic and namespaced steps reject the old 4 to half-beat ending", () => {
    const old = [step(-16, "loopSet", 4), ...[-8, -4, -2].map(t => step(t, "loopHalf")), step(0.5, "loopOff")];
    for (const rule of ["halfBeat", "endBuild", "buildHalvings", "offBar"]) assert.ok(rules(old).includes(rule));
    const build = L.buildIntoDrop({ ...runway, halvings: 2 });
    assert.ok(rules([...build, step(-2, "loop.halve")], runway).includes("halfBeat"));
    assert.ok(rules([...build, step(-15, "loop.halve")], runway).includes("offBar"));
    assert.ok(rules([step(-4, "loopHalf")]).includes("halveNoLoop"));
    assert.ok(rules([step(-4, "loopOff")]).includes("releaseNoLoop"));
    assert.ok(rules([step(-8, "loop", 0.5)]).includes("halfBeat"));
});

test("validate actual transport, preset and pass count, including early stop and legacy releases", () => {
    const [prep, start, play, release] = intro(4);
    for (const [rule, steps] of [
        ["noPrep", [start, play, release]],
        ["paused", [prep, start, release]],
        ["leftLooping", [prep, start, play]],
        ["passes", [prep, start, { ...play, beat: -16 }, release]],
        ["earlyStop", [...intro(4), step(-1, "pause", null, "in")]],
        ["releaseMismatch", [prep, start, play, { ...release, beat: -6 }]],
        ["offBar", [step(-32, "loopSet", 16), step(-16, "loopOff")]],
        ["offBar", [step(-32, "loopSet", 16), step(-20, "loopOff")]],
        ["doubleEngage", [...outro(4), step(-10, "loopSet", 16)]],
        ["unknownLoop", [step(-4, "loop.what")]],
        ["buildFrom", [step(-8, "loop.build"), step(-2, "loop.release")]],
        ["grid", [step(NaN, "roll")]],
        ["deck", [step(-4, "loopOff", null, "mix")]]
    ]) assert.ok(rules(steps).includes(rule), rule);
    assert.deepEqual(rules([step(-32, "loopSet", 16), step(-4, "loopOff")]), []);
});

test("fills use whole 1/4, 1/2 or 1-beat cycles, at most one beat ending on the phrase", () => {
    for (const size of [3, 4, 5]) for (const beats of [1, 2 ** (size - 5)]) {
        const fill = L.phraseFill({ end: -32, size, beats });
        assert.deepEqual(rules(fill), []);
        assert.equal(fill[0].beat, -32 - beats);
    }
    for (const opts of [{ beats: 2 }, { beats: 0 }, { size: 2 }, { size: 6 }, { end: 4 }, { beats: 0.25, size: 4 }])
        assert.throws(() => L.phraseFill(opts), RangeError);
    const fill = L.recipes.rollCut();
    assert.ok(rules([...fill, ...fill]).includes("fillCascade"));
    assert.ok(rules([...fill, step(-0.5, "eq.swap")]).includes("fillCut"));
    assert.ok(rules([...fill, ...outro(4)]).includes("fillOnLoop"));
    assert.ok(rules([step(-2, "roll", { beats: 2 })]).includes("rollLong"));
    assert.ok(rules([step(-1, "roll", { beats: 1, size: 2 })]).includes("rollStutter"));
    assert.ok(rules([step(-5, "roll", { beats: 1 })]).includes("fillBar"));
});

// Compile the production loop implementation and MoveStep parser against
// in-memory deck controls. No application, keyboard or AX connection exists.
test("Swift executes the generated steps safely in both directions", { skip: process.platform !== "darwin" }, () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "relay-loops-"));
    try {
        const swift = path.join(tmp, "Simulation.swift");
        const exe = path.join(tmp, "simulate");
        fs.writeFileSync(swift, simulator);
        const cache = process.env.SWIFT_MODULECACHE_PATH || path.join(tmp, "modules");
        execFileSync("xcrun", ["--sdk", "macosx", "swiftc", "-swift-version", "5", "-parse-as-library",
            "-module-cache-path", cache, "Mac/MoveRunner.swift", "Mac/Aspects/Loops.swift", swift, "-o", exe],
            { cwd: path.join(__dirname, ".."), stdio: "inherit" });
        const plans = [intro(4), intro(8), intro(16), outro(4), outro(8), outro(16),
            L.buildIntoDrop({ ...runway, halvings: 2 }), L.phraseFill()];
        execFileSync(exe, [], { input: JSON.stringify(plans), stdio: ["pipe", "inherit", "inherit"] });
    } finally { fs.rmSync(tmp, { recursive: true, force: true }); }
});

const simulator = String.raw`
import Foundation

struct BridgeIssue: Error { init(_ s: String) {} }
enum Band: String { case low, mid, high }
enum Parse { static func beats(_ title: String?) -> Double? { title.flatMap(Double.init) } }
struct StepContext { let from, to, deck: Int; let beat: Double; let holdLimit: Double? }
struct Deck { var playing = false, playKnown = true; var remaining: Double? = 100
              var tempo: Double? = 120, bpm: Double? = 120 }
enum Key { case loopRoll(Int, Int) }
final class Controls {
    var delayed = false, pending: String?
    var delayedWaits = 0
    var afterToggleRead: (() -> Void)?
    var active = [false, false], sizes = [0.25, 8.0], decks = [Deck(), Deck()]
    var presses = [String](), holds = [Double](), unknown = false, stuck = false
    func deckName(_ name: String, _ d: Int) -> String { name + String(d) }
    func title(_ name: String) -> String? { String(sizes[Int(String(name.last!))!]) }
    func toggleState(_ name: String, _ d: Int) -> Bool? {
        defer { afterToggleRead?(); afterToggleRead = nil }
        return unknown ? nil : active[d]
    }
    func read(_ d: Int) -> Deck { decks[d] }
    func press(_ name: String) throws {
        presses.append(name)
        if stuck { return }
        if delayed {
            precondition(pending == nil)
            pending = name
        } else { apply(name) }
    }
    func apply(_ name: String) {
        let d = Int(String(name.last!))!
        switch name.dropLast() {
        case "Loop": active[d].toggle()
        case "Loop Half": sizes[d] /= 2
        case "Loop Double": sizes[d] *= 2
        default: fatalError("unexpected control")
        }
    }
    func hold(_ key: Key, seconds: Double) async throws { holds.append(seconds) }
    func wait(_ seconds: Double) async throws {
        if delayedWaits > 0 { delayedWaits -= 1; return }
        if let name = pending { apply(name); pending = nil }
    }
    func feature(_ control: String, _ d: Int, _ outcome: String) {}
}
@MainActor final class Engine {
    let c = Controls()
    var link: Controls? { c }; var djay: Controls? { c }; var evidence: Controls? { c }
    struct Flow { var loadedTitles: [String?] = ["left", "right"] }
    var flowState = Flow(), owns = true
    func ownsPair() -> Bool { owns }
    var loopsState = LoopsState(), ownedLoop = Set<Int>()
    var loopLength: [Double?] = [nil,nil]
    func requirePausedDecks() throws {
        if c.decks.contains(where: { $0.playing }) { throw BridgeIssue("playing") }
    }
}
@main @MainActor struct Simulation {
    static func refused(_ f: () async throws -> Void) async {
        do { try await f(); fatalError("unsafe action accepted") } catch {}
    }
    static func main() async throws {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        let plans = try JSONSerialization.jsonObject(with: input) as! [[[String: Any]]]
        for from in 0...1 {
            for plan in plans {
                let steps = plan.map { MoveStep($0)! }
                let e = Engine(), c = e.c
                c.delayed = from == 1
                c.decks[from].playing = true
                try await e.prepareLoops(steps, from: from)
                for s in steps {
                    let d = s.deck == "out" ? from : 1 - from
                    if s.action == "play" { c.decks[d].playing = true; continue }
                    let before = c.presses.count
                    try await e.performLoops(s, StepContext(from: from, to: 1-from, deck: d, beat: 0.5, holdLimit: 0.32))
                    precondition(c.presses.count - before <= 1)
                    if s.action == "loop.fill" { precondition(c.holds == [0.32]) }
                    if s.action == "loop.halve" { precondition(c.sizes[d] >= 1) }
                }
                precondition(!c.active.contains(true) && e.ownedLoop.isEmpty)
                await e.cleanUpLoops()
                precondition(c.sizes == [0.25, 8] && e.loopLength == [nil, nil])
            }
        }
        let e = Engine(), c = e.c
        c.active[0] = true
        await refused { try await e.loopSize(0, 16) }
        await refused { try await e.loopOff(0) }
        await refused { try await e.loopHalf(0) }
        await e.cleanUpLoops()
        precondition(c.presses.isEmpty && c.active[0])
        c.active[0] = false; c.unknown = true
        await refused { try await e.loopSize(0, 16) }
        precondition(c.presses.isEmpty)
        c.unknown = false
        try await e.extrasLoops { _, body in try await body() }
        precondition(c.sizes == [0.25, 8] && !c.active.contains(true) && c.holds.isEmpty)
        c.decks[1].playing = true
        await refused { try await e.extrasLoops { _, body in try await body() } }
        try await e.loopSize(1, 4)
        try await e.loopSet(1, beats: 4)
        c.decks[1].remaining = 20
        await refused { try await e.loopHalf(1) }
        c.decks[1].remaining = nil
        await refused { try await e.loopHalf(1) }
        c.decks[1].remaining = 80
        try await e.loopHalf(1); try await e.loopHalf(1)
        await refused { try await e.loopHalf(1) }
        precondition(c.sizes[1] == 1)
        await e.tidyLoops(1)
        precondition(c.sizes[1] == 8 && !c.active[1])
        try await e.loopSize(1, 16)
        c.sizes[1] = 32; c.active[1] = true
        let count = c.presses.count
        await refused { try await e.loopSet(1, beats: 16) }
        await e.cleanUpLoops()
        precondition(c.presses.count == count && c.sizes[1] == 32 && c.active[1])
        let interrupted = Engine()
        let bad = plans[0].dropLast().map { MoveStep($0)! }
        await refused { try await interrupted.prepareLoops(bad, from: 0) }
        precondition(interrupted.c.presses.isEmpty)
        try await interrupted.loopSize(1, 4)
        try await interrupted.loopSet(1, beats: 4)
        interrupted.c.decks[1].playing = true
        interrupted.c.stuck = true
        await refused { try await interrupted.loopHalf(1) }
        await refused { try await interrupted.loopHalf(1) }
        await interrupted.cleanUpLoops()
        precondition(interrupted.loopLength[1] == 8 && interrupted.ownedLoop.contains(1))
        interrupted.c.stuck = false
        await interrupted.cleanUpLoops()
        precondition(interrupted.c.presses == ["Loop Half1", "Loop1", "Loop Half1", "Loop1"])
        // The release finally appears. Never retry the toggle.
        interrupted.c.active[1] = false
        await interrupted.cleanUpLoops()
        precondition(interrupted.loopLength[1] == nil && interrupted.c.sizes[1] == 8 && !interrupted.c.active[1])

        for deck in 0...1 {
            func armed() async throws -> Engine {
                let e = Engine()
                e.c.decks[deck].playing = true
                try await e.loopSize(deck, 4)
                try await e.loopSet(deck, beats: 4)
                e.c.presses = []
                return e
            }
            for changed in [2.0, 1, 16] {
                let e = try await armed()
                e.c.sizes[deck] = changed
                await refused { try await e.loopOff(deck) }
                e.c.sizes[deck] = 4
                await e.cleanUpLoops()
                precondition(e.c.active[deck] && e.c.presses.isEmpty && !e.ownedLoop.contains(deck))
            }
            // Set 14: the loop was already off when its release came due.
            let gone = try await armed()
            precondition(!gone.loopWentMissing(deck))
            gone.c.active[deck] = false
            precondition(!gone.loopWentMissing(deck) && gone.loopWentMissing(deck) && !gone.loopWentMissing(deck))
            try await gone.loopOff(deck)
            precondition(gone.c.presses.isEmpty && !gone.ownedLoop.contains(deck) && gone.loopsState.endedEarly == [deck])
            await gone.cleanUpLoops()
            precondition(gone.c.sizes == [0.25, 8] && !gone.c.active[deck] && gone.loopLength[deck] == nil)
            // A stray "off" reading: the loop is really on, so release it normally.
            let stray = try await armed()
            stray.c.active[deck] = false
            stray.c.afterToggleRead = { stray.c.active[deck] = true }
            try await stray.loopOff(deck)
            precondition(stray.c.presses == ["Loop\(deck)"] && !stray.c.active[deck] && stray.loopsState.endedEarly.isEmpty)
            for spoil in 0..<3 {
                let e = try await armed()
                e.c.active[deck] = false
                if spoil == 0 { e.c.decks[deck].playing = false }
                if spoil == 1 { e.flowState.loadedTitles[deck] = "new" }
                if spoil == 2 { e.owns = false }
                await refused { try await e.loopOff(deck) }
                precondition(e.c.presses.isEmpty && e.loopsState.endedEarly.isEmpty)
            }

            let late = try await armed()
            late.c.delayed = true
            late.c.delayedWaits = 34
            await refused { try await late.loopHalf(deck) }
            await refused { try await late.loopHalf(deck) }
            await late.cleanUpLoops()
            precondition(!late.c.active[deck] && late.c.sizes == [0.25, 8])
            precondition(late.c.presses.prefix(2) == ["Loop Half\(deck)", "Loop\(deck)"])

            let wrong = try await armed()
            wrong.c.stuck = true
            await refused { try await wrong.loopHalf(deck) }
            wrong.c.sizes[deck] = 1
            await wrong.cleanUpLoops()
            precondition(wrong.c.presses.count == 1 && wrong.c.active[deck])

            let release = try await armed()
            release.c.delayed = true
            release.c.delayedWaits = 34
            await refused { try await release.loopOff(deck) }
            await release.cleanUpLoops()
            precondition(release.c.presses.filter { $0 == "Loop\(deck)" }.count == 1)
            precondition(release.c.sizes == [0.25, 8] && !release.c.active[deck])

            let race = try await armed()
            race.c.afterToggleRead = { race.c.active[deck] = false }
            await race.cleanUpLoops()
            precondition(race.c.presses.isEmpty && !race.c.active[deck])
            let replaced = try await armed()
            replaced.flowState.loadedTitles[deck] = "new"
            await replaced.cleanUpLoops()
            precondition(replaced.c.presses.isEmpty && replaced.c.active[deck])
            let lost = try await armed()
            lost.owns = false
            await refused { try await lost.loopHalf(deck) }
            await lost.cleanUpLoops()
            precondition(lost.c.presses.isEmpty)
        }
        // 8-bar loop, 2 passes, release at bar 15 of playing time.
        precondition(LoopsState.overrun(played: 15.4, bars: 8) == 8 && LoopsState.overrun(played: 14.5, bars: 8) == 8)
        precondition(LoopsState.overrun(played: 7.3, bars: 8) == 0 && LoopsState.overrun(played: 6.6, bars: 8) == 0)
        let resize = Engine()
        resize.c.delayed = true
        resize.c.delayedWaits = 34
        await refused { try await resize.loopSize(1, 16) }
        await resize.cleanUpLoops()
        precondition(resize.loopLength[1] == nil && resize.c.sizes[1] == 8)
        precondition(resize.c.presses == ["Loop Double1", "Loop Half1"])

        let stuck = Engine()
        stuck.c.stuck = true
        try await stuck.loopSize(1, 8)
        await refused { try await stuck.loopSet(1, beats: 8) }
        await refused { try await stuck.loopSet(1, beats: 8) }
        precondition(stuck.ownedLoop.isEmpty)
        stuck.c.active[1] = true
        await stuck.cleanUpLoops()
        precondition(stuck.c.active[1] && stuck.c.presses.count == 1)
    }
}
`;
