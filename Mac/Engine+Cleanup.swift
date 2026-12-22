import AppKit

/// Decide whether one of two playing decks is a safe place to finish an
/// interrupted overlap. Never attempt a second Play press to rescue a stall.
enum HandoffRecovery {
    static func destination(out: Int, playing: [Bool?], remaining: [Double?], volume: [Double?],
                            fader: Double?, startedIncoming: Bool, pauseConfirmed: Bool) -> Int? {
        guard out == 0 || out == 1, startedIncoming, !pauseConfirmed,
              playing == [true, true], remaining.count == 2, volume.count == 2,
              let fader, (0...1).contains(fader) else { return nil }
        let dominant = fader > 0.5 ? 1 : fader < 0.5 ? 0 : out
        for d in [dominant, 1 - dominant] {
            let share = d == 1 ? fader : 1 - fader
            if share > 0.01, let level = volume[d], level > 0.01, level <= 1,
               let time = remaining[d], time.isFinite, time > 3 { return d }
        }
        return nil
    }
}

extension Engine {
    /// Returns the now silent outgoing deck to its previous settings.
    func tidy(_ deck: Int) async {
        cancelRamps(on: deck)
        guard flowState.hasControl, !Task.isCancelled else { return }
        await tidyLoops(deck)
        await tidyKnobs(deck)
        await tidySongFX(deck)
        await tidyEQ(deck)
        await tidyFaders(deck)
        await tidyPads(deck)
        await tidyJog(deck)
        await tidyTempo(deck)
    }

    /// A mix that fails must not end the night. While Relay still holds
    /// control it brings djay back to one playing song and both decks' own
    /// settings. Returns the deck that plays on, or nil if the set has to end.
    func recoverMix(after error: Error, from out: Int) async -> Int? {
        for deck in 0...1 { rollOff(deck) }
        cancelRamps(on: nil)
        crossfaderState.pending = nil
        flowState.emergencyKey = nil
        releaseUI()
        guard flowState.failedMixes < 3, flowState.hasControl, !(error is CancellationError), !Task.isCancelled,
              let djay, let link, !link.cancelled else { return nil }
        flowState.failedMixes += 1
        note("Mix interrupted · \(error.localizedDescription)")
        do {
            try await link.recoveringWindow {}
            if movesState.startedIncoming, movesState.outgoingPauseSeconds == nil {
                // A Play press that djay hasn't shown yet can still take effect.
                let began = ContinuousClock.now
                while djay.toggleState("Play / Pause", 1 - out) != true, seconds(since: began) < 2.5 { try await link.wait(0.05) }
                flowState.handoffStart = movesState.incomingStartSeconds ?? self.seconds(since: started)
                if djay.toggleState("Play / Pause", 1 - out) == true { await recoverOverlap() }
            }
            // A parked song that djay started by itself: silent, so stop it.
            if !movesState.startedIncoming, djay.toggleState("Play / Pause", 1 - out) == true,
               djay.toggleState("Play / Pause", out) == true, (faderToward(out) ?? 0) >= 0.995, ownsPair() {
                try djay.press(djay.deckName("Play / Pause", 1 - out))
                let began = ContinuousClock.now
                while djay.toggleState("Play / Pause", 1 - out) != false, seconds(since: began) < 2 { try await link.wait(0.05) }
                note("djay started deck \(2 - out) by itself · Relay paused it")
            }
            let playing = (0...1).map { djay.toggleState("Play / Pause", $0) }
            guard let keep = playing.firstIndex(of: true), playing[1 - keep] == false, ownsPair() else { return nil }
            if (faderToward(keep) ?? 0) < 0.995 { try await jump(to: keep) }
            movesState = MovesState()
            loopsState.endedEarly = []
            flowState.live = keep
            try await checkLive(keep)
            // An old link can arrive after the failed attempt. Resolve it
            // before the silent deck is unlinked or the next glide starts.
            try await awaitPendingSync()
            try await checkLive(keep)
            guard ownsPair(), djay.toggleState("Play / Pause", 1 - keep) == false else { return nil }
            // The silent deck first, with its tempo. The song that is heard
            // gets its bass, filter and level back and keeps its tempo.
            await tidy(1 - keep)
            await tidyLoops(keep)
            await tidyKnobs(keep)
            await tidySongFX(keep)
            await tidyEQ(keep)
            await tidyFaders(keep)
            try requireFadersRestored(keep)
            refresh()
            recheckGrid(keep)
            followPartialMap(keep)
            try await checkLive(keep)
            flowState.recoveredMixes += 1
            evidence?.extra["recoveredMixes"] = flowState.recoveredMixes
            say("Deck \(keep + 1) plays on · the set continues")
            return keep
        } catch {
            note("The set can't continue · \(error.localizedDescription)")
            return nil
        }
    }

    /// An interrupted loop leaves the song behind its bar grid. Keep the grid
    /// only while djay's own bar count agrees; otherwise measure it again.
    private func recheckGrid(_ deck: Int) {
        let r = decks[deck]
        if let grid = grids[deck], let i = locate(deck, r), let left = r.sectionBars, let end = startBar(deck, i + 1) {
            let shown = end - Double(left)
            if (shown - 0.35...shown + 1.35).contains(grid.bar(at: .now)) { return }
        }
        grids[deck] = nil
    }

    /// Recover just a mix that Relay started. Do not chase the controls
    /// after Release, after the operator changes songs, or during a dialog.
    private func recoverOverlap() async {
        guard let out = movesState.out, movesState.startedIncoming, let djay, let link,
              flowState.hasControl, !link.cancelled, !Task.isCancelled else { return }
        guard ownsPair() else { flowState.hasControl = false; return }
        do {
            // Give any last in-flight step time to appear in the AX display.
            try await link.wait(0.15)
            let position = djay.crossfader()
            var before = [DeckReading](), clocks = [Double?](), choice: Int?
            // The louder song stays. Give its clock three chances to prove it
            // is moving before settling on the other one.
            for _ in 0..<3 {
                before = [djay.read(0), djay.read(1)]
                guard before.allSatisfy({ $0.playKnown && $0.playing }), ownsPair() else { return }
                try await link.wait(1.25)
                let state = [djay.read(0), djay.read(1)]
                // A Play indicator can point at a frozen stream. Only finish
                // onto a genuinely advancing, still-owned deck.
                clocks = (0...1).map { d in
                    guard let initial = before[d].remaining, let after = state[d].remaining,
                          (0.9...3.0).contains(initial - after), before[d].artist == state[d].artist,
                          before[d].title == state[d].title else { return nil }
                    return after
                }
                choice = HandoffRecovery.destination(out: out,
                    playing: state.map { $0.playKnown ? $0.playing : nil }, remaining: clocks,
                    volume: (0...1).map { laneValue(.volume($0)) }, fader: position,
                    startedIncoming: movesState.startedIncoming, pauseConfirmed: movesState.outgoingPauseSeconds != nil)
                if let choice, (faderToward(choice) ?? 0) >= 0.5 { break }
            }
            guard let keep = choice else { return }
            let now = seconds(since: started)
            flowState.progress[keep] = PlaybackProgress()
            _ = flowState.progress[keep].observe(remaining: before[keep].remaining, at: max(0, now - 1.25))
            _ = flowState.progress[keep].observe(remaining: clocks[keep], at: now)
            let stop = 1 - keep
            try await link.wait(0.08)
            guard ownsPair(), let first = position, let current = djay.crossfader(), abs(first - current) <= 0.005,
                  djay.toggleState("Play / Pause", keep) == true, djay.toggleState("Play / Pause", stop) == true else {
                flowState.hasControl = false
                return
            }
            if (faderToward(keep) ?? 0) < 0.995 { try await jump(to: keep) }
            try await verifyArrival(keep)
            try await pause(stop)
            try await checkLive(keep)
            movesState = MovesState()
            evidence?.extra["recoveredDeck"] = keep + 1
            note("Interrupted mix · deck \(keep + 1) continues alone")
        } catch {
            evidence?.feature("overlap", out, "recovery failed")
            note("Could not confirm a single live deck. Check djay's mixer.")
        }
    }

    /// Only a runner check can park its own remaining track on failure.
    private func parkFailedCheck() async {
        guard CheckEvidence.token != nil, options.pauseAtEnd, !options.userInitiatedSet,
              flowState.hasControl, let live = flowState.live, ownsPair(orEmpty: 1 - live), let djay,
              !flowState.pausePending.contains(live),
              evidence?.finalPaused == false, (faderToward(live) ?? 0) >= 0.995,
              djay.toggleState("Play / Pause", live) == true,
              djay.toggleState("Play / Pause", 1 - live) == false else { return }
        do {
            _ = try await confirmMotion(live: live)
            movesState = MovesState()
            try await endCheckPlayback(live)
            evidence?.extra["parkedAfterFailure"] = true
            note("Check failed · confirmed both decks paused")
        } catch {
            note("Check failed · could not verify both decks paused")
        }
    }

    func cleanUp(after failure: Bool) async {
        for deck in 0...1 { rollOff(deck) }     // first: this one needs no control
        cancelRamps(on: nil)
        crossfaderState.pending = nil
        guard flowState.hasControl, !Task.isCancelled, let link, !link.cancelled, (try? link.ensureControl()) != nil else { return }
        if failure {
            await recoverOverlap()
            await parkFailedCheck()
        }
        guard flowState.hasControl, !Task.isCancelled, !link.cancelled, (try? link.ensureControl()) != nil else { return }
        await cleanUpCrossfader()
        await cleanUpEQ()
        await cleanUpLoops()
        await cleanUpKnobs()
        await cleanUpSongFX()
        await cleanUpFaders()
        await cleanUpPads()
        await cleanUpJog()
        await cleanUpTempo()
        await cleanUpPhrase()
        await closeEffectsBar()
    }
}
