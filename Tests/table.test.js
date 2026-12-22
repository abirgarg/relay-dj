"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const {spawnSync} = require("node:child_process");
const path = require("node:path");
const os = require("node:os");
const source = require("node:fs").readFileSync(path.join(__dirname, "../Mac/DjayControls.swift"), "utf8");

test("playlist nodes use owned, bounded, read-only bulk reads and first text", () => {
    const block = source.slice(source.indexOf("private func track("), source.indexOf("func rowTitle("));
    assert.match(block, /ownerIs\(row, link.pid\)/);
    assert.match(block, /depth < 5, ownerIs\(node, link.pid\)/);
    assert.match(block, /AXUIElementCopyMultipleAttributeValues/);
    assert.match(block, /children.prefix\(16\)[\s\S]*if !text.isEmpty \{ return text \}/);
    assert.match(block, /AXCellForColumnAndRow/);
    assert.doesNotMatch(block, /selectRow|\.press\(|AXUIElementSet|AXUIElementPerform/);
});

test("Swift playlist scan spreads partial reads and preserves the complete sample", t => {
    const methods = source.slice(source.indexOf("func tracks(limit:"), source.indexOf("func rowTitle("));
    const program = `
    struct TrackRow { let index: Int }
    struct Playlist { let table = 1; let rows: Range<Int> }
    enum Stop: Error { case now }
    @MainActor final class Reader {
        var playlistTable: Int? = 1
        let list = Playlist(rows: 0..<241)
        var reads = 0
        let link = (pid: 1, ok: true)
        func playlist() -> Playlist? { list }
        func ownerIs(_ a: Int, _ b: Int) -> Bool { a == b }
        func CFEqual(_ a: Int, _ b: Int) -> Bool { a == b }
        func track(_ list: Playlist, at i: Int) -> TrackRow? {
            precondition(list.rows.contains(i))
            reads += 1
            return TrackRow(index: i)
        }
        ${methods}
    }
    @MainActor func run() async throws {
        let reader = Reader()
        for n in -1...245 {
            let expected = reader.tracks(limit: n).map { $0.index }
            let actual = try await reader.tracks(limit: n) { true }
            precondition(actual.map { $0.index } == expected)
        }
        // Only the missing rows are read again.
        reader.reads = 0
        let rest = try await reader.tracks(limit: 245, skipping: Set(0..<200)) { true }
        precondition(reader.reads == 41 && rest.map { $0.index } == Array(200..<241))
        reader.reads = 0
        let partial = try await reader.tracks(limit: 24) { reader.reads < 4 }
        precondition(reader.reads == 4 && partial.map { $0.index } == [0, 60, 120, 180])
        do {
            _ = try await reader.tracks(limit: 24) { throw Stop.now }
            fatalError("checkpoint error swallowed")
        } catch Stop.now {}
        precondition(reader.reads == 4)
        let stale = try await reader.tracks(limit: 24) {
            if reader.reads == 5 { reader.playlistTable = 2 }
            return true
        }
        precondition(stale.isEmpty && reader.reads == 5)
    }
    try await run()
    `;
    const cache = process.env.SWIFT_MODULECACHE_PATH || path.join(os.tmpdir(), "relay-flow-swift-modules");
    const run = spawnSync("swift", ["-module-cache-path", cache, "-"], {input: program, encoding: "utf8", timeout: 90000});
    if (run.error?.code === "ENOENT" && process.platform !== "darwin") return t.skip("Swift unavailable");
    assert.equal(run.status, 0, run.stderr || String(run.error));
});
