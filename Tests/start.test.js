"use strict";
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const { spawnSync } = require("node:child_process");

function part(file, start, end) {
    const source = fs.readFileSync(path.join(__dirname, "../Mac", file + ".swift"), "utf8");
    const a = source.indexOf(start), b = end ? source.indexOf(end, a + 1) : source.length;
    assert.ok(a >= 0 && b > a, file + " missing " + start + " or " + end);
    return source.slice(a, b);
}

test("Swift start replay: late, refused and self-starting songs never end a set, the owner's actions always do", t => {
    // Compile the production load, settle, cue, Play and clock checks as they
    // are. Only djay, the clock, the playlist and the display are replaced.
    const script = [
        "import Foundation",
        part("AX", "struct BridgeIssue", "// The one external"),
        part("DjayControls", "struct SongSection", "@MainActor"),
        part("Shortcuts", "enum Side", "enum DjayKey"),
        part("LiveCheck", "struct ClockSample", "struct HandoffSample"),
        part("Engine+Flow", "struct FlowState"),
        part("Engine+Transport", "struct PlaybackProgress"),
        part("Aspects/Structure", "import CryptoKit", "    /// The mapped section a deck is in") + "}",
        part("AnalysisCache", "struct SectionStore"),
        "extension Engine {",
        part("Aspects/Crossfader", "    func faderToward(", "    /// Relay's own fade"),
        part("Engine+Flow", "    /// The owner may look around in djay's library", "    func normalized(_ s: String) -> String {"),
        part("Engine+Flow", "    func normalized(", "    // MARK: beat jump size"),
        part("Engine+Flow", "    func requirePausedDecks(", "    /// Remembers djay's measured tempo"),
        part("Engine+Flow", "    /// A set that the owner starts joins", "    /// An adopted song may not be in the chosen playlist"),
        part("Engine+Flow", "    /// The build before the first drop, if there is time", "    // Only automated checks pause"),
        part("Engine+Flow", "    var flowPreparationExpired: Bool", "    /// Reserve both music"),
        part("Engine+Flow", "    func mapForSet(", "    func sameLane("),
        "}",
        '#sourceLocation(file: "StartReplay.swift", line: 1)',
        fs.readFileSync(path.join(__dirname, "StartReplay.swift"), "utf8")
    ].join("\n");
    const cache = process.env.SWIFT_MODULECACHE_PATH || path.join(os.tmpdir(), "relay-start-swift-modules");
    const run = spawnSync("swift", ["-module-cache-path", cache, "-"],
        { input: script, encoding: "utf8", timeout: 90000 });
    if (run.error?.code === "ENOENT" && process.platform !== "darwin") return t.skip("No Swift interpreter");
    assert.equal(run.status, 0, run.stderr || String(run.error));
    t.diagnostic(run.stdout.trim());
    assert.match(run.stdout, /Start replay passed/);
});
