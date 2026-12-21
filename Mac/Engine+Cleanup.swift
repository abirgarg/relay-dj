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
            let state = [djay.read(0), djay.read(1)]
            let position = djay.crossfader()
            guard let keep = HandoffRecovery.destination(out: out,
                playing: state.map { $0.playKnown ? $0.playing : nil }, remaining: state.map(\.remaining),
                volume: (0...1).map { laneValue(.volume($0)) }, fader: position,
                startedIncoming: movesState.startedIncoming, pauseConfirmed: movesState.outgoingPauseSeconds != nil)
            else { return }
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
            evidence?.extra["recoveredDeck"] = keep + 1
            note("Interrupted mix · deck \(keep + 1) continues alone")
        } catch {
            evidence?.feature("overlap", out, "recovery failed")
            note("Could not confirm a single live deck. Check djay's mixer.")
        }
    }

    func cleanUp(after failure: Bool) async {
        cancelRamps(on: nil)
        crossfaderState.pending = nil
        guard flowState.hasControl, !Task.isCancelled, let link, !link.cancelled, (try? link.ensureControl()) != nil else { return }
        if failure { await recoverOverlap() }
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
    }
}
