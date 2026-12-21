const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const { spawnSync } = require("node:child_process");

const source = name => fs.readFileSync(path.join(__dirname, "..", "Mac", name + ".swift"), "utf8");
const engine = source("Engine"), flow = source("Engine+Flow"), transport = source("Engine+Transport");
const link = source("DjayLink"), ui = source("RelayDecks"), ax = source("AX");

function declaration(text, marker) {
    const start = text.indexOf(marker), end = text.indexOf("\n}", start);
    assert.ok(start >= 0 && end > start, "Missing " + marker);
    return text.slice(start, end + 2);
}

// Exercise the production decision logic itself. Only these two pure Swift
// types are compiled, with no AppKit, accessibility bridge or application.
test("offline Swift simulation of starts, stop signals, tempo edges and phrase runway", t => {
    const program = [
        declaration(flow, "enum FlowPolicy {"),
        declaration(transport, "struct StopEvidence {"),
        `
        for allow in [true, false] {
            precondition(FlowPolicy.start(playing: [false, false], fader: 0.5, allowAdoption: allow) == .paused)
            for fader in [0.0, 0.5, 1.0] {
                precondition(FlowPolicy.start(playing: [true, true], fader: fader, allowAdoption: allow) == .refuse)
                precondition(FlowPolicy.start(playing: [true, nil], fader: fader, allowAdoption: allow) == .refuse)
                precondition(FlowPolicy.start(playing: [nil, false], fader: fader, allowAdoption: allow) == .refuse)
                let left = FlowPolicy.start(playing: [true, false], fader: fader, allowAdoption: allow)
                let right = FlowPolicy.start(playing: [false, true], fader: fader, allowAdoption: allow)
                precondition(left == (allow && fader == 0 ? .adopt(0) : .refuse))
                precondition(right == (allow && fader == 1 ? .adopt(1) : .refuse))
            }
        }
        precondition(FlowPolicy.start(playing: [true, false], fader: nil, allowAdoption: true) == .refuse)
        var stop = StopEvidence()
        precondition(!stop.observe(playing: false, clock: 49, at: 0))
        precondition(!stop.observe(playing: true, clock: 49, at: 0.5))
        precondition(!stop.observe(playing: false, clock: 49, at: 1))
        precondition(!stop.observe(playing: false, clock: 48, at: 1.5))
        precondition(!stop.observe(playing: false, clock: 47, at: 2))
        precondition(!stop.observe(playing: nil, clock: 47, at: 2.5))
        precondition(!stop.observe(playing: false, clock: nil, at: 3))
        precondition(!stop.observe(playing: false, clock: 47, at: 3.5))
        precondition(!stop.observe(playing: false, clock: 47, at: 4))
        precondition(!stop.observe(playing: false, clock: 47, at: 4.5))
        precondition(stop.observe(playing: false, clock: 47, at: 5))
        precondition(!FlowPolicy.inLane(140, 70))
        precondition(!FlowPolicy.inLane(90, 180))
        precondition(!FlowPolicy.inLane(0, 0))
        precondition(!FlowPolicy.inLane(120, .nan))
        for bpm in [80.0, 124, 132, 140, 180] {
            precondition(!FlowPolicy.inLane(bpm, bpm * 0.94))
            precondition(FlowPolicy.inLane(bpm, bpm * 0.941))
            precondition(FlowPolicy.inLane(bpm, bpm * 1.04))
            precondition(!FlowPolicy.inLane(bpm, bpm * 1.061))
            let bar = 240 / bpm
            for k in -128...256 {
                let at = Double(k) / 4
                let room = FlowPolicy.reserve(bar: bar)
                let ahead = FlowPolicy.emergencyBars(current: at, bar: bar, room: room)!
                precondition((3..<11).contains(ahead))
                precondition((at + ahead).truncatingRemainder(dividingBy: 8) == 0)
                precondition((ahead + 9) * bar < room)
                precondition(FlowPolicy.emergencyBars(current: at, bar: bar, room: 10 * bar) == nil)
            }
        }
        precondition(!FlowPolicy.fits(left: 7, firstBeat: -32, tail: 1, bar: 2, room: 100))
        precondition(!FlowPolicy.fits(left: 16, firstBeat: -32, tail: 9, bar: 2, room: 40))
        precondition(FlowPolicy.fits(left: 16, firstBeat: -32, tail: 9, bar: 2, room: 60))
        print("simulation passed")
        `
    ].join("\n");
    const cache = process.env.SWIFT_MODULECACHE_PATH || path.join(os.tmpdir(), "relay-flow-swift-modules");
    const run = spawnSync("swift", ["-module-cache-path", cache, "-"], { input: program, encoding: "utf8", timeout: 90000 });
    if (run.error?.code === "ENOENT" && process.platform !== "darwin") return t.skip("Swift is unavailable");
    assert.equal(run.status, 0, run.stderr || String(run.error));
    assert.match(run.stdout, /simulation passed/);
});

test("only a manual Start can adopt music and checks verify idle before making changes", () => {
    assert.match(engine, /userInitiatedSet = false/);
    assert.match(flow, /options\.userInitiatedSet && CheckEvidence\.token == nil/);
    assert.match(ui.split("struct CheckView")[0], /userInitiatedSet: true/);
    assert.doesNotMatch(ui.split("struct CheckView")[1], /userInitiatedSet: true/);
    for (const action of ["runCheck()", "runExtras()"]) {
        const block = flow.slice(0, flow.indexOf("try await " + action));
        assert.match(block, /verifyStart\(allowAdoption: false\)\s*$/);
    }
    assert.match(flow, /now < prior/);
    assert.match(flow, /if adoption == nil \{[\s\S]+?try await play\(live\)/);
});

test("load checks the real selection, transport, clock and silence after the selection wait", () => {
    const block = flow.split("func load(")[1].split("func tryLoad(")[0];
    const guard = block.split("try await link.wait(0.15)")[1].split("try link.press(.load(deck))")[0];
    for (const evidence of ["djay.sourceIsAppleMusic", "CFEqual(selected[0], track.row)", "djay.rowTitle(track.row)",
                            "target.playKnown, !target.playing", "target.remaining == before[deck].remaining",
                            "muted <= 0.005", "source.playKnown"]) assert.ok(guard.includes(evidence), evidence);
    assert.equal((block.match(/\.press\(\.load\(/g) || []).length, 1);
    assert.match(block, /stable >= 2/);
    assert.match(flow, /catch is StreamUnavailable/);
    assert.match(flow, /try await tryLoad\(track, on: 0\)/);
    assert.match(flow, /try await tryLoad\(track, on: deck\)/);
});

test("redraw recovery is bounded, rechecks control and never accepts a different main window", () => {
    const retry = link.split("func recoveringWindow")[1].split("private static let blockingRoles")[0];
    assert.match(retry, /min\(deadline, .*seconds\(2\.5\)/);
    assert.match(retry, /try ensureControl\(\)\s+let result = try body\(\)/);
    assert.match(retry, /catch is WindowUnavailable/);
    assert.doesNotMatch(retry, /postToPid|automationPulse|extend\(/);
    assert.match(ax, /CFEqual\(w, main\)/);
    assert.match(ax, /number\(w, "AXWindowNumber"\) == expected/);
    assert.match(link, /CFEqual\(current, window\)/);
});

test("the app keeps active sessions awake and controllable with the window closed", () => {
    assert.match(engine, /beginActivity\(options: \[.userInitiated, .latencyCritical\]/);
    assert.match(engine, /endActivity\(activity\)/);
    assert.doesNotMatch(ui, /onDisappear\s*\{\s*engine.stop\(/);
    assert.match(ui, /MenuBarExtra[\s\S]*?Button\("Release control"\) \{ engine.stop\(\) \}/);
    assert.match(ui, /--hide-window[\s\S]*?window.orderOut\(nil\)/);
    assert.match(engine, /tickJitterMs/);
    assert.match(link, /active \? 8 : 50/);
    assert.match(link, /try automationPulse\?\(\)/);
    assert.match(engine, /displayTask == nil/);
    assert.match(engine, /if displayMix != mix/);
});

test("set preparation reserves time for the live song and rejects unsafe final candidates", () => {
    assert.match(flow, /defer \{ flowState\.preparationDeadline = nil \}/);
    assert.match(flow, /try await mapForSet\(deck, budget: min\(35, preparationTimeAvailable\(\)\)\)/);
    assert.match(flow, /fixedPlan\("emergency"/);
    assert.match(flow, /defer \{ flowState\.emergencyKey = nil \}/);
    assert.match(flow, /previous\.isDisjoint\(with: artistsOf\(t.artist\)\)/);
    assert.match(flow, /guard safePair\(decks\[live\], got\)/);
    assert.match(flow, /sameLane\(now, incoming.bpm\) && sameLane\(now, incoming.tempo/);
    assert.match(flow, /safePair\(a, b\) else [\s\S]*?try await handoff/);
    assert.doesNotMatch(flow, /fixedPlan\("cut"/);
    assert.match(flow, /timeToMusicSeconds/);
    assert.match(flow, /bothDecksReadySeconds/);
});
