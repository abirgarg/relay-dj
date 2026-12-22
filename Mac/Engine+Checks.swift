import AppKit

// The feature check stays parked. The separate handoff check owns its two
// starts and both directions, and requires a real reload on the masked side.
extension Engine {
    private func checkPair() async throws -> (TrackRow, TrackRow, [TrackRow], Set<Int>) {
        try requirePausedDecks()
        let (name, all) = try await readSource(nil)
        selectedPlaylist = name
        let rows = all.filter { $0.seconds == 0 || $0.seconds > 90 }
        guard rows.count >= 2 else { throw BridgeIssue("Select two or more full-length songs in djay.") }
        let ordered = try order(rows, count: min(24, rows.count), favorites: [])
        var used = Set<Int>()
        let first = try await loadOpening(ordered, from: ordered, used: &used)
        flowState.playedTitles = [normalized(first.title)]
        recentArtists = [artistsOf(first.artist)]
        guard let second = try await pausedCandidate(rows, used: &used, limit: 8,
            deadline: .now.advanced(by: .seconds(50)), progress: 0.3) else {
            throw BridgeIssue("No paused pair with compatible native and audible tempos was found.")
        }
        try requirePausedDecks()
        if evidence?.kind != "extras" {
            try await prepareTempoSession()
            await quantizeOn()
        }
        try requirePausedDecks()
        try await jump(to: 0)
        try checkOwnership()
        evidence?.faderStart = djay?.crossfader()
        evidence?.titles = 2
        return (first, second, rows, used)
    }

    private func checkOwnership() throws {
        try Task.checkCancellation()
        guard let link, flowState.hasControl, !link.cancelled else { throw CancellationError() }
        try link.ensureControl()
        guard ownsPair(), djay?.sourceIsAppleMusic == true, djay?.selectedPlaylist() == selectedPlaylist,
              (0...1).allSatisfy({ djay?.toggleState("Play / Pause", $0) == false }) else {
            flowState.hasControl = false
            throw BridgeIssue("The paused decks or their source changed during the check. Control released.")
        }
    }

    private func checkedHandoff(_ id: String, out: Int, from: TrackRow, to: TrackRow, index: Int) async throws {
        try await checkLive(out)
        refresh()
        let next = 1 - out
        var move = try fixedPlan(id, out: out, outgoing: from, incoming: to, index: index)
        guard !move.designedDrop, let entry = move.entry, maps[next].indices.contains(entry) else {
            throw BridgeIssue("The check needs a mapped entry and a measured crossfader ride.")
        }
        try await cueSection(next, entry)
        refresh()
        try await checkLive(out)
        guard let grid = grids[out], let earliest = move.steps.map(\.beat).min() else {
            throw BridgeIssue("No outgoing beat grid for the handoff check.")
        }
        // Use a whole phrase with room for every negative-beat setup step.
        // A section ending too soon must never cause a burst of late actions.
        let now = ContinuousClock.now
        let current = grid.bar(at: now) - flowState.observedBoundary[out]
        let first = max(0, -earliest / 4)
        let bars = ((current + first + 2) / 8).rounded(.up) * 8 - current
        guard FlowPolicy.fits(left: bars, firstBeat: earliest, tail: move.tail, bar: grid.period, room: runway(out)) else {
            throw BridgeIssue("There isn't time for a complete checked handoff.")
        }
        move.target = nil
        flowState.emergencyKey = now.advanced(by: .seconds(bars * grid.period))
        defer { flowState.emergencyKey = nil }
        try await handoff(from: out, plan: move, index: index, cued: true)
    }

    func runCheck() async throws {
        let (first, second, rows, alreadyUsed) = try await checkPair()
        guard rows.count >= 3 else { throw BridgeIssue("The handoff check needs at least three songs.") }
        var used = alreadyUsed
        for d in 0...1 { try await mapForSet(d, budget: 5) }
        guard let opening = maps[0].firstIndex(where: { normalized($0.name) != "trim" && $0.bars > 0 }),
              !maps[1].isEmpty else { throw BridgeIssue("Both songs need a verified entry section.") }
        try await cueSection(0, opening)
        try checkOwnership()
        try validateTempoLane(from: 0)
        guard (faderToward(0) ?? 0) >= 0.995 else { throw BridgeIssue("The opening channel is masked.") }
        try await play(0)
        anchorGrid(0, at: opening)
        _ = try await confirmMotion(live: 0)
        try await checkedHandoff("blend", out: 0, from: first, to: second, index: 1)
        flowState.playedTitles.insert(normalized(second.title))
        recentArtists.append(artistsOf(second.artist))
        guard let third = try await loadNext(on: 0, against: 1, rows: rows, used: &used, progress: 0.75) else {
            try await endCheckPlayback(1)
            throw BridgeIssue("No safe third song for the returning handoff.")
        }
        evidence?.titles = 3
        _ = try await confirmMotion(live: 1)
        try await checkedHandoff("emergency", out: 1, from: second, to: third, index: 2)
        try await endCheckPlayback(0)
        await cleanUp(after: false)
        try checkOwnership()
        evidence?.completed = true
        say("Both directions checked · outgoing deck reloaded · both clocks stopped.")
    }

    func runExtras() async throws {
        _ = try await checkPair()
        link?.sessionGate = { [weak self] in
            guard let self, self.flowState.hasControl else { throw CancellationError() }
            guard self.ownsPair(), (0...1).allSatisfy({ self.djay?.toggleState("Play / Pause", $0) == false }) else {
                self.flowState.hasControl = false
                throw BridgeIssue("Transport changed during a parked feature check. Control released.")
            }
        }
        var checks: [[String: Any]] = []
        func record(_ label: String, _ result: String, _ detail: String = "") {
            var entry: [String: Any] = ["label": label, "result": result, "seconds": seconds(since: started)]
            if !detail.isEmpty { entry["detail"] = detail }
            checks.append(entry)
            evidence?.extra["checks"] = checks
            note(result.capitalized + " · " + label + (detail.isEmpty ? "" : " · " + detail))
        }
        func attempt(_ label: String, _ body: () async throws -> Void) async throws {
            try checkOwnership()
            let first = evidence?.features.count ?? 0
            do {
                try await body()
                try checkOwnership()
                let facts = evidence?.features.dropFirst(first).compactMap { $0["outcome"] as? String } ?? []
                if let failure = facts.first(where: { $0.range(of: "fail|mismatch|unverified", options: [.regularExpression, .caseInsensitive]) != nil }) {
                    record(label, "failed", failure)
                } else if let missing = facts.first(where: { $0.hasPrefix("skipped") || $0.contains("unavailable") }) {
                    record(label, "unavailable", missing)
                } else {
                    record(label, "verified")
                }
            } catch {
                record(label, "failed", error.localizedDescription)
                // A failed individual check can have its own restore after
                // the closure. Never continue past a lost guard or takeover.
                if error is CancellationError { throw error }
                try checkOwnership()
            }
        }

        try await extrasPhrase(attempt)
        await quantizeOn()
        try await extrasPads(attempt)
        for d in 0...1 {
            try await attempt("Phrase mapping and return on deck \(d + 1)") {
                // djay labels sections only after analysing a newly loaded song,
                // as a set waits before it maps (10–25 s for a new stream).
                let analysis = ContinuousClock.now
                while seconds(since: analysis) < 25, let r = djay?.read(d), r.bpm == nil || r.sectionBars == nil || r.section.isEmpty {
                    guard let link else { throw CancellationError() }
                    try await link.wait(0.25)
                }
                let before = djay?.read(d)
                let sections = try await scanStructure(d)
                guard let start = before?.remaining, let after = djay?.read(d).remaining,
                      abs(start - after) <= 1, sections.count >= 2, jumpSize(d)?.lowercased() == "phrase" else {
                    throw BridgeIssue("Could not verify a section jump and the original clock.")
                }
                evidence?.feature("map", d, "verified \(sections.count) sections and return")
            }
        }
        try await extrasCrossfader(attempt)
        try await extrasEQ(attempt)
        try await extrasKnobs(attempt)
        try await extrasSongFX(attempt)
        try await extrasLoops(attempt)
        try await extrasTempo(attempt)
        try await extrasJog(attempt)
        try await extrasFaders(attempt)
        try checkOwnership()
        await cleanUp(after: false)
        try checkOwnership()
        _ = try await confirmMotion(live: nil)
        try checkOwnership()
        evidence?.finalPaused = true
        evidence?.completed = true
        say("Feature check finished · both decks paused. See individual control results.")
    }
}
