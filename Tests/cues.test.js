"use strict";
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const { spawnSync } = require("node:child_process");
const read = file => fs.readFileSync(path.join(__dirname, "../Mac", file + ".swift"), "utf8");
function part(file, start, end) {
    const source = read(file), a = source.indexOf(start), b = source.indexOf(end, a + 1);
    assert.ok(a >= 0 && b > a, file + " missing " + start);
    return source.slice(a, b);
}

test("Swift cue replay verifies masked seeks, changed analysis, stale jumps, short Trim and loss of ownership", t => {
    // Compile the production acquisition path. Replace only the external deck,
    // the clock wait and the UI. There is no application connection.
    const script = [
        "import Foundation",
        part("DjayControls", "struct SongSection", "struct TrackRow"),
        part("DjayControls", "enum Parse {", "\n}\n") + "\n}",
        part("AX", "struct BridgeIssue", "// The one external"),
        part("Aspects/Structure", "import CryptoKit", "    /// The mapped section a deck is in") + "}",
        "extension Engine {\n" + part("Aspects/Structure", "    /// Bar number (0 =", "    func position(") + part("Engine+Flow", "    func jumpSize(", "    func prepareJumpSize(") + "}",
        read("AnalysisCache").slice(read("AnalysisCache").indexOf("struct SectionStore")),
        '#sourceLocation(file: "CueReplay.swift", line: 1)',
        fs.readFileSync(path.join(__dirname, "CueReplay.swift"), "utf8")
    ].join("\n");
    const cache = process.env.SWIFT_MODULECACHE_PATH || path.join(os.tmpdir(), "relay-flow-swift-modules");
    const run = spawnSync("swift", ["-module-cache-path", cache, "-"],
        { input: script, encoding: "utf8", timeout: 90000 });
    if (run.error?.code === "ENOENT" && process.platform !== "darwin") return t.skip("No Swift interpreter");
    assert.equal(run.status, 0, run.stderr || String(run.error));
    assert.match(run.stdout, /Cue replay passed/);
});

test("a changed map gets one new plan, without mutating a blend's timeline", () => {
    const move = part("Engine+Flow", "func mixNext(", "func artistsOf(");
    assert.match(move, /for attempt in 0\.\.\.1/);
    assert.match(move, /catch let mismatch as CueMismatch/);
    assert.match(move, /try await checkLive\(live\)[\s\S]*?try await mapForSet\(into, budget: budget\)/);
    assert.doesNotMatch(move, /\.(?:lead|keyOffset|tail)\s*=(?!=)/);
    assert.match(move, /!grid\.provisional/);
    assert.match(move, /firstBeat: firstBeat, tail: urgent\.tail/);
    assert.doesNotMatch(read("Engine+Flow"), /isCueVerificationIssue|message\.hasPrefix\("Couldn't verify/);
});
