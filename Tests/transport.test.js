"use strict";
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const { spawnSync } = require("node:child_process");

function source(file, start = "", end) {
    const swift = fs.readFileSync(path.join(__dirname, "../Mac", file + ".swift"), "utf8");
    const a = swift.indexOf(start), b = end ? swift.indexOf(end, a + 1) : swift.length;
    assert.ok(a >= 0 && b > a, file + " missing " + start + " or " + end);
    return swift.slice(a, b);
}

test("Swift transport replay checks both handoff directions, clock proof and single presses", t => {
    // Compile the production scheduler, handoff, native arrow and transport as-is.
    // The fixture shadows ContinuousClock and supplies the I/O and unused aspect hooks.
    const script = [
        "import Foundation",
        source("AX", "struct BridgeIssue", "// The one external"),
        source("DjayControls", "enum Parse", "struct TrackRow"),
        source("Shortcuts", "enum Side", "enum DjayKey"),
        source("LiveCheck", "struct ClockSample", "struct CheckEvidence"),
        source("AutomationLanes"), source("Engine+Router", "struct StepContext"),
        source("Engine+Flow", "struct FlowState", "enum FlowPolicy"),
        "enum FlowPolicy {", source("Engine+Flow", "    static func landing(", "    private static func has("),
        source("Engine+Flow", "    static func settlingTitle(", "    static func inLane("), "}",
        source("BarGrid"), source("MoveRunner"),
        source("Engine+Transport", "struct PlaybackProgress"),
        source("Engine+Moves", "extension Engine", "    func movingCaps"),
        source("Engine+Moves", "    struct MoveTiming"),
        source("Engine+Cleanup", "enum HandoffRecovery", "extension Engine {"),
        "extension Engine {",
        source("Engine+Cleanup", "    /// A mix that fails must not end the night.", "    /// Only a runner check can park"),
        source("Engine+Flow", "    func followPartialMap(", "    /// For a song already in progress"),
        "}",
        source("Aspects/Crossfader", "extension Engine", "enum XFCurve"),
        source("Aspects/Loops", "struct LoopsState", "private extension Double"),
        source("Aspects/Pads", "enum PadRole", "private let missingPadID"),
        source("Aspects/Structure", "enum CueProof", "/// Section lengths from djay's clock"),
        source("Aspects/Structure", "enum SectionRole", "extension Engine {"),
        "extension Engine {",
        source("Aspects/Loops", "    func loopWentMissing(", "    private func checkBuildRunway("),
        source("Aspects/Structure", "    func locate(", "    func performStructure("),
        source("Aspects/Structure", "    func sectionStart(", "    private func adoptMap("),
        source("Engine+Flow", "    func isLateSong(", "    /// Throws DeckSettling"),
        source("Aspects/Phrase", "    func barPeriod(", "    func phraseDrift("),
        source("Aspects/Pads", "    private func padMasked", "    func recoverPads("),
        source("Aspects/Pads", "    private func atPadEntry", "    private func samePadSource"),
        "    func installPulse() { let link = self",
        source("Engine+Flow", "        link.automationActive =", "        controls.rescan()"),
        "    }",
        source("Aspects/Crossfader", "    private func xfPosition", "    func readXFCurve("),
        source("Aspects/Crossfader", "    private func performXFStab", "    func extrasCrossfader("),
        source("Engine+Automation", "    func laneValue(", "    func settle("),
        source("Engine+Flow", "    func normalized(", "    /// Only a verified stream"),
        source("Engine", "    func idle(", "    func waitUntil("),
        source("Engine", "    func seconds(since ", "    func nextBar("),
        source("DjayLink", "    private func sleepSlice(", "    private init(app:"),
        source("DjayLink", "    func wait(_ seconds:"),
        '#sourceLocation(file: "TransportReplay.swift", line: 1)',
        fs.readFileSync(path.join(__dirname, "TransportReplay.swift"), "utf8")
    ].join("\n");
    const cache = process.env.SWIFT_MODULECACHE_PATH || path.join(os.tmpdir(), "relay-transport-swift-modules");
    const run = spawnSync("swift", ["-module-cache-path", cache, "-"],
        { input: script, encoding: "utf8", timeout: 90000 });
    if (run.error?.code === "ENOENT" && process.platform !== "darwin") return t.skip("No Swift interpreter");
    assert.equal(run.status, 0, run.stderr || String(run.error));
    assert.match(run.stdout, /Transport replay passed/);
});
