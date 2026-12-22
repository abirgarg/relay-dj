"use strict";
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { spawnSync } = require("node:child_process");

function slice(file, from, to) {
    const src = fs.readFileSync(path.join(__dirname, "../Mac", file + ".swift"), "utf8");
    const start = src.indexOf(from), end = src.indexOf(to, start + 1);
    assert.ok(start >= 0 && end > start, file + " missing " + from + " or " + to);
    return src.slice(start, end);
}

test("Swift audition rechecks a measured reserve and fails closed on takeover", t => {
    const flow = (from, to) => slice("Engine+Flow", from, to);
    const script = [
        "import Foundation", "import JavaScriptCore", "typealias AXUIElement = Int",
        slice("AX", "struct BridgeIssue", "// The one external"),
        slice("AnalysisCache", "struct RefusedSongs", "/// Whole section maps"),
        slice("DjayControls", "struct DeckReading", "@MainActor"),
        slice("Aspects/Structure", "extension DeckReading {", "extension Engine {"),
        "enum CueProof {",
        slice("Aspects/Structure", "    static func atStart(", "    /// Names as djay shows them."),
        "}", flow("struct SongSearch", "/// Pure decisions shared"), "enum FlowPolicy {",
        flow("    static func inLane(", "    static func runway("),
        flow("    static func reserve(", "    static func phraseAhead("),
        "}", "extension Engine {",
        flow("    func normalized(", "    /// Only a verified stream"),
        flow("    func preparationTimeAvailable(", "    func mapForSet("),
        flow("    func safePair(", "    /// Rank only candidates that can follow"),
        flow("    func ranked(", "    func loadNext("),
        flow("    func loadNext(", "    func publishPlan("),
        flow("    func artistsOf(", "struct FlowState"),
        '#sourceLocation(file: "AuditionReplay.swift", line: 1)',
        fs.readFileSync(path.join(__dirname, "AuditionReplay.swift"), "utf8")
    ].join("\n");
    const cache = process.env.SWIFT_MODULECACHE_PATH || path.join(os.tmpdir(), "relay-audition-swift-modules");
    const run = spawnSync("swift", ["-module-cache-path", cache, "-"],
        { input: script, cwd: path.resolve(__dirname, ".."), encoding: "utf8", timeout: 90000 });
    if (run.error?.code === "ENOENT" && process.platform !== "darwin") return t.skip("No Swift interpreter");
    assert.equal(run.status, 0, run.stderr || String(run.error));
    assert.match(run.stdout, /Audition replay passed/);
});
