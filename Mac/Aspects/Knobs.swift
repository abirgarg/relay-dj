import AppKit

// Deck FX menu shortcuts are distinct from the separate Song FX tab.
// An Enabled toggle alone never identifies the effect behind that slot.
private enum FXSlot: Int, CaseIterable {
    case one = 1, two, three

    var expected: String { ["Echo", "Flanger", "Gate"][rawValue - 1] }
    var name: String { expected.lowercased() }

    init?(name: String) {
        guard let slot = FXSlot.allCases.first(where: { $0.name == name.lowercased() }) else { return nil }
        self = slot
    }

    func toggle(_ deck: Int) -> [String] { ["Deck \(deck + 1)", "FX", "FX \(rawValue) Enabled"] }

    @MainActor
    func status(_ deck: Int, in djay: DjayControls) -> Bool? {
        let path = toggle(deck)
        let assignment = ["Deck \(deck + 1)", "FX", "FX \(rawValue) Assignment", expected]
        // Echo 1 was exercised on the free layout. All other slots need
        // positive free evidence before the adapter may admit them.
        guard rawValue == 1, djay.menuAvailable(path), djay.menuAvailable(assignment),
              djay.menuChecked(assignment) == true else { return nil }
        return djay.menuChecked(path)
    }
}

private enum KnobJob: Hashable { case breathe(Int), release(Int) }

struct KnobsState {
    fileprivate var original = [Int: Double]()
    fileprivate var target = [Int: Double]()
    fileprivate var effect = [Int: FXSlot]()        // only switches we found off and turned on
    fileprivate var jobs = [KnobJob: (token: UUID, task: Task<Void, Never>)]()
}

extension Engine {
    // MARK: Background jobs (breathing filter, echo release)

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

    // MARK: FX

    func knobCapabilities(_ deck: Int) -> [String: Bool] {
        var available = [String: Bool]()
        for slot in FXSlot.allCases {
            let free = options.fx && djay.flatMap { slot.status(deck, in: $0) } == false
            available[slot.name] = free
            available["fx\(slot.rawValue)"] = free
        }
        return available
    }

    // Gate can erase a beat. Brake stops a deck. Require fresh play status
    // and an open incoming channel before either can take sound away.
    private func incomingAudible(_ incoming: Int, fullyAcross: Bool) -> Bool {
        guard let djay, let share = faderToward(incoming), ((fullyAcross ? 1.0 : 0.4)...1).contains(share),
              !rampActive(.volume(incoming)), !rampActive(.gain(incoming)),
              !fullyAcross || !rampActive(.crossfader) else { return false }
        if let fade = automation.ramps[.crossfader], (incoming == 1 ? fade.to : 1 - fade.to) < share { return false }
        let r = djay.read(incoming)
        return r.playKnown && r.playing && (r.remaining ?? 0) > 2 &&
            (r.volume ?? 0) >= 0.5 && (r.gain ?? 0) > 0 &&
            (0.25...0.75).contains(r.filter ?? -1) && r.eq.contains { ($0 ?? 0) > 0.1 }
    }

    // Return false only for an optional accent skipped before a write. Keep
    // ownership through missing readback so guarded cleanup can reconcile it.
    @discardableResult
    private func switchEffect(_ slot: FXSlot, _ deck: Int, on: Bool, pausedCheck: Bool = false) async throws -> Bool {
        guard let djay, let link else { throw CancellationError() }
        if !on && knobsState.effect[deck] != slot { return false }
        if on && pausedCheck { try requirePausedDecks() }
        let covered = !on || pausedCheck || slot != .three || incomingAudible(1 - deck, fullyAcross: false)
        // Recheck the assignment even when releasing a switch we owned.
        guard flowState.hasControl, !link.cancelled else { throw CancellationError() }
        let current = slot.status(deck, in: djay)
        if on {
            guard options.fx, covered, knobsState.effect[deck] == nil, current == false else {
                evidence?.feature(slot.name, deck, "skipped")
                return false
            }
            knobsState.effect[deck] = slot
            ownedFX.insert(deck)
        } else if current == nil {
            throw BridgeIssue("Can't read FX \(slot.rawValue) on deck \(deck + 1).")
        }
        if current != on {
            try djay.menu(slot.toggle(deck))
            let began = ContinuousClock.now
            repeat {
                try await link.wait(0.008)
                if djay.menuChecked(slot.toggle(deck)) == on { break }
            } while seconds(since: began) < 0.25
            guard slot.status(deck, in: djay) == on else {
                evidence?.feature(slot.name, deck, "failed")
                throw BridgeIssue("Couldn't confirm FX \(slot.rawValue) on deck \(deck + 1).")
            }
        }
        if !on {
            knobsState.effect[deck] = nil
            ownedFX.remove(deck)
        }
        evidence?.feature(slot.name, deck, on ? "on" : "restored")
        return true
    }

    func fx(_ deck: Int, _ on: Bool) async throws {
        if !on { stopJob(.release(deck)) }
        try await switchEffect(.one, deck, on: on)
    }

    /// `fx.echoThrow {beats}`: Echo on now (the last beat or word), off
    /// exactly `beats` beats after this step began, so the repeats carry over
    /// the cut. Waits inline when the next step leaves room, otherwise hands
    /// the release to a timed job and returns at once.
    private func echoThrow(_ deck: Int, beats: Double, beat: Double, holdLimit: Double?) async throws {
        guard beats.isFinite, (0.5...8).contains(beats), (beats * 4).rounded() == beats * 4,
              beat.isFinite, beat > 0 else { throw BridgeIssue("Invalid echo throw.") }
        let began = ContinuousClock.now
        let length = beats * beat
        let release = began.advanced(by: .seconds(length))
        stopJob(.release(deck))
        guard try await switchEffect(.one, deck, on: true) else { return }
        evidence?.extra["echoThrowBeats"] = beats
        if (holdLimit ?? .infinity) >= length + 0.05 {
            guard let link else { throw CancellationError() }
            while ContinuousClock.now < release {
                let left = ContinuousClock.now.duration(to: release)
                let s = Double(left.components.seconds) + Double(left.components.attoseconds) / 1e18
                try await link.wait(min(0.008, max(0, s)))
                try automationTick()
            }
            try await switchEffect(.one, deck, on: false)
            return
        }
        let key = KnobJob.release(deck)
        startJob(key, label: "echo", deck: deck) { [unowned self] token in
            try await sleep(until: release, key, token)
            try await switchEffect(.one, deck, on: false)
        }
    }

    func brake(_ deck: Int) async throws {
        guard let link, let djay else { throw CancellationError() }
        let outgoing = djay.read(deck)
        guard options.fx, djay.menuAvailable(["Deck \(deck + 1)", "Brake"]),
              outgoing.playKnown, outgoing.playing, incomingAudible(1 - deck, fullyAcross: true) else {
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

    // `{slot: 1|2|3}` or the legacy effect name ("echo", "flanger", "gate").
    private func requestedSlot(_ step: MoveStep) -> FXSlot? {
        if let n = step.options["slot"] { return FXSlot(rawValue: Int(exactly: n) ?? 0) }
        if let n = step.number { return FXSlot(rawValue: Int(exactly: n) ?? 0) }
        return (step.text ?? step.strings["effect"]).flatMap { FXSlot(name: $0) }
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
        case "fx.on", "fx.off":
            guard step.deck == "out", let slot = requestedSlot(step) else {
                throw BridgeIssue("Invalid effect request.")
            }
            if step.action == "fx.off" { stopJob(.release(ctx.from)) }
            try await switchEffect(slot, ctx.from, on: step.action == "fx.on")
        case "fx.echoThrow":
            guard step.deck == "out" else { throw BridgeIssue("Only the outgoing deck can throw an echo.") }
            try await echoThrow(ctx.from, beats: step.options["beats"] ?? step.number ?? 2,
                                beat: ctx.beat, holdLimit: ctx.holdLimit)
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

    /// Exact restore: stop jobs, release only the FX switch Relay turned on,
    /// and return the filter to the very value Relay first read.
    func tidyKnobs(_ deck: Int) async {
        stopJob(.breathe(deck))
        stopJob(.release(deck))
        guard flowState.hasControl, link?.cancelled == false else { return }
        if let slot = knobsState.effect[deck] {
            do { try await switchEffect(slot, deck, on: false) }
            catch { evidence?.feature(slot.name, deck, "failed") }
        }
        if knobsState.original[deck] != nil {
            do { try await filterReset(deck) }
            catch { note("Couldn't restore the filter on deck \(deck + 1).") }
        }
    }

    func cleanUpKnobs() async {
        for deck in 0...1 { await tidyKnobs(deck) }
    }

    /// Live check on two paused decks: filter sweep and back, a short
    /// breathing cycle, each free FX slot toggled and read back, and an echo
    /// throw that must release itself. Everything is left as found.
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
            for slot in FXSlot.allCases {
                try requirePausedDecks()
                guard options.fx, let djay, slot.status(deck, in: djay) == false else {
                    evidence?.feature(slot.name, deck, "unavailable")
                    continue
                }
                try await attempt("FX \(slot.rawValue) (\(slot.name)) on deck \(deck + 1)") {
                    guard try await self.switchEffect(slot, deck, on: true, pausedCheck: true) else {
                        throw BridgeIssue("The effect is unavailable.")
                    }
                    try await self.switchEffect(slot, deck, on: false)
                }
                await tidyKnobs(deck)
            }
            guard options.fx, let djay, FXSlot.one.status(deck, in: djay) == false else { continue }
            try await attempt("Echo throw on deck \(deck + 1)") {
                try self.requirePausedDecks()
                // Force the timed release path: two beats at 0.4 s.
                try await self.echoThrow(deck, beats: 2, beat: 0.4, holdLimit: 0)
                guard self.knobsState.effect[deck] == .one else { throw BridgeIssue("Echo didn't switch on.") }
                let began = ContinuousClock.now
                while self.knobsState.effect[deck] != nil, self.seconds(since: began) < 2 {
                    try await self.idle(0.05)
                }
                let late = self.seconds(since: began)
                self.evidence?.extra["echoReleaseSeconds"] = late
                guard self.knobsState.effect[deck] == nil, djay.menuChecked(FXSlot.one.toggle(deck)) == false else {
                    throw BridgeIssue("Echo didn't release itself.")
                }
            }
            await tidyKnobs(deck)
        }
        try requirePausedDecks()
    }
}
