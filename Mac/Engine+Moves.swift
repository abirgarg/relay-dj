import AppKit
import JavaScriptCore

// Transitions: planning a handoff and running its steps on the bar grid.
extension Engine {
    // MARK: transitions
    struct HandoffPlan {
        var id: String
        var name: String
        var steps: [MoveStep]
        var target: Int?           // outgoing section whose end is the key moment; nil = the current one
        var entry: Int?            // incoming section to cue; nil = first downbeat
        var entryName = ""
        var entryOffset = 0        // bars from the start of that section to the cue; negative = a run-up
        var lead = 0               // bars the incoming deck plays before the key moment
        var tail = 1               // bars the outgoing deck plays after it
        var tempo = ""
        var harmony = ""
        var exit = ""
        var designedDrop = false
        var keyOffset = 0          // bars into the entry section where the incoming is at the key moment
        var context = ""           // section pair: groove, breakdown or build
        var controls = [String]()  // aspects the move relies on (evidence)
        var caps = [String: Bool]()  // capability flags the move was planned against
        var gridTarget: Double?    // absolute phrase line: inside a section, or on a verified partial grid
        /// The same steps, started where another plan has parked the song.
        func cued(like p: HandoffPlan) -> HandoffPlan {
            var plan = self
            plan.entry = p.entry
            plan.entryName = p.entryName
            plan.entryOffset = p.entryOffset
            plan.keyOffset = keyOffset + p.entryOffset
            return plan
        }
        var entryText: String { entryOffset < 0 ? "\(-entryOffset) bars before its \(entryName)" : entryName.isEmpty ? "" : "from its \(entryName)" }
    }

    func movingCaps(from out: Int) -> [String: Bool] {
        quantizeReady()
        var available = caps
        available["xfCurve"] = caps["xfCurve"] != false && readXFCurve() != nil
        available["phraseJump"] = (0...1).allSatisfy { jumpSize($0)?.lowercased() == "phrase" }
        available["earlyCue"] = available["phraseJump"] == true && caps["earlyCue"] != false
        for (name, enabled) in faderCapabilities(out) { available[name] = enabled }
        // Echo, Flanger and Gate: only where djay itself named them on this deck.
        for (name, enabled) in songFXCapabilities(out) { available[name] = enabled }
        available["fx"] = options.fx
        // Avoid undoing a user's existing kill, loop, filter or FX setting
        // when the move restores the controls it touched.
        if !options.eq || caps["eqSweep"] == false || decks.contains(where: { $0.eq.contains(where: { ($0 ?? 0) <= 0.01 }) }) { available["eq"] = false }
        if decks.contains(where: { abs(($0.filter ?? 0) - 0.5) > 0.01 }) { available["filter"] = false }
        if !options.loops || available["quantize"] != true ||
           decks.contains(where: { $0.loopBeats == nil || $0.loopOn }) ||
           (0...1).contains(where: { djay?.toggleState("Loop", $0) != false }) {
            available["loops"] = false
            available["rolls"] = false
        }
        if !options.fx { available["brake"] = false }
        if !options.sync { available["sync"] = false }
        available["drops"] = options.drops
        return available
    }

    /// Plans the next transition from both songs' structure: the key moment
    /// lands on a section boundary inside `window` (bars from now).
    func planNext(out: Int, index: Int, window: (min: Double, target: Double, max: Double)) throws -> HandoffPlan? {
        refresh()
        let a = decks[out], b = decks[1 - out]
        guard grids[out]?.provisional == false, !maps[out].isEmpty, !maps[1 - out].isEmpty, let pos = position(out) else { return nil }
        func side(_ d: Int, _ r: DeckReading, _ energyIndex: Int) -> [String: Any] {
            ["map": maps[d].map { ["name": $0.name, "bars": $0.bars] }, "bpm": r.tempo ?? r.bpm ?? 0,
             "nativeBpm": r.bpm ?? 0, "key": r.key, "complete": mapIsComplete(d),
             "energy": plan.indices.contains(energyIndex) ? plan[energyIndex].energy : 0.5]
        }
        var outSide = side(out, a, index - 1)
        outSide["index"] = pos.index
        outSide["barsLeft"] = pos.barsLeft
        outSide["originBar"] = flowState.observedBoundary[out]
        outSide["provisional"] = grids[out]?.provisional ?? false
        let capsNow = movingCaps(from: out)
        var ctx: [String: Any] = ["out": outSide, "in": side(1 - out, b, index),
                                  "window": ["min": window.min, "target": window.target, "max": window.max],
                                  "cueSeconds": 3.5,
                                  "caps": capsNow, "style": options.style, "recent": recentMoves, "index": index,
                                  "room": runway(out), "incomingRoom": b.remaining ?? 0]
        ctx.merge(setProgress(index)) { _, new in new }
        guard let m = try call("planHandoff", [ctx]).toDictionary(), let id = m["id"] as? String, id != "refused" else { return nil }
        // A swap inside a section is counted on the grid alone.
        if m["line"] != nil, grids[out] == nil { return nil }
        let steps = try decodeMoveSteps(m["steps"])
        func int(_ k: String) -> Int? { (m[k] as? Int) ?? (m[k] as? Double).map { Int($0) } }
        return HandoffPlan(id: id, name: m["name"] as? String ?? id, steps: steps, target: int("boundary"), entry: int("entry"),
                           entryName: m["entryName"] as? String ?? "", entryOffset: min(0, int("entryOffset") ?? 0), lead: int("lead") ?? 0, tail: int("tail") ?? 1,
                           tempo: m["tempo"] as? String ?? "", harmony: m["harmony"] as? String ?? "",
                           exit: [m["exitFrom"] as? String ?? "", m["exitTo"] as? String ?? ""].filter { !$0.isEmpty }.joined(separator: " → "),
                           designedDrop: m["designedDrop"] as? Bool == true,
                           keyOffset: int("keyOffset") ?? int("lead") ?? 0,
                           context: m["context"] as? String ?? "", controls: m["controls"] as? [String] ?? [], caps: capsNow,
                           gridTarget: grids[out] == nil ? nil : int("line").map(Double.init))
    }

    /// Where the set is (0…1) and the tempo it opened at, for the energy arc
    /// and the tempo lane's slow climb.
    func setProgress(_ index: Int) -> [String: Any] {
        let duration = max(1, Double(options.minutes) * 60)
        let progress = musicRemaining.isFinite ? 1 - musicRemaining / duration : Double(index) / Double(max(2, plan.count - 1))
        var info: [String: Any] = ["progress": min(1, max(0, progress)), "shape": options.shape]
        if let start = flowState.setStartBpm ?? plan.first?.bpm, start > 0 { info["setStart"] = start }
        info["songs"] = flowState.tempos
        return info
    }

    func decodeMoveSteps(_ raw: Any?) throws -> [MoveStep] {
        guard let items = raw as? [[String: Any]], !items.isEmpty, items.count <= 256 else {
            throw BridgeIssue("The planner didn't provide a bounded transition.")
        }
        return try items.map {
            guard let step = MoveStep($0) else { throw BridgeIssue("Invalid transition step. Nothing started.") }
            return step
        }
    }

    struct UnavailableWindow: LocalizedError {
        var errorDescription: String? { "No phrase with enough room for the planned transition." }
    }

    /// A verified eight-bar line can outlive the current label. A partial
    /// map never supplies a speculative Drop or a fabricated future section.
    func fixedPlan(_ id: String?, out: Int, outgoing: TrackRow, incoming: TrackRow, index: Int,
                   window: (min: Double, target: Double, max: Double)? = nil) throws -> HandoffPlan {
        refresh()
        let a = decks[out], b = decks[1 - out]
        let raw: [String: Any]
        let capsNow = movingCaps(from: out)
        var gridTarget: Double?
        if let id {
            var context: [String: Any] = ["bpm": a.tempo ?? a.bpm ?? outgoing.bpm, "nextBpm": b.tempo ?? b.bpm ?? incoming.bpm,
                "nativeBpm": a.bpm ?? 0, "nextNativeBpm": b.bpm ?? 0, "key": a.key, "nextKey": b.key, "style": options.style,
                "room": runway(out), "incomingRoom": b.remaining ?? 0, "recent": recentMoves]
            context.merge(setProgress(index)) { _, new in new }
            raw = try call("moveSteps", [id, capsNow, context]).toDictionary() as? [String: Any] ?? [:]
        } else {
            var ctx: [String: Any] = ["bpm": a.tempo ?? a.bpm ?? outgoing.bpm, "nextBpm": b.tempo ?? b.bpm ?? incoming.bpm,
                                      "nativeBpm": a.bpm ?? 0, "nextNativeBpm": b.bpm ?? 0,
                                      "key": a.key.isEmpty ? outgoing.key : a.key, "nextKey": b.key.isEmpty ? incoming.key : b.key,
                                      "energy": plan.indices.contains(index - 1) ? plan[index - 1].energy : 0.5,
                                      "nextEnergy": plan.indices.contains(index) ? plan[index].energy : 0.5,
                                      "index": index, "caps": capsNow, "style": options.style, "room": runway(out),
                                      "incomingRoom": b.remaining ?? 0, "recent": recentMoves]
            ctx.merge(setProgress(index)) { _, new in new }
            if let grid = grids[out], !grid.provisional, let window {
                let current = grid.bar(at: .now)
                let origin = flowState.observedBoundary[out]
                let latest = min(window.max, (runway(out) - 3) / grid.period - 10)
                if let ahead = FlowPolicy.phraseAhead(current: current - origin, earliest: window.min,
                                                       target: window.target, latest: latest) {
                    gridTarget = current + ahead
                    ctx["barsLeft"] = ahead
                }
            }
            if gridTarget == nil, let pos = position(out) {
                var left = pos.barsLeft
                if left < 2, pos.index + 1 < maps[out].count { left += Double(maps[out][pos.index + 1].bars) }
                ctx["barsLeft"] = left
            }
            // Past the mapped prefix: djay's own countdown is what the runway
            // check (barsToKeyFromLabels) measures, so size the move from it.
            if ctx["barsLeft"] == nil, let left = a.sectionBars, left >= 2 { ctx["barsLeft"] = Double(left) }
            guard ctx["barsLeft"] != nil else { throw UnavailableWindow() }
            raw = try call("chooseMove", [ctx]).toDictionary() as? [String: Any] ?? [:]
        }
        guard let move = raw["id"] as? String, raw["designedDrop"] as? Bool != true else {
            throw BridgeIssue("A fixed move needs a verified layered arrangement.")
        }
        if move == "refused" {
            if id == nil, let reason = raw["reason"] as? String, ["runway", "structure"].contains(reason) {
                throw UnavailableWindow()
            }
            throw BridgeIssue((raw["name"] as? String ?? "Transition unavailable") + ". The live deck keeps playing.")
        }
        let steps = try decodeMoveSteps(raw["steps"])
        let names = ["native": "djay transition", "blend": "Bass-swap blend", "longBlend": "Hypnotic bass-swap blend"]
        let pos = position(out)
        var target = gridTarget == nil ? pos?.index : nil
        if let c = target, let left = pos?.barsLeft, left < 2, c + 1 < maps[out].count { target = c + 1 }
        let keyOffset = (raw["keyOffset"] as? Int) ?? (raw["lead"] as? Int) ?? 0
        let entry = FlowPolicy.entry(maps[1 - out], offset: keyOffset)
        let tail = (raw["tail"] as? Int) ?? (raw["tail"] as? Double).map { Int($0) } ?? 9
        return HandoffPlan(id: move, name: raw["name"] as? String ?? names[move] ?? move, steps: steps, target: target,
                           entry: entry, entryName: entry.map { maps[1 - out][$0].name } ?? "", lead: raw["lead"] as? Int ?? 0, tail: tail,
                           tempo: raw["tempo"] as? String ?? "", harmony: raw["harmony"] as? String ?? "", exit: "",
                           designedDrop: false, keyOffset: keyOffset,
                           context: gridTarget == nil ? "fallback" : "phrase", controls: raw["controls"] as? [String] ?? [],
                           caps: capsNow, gridTarget: gridTarget)
    }

    /// Bars from now to the plan's key moment.
    func barsToKey(_ p: HandoffPlan, deck: Int) -> Double? {
        if let bar = p.gridTarget {
            guard let g = grids[deck], !g.provisional else { return nil }
            return bar - g.bar(at: .now)
        }
        if let target = p.target, let g = grids[deck], let end = startBar(deck, target + 1) { return end - g.bar(at: .now) }
        return barsToKeyFromLabels(p, deck: deck).map(Double.init)
    }
    func barsToKeyFromLabels(_ p: HandoffPlan, deck: Int) -> Int? {
        let r = decks[deck]
        guard let left = r.sectionBars else { return nil }
        guard let target = p.target else { return left }
        guard let index = locate(deck, r) else { return nil }
        if index > target { return -1 }
        return barsToEnd(of: target, deck: deck, index: index, left: left)
    }

    struct MoveTiming { var key: ContinuousClock.Instant; var slamMs: Int?; var byGrid: Bool; var corrections: Int; var movedMs: Int }

    /// Plays a move on the outgoing deck's bar grid. Beat 0 is the end of
    /// section `target`. With a grid the key moment is computed from it and
    /// kept fitted to djay's display until just before it arrives; without one
    /// (no readable structure) it falls back to djay's bar countdown.
    func runMove(_ p: HandoffPlan, from out: Int, spb: Double) async throws -> MoveTiming {
        guard let djay, let link else { throw CancellationError() }
        let into = 1 - out
        var beatSeconds = spb
        let bar = spb * 4
        func count(_ deck: Int) -> Int? {
            djay.value(djay.deckName("Current Section", deck)).flatMap { Int($0.replacingOccurrences(of: "−", with: "-")) }.flatMap { (-10000...10000).contains($0) ? abs($0) : nil }
        }
        // Loop lengths are set ahead so engaging a loop is a single press on the beat.
        guard grids[out]?.provisional != true else {
            throw BridgeIssue("The outgoing beat grid is still being measured. Relay kept the live deck.")
        }
        guard quantizeReady() else {
            throw BridgeIssue("Cannot confirm Beat quantization on both decks. Early transport presses withheld.")
        }
        try await prepareLoops(p.steps, from: out)
        let endBar = p.gridTarget ?? p.target.flatMap { startBar(out, $0 + 1) }
        if p.gridTarget != nil, grids[out] == nil { throw BridgeIssue("The planned phrase grid was lost.") }
        let byGrid = flowState.emergencyKey == nil && grids[out]?.provisional == false && endBar != nil
        let corrections0 = grids[out]?.corrections ?? 0, moved0 = grids[out]?.moved ?? 0
        var key: ContinuousClock.Instant? = flowState.emergencyKey ?? (byGrid ? grids[out]!.time(ofBar: endBar!) : nil)
        // Fallback: djay's countdown, averaged over the bar lines it shows.
        var index = locate(out, djay.read(out))
        var lastOut = count(out)
        var estimates = [Double]()
        let origin = ContinuousClock.now
        func anchor(_ value: Int, previous: Int?, at t: ContinuousClock.Instant) {
            if let previous, value > previous, index != nil { index! += 1 }
            let left: Int?
            if let target = p.target, let i = index { left = barsToEnd(of: target, deck: out, index: i, left: value) } else { left = value }
            guard let left else { return }
            estimates.append(seconds(since: origin) - seconds(since: t) + Double(left) * bar - 0.5)
            if estimates.count > 3 { estimates.removeFirst() }
            key = origin.advanced(by: .seconds(estimates.reduce(0, +) / Double(estimates.count)))
        }
        var pendingStart: (deck: Int, at: ContinuousClock.Instant, downbeat: ContinuousClock.Instant)?
        var lastRefresh = ContinuousClock.now
        var lastPoll = ContinuousClock.now
        var lastGridSample = ContinuousClock.now.advanced(by: .seconds(-1))
        func poll() throws {
            let now = ContinuousClock.now
            let fresh = seconds(since: lastPoll) < 0.03
            lastPoll = now
            let before = key.map { now < $0.advanced(by: .seconds(-0.25)) } ?? true
            if seconds(since: lastGridSample) < 0.012 { return }
            lastGridSample = now
            try settleRolls()
            if movesState.incomingStartSeconds != nil {
                sampleGrid(into)
                try sampleIncomingClock(into)
            }
            if byGrid {
                sampleGrid(out)
                // djay plays the commanded pitch at once; its display trails.
                if let ramp = automation.ramps[.tempo(out)], let native = decks[out].bpm, native > 40 {
                    grids[out]?.retime(240 / (native * (1 + ramp.sent)), at: now)
                }
                if let g = grids[out] {
                    beatSeconds = g.period / 4
                    if before { key = g.time(ofBar: endBar!) }
                }
            } else if flowState.emergencyKey == nil, let v = count(out) {
                if let l = lastOut, v != l {
                    if fresh && before { anchor(v, previous: l, at: now) } else if v > l, index != nil { index! += 1 }
                }
                lastOut = v
            }
        }
        func confirmStart(wait: Bool) async throws {
            guard let ps = pendingStart else { return }
            repeat {
                if djay.toggleState("Play / Pause", ps.deck) == true {
                    guard ownsPair() else {
                        flowState.hasControl = false
                        throw BridgeIssue("The incoming song changed during Play.")
                    }
                    movesState.incomingStartSeconds = seconds(since: started)
                    if let entry = p.entry {
                        anchorIncomingGrid(into, entry: entry, offset: p.entryOffset, at: ps.downbeat, period: 4 * beatSeconds)
                    }
                    pendingStart = nil
                    setDeckState(ps.deck, "Playing")
                    note("Deck \(ps.deck + 1) playing")
                    return
                }
                if seconds(since: ps.at) > 1.6 { throw BridgeIssue("Deck \(ps.deck + 1) didn't start. One Play press was sent.") }
                if wait { try await link.wait(0.03) }
            } while wait
        }
        while key == nil {
            try await link.wait(0.008)
            try poll()
            if seconds(since: origin) > 6 { throw BridgeIssue("djay's bar countdown isn't moving on deck \(out + 1).") }
        }
        let ordered = p.steps.enumerated().sorted { ($0.element.beat, $0.offset) < ($1.element.beat, $1.offset) }
        var slamMs: Int?
        var skippedLoops = Set<Int>()
        var overrunBars = 0.0   // the incoming intro loop ended early
        var dropVerified = false
        defer { movesState.dispatchDeadline = nil; releaseUI(); rollOff(out) }
        for (n, item) in ordered.enumerated() {
            let (offset, step) = item
            func due(_ s: MoveStep) -> ContinuousClock.Instant { key!.advanced(by: .seconds(s.beat * beatSeconds - s.lead(beatSeconds))) }
            movesState.dispatchDeadline = nil
            while ContinuousClock.now < due(step) {
                let wait = -seconds(since: due(step))
                if wait > 1.2 { if holdUI { releaseUI() } } else { holdUI = true }
                try await link.wait(min(0.008, max(0, wait)))
                try poll()
                if wait > 0.12 { try await confirmStart(wait: false) }
                if wait > 1.5, !rampsActive, crossfaderState.pending == nil,
                   seconds(since: lastRefresh) > 0.5 { refresh(); lastRefresh = .now; try poll() }
            }
            try Task.checkCancellation()
            guard flowState.hasControl, !link.cancelled, ownsPair() else {
                flowState.hasControl = false
                throw BridgeIssue("The loaded songs changed. Control released before the next step.")
            }
            let timedHit = ["play", "transition", "xf.slam", "xf.cut", "slam", "xfade"].contains(step.action)
            func lateNow() -> Bool {
                let at = due(step)
                let late = seconds(since: at)
                movesState.maxLateMs = max(movesState.maxLateMs, max(0, late) * 1000)
                if timedHit { movesState.dispatchDeadline = at.advanced(by: .seconds(0.5 * beatSeconds)) }
                return late > 0.5 * beatSeconds
            }
            let late = lateNow()
            let loopDeck = step.deck == "out" ? out : into
            let loopStart = ["loop.build", "loop.hold", "loop.extend", "loopSet", "loop"].contains(step.action)
            let loopChange = ["loopHalf", "loop.halve", "loop.release", "loopOff"].contains(step.action)
            if loopStart { skippedLoops.remove(loopDeck) }
            if (late && (loopStart || loopChange)) || (loopChange && skippedLoops.contains(loopDeck)) {
                // An intro extension changes the planned landing. Don't play
                // a different phrase when that essential preparation missed.
                if loopStart && loopDeck == into { throw BridgeIssue("The incoming loop setup missed its beat. Play withheld.") }
                skippedLoops.insert(loopDeck)
                if ownedLoop.contains(loopDeck) { try await loopOff(loopDeck) }
                movesState.skipped += 1
                note("Skipped late loop change · kept the track running")
                continue
            }
            if late && ["roll", "loop.roll", "loop.fill", "loop.rollTo", "pad.stab", "pad.juggle", "eq.stab", "xf.stab",
                        "jog.check", "jog.align", "jog.watch", "jog.bend", "phrase.check"].contains(step.action) {
                note("Skipped a late \(step.label.lowercased())")
                movesState.skipped += 1
                continue
            }
            try checkDispatchDeadline()
            if step.action == "play" {
                // One guarded press. No fader motion can precede its readback.
                let deck = step.deck == "out" ? out : into
                stepStarted(offset, step.label)
                guard deck == into, !movesState.startedIncoming,
                      djay.toggleState("Play / Pause", deck) == false,
                      djay.toggleState("Play / Pause", out) == true,
                      (faderToward(out) ?? 0) >= 0.995,
                      ownsPair() else {
                    try refuseStrayStart(deck)
                    flowState.hasControl = false
                    throw BridgeIssue("Deck or transport changed before the start. Control released.")
                }
                if p.designedDrop {
                    guard p.id == "switchUp", step.beat == 0, p.lead == 0, p.keyOffset == 0, p.entryOffset == 0,
                          byGrid, p.target != nil, p.caps["quantize"] == true, let entry = p.entry,
                          verifiedDropEntry(deck, entry: entry) else {
                        throw BridgeIssue("The mapped drop could not be verified. Play withheld.")
                    }
                    dropVerified = true
                }
                try beginIncomingClock(deck)
                setDeckState(deck, "Starting")
                try checkDispatchDeadline()
                let at = ContinuousClock.now
                lastPress[deck] = at
                try djay.press(djay.deckName("Play / Pause", deck))
                movesState.startedIncoming = true
                pendingStart = (deck, at, key!.advanced(by: .seconds(step.beat * beatSeconds)))
                continue
            }
            if step.action == "fade" || step.action == "xfade" || step.action == "slam" || (step.namespace == "xf" && step.action != "xf.curve") ||
               (step.namespace == "lane" && ["xf", "crossfader"].contains(step.strings["lane"] ?? "")) {
                try await confirmStart(wait: true)
                guard djay.toggleState("Play / Pause", into) == true else { throw BridgeIssue("The incoming deck stopped before the layer.") }
                if step.action == "fade" { releaseUI() }
                // Lane-aware: let the previous crossfader move land (it keeps
                // ticking with every other lane) instead of colliding with it.
                try await settleCrossfaderLane(limit: 1.5 * beatSeconds) { try poll() }
                try sampleIncomingClock(into, force: true)
                if ["xf.cut", "xf.slam", "slam", "xfade"].contains(step.action) {
                    let onOne = dropVerified && step.action == "xf.slam" && step.beat == 0 &&
                        movesState.incomingStartSeconds != nil && (faderToward(out) ?? 0) >= 0.995 &&
                        (laneValue(.volume(into)) ?? 0) > 0 && (laneValue(.volume(out)) ?? 0) > 0
                    guard onOne || flowState.progress[into].recentlyMoving(at: seconds(since: started)) else {
                        throw BridgeIssue("The incoming clock did not advance. Cut withheld.")
                    }
                    dropVerified = false
                }
            }
            if step.action == "pause" {
                guard step.deck == "out" else { throw BridgeIssue("Unexpected pause step.") }
                try await confirmStart(wait: true)
                try await verifyArrival(into)
            }
            // Both the entry confirmation and the previous fader can take
            // time. Price this step against the current grid after those waits.
            if lateNow(), step.action == "xf.stab" { movesState.skipped += 1; continue }
            try checkDispatchDeadline()
            let holdLimit = n + 1 < ordered.count ? max(0, -seconds(since: due(ordered[n + 1].element)) - 0.05) : nil
            let runner = MoveRunner(ops: self, from: out, beat: beatSeconds)
            try await runner.perform(step, index: offset, holdLimit: holdLimit)
            if step.action == "loop.release", loopDeck == into, loopsState.endedEarly.remove(into) != nil,
               let before = movesState.incomingClockBefore, let left = remainingClock(into), let beats = step.options["beats"] {
                overrunBars = LoopsState.overrun(played: (before - left) / (4 * beatSeconds), bars: beats / 4)
                note("Loop on deck \(into + 1) had already ended · song is \(Int(overrunBars)) bars further on")
            }
            if step.action == "tempo.check" {
                let actual = djay.read(out)
                if let bpm = TempoState.live(actual), (40...250).contains(bpm) {
                    beatSeconds = 60 / bpm
                    grids[out]?.retime(4 * beatSeconds, at: .now)
                }
            }
            if step.action == "pause" {
                if movesState.outgoingPauseSeconds == nil { movesState.outgoingPauseSeconds = seconds(since: started) }
                flowState.live = into
            }
            if ["slam", "xf.slam"].contains(step.action), let sent = slamSent, let k = key { slamMs = Int(((seconds(since: k) - seconds(since: sent)) * 1000).rounded()) }
            try poll()
        }
        try await confirmStart(wait: true)
        try await finishCrossfader()
        releaseUI()
        // The new live deck inherits the grid: at the key moment it sits on a
        // known bar of its own song (its entry section start plus the offset).
        if p.id != "native", grids[into] == nil || p.keyOffset - p.entryOffset != p.lead,
           let k = key, let entry = p.entry, let sb = startBar(into, entry), playing(into) {
            let period = (p.steps.contains { ["sync", "tempo.sync"].contains($0.action) } ? grids[out]?.period : nil) ?? barPeriod(into)
            grids[into] = BarGrid(anchor: k, bar: sb + Double(p.keyOffset) + overrunBars, period: period)
        }
        return MoveTiming(key: key ?? .now, slamMs: slamMs, byGrid: byGrid,
                          corrections: (grids[out]?.corrections ?? corrections0) - corrections0,
                          movedMs: Int((((grids[out]?.moved ?? moved0) - moved0) * 1000).rounded()))
    }

    /// Waits, without blocking any other lane, for a pending crossfader move
    /// to arrive. A move still unfinished after `limit` seconds fails the
    /// step the way the crossfader handler would.
    func settleCrossfaderLane(limit: Double, poll: () throws -> Void) async throws {
        guard let link, crossfaderState.pending != nil else { return }
        let until = ContinuousClock.now.advanced(by: .seconds(max(0.05, limit)))
        while crossfaderState.pending != nil, ContinuousClock.now < until {
            try await link.wait(0.008)
            try poll()
        }
        guard crossfaderState.pending == nil else { throw BridgeIssue("The previous fader move is still pending.") }
    }

    func checkDispatchDeadline() throws {
        if let end = movesState.dispatchDeadline, ContinuousClock.now > end {
            throw BridgeIssue("The entry or cut beat passed during a redraw. No late command was sent.")
        }
    }

    /// Both decks still hold the songs Relay put there. `orEmpty` names a
    /// parked deck that may also be as empty as Relay last saw it.
    func ownsPair(orEmpty empty: Int? = nil) -> Bool {
        guard let djay, flowState.hasControl else { return false }
        return (0...1).allSatisfy { d in
            if d == empty, flowState.loadedTitles[d] == "" {
                return normalized(djay.value(djay.deckName("Title", d)) ?? "").isEmpty
            }
            guard let title = flowState.loadedTitles[d], !title.isEmpty,
                  let actual = djay.value(djay.deckName("Title", d)) else { return false }
            return normalized(actual) == title
        }
    }

    func beginIncomingClock(_ deck: Int) throws {
        guard let djay, let out = movesState.out, out == 1 - deck,
              !movesState.startedIncoming, ownsPair(), djay.toggleState("Play / Pause", deck) == false,
              djay.toggleState("Play / Pause", out) == true, (faderToward(out) ?? 0) >= 0.995 else {
            flowState.hasControl = false
            throw BridgeIssue("Incoming deck is no longer parked and masked. Control released.")
        }
        guard let value = remainingClock(deck), value > 0 else {
            throw BridgeIssue("No readable clock before incoming Play.")
        }
        movesState.incomingClockBefore = value
        let now = seconds(since: started)
        flowState.progress[deck] = PlaybackProgress(startingAt: now)
        _ = flowState.progress[deck].observe(remaining: value, at: now)
    }

    /// Read the same whole-second counter in either of djay's clock modes.
    func remainingClock(_ deck: Int) -> Double? {
        guard let djay, let clock = Parse.clock(djay.value(djay.deckName("Time", deck))) else { return nil }
        if clock.remaining { return clock.seconds }
        return decks[deck].duration.map { $0 - clock.seconds }
    }

    func sampleIncomingClock(_ deck: Int, force: Bool = false) throws {
        guard let djay, movesState.out == 1 - deck,
              let start = movesState.incomingStartSeconds, let baseline = movesState.incomingClockBefore else { return }
        let now = seconds(since: started)
        if !force, now - movesState.lastClockSample < 0.2 { return }
        movesState.lastClockSample = now
        guard ownsPair(), djay.toggleState("Play / Pause", deck) == true else {
            if try pairUnreadable() { return }
            flowState.hasControl = false
            throw BridgeIssue("Playback changed during the layer. Control released.")
        }
        movesState.unreadSince = nil
        if loopWentMissing(deck) { note("Loop on deck \(deck + 1) is off before its release") }
        let remaining = remainingClock(deck)
        let status = flowState.progress[deck].observe(remaining: remaining, at: now, looping: ownedLoop.contains(deck) || rollHidesClock(deck))
        switch status {
        case .advanced:
            if movesState.incomingMotionSeconds == nil, let remaining, baseline - remaining >= 0.9, now > start {
                movesState.incomingClockAfter = remaining
                movesState.incomingMotionSeconds = now
            }
        case .seek:
            note("Deck \(deck + 1) clock moved \(Int((flowState.progress[deck].jump ?? 0).rounded())) s at once")
            flowState.hasControl = false
            throw BridgeIssue("The incoming clock jumped during the mix. Control released.")
        case .stalled:
            throw BridgeIssue("The incoming deck is active but its clock is frozen. Outgoing pause withheld.")
        case .unknown:
            if force || now - (flowState.progress[deck].advancedAt ?? start) > 1.5 {
                throw BridgeIssue("The incoming clock became unreadable. Outgoing pause withheld.")
            }
        case .waiting: break
        }
    }

    /// djay shows nothing for a moment while it redraws a deck. That is no
    /// takeover: hold everything still and look again. If it lasts, the mix
    /// stops, and only positive readings can bring it back.
    func pairUnreadable() throws -> Bool {
        guard let djay, flowState.hasControl, (0...1).contains(where: { d in
            djay.toggleState("Play / Pause", d) == nil || (djay.value(djay.deckName("Title", d)) ?? "").isEmpty
        }) else { return false }
        let since = movesState.unreadSince ?? .now
        movesState.unreadSince = since
        guard seconds(since: since) < 0.6 else { throw BridgeIssue("djay's decks can't be read.") }
        return true
    }

    /// The parked, masked song plays although Relay hasn't started it yet.
    /// Ends the mix but keeps control, once.
    func refuseStrayStart(_ deck: Int) throws {
        guard let djay, movesState.running, movesState.out == 1 - deck, !movesState.startedIncoming, flowState.strayStarts == 0,
              ownsPair(), djay.toggleState("Play / Pause", 1 - deck) == true, djay.toggleState("Play / Pause", deck) == true,
              (faderToward(1 - deck) ?? 0) >= 0.995 else { return }
        flowState.strayStarts += 1
        throw BridgeIssue("Deck \(deck + 1) started before its turn.")
    }

    /// Called ahead of each lane input. A late readback is never a reason
    /// to issue a second Play command or to move controls on another song.
    func guardMixInput() throws {
        guard movesState.running, let out = movesState.out, let djay else { return }
        let into = 1 - out
        // djay shows our own Pause a moment before pause() confirms it. Until
        // then either state is ours; a Pause that Relay never sent is not.
        guard ownsPair(), let source = djay.toggleState("Play / Pause", out),
              source == (movesState.outgoingPauseSeconds == nil) || flowState.pausePending.contains(out),
              let playing = djay.toggleState("Play / Pause", into),
              movesState.startedIncoming ? (playing || movesState.incomingStartSeconds == nil) : !playing else {
            if try pairUnreadable() { throw WindowUnavailable() }
            // djay can start the parked song by itself around the SYNC press
            // (live 23 Dec). Nobody hears it: recoverMix stops it and plans the
            // mix again. A second start in a row is someone at the controls.
            try refuseStrayStart(into)
            flowState.hasControl = false
            throw BridgeIssue("Transport or song changed while mixing. Control released.")
        }
        movesState.unreadSince = nil
        if movesState.solo {
            guard flowState.live == out, (faderToward(out) ?? 0) >= 0.995, (laneValue(.volume(out)) ?? 0) > 0.1 else {
                flowState.hasControl = false
                throw BridgeIssue("The mixer changed during the song. Control released.")
            }
        }
        try sampleIncomingClock(into)
    }

    /// The audience must have a live destination before we stop the source.
    /// A planned endpoint, a shortcut sent, or a missing reading cannot count.
    func verifyArrival(_ into: Int) async throws {
        try await finishCrossfader()
        guard let djay, let link, ownsPair() else {
            flowState.hasControl = false
            throw BridgeIssue("The decks changed during the mix. Control released.")
        }
        if movesState.out == 1 - into {
            let began = ContinuousClock.now
            repeat {
                try await link.recoveringWindow {}
                try sampleIncomingClock(into, force: true)
                if movesState.incomingMotionSeconds != nil,
                   flowState.progress[into].recentlyMoving(at: seconds(since: started)) { break }
                guard seconds(since: began) < 1.6 else {
                    throw BridgeIssue("No recent incoming clock progress. Outgoing pause withheld.")
                }
                try await link.wait(0.12)
            } while true
        }
        guard djay.toggleState("Play / Pause", into) == true,
              (laneValue(.volume(into)) ?? 0) > 0, (faderToward(into) ?? 0) >= 0.995 else {
            throw BridgeIssue("Incoming playback and fader travel were not confirmed. Pause withheld.")
        }
    }

    /// Plays one planned transition from deck `out` to the other deck.
    func handoff(from out: Int, plan p: HandoffPlan, index: Int, cued: Bool = false) async throws {
        let into = 1 - out
        retireGlide()          // no stale glide marker or ramp may survive into this move
        refresh()
        let a = decks[out], b = decks[into]
        let bpm = a.tempo ?? a.bpm ?? 120
        let spb = 60 / max(60, bpm)
        let detail = [p.entryText, p.harmony, p.tempo].filter { !$0.isEmpty }.joined(separator: " · ")
        let ordered = p.steps.enumerated().sorted { ($0.element.beat, $0.offset) < ($1.element.beat, $1.offset) }
        var labels = [String](), display = [Int](repeating: 0, count: p.steps.count)
        for (offset, step) in ordered {
            if labels.last != step.label { labels.append(step.label) }
            display[offset] = labels.count - 1
        }
        stepDisplay = display
        var m = mix
        markMove(p, from: out, in: &m)
        m.technique = p.name; m.detail = detail; m.steps = labels; m.stepIndex = -1; m.toKey = nil
        mix = m
        say("\(p.name) · deck \(out + 1) → \(into + 1)" + (detail.isEmpty ? "" : " · " + detail))
        if !cued {
            if let e = p.entry, !maps[into].isEmpty { try await cueSection(into, e, back: -p.entryOffset) } else { try await cueFirstBeat(into) }
        }
        if !p.exit.isEmpty {
            note("Key moment: \(p.exit) on deck \(out + 1)" + (p.lead > 0 ? " · deck \(into + 1) comes in \(p.lead) bars before, \(p.entryText)" : ""))
        }
        faderPath = []
        slamSent = nil
        let began = ContinuousClock.now
        try validateTempoLane(from: out)
        try await checkLive(out)
        movesState = MovesState(out: out)
        movesState.running = true
        defer { movesState.running = false }
        let timing = try await runMove(p, from: out, spb: spb)
        try await finishEQMoves()
        try await finishFaderMoves()
        try await verifyArrival(into)
        for band in Band.allCases where originalEQ[into][Band.allCases.firstIndex(of: band)!] != nil { try await eq(into, band, false) }
        if filterTouched.contains(into) { try await filterReset(into) }
        if ownedLoop.contains(into) { try await loopOff(into) }
        await restoreLoopLength(into)
        // Every move ends with only the incoming deck playing, fader across.
        guard let active = djay?.toggleState("Play / Pause", out) else { throw BridgeIssue("Lost outgoing transport state.") }
        if active {
            guard movesState.outgoingPauseSeconds == nil else {
                flowState.hasControl = false
                throw BridgeIssue("The outgoing deck restarted. Control released.")
            }
            try await verifyArrival(into)
            try await pause(out)
        }
        if movesState.outgoingPauseSeconds == nil { movesState.outgoingPauseSeconds = seconds(since: started) }
        flowState.live = into
        await tidy(out)
        try requireFadersRestored(out)
        _ = try await confirmMotion(live: into)
        guard let start = movesState.incomingStartSeconds, let stop = movesState.outgoingPauseSeconds,
              let before = movesState.incomingClockBefore, let after = movesState.incomingClockAfter,
              let motion = movesState.incomingMotionSeconds, start < motion, motion <= stop, before - after >= 0.9,
              let djay, djay.toggleState("Play / Pause", out) == false,
              djay.toggleState("Play / Pause", into) == true else { throw BridgeIssue("Missing transition readback.") }
        recentMoves.append(p.id)
        var sample = HandoffSample(from: out + 1, to: into + 1, move: p.id, seconds: seconds(since: began),
                                   paths: faderPath, outgoingPaused: true, incomingPlaying: true)
        var info: [String: Any] = ["style": options.style, "move": p.id, "moveName": p.name, "context": p.context,
                                   "controls": p.controls, "stepCount": p.steps.count,
                                   "landing": p.entry.flatMap { FlowPolicy.landing(maps[into], entry: $0, offset: p.keyOffset) }
                                       .map { maps[into][$0].name } ?? "unmapped",
                                   "capabilities": p.caps.filter { $0.value }.keys.sorted(),
                                   "keyOffset": p.keyOffset, "entryOffset": p.entryOffset, "tail": p.tail,
                                   "bpm": [a.tempo ?? a.bpm ?? 0, b.tempo ?? b.bpm ?? 0], "key": [a.key, b.key], "tempo": p.tempo,
                                   "harmony": p.harmony, "outgoingSection": a.section, "exit": p.exit, "entry": p.entryName, "lead": p.lead]
        info["incomingStartSeconds"] = start
        flowState.handoffStart = start
        if let target = p.gridTarget { info["phraseBar"] = target }
        info["incomingClockBefore"] = before
        info["incomingClockAfter"] = after
        info["incomingMotionSeconds"] = motion
        info["outgoingPauseSeconds"] = stop
        info["keySeconds"] = seconds(since: started) - seconds(since: timing.key)
        info["designedDrop"] = p.designedDrop
        info["loadCount"] = evidence?.loads.count ?? 0
        info["maxStepLatenessMs"] = movesState.maxLateMs
        info["skippedSteps"] = movesState.skipped
        info["nativeBpm"] = [a.bpm ?? 0, b.bpm ?? 0]
        info["schedule"] = p.steps.map { ["beat": $0.beat, "do": $0.action, "deck": $0.deck,
            "arg": $0.options, "options": $0.strings] as [String: Any] }
        if let s = timing.slamMs { info["slamMs"] = s }
        info["timing"] = flowState.emergencyKey != nil ? "runway" : (timing.byGrid ? "grid" : "countdown")
        info["gridCorrections"] = timing.corrections
        info["gridMovedMs"] = timing.movedMs
        sample.info = info
        evidence?.handoffs.append(sample)
        movesState = MovesState()
        if timing.byGrid { note("Timed on the bar grid" + (timing.corrections > 0 ? " · refined \(timing.corrections)× by \(timing.movedMs) ms" : "")) }
        var done = mix; done.handoffs += 1; done.stepIndex = done.steps.count; mix = done
        say("\(p.name) done · deck \(into + 1) playing, deck \(out + 1) paused")
        // tidyTempo has already applied the move's requested destination.
        // Re-arming here would start a second, unplanned ride to native BPM.
    }

}

/// Ownership and measured timing for an in-flight handoff.
struct MovesState {
    var out: Int?
    var unreadSince: ContinuousClock.Instant?
    var dispatchDeadline: ContinuousClock.Instant?
    var running = false
    var solo = false
    var startedIncoming = false
    var incomingStartSeconds: Double?
    var incomingClockBefore: Double?
    var incomingClockAfter: Double?
    var incomingMotionSeconds: Double?
    var lastClockSample = -1.0
    var outgoingPauseSeconds: Double?
    var maxLateMs = 0.0
    var skipped = 0
}
