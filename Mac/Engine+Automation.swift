import AppKit

extension Engine {
    /// djay's current value of a lane, nil when it isn't readable.
    func laneValue(_ lane: Lane) -> Double? {
        guard let djay else { return nil }
        switch lane {
        case .crossfader: return djay.crossfader()
        case .songFX(let d, let slot, let param): return songFXValue(d, slot: slot, parameter: param)
        case .eq(let d, let b): return Parse.percent(djay.value(djay.deckName(["Low EQ", "Mid EQ", "High EQ"][Band.allCases.firstIndex(of: b)!], d)))
        case .filter(let d): return Parse.percent(djay.value(djay.deckName("Filter", d)))
        case .volume(let d): return Parse.percent(djay.value(djay.deckName("Line volume", d)))
        case .gain(let d): return Parse.percent(djay.value(djay.deckName("Gain", d)))
        case .tempo(let d): return Parse.percent(djay.value(djay.deckName("Tempo", d)))
        }
    }

    /// One step of a lane, in djay's own units.
    func laneQuantum(_ lane: Lane) -> Double {
        switch lane {
        case .crossfader: return 0.02
        case .tempo(let d): return Lane.tempoStep(bpm: decks[d].bpm)
        default: return automation.quantum[lane.kind] ?? 0.05
        }
    }

    private func sendLaneStep(_ lane: Lane, up: Bool) throws {
        guard let djay, let link else { throw CancellationError() }
        try guardMixInput()
        switch lane {
        case .crossfader: try link.press(.crossfadeStep(up ? .right : .left))
        case .tempo(let d): try link.press(.tempo(d, up: up))
        case .songFX(let d, let slot, let param): try stepSongFX(d, slot: slot, parameter: param, up: up)
        case .eq(let d, let b): try djay.step(djay.deckName(["Low EQ", "Mid EQ", "High EQ"][Band.allCases.firstIndex(of: b)!], d), up: up)
        case .filter(let d): filterTouched.insert(d); try djay.step(djay.deckName("Filter", d), up: up)
        case .volume, .gain: try sendFaderStep(lane, up: up)
        }
    }
    private func minGap(_ lane: Lane) -> Double {
        switch lane {
        case .crossfader: return 0.012
        case .tempo: return 0.04
        default: return 0.015
        }
    }

    /// Starts a smooth move of one control, or retargets one already moving.
    /// Non-blocking: `automationTick()` sends the steps. `seconds` 0 jumps.
    func ramp(_ lane: Lane, to target: Double, seconds: Double, curve: Curve = .sCurve) {
        guard target.isFinite && seconds.isFinite && seconds >= 0 else {
            note("Invalid duration or target for \(lane)")
            return
        }
        let range: ClosedRange<Double> = lane.kind == "tempo" ? -0.5...0.5 : 0...1
        let goal = min(range.upperBound, max(range.lowerBound, target))
        let now = laneValue(lane)
        guard let now else { note("Can't read the \(lane) · move skipped"); return }
        if !rampsActive { automation.lastTick = nil }
        let old = automation.ramps[lane]
        let base = old?.sent ?? now
        var next = Ramp(lane: lane, from: base, to: goal, start: .now, seconds: max(0, seconds),
                        curve: curve, sent: base, lastSend: nil, lastRead: .now)
        if let old { next.inherit(old) }
        automation.ramps[lane] = next
    }
    func ramp(_ lane: Lane, to target: Double, beats: Double, beat: Double, curve: Curve = .sCurve) {
        ramp(lane, to: target, seconds: beats * beat, curve: curve)
    }
    /// A song that plays alone goes on with its tempo ride where it stopped.
    /// In a mix every control stays tied to the beat.
    func holdTempoRide(for pause: Double) {
        guard link?.mixing?() == false else { return }
        for lane in Array(automation.ramps.keys) where lane.kind == "tempo" { automation.ramps[lane]?.hold(for: pause) }
    }
    var rampsActive: Bool { !automation.ramps.isEmpty }
    func rampActive(_ lane: Lane) -> Bool { automation.ramps[lane] != nil }

    /// Drops ramps without moving anything further (a deck that stops, or the end of a session).
    func cancelRamps(on deck: Int?) {
        for lane in Array(automation.ramps.keys) where deck == nil || lane.deck == deck {
            automation.ramps[lane] = nil
        }
    }

    /// Advances every active ramp by the steps now due. Call it every few
    /// milliseconds from any wait loop; it returns at once when nothing moves.
    func automationTick() throws {
        let now = ContinuousClock.now
        let active = rampsActive || crossfaderState.pending != nil
        defer {
            if active { automation.work.insert(milliseconds: seconds(since: now) * 1000) }
        }
        automation.recordTick(now)
        for lane in Array(automation.ramps.keys) {
            guard var ramp = automation.ramps[lane] else { continue }
            let learn = automation.quantum[lane.kind] == nil && lane.kind != "crossfader" && lane.kind != "tempo"
            do {
                let result = try ramp.advance(at: .now, quantum: laneQuantum(lane), learn: learn,
                                              gap: minGap(lane), sentAt: { .now }, read: { laneValue(lane) },
                                              send: { try sendLaneStep(lane, up: $0) })
                if let q = result.quantum { automation.quantum[lane.kind] = q }
                if result.finished {
                    automation.ramps[lane] = nil
                    automation.finished += 1
                } else {
                    automation.ramps[lane] = ramp
                }
            } catch is WindowUnavailable {
                // djay is redrawing its window. The control stays where it is
                // until the next wait has found the same window again, or has
                // given up on it.
                automation.ramps[lane] = ramp
                return
            } catch {
                if error is CrossfaderTakeover { flowState.hasControl = false }
                automation.ramps[lane] = nil
                // An effect is decoration: drop its sweep and play on. The next
                // wait still stops everything if djay itself is out of reach.
                if case let .songFX(deck, slot, _) = lane, flowState.hasControl, link?.cancelled == false,
                   !(error is CancellationError) {
                    songFXLaneLost(deck, slot: slot, error)
                    continue
                }
                automation.failed += 1
                evidence?.feature("lane.\(lane.kind)", lane.deck ?? 0, "failed")
                throw error
            }
        }
        // A shortcut (slam/cut) can still have a pending readback when no
        // continuous lane is active.
        try verifyCrossfader()
    }

    /// Waits until a lane (or every lane) has arrived, ticking meanwhile.
    func settle(_ lane: Lane? = nil, timeout: Double = 8) async throws {
        guard let link else { throw CancellationError() }
        let began = ContinuousClock.now
        while lane.map({ automation.ramps[$0] != nil }) ?? rampsActive {
            try automationTick()
            if seconds(since: began) > timeout {
                if let lane { automation.ramps[lane] = nil } else { cancelRamps(on: nil) }
                automation.failed += 1
                throw BridgeIssue("Timed out waiting for the mixer to reach its target.")
            }
            try await link.wait(0.008)
        }
    }

    /// Final readback: moves a lane the last step or two if djay rounded.
    func confirmLane(_ lane: Lane, at value: Double) async throws -> Bool {
        guard let actual = laneValue(lane) else { return false }
        let q = laneQuantum(lane)
        if abs(actual - value) <= q * 0.6 { return true }
        automation.corrected += 1
        ramp(lane, to: value, seconds: 0)
        try await settle(lane, timeout: 2)
        return abs((laneValue(lane) ?? actual) - value) <= q * 0.6
    }

    /// Tick timing for the report: how steady Relay's clock stayed.
    func tickJitter() -> [String: Double] {
        automation.jitter.percentiles
    }

    /// Generic `lane.ramp` step: {lane: "eq.low"|"filter"|"volume"|"gain"|"xf"|"tempo",
    /// to: 0…1, beats: n, curve: "sCurve"|…, wait: 1 to block until it arrives}.
    func performLane(_ step: MoveStep, _ ctx: StepContext) async throws {
        guard step.action == "lane.ramp", let name = step.strings["lane"], let lane = Lane.parse(name, deck: ctx.deck),
              let to = step.options["to"] else { throw BridgeIssue("Unknown lane step \(step.action).") }
        let beats = step.options["beats"] ?? 4
        guard (0.125...256).contains(beats), to.isFinite, ctx.beat > 0, ctx.beat.isFinite,
              let curve = Curve(rawValue: step.strings["curve"] ?? "sCurve") else {
            throw BridgeIssue("A mixer ramp needs a finite target, duration and curve.")
        }
        // Direct lanes share the same readback, safety and restoration
        // rules as the corresponding technique. Never bypass ownership.
        switch lane {
        case .songFX: throw BridgeIssue("Effects have their own steps.")
        case .tempo:
            try await performTempo(step, ctx)
        case .eq(let d, let band):
            guard options.eq, caps["eqSweep"] != false else { throw BridgeIssue("EQ sweeps are unavailable.") }
            try startEQSweep(d, band, to: to, beats: beats, beat: ctx.beat, curve: curve)
        case .crossfader:
            // The generic lane uses an absolute value. xf.ramp points
            // towards the incoming channel, even when it is on the left.
            guard let xf = MoveStep(["beat": step.beat, "do": "xf.ramp", "deck": "mix",
                    "arg": ["to": ctx.to == 1 ? to : 1 - to, "beats": beats, "curve": curve.rawValue] as [String: Any]]) else {
                throw BridgeIssue("Invalid crossfader ramp.")
            }
            try await performCrossfader(xf, ctx)
        case .filter: return try await performFilterLane(step, ctx)
        case .volume, .gain:
            try await performFaders(step, ctx)
        }
        if (step.options["wait"] ?? 0) > 0 { try await settle(lane, timeout: beats * ctx.beat + 4) }
    }
}
