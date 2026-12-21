import AppKit

struct EQState {
    // A stab may interrupt a duck. Release returns to the duck, cleanup
    // returns to originalEQ (the value before Relay touched this band).
    var killed = [Lane: Double]()
    var targets = [Lane: Double]()
}

extension Engine {
    private func readEQ(_ lane: Lane) throws -> Double {
        guard let value = laneValue(lane), (0...1).contains(value) else {
            throw BridgeIssue("Can't read \(lane).")
        }
        return value
    }

    private func verifyEQ(_ deck: Int, _ band: Band, at goal: Double) async throws {
        let lane = Lane.eq(deck, band)
        guard try await confirmLane(lane, at: goal),
              let actual = laneValue(lane), abs(actual - goal) <= laneQuantum(lane) * 0.6 else {
            caps["eqSweep"] = false
            evidence?.feature(band.rawValue, deck, "failed")
            throw BridgeIssue("Couldn't confirm \(lane).")
        }
        evidence?.feature(band.rawValue, deck, "read \(Int((actual * 100).rounded()))%")
    }

    // Legacy kill/restore and paired rhythmic stabs share the same ownership.
    func eq(_ deck: Int, _ band: Band, _ kill: Bool) async throws {
        guard let link else { throw CancellationError() }
        let lane = Lane.eq(deck, band)
        let i = Band.allCases.firstIndex(of: band)!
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
        if let original = originalEQ[deck][i] {
            try await verifyEQ(deck, band, at: original)
            originalEQ[deck][i] = nil
        }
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
    func startEQSweep(_ deck: Int, _ band: Band, to: Double?, beats: Double, beat: Double, curve: Curve) throws {
        let lane = Lane.eq(deck, band)
        let i = Band.allCases.firstIndex(of: band)!
        let now = try readEQ(lane)
        guard let goal = to ?? originalEQ[deck][i] else { return }
        guard beats > 0, beat > 0, (beats * beat).isFinite, (0...1).contains(goal),
              goal != 0 || (beats >= 1 && curve != .linear),
              eqState.killed[lane] == nil, now > 0.01 || originalEQ[deck][i] != nil else {
            throw BridgeIssue("Unsafe sweep or existing kill on \(lane).")
        }
        if originalEQ[deck][i] == nil { originalEQ[deck][i] = now }
        ramp(lane, to: goal, beats: beats, beat: beat, curve: curve)
        guard rampActive(lane) else { throw BridgeIssue("Couldn't start \(lane).") }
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
        let i = Band.allCases.firstIndex(of: band)!
        if originalEQ[deck][i] == goal { originalEQ[deck][i] = nil }
    }

    func finishEQMoves() async throws {
        for deck in 0...1 {
            for band in Band.allCases { try await checkEQ(deck, band, wait: true) }
        }
    }

    func tidyEQ(_ deck: Int) async {
        for band in Band.allCases where originalEQ[deck][Band.allCases.firstIndex(of: band)!] != nil {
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

    func performEQ(_ step: MoveStep, _ ctx: StepContext) async throws {
        guard let band = Band(rawValue: step.strings["band"] ?? step.text ?? "low"),
              let curve = Curve(rawValue: step.strings["curve"] ?? "sCurve"),
              ["in", "out"].contains(step.deck) || (step.deck == "mix" && ["eq.swap", "eq.check"].contains(step.action))
        else { throw BridgeIssue("Invalid EQ step.") }
        let deck = ctx.deck
        let lane = Lane.eq(deck, band)
        let beats = step.options["beats"] ?? (step.action == "eq.swap" ? 1 : 4)
        switch step.action {
        case "eq.ramp", "eq.restore":
            let goal = step.action == "eq.restore" ? nil : step.options["to"]
            guard goal != nil || step.action == "eq.restore" else { throw BridgeIssue("Missing EQ target.") }
            try startEQSweep(deck, band, to: goal, beats: beats, beat: ctx.beat, curve: curve)
        case "eq.swap":
            let floor = step.options["floor"] ?? (band == .low ? 0.05 : 0.3)
            guard step.deck == "mix", band != .low || step.beat.truncatingRemainder(dividingBy: 4) == 0,
                  (0.05..<0.5).contains(floor),
                  originalEQ[ctx.to][Band.allCases.firstIndex(of: band)!] != nil,
                  abs(try readEQ(lane) - floor) <= laneQuantum(lane) * 0.6 else {
                throw BridgeIssue("EQ swap needs a prepared incoming band and bass on a downbeat.")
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
            let i = Band.allCases.firstIndex(of: band)!
            if originalEQ[deck][i] == previous { originalEQ[deck][i] = nil }
        default: throw BridgeIssue("Unknown EQ step \(step.action).")
        }
    }

    func extrasEQ(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {
        for band in Band.allCases {
            try await attempt("\(band.rawValue) EQ sweep and return") {
                try requirePausedDecks()
                do {
                    let before = try readEQ(.eq(1, band))
                    try startEQSweep(1, band, to: before > 0.25 ? before - 0.15 : before + 0.15,
                                     beats: 2, beat: 0.3, curve: .sCurve)
                    try await finishEQMoves()
                    try startEQSweep(1, band, to: nil, beats: 2, beat: 0.3, curve: .sCurve)
                    try await finishEQMoves()
                    evidence?.extra["eqStep"] = automation.quantum["eq"]
                } catch {
                    await tidyEQ(1)
                    throw error
                }
            }
        }
    }
}
