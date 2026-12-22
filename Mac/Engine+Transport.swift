import AppKit
import JavaScriptCore

/// Whole-second djay counters can repeat across multiple polls. A lit Play
/// button is independent evidence and cannot satisfy this progress check.
struct PlaybackProgress {
    enum Reading { case waiting, advanced, stalled, seek, unknown }
    private(set) var previous: Double?
    private var observedAt: Double?
    private var unchangedSince: Double?
    private var samples = 0
    private var lastSampleCounted = 0.0
    private(set) var advancedAt: Double?
    /// Seconds the clock moved at the last unexpected jump (positive = forward).
    private(set) var jump: Double?
    /// Set for a deck that Relay is about to start. djay then shifts the song
    /// onto the beat, which can turn its whole-second clock back by one.
    private var alignUntil: Double?

    init(startingAt time: Double? = nil) { alignUntil = time.map { $0 + 1.5 } }

    mutating func observe(remaining value: Double?, at time: Double, looping: Bool = false) -> Reading {
        guard time.isFinite, time >= 0, let value, value.isFinite, value > 0,
              time >= (observedAt ?? 0) else { return .unknown }
        if looping { self = PlaybackProgress(); return .waiting }
        defer { previous = value; observedAt = time }
        guard let before = previous, let last = observedAt else {
            unchangedSince = time
            lastSampleCounted = time
            samples = 1
            return .waiting
        }
        let change = before - value
        if let end = alignUntil, advancedAt == nil, time <= end, change < -0.5, change >= -1.01 {
            alignUntil = nil            // once only
            return .waiting
        }
        if change < -0.5 || change > 2 + (time - last) * 1.5 { jump = change; return .seek }
        if change >= 0.9 {
            advancedAt = time
            unchangedSince = time
            lastSampleCounted = time
            samples = 1
            return .advanced
        }
        if time - lastSampleCounted >= 0.08 {
            lastSampleCounted = time
            samples += 1
        }
        return samples >= 3 && time - (unchangedSince ?? time) >= 2.5 ? .stalled : .waiting
    }

    func recentlyMoving(at time: Double) -> Bool {
        guard let advancedAt, let observedAt, time >= observedAt else { return false }
        return time - advancedAt <= 1.65 && time - observedAt <= 0.4
    }
}

/// A stopped reading is actionable only with a still, readable clock over
/// at least one complete display second. Missing data breaks the streak.
struct StopEvidence {
    private var first: Double?
    private var clock: Double?
    private var count = 0

    mutating func observe(playing: Bool?, clock value: Double?, at seconds: Double) -> Bool {
        guard playing == false, let value, value.isFinite else {
            self = StopEvidence()
            return false
        }
        if clock != value { clock = value; first = seconds; count = 0 }
        count += 1
        return count >= 3 && seconds - (first ?? seconds) >= 1.2
    }
}

extension Engine {
    func playing(_ deck: Int) -> Bool { djay?.read(deck).playing == true }

    func play(_ deck: Int) async throws {
        guard let djay, let link else { throw CancellationError() }
        let state = djay.read(deck)
        guard state.playKnown, !state.playing, !state.title.isEmpty, normalized(state.title) == flowState.loadedTitles[deck],
              (state.remaining ?? 0) > 0, djay.toggleState("Play / Pause", 1 - deck) == false,
              (faderToward(deck) ?? 0) >= 0.995 else {
            flowState.hasControl = false
            throw BridgeIssue("Can't verify the opening song and parked decks before Play.")
        }
        flowState.progress[deck] = PlaybackProgress()
        _ = flowState.progress[deck].observe(remaining: state.remaining, at: seconds(since: started))
        setDeckState(deck, "Starting")
        lastPress[deck] = .now
        try djay.press(djay.deckName("Play / Pause", deck))
        for _ in 0..<30 {
            try await link.wait(0.05)
            let r = djay.read(deck)
            if r.playKnown, r.playing {
                guard normalized(r.title) == flowState.loadedTitles[deck] else {
                    flowState.hasControl = false
                    throw BridgeIssue("The opening song changed during Play. Control released.")
                }
                setDeckState(deck, "Playing")
                note("Deck \(deck + 1) playing")
                return
            }
        }
        throw BridgeIssue("Deck \(deck + 1) didn't start. One Play press was sent.")
    }

    /// This runs after any same-window recovery. Prior arrival checks can
    /// be several seconds old by the time the Play/Pause toggle is available.
    func verifyPauseTarget(_ deck: Int) throws {
        guard let djay, flowState.hasControl else { throw CancellationError() }
        let other = 1 - deck
        if flowState.loadingTitle != nil {
            guard (faderToward(deck) ?? 1) <= 0.005,
                  djay.toggleState("Play / Pause", other) == (flowState.live == other),
                  normalized(djay.value(djay.deckName("Title", other)) ?? "") == flowState.loadedTitles[other] else {
                flowState.hasControl = false
                throw BridgeIssue("The mixer changed during the masked load. Pause withheld.")
            }
            return
        }
        // The last song can end alone: djay leaves a deck empty when it
        // refuses a song.
        guard ownsPair(orEmpty: movesState.startedIncoming ? nil : other) else {
            flowState.hasControl = false
            throw BridgeIssue("The deck pair changed. Pause withheld.")
        }
        if movesState.startedIncoming, let out = movesState.out {
            if other != out { try sampleIncomingClock(other, force: true) }
            guard djay.toggleState("Play / Pause", other) == true, (faderToward(other) ?? 0) >= 0.995,
                  (laneValue(.volume(other)) ?? 0) > 0,
                  flowState.progress[other].recentlyMoving(at: seconds(since: started)) else {
                if try pairUnreadable() { throw WindowUnavailable() }    // pause() looks again
                flowState.hasControl = false
                throw BridgeIssue("Lost live coverage before Pause. Control released.")
            }
        } else {
            guard flowState.live == deck, (faderToward(deck) ?? 0) >= 0.995,
                  djay.toggleState("Play / Pause", other) == false, options.pauseAtEnd,
                  !options.userInitiatedSet, CheckEvidence.token != nil else {
                flowState.hasControl = false
                throw BridgeIssue("The check no longer owns the last deck. Pause withheld.")
            }
        }
    }

    func pause(_ deck: Int) async throws {
        guard let djay, let link else { throw CancellationError() }
        let title = normalized(djay.read(deck).title)
        try await link.recoveringWindow {
            let state = djay.read(deck)
            guard state.playKnown, !title.isEmpty, normalized(state.title) == title,
                  title == (flowState.loadedTitles[deck] ?? flowState.loadingTitle) else {
                flowState.hasControl = false
                throw BridgeIssue("Can't verify Pause on deck \(deck + 1).")
            }
            guard state.playing else { return }
            guard !flowState.pausePending.contains(deck) else { throw BridgeIssue("Pause was already sent.") }
            setDeckState(deck, "Pausing")
            try verifyPauseTarget(deck)
            try djay.press(djay.deckName("Play / Pause", deck))
            flowState.pausePending.insert(deck)
        }
        for _ in 0..<30 {
            try await link.wait(0.05)
            let r = djay.read(deck)
            guard normalized(r.title) == title else {
                flowState.hasControl = false
                throw BridgeIssue("The song changed during Pause. Control released.")
            }
            if r.playKnown, !r.playing {
                flowState.pausePending.remove(deck)
                if movesState.running, movesState.out == deck, movesState.outgoingPauseSeconds == nil {
                    movesState.outgoingPauseSeconds = seconds(since: started)
                }
                grids[deck] = nil
                flowState.progress[deck] = PlaybackProgress()
                setDeckState(deck, "Paused")
                note("Deck \(deck + 1) paused")
                return
            }
        }
        throw BridgeIssue("Deck \(deck + 1) didn't pause. One Pause press was sent.")
    }

    /// No further automatic changes (including cleanup presses) when the
    /// owner takes over. A single flicker suspends the runner for a recheck.
    func checkLive(_ live: Int) async throws {
        guard let djay, let link else { throw CancellationError() }
        var stopped = StopEvidence()
        let began = ContinuousClock.now
        repeat {
            let r = djay.read(live)
            if let expected = flowState.loadedTitles[live], !r.title.isEmpty, normalized(r.title) != expected {
                flowState.hasControl = false
                throw BridgeIssue("The live song changed. Control released.")
            }
            let position = faderToward(live)
            if let f = position, f < 0.995 {
                flowState.hasControl = false
                throw BridgeIssue("The crossfader moved. Relay released control.")
            }
            if position != nil, !r.title.isEmpty, r.playKnown, r.playing, let value = r.remaining, value > 0 {
                let other = 1 - live
                if flowState.hasControl, flowState.loadingTitle == nil {
                    let title = normalized(djay.value(djay.deckName("Title", other)) ?? "")
                    let still = djay.toggleState("Play / Pause", other) == false
                    // A song that Relay asked for may still arrive and start.
                    let late = flowState.pendingStream == other && (title == flowState.pendingTitle ||
                        still && FlowPolicy.settlingTitle(title, requested: flowState.pendingTitle, previous: flowState.previousTitle))
                    guard still && title == flowState.loadedTitles[other] || late else {
                        flowState.hasControl = false
                        throw BridgeIssue("The parked deck changed. Control released.")
                    }
                }
                let result = flowState.progress[live].observe(remaining: value, at: seconds(since: started),
                                                               looping: ownedLoop.contains(live) || rollHidesClock(live))
                if result == .stalled || result == .seek {
                    grids[live] = nil
                    flowState.hasControl = false
                    throw BridgeIssue(result == .seek ? "The live clock jumped. Control released." :
                        "The live clock is frozen while Play is active. Control released.")
                }
                if result != .unknown { return }
            }
            if stopped.observe(playing: r.playKnown ? r.playing : nil, clock: r.remaining, at: seconds(since: began)) {
                grids[live] = nil
                flowState.hasControl = false
                throw BridgeIssue("The live deck stopped. Control released.")
            }
            try await link.wait(0.61)
        } while seconds(since: began) < 3.2
        flowState.hasControl = false
        throw BridgeIssue("Can't verify the live deck's transport and clock. Control released.")
    }

    /// The display has one-second steps. Retry a late redraw, but never
    /// infer motion or a pause from a missing clock.
    func confirmMotion(live: Int?) async throws -> [Bool] {
        guard let djay else { throw CancellationError() }
        if let live { try await checkLive(live) }
        var before = [djay.read(0), djay.read(1)]
        for attempt in 0...2 {
            // A retry starts from a fresh sample and waits a full display redraw,
            // so one transient reading can't fail every attempt.
            if attempt > 0 {
                if let late = flowState.pendingStream, isLateSong(late, djay.read(late)) {
                    // checkLive has just seen the opener play. Settle around it.
                    flowState.live = live
                    try await settleSilentDeck(late)
                }
                before = [djay.read(0), djay.read(1)]
            }
            try await idle(1.25)
            if let live { try await checkLive(live) }
            let after = [djay.read(0), djay.read(1)]
            let moving = (0...1).map { i -> Bool in
                guard let a = before[i].remaining, let b = after[i].remaining else { return false }
                return i == live ? a - b >= 0.9 : abs(a - b) >= 0.9
            }
            let verified = (0...1).allSatisfy { i in
                let empty = i != live && before[i].title.isEmpty && after[i].title.isEmpty &&
                    before[i].remaining == nil && after[i].remaining == nil
                let clocks = before[i].remaining != nil && after[i].remaining != nil
                let same = normalized(before[i].title) == flowState.loadedTitles[i] &&
                    normalized(after[i].title) == flowState.loadedTitles[i] && before[i].artist == after[i].artist
                return same && (empty || clocks) && before[i].playKnown && before[i].playing == (i == live) &&
                    after[i].playKnown && after[i].playing == (i == live) && moving[i] == (i == live)
            }
            if !verified, attempt < 2 { continue }
            evidence?.clocks.append(ClockSample(live: live.map { $0 + 1 } ?? 0,
                before: before.map { $0.remaining ?? -1 }, after: after.map { $0.remaining ?? -1 },
                playing: after.map { $0.playing }, moving: moving, capturedSeconds: seconds(since: started)))
            guard verified else {
                flowState.hasControl = false
                throw BridgeIssue("Can't confirm both decks' clocks. Control released.")
            }
            flowState.live = live
            return moving
        }
        throw CancellationError()
    }
}
