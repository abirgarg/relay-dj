import Foundation
import JavaScriptCore

/// A solo gesture is bounded by two things the runner can actually observe:
/// the established playing grid and the remaining time before handoff prep.
struct SoloState {
    var deck: Int?
    var lastLine: Double?
    var nextCheck = 0.0
    var recent = [String]()
    var opportunities = 0
    var receipts = [[String: Any]]()
    var disabled = Set<String>()

    static func line(current: Double, origin: Double, period: Double, window: Double,
                     last: Double?, style: String) -> Double? {
        guard [current, origin, period, window].allSatisfy(\.isFinite),
              (0.96...6).contains(period), window > 0, style != "native" else { return nil }
        // Leave two whole bars for readbacks, cleanup and the next operation.
        let latest = current + window / period - 2
        let spacing = ["techno", "cut"].contains(style) ? 8.0 : 16.0
        let earliest = max(current + 2, last.map { $0 + spacing } ?? (origin + 8))
        var target = origin + ((earliest - origin) / 8).rounded(.up) * 8
        // Give a long hypnotic sweep its full eight bars if they are free.
        if style == "hypnotic", target - current < 8.5, target + 8 <= latest { target += 8 }
        guard target <= latest, target - current <= 12 else { return nil }
        return target
    }

    /// The bar where the song's own drop starts, if a build into it still
    /// fits. Drops are not bound to eight-bar lines: djay's count is.
    static func dropLine(current: Double, end: Double, period: Double, window: Double, last: Double?) -> Double? {
        guard [current, end, period, window].allSatisfy(\.isFinite), (0.96...6).contains(period),
              (1.25...12).contains(end - current), end + 2 <= current + window / period,
              last.map({ end > $0 + 1 }) ?? true else { return nil }
        return end
    }

    static func allows(_ steps: [MoveStep]) -> Bool {
        let allowed = ["knob.filter", "knob.confirm", "eq.ramp", "eq.check", "eq.restore", "loop.fill", "loop.rollTo", "loop.rollOff",
                       "fx.set", "fx.on", "fx.ramp", "fx.rate", "fx.off"]
        guard (1...12).contains(steps.count), let first = steps.first, first.beat < 0 else { return false }
        var prev = -32.0
        for step in steps {
            guard step.deck == "out", allowed.contains(step.action), (prev...2).contains(step.beat),
                  (step.beat * 4).rounded() == step.beat * 4 else { return false }
            if step.namespace == "fx", DeckEffect(rawValue: step.strings["effect"] ?? "") == nil { return false }
            prev = step.beat
        }
        return true
    }
}

extension Engine {
    private struct SoloAccent {
        let id: String
        let name: String
        let steps: [MoveStep]
        let line: Double
        let period: Double
        let role: String
        let deck: Int
        let intoDrop: Bool
        /// The controls it uses: knob, eq, loop, fx.
        var kinds: Set<String> { Set(steps.map(\.namespace)) }
        var control: String { kinds.sorted().joined(separator: "+") }
        /// The one filter or EQ band that it sweeps, if any.
        var lane: Lane? {
            if kinds.contains("knob") { return .filter(deck) }
            if let b = steps.first(where: { $0.namespace == "eq" }).flatMap({ Band(rawValue: $0.strings["band"] ?? "") }) { return .eq(deck, b) }
            return nil
        }
    }

    private struct MissedAccent: Error {}

    /// The start of the song's own drop, when this section leads straight into
    /// it: a labelled Drop, or a Chorus after a build.
    private func ownDrop(_ live: Int) -> Double? {
        guard let i = position(live)?.index, maps[live].indices.contains(i + 1), let end = startBar(live, i + 1) else { return nil }
        let role = SectionRole(maps[live][i].name), next = SectionRole(maps[live][i + 1].name)
        return role != .drop && (next == .drop || role == .build && next == .hook) ? end : nil
    }

    private func soloPlan(_ live: Int, grid: BarGrid, line: Double) throws -> SoloAccent? {
        let r = decks[live]
        let eqClean = originalEQ[live].allSatisfy { $0 == nil } && r.eq.allSatisfy { abs(($0 ?? -1) - 0.5) < 0.001 }
        let filterClean = !filterTouched.contains(live) && abs((r.filter ?? -1) - 0.5) < 0.001
        var available = songFXCapabilities(live)
        available["fx"] = options.fx && !soloState.disabled.contains("fx")
        available["filter"] = options.fx && filterClean && caps["filter"] == true && !soloState.disabled.contains("knob")
        available["eq"] = options.eq && eqClean && caps["eq"] == true && caps["eqSweep"] != false && !soloState.disabled.contains("eq")
        available["loops"] = options.loops && caps["loops"] == true && !soloState.disabled.contains("loop")
        available["rolls"] = caps["rolls"] == true
        available["quantize"] = caps["quantize"] == true
        var next = "", atEnd = false
        if let i = position(live)?.index, maps[live].indices.contains(i + 1),
           let end = startBar(live, i + 1), abs(end - line) < 0.25 { next = maps[live][i + 1].name; atEnd = true }
        let ahead = line - grid.bar(at: .now)
        let role = SectionRole(r.section)
        let energy = role.energy ?? (plan.indices.contains(mix.nowIndex) ? plan[mix.nowIndex].energy : 0.5)
        let context: [String: Any] = [
            "style": options.style, "role": r.section, "nextRole": next, "atEnd": atEnd,
            "vocal": SectionRole.likelyVocal(r.section) || SectionRole.likelyVocal(next),
            "energy": energy, "progress": setProgress(mix.nowIndex)["progress"] ?? 0,
            "recent": soloState.recent, "index": soloState.opportunities, "caps": available,
            "barsAhead": ahead - 0.25, "barsAfter": max(0, (r.remaining ?? 0) / grid.period - ahead), "bpm": 240 / grid.period
        ]
        let value = try call("planSoloAccent", [context])
        guard !value.isNull, !value.isUndefined else { return nil }
        guard let raw = value.toDictionary(), let name = raw["name"] as? String, let id = raw["id"] as? String,
              try call("validateSoloAccent", [value, context]).toArray()?.isEmpty == true else {
            throw BridgeIssue("The song gesture did not pass its safety checks.")
        }
        let steps = try decodeMoveSteps(raw["steps"])
        guard SoloState.allows(steps) else { throw BridgeIssue("Invalid song gesture.") }
        return SoloAccent(id: id, name: name, steps: steps, line: line, period: grid.period, role: role.rawValue, deck: live,
                          intoDrop: atEnd && ownDrop(live) != nil)
    }

    func performSoloIfReady(_ live: Int, window: Double) async throws {
        let now = seconds(since: started)
        guard evidence?.kind == "set", !options.startupTest, now >= soloState.nextCheck, window > 0,
              !movesState.running, !rampsActive, glideDeck == nil, crossfaderState.pending == nil,
              flowState.live == live, flowState.hasControl, flowState.loadingTitle == nil, flowState.pendingStream == nil,
              let grid = grids[live], !grid.provisional, !decks[live].loopOn, ownedLoop.isEmpty,
              (decks[live].volume ?? 0) > 0.1, flowState.progress[live].recentlyMoving(at: now) else { return }
        if soloState.deck != live {
            soloState.lastLine = nil
            soloState.deck = live
        }
        soloState.nextCheck = now + 0.8
        let room = min(window, runway(live))
        let current = grid.bar(at: .now), drop = ownDrop(live)
        var line = drop.flatMap { SoloState.dropLine(current: current, end: $0, period: grid.period, window: room, last: soloState.lastLine) }
        if line == nil {
            line = SoloState.line(current: current, origin: flowState.observedBoundary[live],
                                  period: grid.period, window: room, last: soloState.lastLine, style: options.style)
            // Keep the run-up to a drop free for its own build.
            if let drop, let plain = line, drop > current, plain > drop - 6 { return }
        }
        guard let line, ownsPair() else { return }
        let accent: SoloAccent
        do {
            guard let planned = try soloPlan(live, grid: grid, line: line) else { return }
            accent = planned
        } catch {
            // Decoration only: play on without it.
            soloState.disabled.formUnion(["knob", "eq", "loop", "fx"])
            note("Song accents off · \(error.localizedDescription)")
            return
        }
        soloState.lastLine = line
        soloState.opportunities += 1
        try await runSolo(accent, live: live, deadline: .now.advanced(by: .seconds(room)))
    }

    /// All step times follow the same bar clock as the handoff. A late
    /// flourish is dropped. No entry, transport or crossfader action is legal.
    private func runSolo(_ accent: SoloAccent, live: Int, deadline: ContinuousClock.Instant) async throws {
        guard let djay, let link else { throw CancellationError() }
        let previous = mix
        var first: Double?
        var peakLate = 0.0
        var lastCheck = ContinuousClock.now
        var observed = [Double]()
        let lane = accent.lane
        var nextLevel = 0.0
        var outcome = "skipped"
        var sounded = false          // an effect or a fast loop was really on
        movesState = MovesState(out: live)
        movesState.running = true
        movesState.solo = true
        defer {
            movesState = MovesState()
            mix.accent = ""
            mix.detail = previous.detail
            mix.toKey = previous.toKey
            var item: [String: Any] = ["id": accent.id, "control": accent.control, "deck": live + 1, "intoDrop": accent.intoDrop,
                "bar": accent.line, "role": accent.role, "outcome": outcome, "readings": observed,
                "maxLateMs": peakLate, "endSeconds": seconds(since: started)]
            if let first { item["startSeconds"] = first }
            soloState.receipts.append(item)
            evidence?.extra["songAccents"] = soloState.receipts
            evidence?.feature("accent." + accent.id, live, outcome)
        }
        func recordLevel(_ force: Bool = false) {
            guard let lane, force || seconds(since: started) >= nextLevel else { return }
            nextLevel = seconds(since: started) + 0.15
            guard let value = laneValue(lane), value.isFinite else { return }
            if observed.last != value { observed.append(value) }
            switch lane {
            case .filter: mix.decks[live].filter = value
            case .eq(_, let b):
                if let i = Band.allCases.firstIndex(of: b) { mix.decks[live].eq[i] = value }
            default: break
            }
        }
        func confirmLive() async throws {
            try await checkLive(live)
            try guardMixInput()
            // djay's clock stands still during a fast loop and needs up to two
            // seconds of play afterwards to prove itself again.
            let rolled = loopsState.roll[live] != nil || loopsState.rollEnd[live].map { seconds(since: $0.at) < 2.6 } ?? false
            guard rolled || flowState.progress[live].recentlyMoving(at: seconds(since: started)) else { throw MissedAccent() }
            lastCheck = .now
        }
        do {
            for (index, step) in accent.steps.enumerated() {
                try Task.checkCancellation()
                while true {
                    guard let grid = grids[live], !grid.provisional, abs(grid.period - accent.period) < 0.02,
                          deadline > grid.time(ofBar: accent.line + 1) else { throw MissedAccent() }
                    let beat = grid.period / 4
                    let due = grid.time(ofBar: accent.line + step.beat / 4).advanced(by: .seconds(-step.lead(beat)))
                    let left = -seconds(since: due)
                    if left <= 0 {
                        try guardMixInput()
                        if first == nil {
                            // A vocal or drop can arrive while waiting. Do not
                            // continue a build into the new section.
                            let r = djay.read(live)
                            guard r.playKnown, r.playing, !r.loopOn, SectionRole(r.section).rawValue == accent.role,
                                  !SectionRole.likelyVocal(r.section) || ["softShade", "topShade"].contains(accent.id),
                                  lane.map({ abs((laneValue($0) ?? -1) - 0.5) < 0.001 }) ?? true else { throw MissedAccent() }
                            // djay's own countdown must agree about where the drop is.
                            if accent.intoDrop {
                                guard let bars = r.sectionBars, abs(Double(bars) - (accent.line - grid.bar(at: .now))) < 1.2 else { throw MissedAccent() }
                            }
                            if accent.kinds.contains("loop"), !quantizeReady() { throw MissedAccent() }
                            recordLevel(true)
                        }
                        let late = max(0, seconds(since: due))
                        peakLate = max(peakLate, late * 1000)
                        guard late < min(0.19, beat * 0.42), flowState.hasControl, !link.cancelled else { throw MissedAccent() }
                        if first == nil {
                            first = seconds(since: started)
                            mix.accent = "Deck \(live + 1) · \(accent.name)"
                            mix.toKey = nil
                            note("Deck \(live + 1) · \(accent.name)")
                        }
                        mix.detail = step.label
                        try await performExtended(step, from: live, beat: beat, holdLimit: beat)
                        if songFXState.active || loopsState.roll[live] != nil || step.action == "loop.fill" { sounded = true }
                        recordLevel(true)
                        break
                    }
                    if seconds(since: lastCheck) > 0.4, left > 0.06 {
                        try await confirmLive()
                        if !rampsActive && first == nil { refresh() }
                        continue
                    }
                    try await link.wait(min(left, 0.018))
                    try settleRolls()
                    sampleGrid(live)
                    if first != nil { recordLevel() }
                }
                if index == accent.steps.count - 1 && accent.kinds.contains("eq") { try await finishEQMoves() }
            }
            if loopsState.rollEnd[live]?.settled == false { await tidyLoops(live) }
            if accent.kinds.contains("fx") { await tidySongFX(live) }
            // After a fast loop or a pause in the checks the clock proves itself anew.
            let ending = ContinuousClock.now
            while true {
                try await checkLive(live)
                try guardMixInput()
                if flowState.progress[live].recentlyMoving(at: seconds(since: started)) { break }
                guard seconds(since: ending) < 3 else { throw MissedAccent() }
                try await link.wait(0.2)
                sampleGrid(live)
            }
            recordLevel(true)
            if let lane {
                guard observed.contains(where: { abs($0 - 0.5) >= 0.049 }),
                      abs((laneValue(lane) ?? -1) - 0.5) < 0.001, !rampActive(lane) else {
                    throw BridgeIssue("Missing song gesture or mixer return.")
                }
            }
            guard !songFXState.occupied, loopsState.rollEnd[live]?.settled != false else { throw BridgeIssue("An effect or fast loop didn't end.") }
            if lane == nil, !sounded { throw MissedAccent() }
            outcome = "verified"
            mix.accentCount += 1
            note("\(accent.name) · return verified")
            soloState.recent = Array((soloState.recent + [accent.id]).suffix(4))
            refresh()
        } catch {
            rollOff(live)        // before anything else, and also without control
            outcome = (error is MissedAccent || error is CancellationError) ? "skipped" : "failed"
            guard flowState.hasControl, !Task.isCancelled, !link.cancelled, ownsPair() else { throw error }
            if first != nil {
                // Reconcile only this gesture's own settings, never any deck
                // controls after a takeover or an unconfirmed identity.
                try await checkLive(live)
                if let lane, rampActive(lane) { try await settle(lane, timeout: 2) }
                if accent.kinds.contains("loop") { await tidyLoops(live) }
                if accent.kinds.contains("eq") { await tidyEQ(live) }
                if accent.kinds.contains("knob") { await tidyKnobs(live) }
                if accent.kinds.contains("fx") { await tidySongFX(live) }
                recordLevel(true)
                guard !songFXState.occupied, !filterTouched.contains(live),
                      originalEQ[live].allSatisfy({ $0 == nil }),
                      lane.map({ abs((laneValue($0) ?? -1) - 0.5) < 0.001 }) ?? true,
                      !accent.kinds.contains("loop") || djay.toggleState("Loop", live) == false else {
                    outcome = "restore failed"
                    // Only a loop still running can harm the next phrase. The
                    // original EQ, filter and FX values stay owned, so the
                    // handoff's own cleanup retries them. A flourish never
                    // ends the set, but no further one is attempted.
                    if accent.kinds.contains("loop"), djay.toggleState("Loop", live) != false { throw error }
                    soloState.disabled.formUnion(["knob", "eq", "loop", "fx"])
                    note("Song accents off · the \(accent.name) return is retried at the next mix")
                    return
                }
                if outcome == "failed" { soloState.disabled.formUnion(accent.kinds) }
            }
            if outcome == "failed" { note("Song accent unavailable · \(error.localizedDescription)") }
            else { note("Skipped a song accent · preserving the next phrase") }
        }
    }
}
