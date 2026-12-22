import AppKit

// The colour filter on each deck, and the brake. Echo, Flanger and Gate are in
// SongFX.swift.

private enum KnobJob: Hashable { case breathe(Int) }

struct KnobsState {
    fileprivate var original = [Int: Double]()
    fileprivate var target = [Int: Double]()
    fileprivate var jobs = [KnobJob: (token: UUID, task: Task<Void, Never>)]()
}

extension Engine {
    // MARK: Background job (breathing filter)

    // Jobs never block the move runner. Each checks its token before acting,
    // so a reset state or a newer request silently retires it.
    private func jobAlive(_ key: KnobJob, _ token: UUID) -> Bool {
        flowState.hasControl && !Task.isCancelled && knobsState.jobs[key]?.token == token && !(link?.cancelled ?? true)
    }

    private func startJob(_ key: KnobJob, label: String, deck: Int,
                          _ work: @escaping @MainActor (UUID) async throws -> Void) {
        stopJob(key)
        let token = UUID()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do { try await work(token) } catch {
                if self.jobAlive(key, token) {
                    self.evidence?.feature(label, deck, "failed")
                    self.note("Couldn't finish the \(label) on deck \(deck + 1).")
                }
            }
            if self.knobsState.jobs[key]?.token == token { self.knobsState.jobs[key] = nil }
        }
        knobsState.jobs[key] = (token, task)
    }

    private func stopJob(_ key: KnobJob) {
        knobsState.jobs[key]?.task.cancel()
        knobsState.jobs[key] = nil
    }

    // A plain clock sleep: the main wait loops already tick the lanes, and a
    // job must not swallow their errors.
    private func sleep(until deadline: ContinuousClock.Instant, _ key: KnobJob, _ token: UUID) async throws {
        while ContinuousClock.now < deadline {
            guard jobAlive(key, token) else { throw CancellationError() }
            try await ContinuousClock().sleep(until: min(deadline, .now.advanced(by: .milliseconds(8))))
        }
        guard jobAlive(key, token) else { throw CancellationError() }
    }

    // MARK: Filters

    // Preserve the exact starting position, including non-neutral positions
    // in checks and legacy moves. Never drive a slider to a clipped end stop
    // if that would leave the original outside its 5% increment grid.
    private func startFilter(_ deck: Int, to target: Double, beats: Double, beat: Double, curve: Curve) throws {
        let lane = Lane.filter(deck)
        guard beats.isFinite, beats >= 0, beat.isFinite, beat > 0, (beats * beat).isFinite,
              (0...1).contains(target), let current = laneValue(lane), (0...1).contains(current) else {
            throw BridgeIssue("Invalid or unreadable filter on deck \(deck + 1).")
        }
        let original = knobsState.original[deck] ?? current
        let steps = (target - original) / 0.05
        guard abs(steps - steps.rounded()) < 0.0001 else {
            throw BridgeIssue("The filter target isn't reachable in 5% steps.")
        }
        knobsState.original[deck] = original
        knobsState.target[deck] = target
        filterTouched.insert(deck)
        ramp(lane, to: target, beats: beats, beat: beat, curve: curve)
        guard rampActive(lane) || abs(current - target) < 0.0001 else {
            throw BridgeIssue("Couldn't start the filter sweep.")
        }
    }

    private func verifyFilter(_ deck: Int, at target: Double) async throws {
        let lane = Lane.filter(deck)
        guard knobsState.original[deck] != nil, !rampActive(lane),
              try await confirmLane(lane, at: target),
              let actual = laneValue(lane), abs(actual - target) < 0.0001 else {
            evidence?.feature("filter", deck, "failed")
            throw BridgeIssue("Couldn't confirm the filter on deck \(deck + 1).")
        }
        if let original = knobsState.original[deck], abs(original - actual) < 0.0001 {
            knobsState.original[deck] = nil
            knobsState.target[deck] = nil
            filterTouched.remove(deck)
            evidence?.feature("filter", deck, "restored")
        } else {
            evidence?.feature("filter", deck, "moved")
        }
    }

    // Hook for generic lane.ramp, so cleanup owns the original before the
    // very first tick. Named musical sweeps schedule their own confirmation.
    // A new sweep replaces any breathing movement on the same deck.
    func performFilterLane(_ step: MoveStep, _ ctx: StepContext) async throws {
        guard step.deck == "in" || step.deck == "out",
              let to = step.options["to"], (0.25...0.75).contains(to),
              let curve = Curve(rawValue: step.strings["curve"] ?? "sCurve") else {
            throw BridgeIssue("Invalid filter sweep.")
        }
        let beats = step.options["beats"] ?? 4
        stopJob(.breathe(ctx.deck))
        try startFilter(ctx.deck, to: to, beats: beats, beat: ctx.beat, curve: curve)
        if step.action == "lane.ramp", (step.options["wait"] ?? 0) > 0 {
            try await settle(.filter(ctx.deck), timeout: beats * ctx.beat + 1)
            try await verifyFilter(ctx.deck, at: to)
        }
    }

    func filterStep(_ deck: Int, _ steps: Int) async throws {
        guard steps != 0 else { return }
        guard let before = laneValue(.filter(deck)) else { throw BridgeIssue("Can't read the filter.") }
        let goal = max(0, min(1, before + Double(steps) * 0.05))
        if abs(goal - before) < 0.0001 { return }
        stopJob(.breathe(deck))
        try startFilter(deck, to: goal, beats: 0, beat: 1, curve: .sCurve)
        try await settle(.filter(deck), timeout: 1)
        try await verifyFilter(deck, at: goal)
    }

    /// Returns the filter to the exact position Relay found. On a playing
    /// deck the return is eased over about a third of a second, never a jump.
    func filterReset(_ deck: Int) async throws {
        stopJob(.breathe(deck))
        guard let original = knobsState.original[deck] else { return }
        let lane = Lane.filter(deck)
        // An interrupted sweep may still be queued. Cancel only this lane.
        automation.ramps[lane] = nil
        if let now = laneValue(lane), abs(now - original) > 0.06, djay?.read(deck).playing == true {
            ramp(lane, to: original, seconds: 0.35, curve: .sCurve)
            try await settle(lane, timeout: 2)
        }
        try await verifyFilter(deck, at: original)
    }

    /// `knob.breathe {depth, every, beats}`: a slow hypnotic swell. The filter
    /// leans `depth` away from where it is (positive = high-pass) and comes
    /// back once every `every` beats, for `beats` beats, on S-curves, and ends
    /// exactly where it started. Returns at once; a later sweep on the same
    /// deck takes over.
    private func breathe(_ deck: Int, depth: Double, every: Double, beats: Double, beat: Double) throws {
        let lane = Lane.filter(deck)
        let grid = (depth * 20).rounded()
        guard depth.isFinite, abs(depth * 20 - grid) < 0.0001, (1...4).contains(abs(grid)),
              every.isFinite, every >= 4, every.truncatingRemainder(dividingBy: 4) == 0,
              beats.isFinite, beats >= every, beats <= 256, beats.truncatingRemainder(dividingBy: every) == 0,
              beat.isFinite, beat > 0 else {
            throw BridgeIssue("Invalid filter breathing.")
        }
        guard !rampActive(lane), let base = laneValue(lane), (0.25...0.75).contains(base + depth) else {
            evidence?.feature("breathe", deck, "skipped")
            return
        }
        let peak = base + depth
        let half = every / 2 * beat
        let cycles = Int(beats / every)
        let began = ContinuousClock.now
        // Check reachability before the job owns anything.
        try startFilter(deck, to: peak, beats: every / 2, beat: beat, curve: .sCurve)
        evidence?.feature("breathe", deck, "started")
        let key = KnobJob.breathe(deck)
        startJob(key, label: "breathe", deck: deck) { [unowned self] token in
            for cycle in 0..<cycles {
                if cycle > 0 {
                    try startFilter(deck, to: peak, beats: every / 2, beat: beat, curve: .sCurve)
                }
                try await sleep(until: began.advanced(by: .seconds(half * Double(2 * cycle + 1))), key, token)
                try startFilter(deck, to: base, beats: every / 2, beat: beat, curve: .sCurve)
                try await sleep(until: began.advanced(by: .seconds(half * Double(2 * cycle + 2))), key, token)
            }
            // Let the last increment land, then read back exactly.
            try await sleep(until: .now.advanced(by: .milliseconds(150)), key, token)
            if rampActive(lane) { throw BridgeIssue("Filter breathing missed its return target.") }
            try await verifyFilter(deck, at: base)
            evidence?.feature("breathe", deck, "finished")
        }
    }

    // MARK: Brake

    // The brake stops a deck. The other song must be playing, fully across and
    // open before it can take sound away.
    private func playsAlone(_ incoming: Int) -> Bool {
        guard let djay, faderToward(incoming) == 1, !rampActive(.crossfader),
              !rampActive(.volume(incoming)), !rampActive(.gain(incoming)) else { return false }
        let r = djay.read(incoming)
        return r.playKnown && r.playing && (r.remaining ?? 0) > 2 &&
            (r.volume ?? 0) >= 0.5 && (r.gain ?? 0) > 0 &&
            (0.25...0.75).contains(r.filter ?? -1) && r.eq.contains { ($0 ?? 0) > 0.1 }
    }

    func brake(_ deck: Int) async throws {
        guard let link, let djay else { throw CancellationError() }
        let outgoing = djay.read(deck)
        guard options.fx, djay.menuAvailable(["Deck \(deck + 1)", "Brake"]),
              outgoing.playKnown, outgoing.playing, playsAlone(1 - deck) else {
            evidence?.feature("brake", deck, "skipped")
            return
        }
        try await verifyArrival(1 - deck)
        try link.press(.brake(deck))
        let began = ContinuousClock.now
        while seconds(since: began) < 1 {
            try await link.wait(0.008)
            try automationTick()
            let r = djay.read(deck)
            if r.playKnown && !r.playing && djay.read(1 - deck).playing {
                grids[deck] = nil
                movesState.outgoingPauseSeconds = seconds(since: started)
                setDeckState(deck, "Paused")
                evidence?.feature("brake", deck, "stopped")
                return
            }
        }
        evidence?.feature("brake", deck, "failed")
        throw BridgeIssue("Couldn't confirm the brake stop on deck \(deck + 1).")
    }

    func performKnobs(_ step: MoveStep, _ ctx: StepContext) async throws {
        switch step.action {
        case "knob.filter":
            try await performFilterLane(step, ctx)
        case "knob.confirm":
            guard step.deck == "in" || step.deck == "out", let to = step.options["to"],
                  knobsState.target[ctx.deck] == to else {
                throw BridgeIssue("Invalid filter confirmation.")
            }
            try automationTick()
            try await verifyFilter(ctx.deck, at: to)
        case "knob.breathe":
            guard step.deck == "in" || step.deck == "out" else { throw BridgeIssue("Invalid filter breathing.") }
            try breathe(ctx.deck, depth: step.options["depth"] ?? 0.1, every: step.options["every"] ?? 8,
                        beats: step.options["beats"] ?? 32, beat: ctx.beat)
        case "fx.brake":
            guard step.deck == "out" else { throw BridgeIssue("Only the outgoing deck can brake.") }
            guard (ctx.holdLimit ?? 1) >= 1 else {
                evidence?.feature("brake", ctx.from, "skipped")
                return
            }
            try await brake(ctx.from)
        default: throw BridgeIssue("Unknown knob step \(step.action).")
        }
    }

    /// Exact restore: stop the job and return the filter to the very value
    /// Relay first read.
    func tidyKnobs(_ deck: Int) async {
        stopJob(.breathe(deck))
        guard flowState.hasControl, link?.cancelled == false else { return }
        if knobsState.original[deck] != nil {
            do { try await filterReset(deck) }
            catch { note("Couldn't restore the filter on deck \(deck + 1).") }
        }
    }

    func cleanUpKnobs() async {
        for deck in 0...1 { await tidyKnobs(deck) }
    }

    /// Live check on two paused decks: filter sweep and back, and a short
    /// breathing cycle. Everything is left as found.
    func extrasKnobs(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {
        try requirePausedDecks()
        for deck in 0...1 {
            try await attempt("Filter sweeps on deck \(deck + 1)") {
                for goal in [0.65, 0.35] {
                    try self.requirePausedDecks()
                    try self.startFilter(deck, to: goal, beats: 2, beat: 0.5, curve: .sCurve)
                    try await self.settle(.filter(deck), timeout: 2)
                    try await self.verifyFilter(deck, at: goal)
                }
                try await self.filterReset(deck)
                guard self.knobsState.original[deck] == nil else { throw BridgeIssue("The filter didn't return.") }
            }
            await tidyKnobs(deck)
            try await attempt("Filter breathing on deck \(deck + 1)") {
                try self.requirePausedDecks()
                // One 4-beat swell at 0.25 s per beat: up and back in a second.
                try self.breathe(deck, depth: 0.1, every: 4, beats: 4, beat: 0.25)
                let began = ContinuousClock.now
                while self.knobsState.jobs[.breathe(deck)] != nil, self.seconds(since: began) < 3 {
                    try await self.idle(0.05)
                }
                guard self.knobsState.jobs[.breathe(deck)] == nil, self.knobsState.original[deck] == nil else {
                    throw BridgeIssue("The filter didn't breathe back to where it was.")
                }
            }
            await tidyKnobs(deck)
        }
        try requirePausedDecks()
    }
}
