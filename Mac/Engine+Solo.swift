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

    static func allows(_ steps: [MoveStep]) -> Bool {
        let allowed = ["knob.filter", "knob.confirm", "eq.ramp", "eq.check", "eq.restore",
                       "loop.fill", "fxtab.prepare", "fxtab.on", "fxtab.ramp", "fxtab.off", "fxtab.restore"]
        guard (1...8).contains(steps.count), let first = steps.first, first.beat < 0 else { return false }
        var prev = -32.0
        for step in steps {
            guard step.deck == "out", step.namespace == first.namespace,
                  allowed.contains(step.action), (prev...2).contains(step.beat),
                  (step.beat * 4).rounded() == step.beat * 4 else { return false }
            if step.namespace == "fxtab", !["echo", "reverb"].contains(step.strings["effect"] ?? "") { return false }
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
        var kind: String { steps[0].namespace }
        var lane: Lane? {
            let d = deck
            if kind == "knob" { return .filter(d) }
            if kind == "eq", let b = Band(rawValue: steps[0].strings["band"] ?? "") { return .eq(d, b) }
            return nil
        }
        let deck: Int
    }

    private struct MissedAccent: Error {}

    private func soloPlan(_ live: Int, grid: BarGrid, line: Double) throws -> SoloAccent? {
        let r = decks[live]
        let eqClean = originalEQ[live].allSatisfy { $0 == nil } && r.eq.allSatisfy { abs(($0 ?? -1) - 0.5) < 0.001 }
        let filterClean = !filterTouched.contains(live) && abs((r.filter ?? -1) - 0.5) < 0.001
        var available = songFXCapabilities(live)
        available["fx"] = options.fx
        available["filter"] = options.fx && filterClean && caps["filter"] == true && !soloState.disabled.contains("knob")
        available["eq"] = options.eq && eqClean && caps["eq"] == true && caps["eqSweep"] != false && !soloState.disabled.contains("eq")
        available["loops"] = options.loops && caps["loops"] == true && !soloState.disabled.contains("loop")
        available["rolls"] = caps["rolls"] == true
        available["quantize"] = caps["quantize"] == true
        if soloState.disabled.contains("fxtab") {
            available["songFXEcho"] = false
            available["songFXReverb"] = false
        }
        var next = ""
        if let i = position(live)?.index, maps[live].indices.contains(i + 1),
           let end = startBar(live, i + 1), abs(end - line) < 0.25 { next = maps[live][i + 1].name }
        let role = SectionRole(r.section)
        let energy = role.energy ?? (plan.indices.contains(mix.nowIndex) ? plan[mix.nowIndex].energy : 0.5)
        let context: [String: Any] = [
            "style": options.style, "role": r.section, "nextRole": next,
            "vocal": SectionRole.likelyVocal(r.section) || SectionRole.likelyVocal(next),
            "energy": energy, "progress": setProgress(mix.nowIndex)["progress"] ?? 0,
            "recent": soloState.recent, "index": soloState.opportunities, "caps": available,
            "barsAhead": line - grid.bar(at: .now) - 0.25, "bpm": 240 / grid.period
        ]
        let value = try call("planSoloAccent", [context])
        guard !value.isNull, !value.isUndefined else { return nil }
        guard let raw = value.toDictionary(), let name = raw["name"] as? String, let id = raw["id"] as? String,
              try call("validateSoloAccent", [value, context]).toArray()?.isEmpty == true else {
            throw BridgeIssue("The song gesture did not pass its safety checks.")
        }
        let steps = try decodeMoveSteps(raw["steps"])
        guard SoloState.allows(steps) else { throw BridgeIssue("Invalid song gesture.") }
        return SoloAccent(id: id, name: name, steps: steps, line: line, period: grid.period, role: role.rawValue, deck: live)
    }

    func performSoloIfReady(_ live: Int, window: Double) async throws {
        let now = seconds(since: started)
        guard evidence?.kind == "set", !options.startupTest, now >= soloState.nextCheck, window > 0,
              !movesState.running, !rampsActive, glideDeck == nil, crossfaderState.pending == nil,
              flowState.live == live, flowState.hasControl, flowState.loadingTitle == nil, flowState.pendingStream == nil,
              let grid = grids[live], !grid.provisional, !decks[live].loopOn, ownedLoop.isEmpty, ownedFX.isEmpty,
              (decks[live].volume ?? 0) > 0.1, flowState.progress[live].recentlyMoving(at: now) else { return }
        if soloState.deck != live {
            soloState.lastLine = nil
            soloState.deck = live
        }
        soloState.nextCheck = now + 0.8
        let room = min(window, runway(live))
        guard let line = SoloState.line(current: grid.bar(at: .now), origin: flowState.observedBoundary[live],
                                        period: grid.period, window: room, last: soloState.lastLine, style: options.style),
              ownsPair(), let accent = try soloPlan(live, grid: grid, line: line) else { return }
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
        var fxOn = false
        movesState = MovesState(out: live)
        movesState.running = true
        movesState.solo = true
        defer {
            movesState = MovesState()
            mix.accent = ""
            mix.detail = previous.detail
            mix.toKey = previous.toKey
            var item: [String: Any] = ["id": accent.id, "control": accent.kind, "deck": live + 1,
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
            guard flowState.progress[live].recentlyMoving(at: seconds(since: started)) else { throw MissedAccent() }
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
                            if accent.kind == "loop", !quantizeReady() { throw MissedAccent() }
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
                        if step.action == "fxtab.on" { fxOn = songFXState.active }
                        if step.action == "fxtab.prepare", !songFXState.occupied { throw MissedAccent() }
                        recordLevel(true)
                        break
                    }
                    if seconds(since: lastCheck) > 0.4, left > 0.06 {
                        try await confirmLive()
                        if !rampsActive && first == nil { refresh() }
                        continue
                    }
                    try await link.wait(min(left, 0.018))
                    sampleGrid(live)
                    if first != nil { recordLevel() }
                }
                if index == accent.steps.count - 1 && accent.kind == "eq" { try await finishEQMoves() }
            }
            if accent.kind == "fxtab" { await tidySongFX(live) }
            try await confirmLive()
            recordLevel(true)
            if let lane {
                guard observed.contains(where: { abs($0 - 0.5) >= 0.049 }),
                      abs((laneValue(lane) ?? -1) - 0.5) < 0.001, !rampActive(lane) else {
                    throw BridgeIssue("Missing song gesture or mixer return.")
                }
            } else if accent.kind == "fxtab" {
                guard !songFXState.occupied else { throw BridgeIssue("Unconfirmed Song FX reset.") }
                if !fxOn { throw MissedAccent() }
            }
            outcome = accent.kind == "loop" ? "hold sent, release verified" : "verified"
            if accent.kind == "loop" { note("Short roll released") }
            else { mix.accentCount += 1; note("\(accent.name) · return verified") }
            soloState.recent = Array((soloState.recent + [accent.id]).suffix(4))
            refresh()
        } catch {
            outcome = (error is MissedAccent || error is CancellationError) ? "skipped" : "failed"
            guard flowState.hasControl, !Task.isCancelled, !link.cancelled, ownsPair() else { throw error }
            if first != nil {
                // Reconcile only this gesture's own settings, never any deck
                // controls after a takeover or an unconfirmed identity.
                try await checkLive(live)
                if let lane, rampActive(lane) { try await settle(lane, timeout: 2) }
                if accent.kind == "eq" { await tidyEQ(live) }
                if accent.kind == "knob" { await tidyKnobs(live) }
                if accent.kind == "fxtab" { await tidySongFX(live) }
                recordLevel(true)
                guard !songFXState.occupied, !filterTouched.contains(live),
                      originalEQ[live].allSatisfy({ $0 == nil }),
                      lane.map({ abs((laneValue($0) ?? -1) - 0.5) < 0.001 }) ?? true,
                      accent.kind != "loop" || djay.toggleState("Loop", live) == false else {
                    outcome = "restore failed"
                    // Only a loop still running can harm the next phrase. The
                    // original EQ, filter and FX values stay owned, so the
                    // handoff's own cleanup retries them. A flourish never
                    // ends the set, but no further one is attempted.
                    if accent.kind == "loop" { throw error }
                    soloState.disabled.formUnion(["knob", "eq", "loop", "fxtab"])
                    note("Song accents off · the \(accent.name) return is retried at the next mix")
                    return
                }
                if outcome == "failed" { soloState.disabled.insert(accent.kind) }
            }
            if outcome == "failed" { note("Song accent unavailable · \(error.localizedDescription)") }
            else { note("Skipped a song accent · preserving the next phrase") }
        }
    }
}
