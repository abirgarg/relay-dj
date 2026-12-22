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
            let before = [djay.read(0), djay.read(1)]
            guard before.allSatisfy({ $0.playKnown && $0.playing }), ownsPair() else { return }
            try await link.wait(1.25)
            let state = [djay.read(0), djay.read(1)]
            // A Play indicator can point at a frozen stream. Only finish
            // onto a genuinely advancing, still-owned deck.
            let clocks: [Double?] = (0...1).map { d in
                guard let initial = before[d].remaining, let after = state[d].remaining,
                      (0.9...3.0).contains(initial - after), before[d].artist == state[d].artist,
                      before[d].title == state[d].title else { return nil }
                return after
            }
            guard let keep = HandoffRecovery.destination(out: out,
                playing: state.map { $0.playKnown ? $0.playing : nil }, remaining: clocks,
                volume: (0...1).map { laneValue(.volume($0)) }, fader: position,
                startedIncoming: movesState.startedIncoming, pauseConfirmed: movesState.outgoingPauseSeconds != nil)
            else { return }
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
            _ = try await confirmMotion(live: keep)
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
              flowState.hasControl, let live = flowState.live, ownsPair(), let djay,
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
