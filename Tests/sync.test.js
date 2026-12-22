"use strict";
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const { spawnSync } = require("node:child_process");
const { tempo } = require("../Mac/techniques");
const planner = require("../Mac/Planner");
const read = file => fs.readFileSync(path.join(__dirname, "../Mac", file + ".swift"), "utf8");
function part(file, start, end) {
    const source = read(file), a = source.indexOf(start), b = source.indexOf(end, a + 1);
    assert.ok(a >= 0 && b > a, file + " missing " + start);
    return source.slice(a, b);
}

test("Swift replays consecutive tempo links, native SYNC, interrupted glides, takeover and restoration", t => {
    // B0B7B161 (132 → 130) and 424142DF (121 → 122) both failed at the next
    // prepare. Use their first glide requests, then exercise each return path.
    const native = planner.moveSteps("native", { native: true, sync: true, quantize: true },
        { bpm: 132, nextBpm: 130, style: "native", barsLeft: 16, room: 90, incomingRoom: 100 });
    assert.equal(native.id, "native");
    const plans = {
        first: tempo.overlap({ at: 0, change: 0.015, glideBpm: 126.3 }),
        second: tempo.overlap({ at: 0, change: 0.015, glideBpm: 132 }),
        third: tempo.overlap({ at: 0, change: 0.015, glideBpm: 130.869 }),
        blend: tempo.overlap({ at: -32, beats: 64, glideBpm: 121.6 }),
        manual: tempo.overlap({ at: 0, sync: false, change: 0.02, glideBpm: 130 }),
        native: native.steps
    };
    const script = [
        "import Foundation",
        part("AX", "struct BridgeIssue", "// The one external"),
        part("DjayControls", "struct DeckReading", "struct TrackRow"),
        part("Shortcuts", "enum Band", "enum DjayKey"),
        part("Engine+Router", "struct StepContext", "extension Engine"),
        part("MoveRunner", "struct MoveStep", "@MainActor"),
        read("AutomationLanes"),
        read("Aspects/Tempo").replace(/^import AppKit/, ""),
        "enum FlowPolicy {",
        part("Engine+Flow", "    static func missedPresses(", "    /// Songs of this set that may be"),
        "}", "extension Engine {",
        part("Engine+Flow", "    func requirePausedDecks(", "    /// Remembers"),
        part("Engine+Transport", "    func playing(", "    func play("),
        part("Engine+Flow", "    func finishTempoForPlanning(", "    func mixNext("),
        "}",
        'let plansJSON = #"' + JSON.stringify(plans) + '"#',
        fs.readFileSync(path.join(__dirname, "SyncReplay.swift"), "utf8")
    ].join("\n");
    const cache = process.env.SWIFT_MODULECACHE_PATH || path.join(os.tmpdir(), "relay-sync-swift-modules");
    const run = spawnSync("swift", ["-module-cache-path", cache, "-"],
        { input: script, encoding: "utf8", timeout: 90000 });
    if (run.error?.code === "ENOENT" && process.platform !== "darwin") return t.skip("No Swift interpreter");
    assert.equal(run.status, 0, run.stderr || String(run.error));
    assert.match(run.stdout, /SYNC replay passed/);
});

test("the handoff retires the previous glide and leaves the planned glide to tidyTempo", () => {
    const handoff = part("Engine+Moves", "func handoff(", "struct MovesState");
    assert.match(handoff, /retireGlide\(\)[\s\S]*?runMove\([\s\S]*?await tidy\(out\)/);
    assert.doesNotMatch(handoff.slice(handoff.indexOf("await tidy(out)")), /glideDeck\s*=(?!=)/);
});
