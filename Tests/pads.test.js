"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs"), path = require("node:path"), vm = require("node:vm");
const { execFileSync } = require("node:child_process");
const pads = require("../Mac/techniques/pads");
const padsFile = path.join(__dirname, "../Mac/Aspects/Pads.swift");
const swift = fs.readFileSync(padsFile, "utf8");

test("pad builders load in JavaScriptCore order, independently of Node", () => {
    const sandbox = {};
    vm.runInNewContext(fs.readFileSync(require.resolve("../Mac/techniques/pads"), "utf8"), sandbox);
    assert.deepEqual(Object.keys(sandbox.RelayTechniques.pads), Object.keys(pads));
    assert.equal(require("../Mac/techniques").pads, pads);
});

test("a mapped cue drop resolves early, with one quantized start on the one", () => {
    for (const at of [0, -32, -64]) {
        const steps = pads.cueDrop({ at, entry: 5 });
        assert.equal(steps.length, 2);
        assert.deepEqual(steps[0], { beat: at - 8, do: "pad.prepare", deck: "in",
            arg: { role: "drop", entry: 5, required: 1 }, label: "Cue drop" });
        assert.deepEqual(steps[1], { beat: at, do: "play", deck: "in", lead: 0.3, label: "Cue drop" });
    }
    for (const role of ["drop", "build", "hook"]) {
        const [s] = pads.prepare({ role, entry: 0, slot: 1, title: "private" });
        assert.deepEqual(s.arg, { role, entry: 0 });
    }
    for (const entry of [-1, 4097, NaN, 0.5, Infinity, "0", null]) assert.deepEqual(pads.cueDrop({ entry }), []);
    for (const at of [-4096, -3, -0.5, 1, 4, 32, NaN]) assert.deepEqual(pads.cueDrop({ at }), []);
    assert.deepEqual(pads.cueDrop({ quantize: false }), []);
    assert.deepEqual(pads.prepare({ role: "erase" }), []);
    assert.deepEqual(pads.prepare({ at: 0 }), []);
});

test("stab and juggle are distinct short phrase-end fills, never transport or loop length changes", () => {
    for (const kind of ["stab", "juggle"]) {
        for (const deck of ["out", "in"]) for (const at of [-65, -33, -1]) {
            const result = pads[kind]({ at, deck });
            assert.equal(result.length, 1);
            const [s] = result;
            assert.equal(s.do, "pad." + kind);
            assert.equal(s.deck, deck);
            assert.equal(s.beat, at);
            assert.equal(s.lead, 0.12);
            assert.ok(s.arg.beats > 0 && s.arg.beats <= 1);
            assert.ok([3, 4].includes(s.arg.size));
        }
        for (const at of [-4097, -2, -0.5, 0, 1, 31, NaN]) assert.deepEqual(pads[kind]({ at }), []);
        assert.deepEqual(pads[kind]({ rolls: false }), []);
        assert.deepEqual(pads[kind]({ deck: "mix" }), []);
    }
    assert.notDeepEqual(pads.stab()[0].arg, pads.juggle()[0].arg);
});

test("no cue keyboard shortcuts, global erasure, edit-mode guess or user metadata in pad evidence", () => {
    assert.doesNotMatch(swift, /\.(?:clearCues|setCue|cue|startCue)\(|Clear Cue Points|deckName\("Edit"/);
    assert.doesNotMatch(swift, /\.(?:press|perform)\([^\n]*(?:Cue|Edit|Magic)/);
    for (const line of swift.split("\n")) if (/feature\(|BridgeIssue\(|note\(|extra\[/.test(line))
        assert.doesNotMatch(line, /\.(?:title|artist|track|revision)\b/);
    assert.match(swift, /faderToward\(deck\) == 0/);
    assert.match(swift, /options.loops, caps\["rolls"\] == true/);
});

// Compile the actual Swift handlers against in-memory controls. No live app,
// AX elements or keyboard events. Journal files live only in the scratch folder.
test("Swift preserves owner cues through crashes and verifies phrase/roll fallback in both directions", {
    skip: process.platform !== "darwin" && "Requires the Relay Mac Swift toolchain"
}, t => {
    const folder = fs.mkdtempSync("/private/tmp/relay-pad-journal-");
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    const source = path.join(folder, "Journal.swift"), exe = path.join(folder, "simulate-pads");
    fs.writeFileSync(source, String.raw`
import Foundation
import ApplicationServices
@MainActor final class Deck: PadAccess {
    var state: PadBank
    var creates = 0, removals = 0, recalls = 0, reads = 0
    var crash = false, stale = false, confirmRemoval = true
    init(_ state: PadBank) { self.state = state }
    func read(_ deck: Int) -> PadBank? {
        reads += 1
        if stale && reads == 3 { state.slots[1] = .occupied(beat: 64, revision: UUID()) }
        return state
    }
    func create(_ deck: Int, slot: Int, revision: UUID, ifUnchanged bank: PadBank) throws {
        precondition(state == bank && state.maskedAndPaused && state.slots[slot - 1] == .empty)
        creates += 1
        state.slots[slot - 1] = .occupied(beat: state.beat, revision: revision)
        if crash { throw CancellationError() }
    }
    func recall(_ deck: Int, slot: Int, ifUnchanged bank: PadBank) {
        precondition(state == bank && state.maskedAndPaused)
        guard case let .occupied(beat, _) = state.slots[slot - 1] else { fatalError() }
        recalls += 1
        state.beat = beat
    }
    func removeOne(_ deck: Int, slot: Int, ifUnchanged bank: PadBank) {
        precondition(state == bank && state.maskedAndPaused)
        removals += 1
        if confirmRemoval { state.slots[slot - 1] = .empty }
    }
}

@main @MainActor struct Verify {
    static func main() async throws {
        try await VerifyFallback.check()
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let journal = PadJournal(directory: folder)
        precondition(PadRole.drop.matches("Drop #2") && !PadRole.drop.matches("Drop / Break"))
        precondition(!PadRole.drop.matches("Hook") && PadRole.hook.matches("Chorus"))
        precondition(PadRole.build.matches("Build-up") && !PadRole.hook.matches("Pre-Chorus"))
        let user = PadSlot.occupied(beat: 8, revision: UUID())
        let initial = PadBank(track: UUID(), beat: 64, maskedAndPaused: true,
                              slots: [user, .empty, .empty, .empty, .empty, .empty, .empty, .empty], removable: [1,2,3,4])
        let deck = Deck(initial)
        func stage(_ role: PadRole = .drop, _ beat: Int = 64, _ landed: Bool = true) -> Bool {
            (try? journal.prepare(1, deck, role: role, beat: beat, landed: landed)) == true
        }
        // Empty signals must be positive, complete and consistent.
        deck.state.removable = []
        precondition(!stage())
        deck.state = initial
        deck.state.beat = 8
        precondition(!stage(.drop, 8))
        deck.state = initial
        deck.state.slots[7] = user
        precondition(!stage())
        deck.state = initial
        deck.state.maskedAndPaused = false
        precondition(!stage())
        deck.state = initial
        deck.state.slots[7] = .unknown
        precondition(!stage())
        deck.state.slots.removeLast()
        precondition(!stage())
        deck.state = initial
        for i in 1...3 { deck.state.slots[i] = .occupied(beat: i, revision: UUID()) }
        precondition(!stage())
        deck.state = initial
        precondition(!stage(.drop, 65) && !stage(.hook, 64, false))
        precondition(deck.creates == 0)
        // Slot changes during the journal write. Never overwrite the new cue.
        deck.reads = 0; deck.stale = true
        precondition(!stage() && deck.creates == 0)
        deck.stale = false
        let untouched = try journal.recover(1, deck)
        precondition(untouched == 0 && deck.removals == 0)
        deck.state = initial
        // Recover even if the process disappeared between create and readback.
        deck.crash = true
        precondition(!stage() && deck.creates == 1)
        let restored = PadJournal(directory: folder)
        let owned = deck.state
        deck.state = PadBank(track: UUID(), beat: 64, maskedAndPaused: true, slots: owned.slots)
        let other = try restored.recover(0, deck)
        precondition(other == 0 && deck.removals == 0)
        deck.state = owned
        deck.state.maskedAndPaused = false
        precondition((try? restored.recover(0, deck)) == nil && deck.removals == 0)
        deck.state = owned
        deck.state.slots[0] = .unknown
        precondition((try? restored.recover(0, deck)) == nil && deck.removals == 0)
        deck.state = owned
        deck.state.removable.remove(2)
        precondition((try? restored.recover(0, deck)) == nil && deck.removals == 0)
        deck.state = owned
        let recovered = try restored.recover(0, deck)
        precondition(recovered == 1 && deck.state == initial)
        // Use all three roles around an existing user cue. Recall only our own.
        deck.crash = false
        precondition(stage())
        deck.state.beat = 32
        precondition(stage(.build, 32))
        deck.state.beat = 128
        precondition(stage(.hook, 128))
        precondition(stage(.drop, 64, false) && deck.recalls == 1 && deck.state.beat == 64)
        // Same beat and slot, different revision. Also test an edited beat.
        let replacement = PadSlot.occupied(beat: 64, revision: UUID())
        deck.state.slots[1] = replacement
        guard case let .occupied(_, revision) = deck.state.slots[2] else { fatalError() }
        let edited = PadSlot.occupied(beat: 36, revision: revision)
        deck.state.slots[2] = edited
        precondition(!stage(.drop, 64, false) && deck.recalls == 1)
        deck.confirmRemoval = false
        precondition((try? restored.recover(1, deck)) == nil)
        deck.confirmRemoval = true
        let removed = try restored.recover(1, deck)
        precondition(removed == 1 && deck.state.slots[0] == user && deck.state.slots[1] == replacement &&
                     deck.state.slots[2] == edited && deck.state.slots[3] == .empty)
        let twice = try restored.recover(1, deck)
        precondition(twice == 0)
        // Dispatch and cleanup with the same journal across simulated sessions.
        let engine = Engine()
        engine.masked = 1
        engine.padsState.journal = journal
        engine.padsState.access = deck
        deck.state = initial
        deck.state.beat = 32
        engine.djay!.decks[1].elapsed = 16
        engine.djay!.decks[1].section = "Drop"
        let prep = MoveStep(action:"pad.prepare", deck:"in", beat:-8, options:["entry":1], strings:["role":"drop"])
        try await engine.performPads(prep, StepContext(to:1,deck:1))
        precondition(engine.caps["tempCues"] == true && deck.state.slots[1] != .empty)
        precondition(engine.verifiedDropEntry(1, entry: 1) && !engine.verifiedDropEntry(1, entry: 0))
        engine.djay!.decks[1].volume = nil
        precondition(!engine.verifiedDropEntry(1, entry: 1))
        engine.djay!.decks[1].volume = 1
        engine.djay!.decks[1].playing = true
        precondition(!engine.verifiedDropEntry(1, entry: 1))
        await engine.cleanUpPads()
        precondition(deck.state.slots[1] != .empty)
        let reload = Engine()
        reload.masked = 1
        reload.padsState.journal = restored
        reload.padsState.access = deck
        await reload.recoverPads(1)
        precondition(deck.state.slots[0] == user && deck.state.slots[1] == .empty)
        let count = deck.removals
        await reload.tidyPads(1)
        precondition(deck.removals == count)
        deck.state = initial
        // A corrupt journal prevents both new writes and cleanup.
        try Data("broken".utf8).write(to: folder.appendingPathComponent(initial.track.uuidString + ".json"))
        let saved = deck.state
        precondition(!stage() && (try? journal.recover(1, deck)) == nil && deck.state == saved)
    }
}

struct BridgeIssue: Error { let message: String; init(_ message: String) { self.message = message } }
enum Lane { case crossfader }
enum Key { case beatJump(Int, forward: Bool) }
struct DeckReading {
    var playKnown = true, playing = false, loopOn = false
    var loopBeats: Double? = 4, elapsed: Double? = 0, duration: Double? = 200
    var section = "Buildup", title = "Test", artist = "Synthetic"
    var sectionBars: Int? = 8
    var bpm: Double? = 120, volume: Double? = 1
    var remaining: Double? { guard let elapsed, let duration else { return nil }; return duration - elapsed }
    var sectionName: String? { section.isEmpty ? nil : section }
}
struct StructureState {
    struct Track: Equatable {
        let title: String
        init?(_ r: DeckReading) {
            guard !r.title.isEmpty, r.bpm != nil, r.duration != nil else { return nil }
            title = r.title
        }
    }
    var loaded = [0:Track(DeckReading())!,1:Track(DeckReading())!]
}
struct Section { let name: String; let bars = 8 }
struct StepContext { let to, deck: Int; var beat: Double = 0.4; var holdLimit: Double? = 1 }
struct MoveStep { let action, deck: String; let beat: Double; var options = [String:Double](); var strings = [String:String]() }
struct Options { var loops = true }
struct Evidence {
    var extra = [String:Any](), events = [String]()
    mutating func feature(_ key: String, _ deck: Int, _ note: String) { events.append(note) }
}
func axValue(_ e: AXUIElement, _ key: String) -> CFTypeRef? { fatalError("unexpected AX access") }
func axText(_ e: AXUIElement, _ key: String) -> String { fatalError("unexpected AX access") }
@MainActor final class DjayControls {
    var decks = [DeckReading(),DeckReading()], jumped = 0, mode = "Phrase", stuck = false
    var loopUnknown = false, jumpTime = 16.0
    func read(_ deck: Int) -> DeckReading { decks[deck] }
    func toggleState(_ name: String, _ d: Int) -> Bool? {
        guard name == "Loop", !loopUnknown else { return nil }
        return decks[d].loopOn
    }
    func element(_ name: String) -> AXUIElement? { nil }
    func deckName(_ name: String, _ deck: Int) -> String { name }
    func value(_ name: String) -> String? { name == "Beat Jump Forward" ? mode : nil }
    func menu(_ path: [String]) throws { precondition(path.last == "Go to Beginning"); decks[path[0]=="Deck 1" ? 0 : 1] = DeckReading() }
    func ensureControl() throws {}
    func wait(_ s: Double) async throws { try await Task.sleep(for: .seconds(s)) }
    func press(_ key: Key) throws {
        guard case .beatJump(let d, true) = key, !decks[d].playing else { fatalError("bad jump") }
        jumped += 1
        if !stuck { decks[d].elapsed = jumpTime; decks[d].section = "Drop" }
    }
}

@MainActor final class Engine {
    var padsState = PadsState(), options = Options(), evidence: Evidence? = Evidence(), caps = ["rolls":true]
    var structureState = StructureState(), invisible = false
    var ownedLoop = Set<Int>(), maps = Array(repeating:[Section(name:"Buildup"),Section(name:"Drop")],count:2)
    var djay: DjayControls? = DjayControls()
    var link: DjayControls? { djay }
    var ticks = 0, ramp = false, masked = 0, rolls = [Double](), stuckRoll = false
    func faderToward(_ d: Int) -> Double? { d == masked ? 0 : 1 }
    func rampActive(_ lane: Lane) -> Bool { ramp }
    func note(_ msg: String) {}
    func seconds(since t: ContinuousClock.Instant) -> Double {
        let c = (ContinuousClock.now - t).components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
    func locate(_ d: Int, _ r: DeckReading) -> Int? { maps[d].firstIndex { $0.name == r.section } }
    func startBar(_ d: Int, _ i: Int) -> Double? { Double(i*8) }
    // 120 BPM: a bar lasts two seconds. Production compares name and clock.
    func parkedAt(_ d: Int, _ i: Int, _ r: DeckReading) -> Bool {
        maps[d].indices.contains(i) && maps[d][i].name == r.section && abs((r.elapsed ?? -9) - Double(i*16)) <= 1
    }
    func automationTick() throws { ticks += 1 }
    func roll(_ d: Int, size: Int, seconds: Double) async throws {
        precondition([3,4].contains(size))
        rolls.append(seconds)
        djay!.decks[d].loopOn = !invisible
        defer { djay!.decks[d].loopOn = stuckRoll }
        try await Task.sleep(for: .seconds(seconds))
    }
}

@MainActor struct VerifyFallback {
    static func check() async throws {
        for d in 0...1 {
            let e = Engine(), c = e.djay!
            e.masked = d
            let prep = MoveStep(action:"pad.prepare", deck:"in", beat:-8, options:["entry":1], strings:["role":"drop"])
            var ctx = StepContext(to:d, deck:d)
            var drop = prep
            drop.options["required"] = 1
            do { try await e.performPads(drop,ctx); fatalError("accepted unquantized drop") }
            catch is BridgeIssue {}
            e.caps["quantize"] = true
            c.decks[d].title = "Changed"
            do { try await e.performPads(drop,ctx); fatalError("stale map accepted") }
            catch is BridgeIssue {}
            c.decks[d].title = "Test"
            c.loopUnknown = true
            try await e.performPads(prep,ctx)
            c.loopUnknown = false
            e.ramp = true
            try await e.performPads(prep,ctx)
            e.ramp = false
            e.masked = 1-d
            try await e.performPads(prep,ctx)
            e.masked = d
            c.decks[d].playing = true
            try await e.performPads(prep,ctx)
            c.decks[d].playing = false
            c.mode = "4 Beats"
            try await e.performPads(prep,ctx)
            c.mode = "Phrase"
            ctx.holdLimit = 0.2
            try await e.performPads(prep,ctx)
            precondition(c.jumped == 0)
            ctx.holdLimit = 1.0
            try await e.performPads(drop,ctx)
            try await e.performPads(drop,ctx)
            precondition(c.jumped == 1 && c.decks[d].section == "Drop" && e.caps["tempCues"] == false)
            c.decks[d] = DeckReading()
            try await e.extrasPads { _, body in try await body() }
            precondition(c.jumped == 2 && c.decks[d].elapsed == 0)
            let inventory = e.evidence!.extra["padDeck"+String(d+1)] as! [String:Int]
            precondition(inventory["buttons"] == 0 && inventory["deleteActions"] == 0)
            c.decks[d].elapsed = 2
            try await e.extrasPads { _, body in try await body() }
            precondition(c.jumped == 2 && c.decks[d].elapsed == 2)
            c.decks[d].elapsed = 0
            c.stuck = true
            ctx.holdLimit = 0.7
            do { try await e.performPads(prep,ctx); fatalError("accepted stuck jump") }
            catch is BridgeIssue {}
            precondition(c.jumped == 3)
            c.stuck = false
            c.jumpTime = 2
            do { try await e.performPads(drop,ctx); fatalError("accepted wrong displacement") }
            catch is BridgeIssue {}
            precondition(c.jumped == 4)
            c.decks[d].playing = true
            let fill = MoveStep(action:"pad.juggle",deck:"in",beat:-1,options:["size":3,"beats":1])
            ctx.holdLimit = 0.02
            try await e.performPads(fill,ctx)
            ctx.holdLimit = 0.23
            e.options.loops = false
            try await e.performPads(fill,ctx)
            e.options.loops = true
            c.decks[d].loopOn = true
            try await e.performPads(fill,ctx)
            c.decks[d].loopOn = false
            precondition(e.rolls.isEmpty)
            let ticks = e.ticks
            try await e.performPads(fill,ctx)
            precondition(e.rolls.count == 1 && e.rolls[0] < 0.23 && e.ticks > ticks)
            precondition(e.evidence!.events.contains("active and released"))
            e.invisible = true
            let stab = MoveStep(action:"pad.stab",deck:"in",beat:-1,options:["size":4,"beats":0.75])
            try await e.performPads(stab,ctx)
            try await e.performPads(stab,ctx)
            precondition(e.rolls.count == 2 && e.padsState.unconfirmedRoll.contains(d))
            e.padsState.unconfirmedRoll.remove(d)
            e.invisible = false
            e.stuckRoll = true
            do { try await e.performPads(fill,ctx); fatalError("accepted stuck roll") }
            catch is BridgeIssue {}
        }
    }
}
`);
    execFileSync("xcrun", ["--sdk", "macosx", "swiftc", "-parse-as-library", "-swift-version", "5",
        "-module-cache-path", process.env.SWIFT_MODULECACHE_PATH || process.env.CLANG_MODULE_CACHE_PATH || path.join(folder, "cache"),
        "-target", (process.arch === "arm64" ? "arm64" : "x86_64") + "-apple-macosx14.0", padsFile, source, "-o", exe]);
    execFileSync(exe, [path.join(folder, "journal")], { cwd: folder });
});
