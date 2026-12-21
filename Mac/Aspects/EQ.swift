import AppKit

// EQ: smooth sweeps, bass swaps on the 1, mid/high trades, vocal carves and
// short rhythmic stabs. Kill toggles are used only for stabs (and the legacy
// eqKill/eqRestore steps); everything else is an eased lane ramp.
//
// djay 6 steps Low/Mid/High EQ exactly 5 % per AXIncrement (live probe,
// 21 Dec 2026), 50 % neutral. Every ramp target is snapped onto the step
// lattice of the owner's original value, so the knob can always walk back to
// that exact value: a 53 % knob ducks to 3 %, not 0 %, and returns to 53 %.

struct EQState {
    // A stab may interrupt a duck. Release returns to the duck, cleanup
    // returns to originalEQ (the value before Relay touched this band).
    var killed = [Lane: Double]()
    var targets = [Lane: Double]()
    /// Largest difference between a restored band and its original, for the report.
    var residual = 0.0
}

extension Engine {
    private func bandIndex(_ band: Band) -> Int { Band.allCases.firstIndex(of: band)! }

    private func readEQ(_ lane: Lane) throws -> Double {
        guard let value = laneValue(lane), (0...1).contains(value) else {
            throw BridgeIssue("Can't read \(lane).")
        }
        return value
    }

    /// The reachable value nearest to `goal` on the 5 % lattice through the
    /// band's original (or current) value. Keeps every restore exact.
    func eqLattice(_ deck: Int, _ band: Band, _ goal: Double, from now: Double) -> Double {
        let anchor = originalEQ[deck][bandIndex(band)] ?? now
        let q = laneQuantum(.eq(deck, band))
        guard q > 0, q.isFinite else { return goal }
        var v = anchor + ((goal - anchor) / q).rounded() * q
        while v < -1e-9 { v += q }
        while v > 1 + 1e-9 { v -= q }
        return abs(v - anchor) < 1e-9 ? anchor : max(0, min(1, v))
    }

    private func verifyEQ(_ deck: Int, _ band: Band, at goal: Double) async throws {
        let lane = Lane.eq(deck, band)
        guard try await confirmLane(lane, at: goal),
              let actual = laneValue(lane), abs(actual - goal) <= laneQuantum(lane) * 0.6 else {
            caps["eqSweep"] = false
            evidence?.feature(band.rawValue, deck, "failed")
            throw BridgeIssue("Couldn't confirm \(lane).")
        }
        if let original = originalEQ[deck][bandIndex(band)], goal == original {
            eqState.residual = max(eqState.residual, abs(actual - original))
            evidence?.extra["eqRestoreResidual"] = eqState.residual
            guard abs(actual - original) <= 0.005 else {
                evidence?.feature(band.rawValue, deck, "restore failed")
                throw BridgeIssue("An EQ band no longer matches its original value.")
            }
        }
        evidence?.feature(band.rawValue, deck, "read \(Int((actual * 100).rounded()))%")
    }

    // Legacy kill/restore and paired rhythmic stabs share the same ownership.
    // Restore (kill false) returns the band exactly to the owner's value:
    // eased over two beats when the deck is audible, at once when silent.
    func eq(_ deck: Int, _ band: Band, _ kill: Bool) async throws {
        guard let link else { throw CancellationError() }
        let lane = Lane.eq(deck, band)
        let i = bandIndex(band)
        if !kill && originalEQ[deck][i] == nil { return }
        let now = try readEQ(lane)
        if kill {
            guard now > 0.01, eqState.killed[lane] == nil else { return }
            guard !rampActive(lane) else { throw BridgeIssue("Can't stab a moving \(lane).") }
            if originalEQ[deck][i] == nil { originalEQ[deck][i] = now }
            eqState.killed[lane] = now
            try await toggleEQ(deck, band, kill: true, link: link)
            return
        }
        automation.ramps[lane] = nil
        eqState.targets[lane] = nil
        if eqState.killed[lane] != nil && now <= 0.01 {
            try await toggleEQ(deck, band, kill: false, link: link)
        }
        eqState.killed[lane] = nil
        guard let original = originalEQ[deck][i] else { return }
        if playing(deck), let current = laneValue(lane), abs(current - original) > laneQuantum(lane) * 1.5 {
            let beat = 60 / max(60, min(200, decks[deck].tempo ?? 128))
            ramp(lane, to: original, seconds: 2 * beat, curve: .sCurve)
            try await settle(lane, timeout: 2 * beat + 4)
        }
        try await verifyEQ(deck, band, at: original)
        originalEQ[deck][i] = nil
    }

    private func toggleEQ(_ deck: Int, _ band: Band, kill: Bool, link: DjayLink) async throws {
        try link.press(.eqKill(deck, band))
        for _ in 0..<10 {
            if let value = laneValue(.eq(deck, band)), (value <= 0.01) == kill {
                evidence?.feature(band.rawValue, deck, kill ? "cut" : "restored")
                return
            }
            try automationTick()
            try await link.wait(0.008)
        }
        evidence?.feature(band.rawValue, deck, "failed")
        throw BridgeIssue("Couldn't confirm \(band.rawValue) EQ toggle.")
    }

    // A nil destination means the user's original setting, including boosts.
    // A full cut (or reopening one) needs at least one beat on an eased curve.
    func startEQSweep(_ deck: Int, _ band: Band, to: Double?, beats: Double, beat: Double, curve: Curve) throws {
        let lane = Lane.eq(deck, band)
        let i = bandIndex(band)
        let now = try readEQ(lane)
        guard let wanted = to ?? originalEQ[deck][i] else { return }
        guard (0...1).contains(wanted) else { throw BridgeIssue("Unsafe EQ target on \(lane).") }
        let goal = eqLattice(deck, band, wanted, from: now)
        let full = (goal <= 0.01 || now <= 0.01) && abs(goal - now) >= 0.2
        guard beats > 0, beat > 0, (beats * beat).isFinite,
              !full || (beats >= 1 && curve != .linear),
              eqState.killed[lane] == nil, now > 0.01 || originalEQ[deck][i] != nil else {
            throw BridgeIssue("Unsafe sweep or existing kill on \(lane).")
        }
        if originalEQ[deck][i] == nil { originalEQ[deck][i] = now }
        ramp(lane, to: goal, beats: beats, beat: beat, curve: curve)
        guard rampActive(lane) || abs(now - goal) < laneQuantum(lane) * 0.5 else {
            throw BridgeIssue("Couldn't start \(lane).")
        }
        eqState.targets[lane] = goal
    }

    private func checkEQ(_ deck: Int, _ band: Band, wait: Bool) async throws {
        let lane = Lane.eq(deck, band)
        guard let goal = eqState.targets[lane] else { return }
        try automationTick()
        if rampActive(lane) {
            // Never wait out a ramp during a timed move. Grid corrections
            // can make a checkpoint early. Finish it at the handoff boundary.
            guard wait else { return }
            try await settle(lane, timeout: (automation.ramps[lane]?.seconds ?? 0) + 4)
        }
        try await verifyEQ(deck, band, at: goal)
        eqState.targets[lane] = nil
        let i = bandIndex(band)
        if originalEQ[deck][i] == goal { originalEQ[deck][i] = nil }
    }

    func finishEQMoves() async throws {
        for deck in 0...1 {
            for band in Band.allCases { try await checkEQ(deck, band, wait: true) }
        }
    }

    /// Exact restore of every band Relay touched on this deck, sweeps included.
    func tidyEQ(_ deck: Int) async {
        for band in Band.allCases {
            let lane = Lane.eq(deck, band)
            guard originalEQ[deck][bandIndex(band)] != nil || eqState.killed[lane] != nil else {
                eqState.targets[lane] = nil
                continue
            }
            do { try await eq(deck, band, false) }
            catch {
                evidence?.feature(band.rawValue, deck, "restore failed")
                note("Couldn't restore deck \(deck + 1) \(band.rawValue) EQ.")
            }
        }
    }

    func cleanUpEQ() async {
        for deck in 0...1 { await tidyEQ(deck) }
    }

    private func eqBands(_ step: MoveStep) throws -> [Band] {
        let raw = step.strings["bands"] ?? step.strings["band"] ?? step.text ?? "mid"
        let names = raw.split(whereSeparator: { ",+ ".contains($0) })
        let bands = names.compactMap { Band(rawValue: String($0)) }
        guard !bands.isEmpty, bands.count == names.count, Set(bands).count == bands.count else { throw BridgeIssue("Invalid EQ bands.") }
        return bands
    }

    func performEQ(_ step: MoveStep, _ ctx: StepContext) async throws {
        let paired = ["eq.swap", "eq.check", "eq.trade"]
        guard let curve = Curve(rawValue: step.strings["curve"] ?? "sCurve"),
              ["in", "out"].contains(step.deck) || (step.deck == "mix" && paired.contains(step.action))
        else { throw BridgeIssue("Invalid EQ step.") }
        if step.action == "eq.trade" {
            // Mids/highs only: the bass changes hands with eq.swap on the 1.
            let bands = try eqBands(step)
            let beats = step.options["beats"] ?? 8
            let floor = step.options["floor"] ?? 0.3
            guard step.deck == "mix", !bands.contains(.low), beats >= 1, (0.05..<0.5).contains(floor), curve != .linear else {
                throw BridgeIssue("An EQ trade moves mids or highs over at least a beat.")
            }
            for band in bands {
                try startEQSweep(ctx.from, band, to: floor, beats: beats, beat: ctx.beat, curve: curve)
                try startEQSweep(ctx.to, band, to: nil, beats: beats, beat: ctx.beat, curve: curve)
            }
            evidence?.feature("eqTrade", ctx.to, bands.map(\.rawValue).joined(separator: "+"))
            return
        }
        guard let band = Band(rawValue: step.strings["band"] ?? step.text ?? "low") else { throw BridgeIssue("Invalid EQ band.") }
        let deck = ctx.deck
        let lane = Lane.eq(deck, band)
        let i = bandIndex(band)
        let beats = step.options["beats"] ?? (step.action == "eq.swap" ? 1 : 4)
        switch step.action {
        case "eq.ramp":
            guard let goal = step.options["to"] else { throw BridgeIssue("Missing EQ target.") }
            try startEQSweep(deck, band, to: goal, beats: beats, beat: ctx.beat, curve: curve)
        case "eq.restore":
            // Eased return to the owner's value. A stab still held is let go first.
            if eqState.killed[lane] != nil, let link {
                if try readEQ(lane) <= 0.01 { try await toggleEQ(deck, band, kill: false, link: link) }
                eqState.killed[lane] = nil
            }
            guard beats >= 0.5, curve != .linear || beats >= 4 else { throw BridgeIssue("An EQ restore must be eased.") }
            try startEQSweep(deck, band, to: nil, beats: beats, beat: ctx.beat, curve: curve)
        case "eq.carve":
            // Dip a band (usually incoming mids under a vocal) by a share of its level.
            let depth = step.options["depth"] ?? 0.4
            guard (0.1...0.8).contains(depth), beats >= 1 else { throw BridgeIssue("A carve dips 10–80 % over at least a beat.") }
            let base = try originalEQ[deck][i] ?? readEQ(lane)
            try startEQSweep(deck, band, to: base * (1 - depth), beats: beats, beat: ctx.beat, curve: curve)
            evidence?.feature("eqCarve", deck, "\(band.rawValue) −\(Int((depth * 100).rounded()))%")
        case "eq.swap":
            let floor = step.options["floor"] ?? (band == .low ? 0.05 : 0.3)
            guard step.deck == "mix", band != .low || (step.beat == 0 && beats >= 1),
                  (0.05..<0.5).contains(floor), originalEQ[ctx.to][i] != nil else {
                throw BridgeIssue("EQ swap needs a prepared incoming band and bass on a downbeat.")
            }
            let now = try readEQ(lane)
            guard abs(now - eqLattice(ctx.to, band, floor, from: now)) <= laneQuantum(lane) * 0.6 else {
                throw BridgeIssue("EQ swap needs the incoming band ducked first.")
            }
            try startEQSweep(ctx.from, band, to: floor, beats: beats, beat: ctx.beat, curve: curve)
            try startEQSweep(ctx.to, band, to: nil, beats: beats, beat: ctx.beat, curve: curve)
        case "eq.check":
            if step.deck == "mix" { try await checkEQ(ctx.from, band, wait: false) }
            try await checkEQ(deck, band, wait: false)
        case "eq.stab":
            try await eq(deck, band, true)
        case "eq.release":
            guard let previous = eqState.killed[lane], let link else { return }
            if try readEQ(lane) <= 0.01 { try await toggleEQ(deck, band, kill: false, link: link) }
            eqState.killed[lane] = nil
            try await verifyEQ(deck, band, at: previous)
            if originalEQ[deck][i] == previous { originalEQ[deck][i] = nil }
        default: throw BridgeIssue("Unknown EQ step \(step.action).")
        }
    }

    /// Live check with both decks paused: every band on deck 2 dips and
    /// eases back through the real step verbs, then one bass swap runs across
    /// the two paused decks. Every band must read exactly what it read before.
    func extrasEQ(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {
        let beat = 0.3
        func run(_ action: String, _ deck: String, _ arg: [String: Any], at: Double = 0) async throws {
            guard let s = MoveStep(["beat": at, "do": action, "deck": deck, "arg": arg]) else {
                throw BridgeIssue("Invalid EQ check step.")
            }
            try await performEQ(s, StepContext(from: 0, to: 1, deck: deck == "out" ? 0 : 1, beat: beat, holdLimit: nil))
        }
        func snapshot() throws -> [[Double]] {
            try (0...1).map { d in try Band.allCases.map { try readEQ(.eq(d, $0)) } }
        }
        func requireUnchanged(_ before: [[Double]]) throws {
            let after = try snapshot()
            let worst = zip(before.joined(), after.joined()).map { abs($0 - $1) }.max() ?? 0
            evidence?.extra["eqCheckResidual"] = worst
            guard worst <= 0.005 else { throw BridgeIssue("An EQ band didn't return exactly to its setting.") }
        }
        for band in Band.allCases {
            try await attempt("\(band.rawValue) EQ ramp down and back") {
                try requirePausedDecks()
                let before = try snapshot()
                do {
                    try await run("eq.ramp", "in", ["band": band.rawValue, "to": 0.1, "beats": 2, "curve": "easeOut"])
                    try await finishEQMoves()
                    try await run("eq.restore", "in", ["band": band.rawValue, "beats": 2, "curve": "sCurve"])
                    try await finishEQMoves()
                    try requireUnchanged(before)
                    evidence?.extra["eqStep"] = automation.quantum["eq"]
                } catch {
                    await cleanUpEQ()
                    throw error
                }
            }
        }
        try await attempt("bass swap on the 1") {
            try requirePausedDecks()
            let before = try snapshot()
            do {
                try await run("eq.ramp", "in", ["band": "low", "to": 0.05, "beats": 2, "curve": "easeOut"], at: -8)
                try await finishEQMoves()
                try await run("eq.swap", "mix", ["band": "low", "floor": 0.05, "beats": 2])
                try await finishEQMoves()
                await cleanUpEQ()
                try requireUnchanged(before)
                evidence?.feature("eqSwap", 1, "restored")
            } catch {
                await cleanUpEQ()
                throw error
            }
        }
    }
}
