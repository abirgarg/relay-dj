import AppKit
import JavaScriptCore

// Live checks: the handoff check and the feature check (--extras).
extension Engine {
    func runCheck() async throws {
        guard let link else { throw CancellationError() }
        try requirePausedDecks()
        let (name, rows) = try await readSource(nil)
        selectedPlaylist = name
        let ordered = try order(rows.filter { $0.seconds == 0 || $0.seconds > 75 }, count: 3, favorites: [])
        guard ordered.count >= 3 else { throw BridgeIssue("The check needs three songs over 75 seconds.") }
        evidence?.titles = 3
        try await load(ordered[0], on: 0)
        try await scanStructure(0)
        try await load(ordered[1], on: 1)
        try await scanStructure(1)
        await quantizeOn()
        let opening = maps[0].firstIndex(where: { $0.name.lowercased() != "trim" && $0.bars > 0 })
        if let opening { try await cueSection(0, opening) }
        try await jump(to: 0)
        evidence?.faderStart = djay?.crossfader()
        try await play(0)
        if let opening { anchorGrid(0, at: opening) }
        _ = try await confirmMotion(live: 0)
        try await idle(5)
        try await handoff(from: 0, plan: try fixedPlan("blend", out: 0, outgoing: ordered[0], incoming: ordered[1], index: 1), index: 1)
        try await load(ordered[2], on: 0)
        try await scanStructure(0)
        _ = try await confirmMotion(live: 1)
        try await idle(4)
        try await handoff(from: 1, plan: try fixedPlan("native", out: 1, outgoing: ordered[1], incoming: ordered[2], index: 2), index: 2)
        try await idle(3)
        // As at the end of a set: put SYNC back while the last song still plays.
        await restoreSync()
        try await pause(0)
        _ = try await confirmMotion(live: nil)
        await cleanUp(after: false)
        evidence?.finalPaused = true
        evidence?.completed = true
        say("Check finished · 3 loads, 2 handoffs, both decks paused.")
        _ = link
    }

    func runExtras() async throws {
        guard let djay, let link else { throw CancellationError() }
        try requirePausedDecks()
        let (name, rows) = try await readSource(nil)
        selectedPlaylist = name
        let ordered = try order(rows.filter { $0.seconds == 0 || $0.seconds > 90 }, count: 2, favorites: [])
        guard ordered.count >= 2 else { throw BridgeIssue("The feature check needs two songs.") }
        try await load(ordered[0], on: 0)
        try await load(ordered[1], on: 1)
        try await jump(to: 0)
        try await play(0)
        _ = try await confirmMotion(live: 0)
        // Each feature is independent, but losing control ends the whole check.
        func attempt(_ label: String, _ body: () async throws -> Void) async throws {
            do { try await body(); note("✓ " + label) }
            catch {
                if link.cancelled || error is CancellationError || (try? link.ensureControl()) == nil { throw error }
                note("✗ " + label + " · " + error.localizedDescription); evidence?.feature(label, 0, "failed")
            }
        }
        try await attempt("sync") { try await sync(1); try await unsync(1) }
        try await attempt("sections") {
            let map = try await scanStructure(1)
            guard map.count >= 3 else { throw BridgeIssue("djay showed no sections for deck 2.") }
        }
        try await attempt("bass kill") { try await eq(0, .low, true); try await idle(1.5); try await eq(0, .low, false) }
        try await attempt("mid and high kills") {
            try await eq(0, .mid, true); try await idle(1); try await eq(0, .mid, false)
            try await eq(0, .high, true); try await idle(1); try await eq(0, .high, false)
        }
        try await attempt("crossfader centre and back") { try await crossfade(0.5, toward: 1); try await idle(1); try await jump(to: 0) }
        try await attempt("filter rise") {
            for _ in 0..<6 { try await filterStep(0, 1); try await idle(0.25) }
            try await filterReset(0)
        }
        try await attempt("tempo nudge and glide back") {
            let before = djay.read(0).pitch ?? 0
            for _ in 0..<3 { try link.press(.tempo(0, up: true)); try await idle(0.25) }
            guard (djay.read(0).pitch ?? before) > before + 0.002 else { throw BridgeIssue("The tempo nudge didn't move deck 1.") }
            glideDeck = 0
            for _ in 0..<12 where glideDeck != nil { await glideStep(); try await idle(0.3) }
            guard abs(djay.read(0).pitch ?? 1) < 0.0005 else { throw BridgeIssue("Deck 1 didn't glide back to its own tempo.") }
            evidence?.feature("tempo", 0, "restored")
        }
        try await attempt("16-beat loop released on the bar") {
            let bar = try await nextBar(0)
            try await waitUntil(bar)
            try await loopSet(0, beats: 16)
            try await idle(60 / (decks[0].tempo ?? 120) * 20)
            try await loopOff(0)
            await restoreLoopLength(0)
        }
        try await attempt("filter sweep") {
            let before = djay.read(0).filter ?? 0.5
            try djay.step(djay.deckName("Filter", 0), up: true, times: 4); try await idle(1.2)
            let mid = djay.read(0).filter ?? before
            try djay.step(djay.deckName("Filter", 0), up: false, times: 4); try await idle(0.3)
            guard mid > before + 0.15, abs((djay.read(0).filter ?? 0) - before) < 0.011 else { throw BridgeIssue("Filter didn't sweep and return.") }
            evidence?.feature("filter", 0, "restored")
        }
        try await attempt("loop build 4 → 2 → 1") {
            let bar = try await nextBar(0)
            try await waitUntil(bar)
            try await loopSet(0, beats: 4); try await idle(60 / ((decks[0].tempo ?? 120)) * 4)
            try await loopHalf(0); try await idle(60 / ((decks[0].tempo ?? 120)) * 2)
            try await loopHalf(0); try await idle(60 / ((decks[0].tempo ?? 120)) * 2)
            try await loopOff(0)
            await restoreLoopLength(0)
            evidence?.feature("build", 0, "restored")
        }
        try await attempt("echo") { try await fx(0, true); try await idle(1.5); try await fx(0, false) }
        try await attempt("beat jump") {
            let before = djay.read(0).remaining ?? 0
            try link.press(.beatJump(0, forward: true)); try await idle(0.6)
            let after = djay.read(0).remaining ?? before
            guard before - after > 4 else { throw BridgeIssue("Beat jump didn't move the playhead.") }
            evidence?.feature("jump", 0, "seek")
            try link.press(.beatJump(0, forward: false)); try await idle(0.4)
        }
        try await attempt("loop roll") { try await roll(0, size: 3, seconds: 60 / (decks[0].tempo ?? 120)) }
        try await attempt("bass-swap blend") {
            try await handoff(from: 0, plan: try fixedPlan("blend", out: 0, outgoing: ordered[0], incoming: ordered[1], index: 1), index: 1)
        }
        try await attempt("brake stop") { try await brake(1); try await idle(2.5) }
        if playing(0) { try await pause(0) }
        if playing(1) { try await pause(1) }
        await cleanUp(after: false)
        // Each aspect checks its own new controls (see docs/aspects/CONTRACT.md).
        try await extrasCrossfader(attempt)
        try await extrasEQ(attempt)
        try await extrasKnobs(attempt)
        try await extrasLoops(attempt)
        try await extrasTempo(attempt)
        try await extrasPads(attempt)
        try await extrasJog(attempt)
        try await extrasFaders(attempt)
        if playing(0) { try await pause(0) }
        if playing(1) { try await pause(1) }
        await cleanUp(after: false)
        evidence?.finalPaused = !playing(0) && !playing(1)
        evidence?.completed = true
        say("Feature check finished.")
    }
}
