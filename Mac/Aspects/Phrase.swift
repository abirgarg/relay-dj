import Foundation

struct PhraseState {
    // Only undo toggles we sent, including an unconfirmed toggle after a redraw.
    var changed = Set<Int>()
    var checks = [[String: Any]]()
}

extension Engine {
    private func quantizePath(_ deck: Int) -> [String] { ["Deck \(deck + 1)", "Quantize"] }

    private var canManageQuantize: Bool {
        guard flowState.hasControl, !Task.isCancelled, let link, !link.cancelled else { return false }
        return (try? link.ensureControl()) != nil
    }

    // The toggle alone says nothing about its resolution. Neither the
    // resolution nor the independent cue switch belongs to Relay.
    private func beatResolution(_ deck: Int) -> Bool {
        guard let djay else { return false }
        return djay.value(djay.deckName("Quantize", deck))?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "beat"
    }

    /// Recheck during preparation, away from the performance deadline.
    @discardableResult
    func quantizeReady() -> Bool {
        let ready = canManageQuantize && (0...1).allSatisfy {
            beatResolution($0) && djay?.menuChecked(quantizePath($0)) == true
        }
        caps["quantize"] = ready
        caps["quantizeCues"] = ready && (0...1).allSatisfy { djay?.toggleState("Quantize Cues", $0) == true }
        return ready
    }

    private func recordPendingQuantize() {
        evidence?.extra["quantizeRestorePending"] = phraseState.changed.sorted().map { $0 + 1 }
    }

    /// Snapshot both decks before changing either. Roll back a partial pair.
    func quantizeOn() async {
        caps["quantize"] = false
        caps["quantizeCues"] = false
        guard canManageQuantize, let djay, let link else { return }
        let before = (0...1).map { djay.menuChecked(quantizePath($0)) }
        for deck in 0...1 {
            guard before[deck] != nil, beatResolution(deck) else {
                evidence?.feature("quantize", deck, "missing mark or Beat resolution")
                return
            }
        }
        for deck in 0...1 where before[deck] == false {
            let path = quantizePath(deck)
            guard canManageQuantize, djay.menuChecked(path) == false, beatResolution(deck),
                  !phraseState.changed.contains(deck) else { break }
            initialQuantize[deck] = before[deck]
            do {
                try djay.menu(path)
                phraseState.changed.insert(deck)
                recordPendingQuantize()
                try await link.wait(0.15)
                guard djay.menuChecked(path) == true else { break }
            } catch { break }
        }
        if quantizeReady() {
            for deck in 0...1 { evidence?.feature("quantize", deck, "Beat confirmed") }
        } else {
            for deck in 0...1 { evidence?.feature("quantize", deck, "pair not confirmed") }
            await restoreQuantize()
        }
    }

    func restoreQuantize() async {
        caps["quantize"] = false
        caps["quantizeCues"] = false
        guard let djay, let link else { return }
        for deck in phraseState.changed.sorted() {
            guard canManageQuantize else { return }
            let path = quantizePath(deck)
            guard let want = initialQuantize[deck], let now = djay.menuChecked(path) else {
                evidence?.feature("quantize", deck, "restore unreadable")
                continue
            }
            if now != want {
                do {
                    try djay.menu(path)
                    try await link.wait(0.15)
                } catch {
                    evidence?.feature("quantize", deck, "restore unconfirmed")
                    continue
                }
            }
            if djay.menuChecked(path) == want {
                evidence?.feature("quantize", deck, "restored")
                phraseState.changed.remove(deck)
                initialQuantize[deck] = nil
                recordPendingQuantize()
            } else {
                evidence?.feature("quantize", deck, "restore failed")
            }
        }
    }

    func barPeriod(_ deck: Int) -> Double { 240 / max(60, decks[deck].tempo ?? decks[deck].bpm ?? 120) }

    /// Opening track. The historical 12 ms press allowance is a seed only.
    func anchorGrid(_ deck: Int, at index: Int) {
        guard let pressed = lastPress[deck], playing(deck),
              let bpm = decks[deck].tempo ?? decks[deck].bpm, (40...250).contains(bpm) else { return }
        anchorIncomingGrid(deck, entry: index, at: pressed.advanced(by: .seconds(0.012)), period: 240 / bpm)
    }

    /// After confirming Play, pass the intended downbeat (not the early
    /// quantized keypress) and the period after any tempo preparation.
    /// `offset`: bars from the start of the entry section, negative for a run-up.
    func anchorIncomingGrid(_ deck: Int, entry: Int, offset: Int = 0, at t: ContinuousClock.Instant, period: Double) {
        guard maps[deck].indices.contains(entry), maps[deck][entry].bars > 0,
              let bar = startBar(deck, entry), bar + Double(offset) >= 0, period.isFinite, (40...250).contains(240 / period) else {
            grids[deck] = nil
            return
        }
        grids[deck] = BarGrid(anchor: t, bar: bar + Double(offset), period: period)
    }

    func sampleGrid(_ deck: Int) {
        guard grids[deck] != nil, !rollHidesClock(deck), let djay else { return }
        let clock = djay.value(djay.deckName("Time", deck)) ?? ""
        let time = ContinuousClock.now
        let raw = djay.value(djay.deckName("Current Section", deck))
        let count = raw.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "−", with: "-")) }.flatMap { (-10000...10000).contains($0) ? abs($0) : nil }
        var end: Double?
        let acquiring = grids[deck]?.provisional == true
        if acquiring, flowState.observeDeck == deck, let i = flowState.observedIndex,
           maps[deck].indices.contains(i), let count, let last = flowState.lastBars, count <= last {
            end = startBar(deck, i + 1)
        }
        grids[deck]?.sample(clock: clock, count: count, at: time, sectionEnd: end)
        if acquiring, grids[deck]?.provisional == false {
            evidence?.feature("phrase", deck, "observed bar acquired")
        }
    }

    /// Only make a jog decision from two independent, fresh fits. Confirm
    /// current transport and tempo before suggesting a correction.
    func phraseDrift(from out: Int, to into: Int) -> PhraseDrift? {
        guard flowState.hasControl, !Task.isCancelled, link?.cancelled == false,
              grids.indices.contains(out), grids.indices.contains(into), out != into,
              let a = grids[out], let b = grids[into], let djay,
              a.drift(to: b, at: .now) != nil else { return nil }
        let left = djay.read(out), right = djay.read(into)
        guard left.playKnown, left.playing, right.playKnown, right.playing, !left.loopOn, !right.loopOn,
              djay.toggleState("Loop", out) == false, djay.toggleState("Loop", into) == false,
              !ownedLoop.contains(out), !ownedLoop.contains(into),
              let estimate = a.drift(to: b, at: .now) else { return nil }
        func current(_ reading: DeckReading, _ grid: BarGrid) -> Bool {
            guard let bpm = reading.tempo else { return false }
            return reading.sectionBars != nil && abs(grid.period * bpm / 240 - 1) < 0.001
        }
        let safe = estimate.canCorrect && current(left, a) && current(right, b) &&
            !left.sync && !right.sync && djay.toggleState("Sync", out) == false &&
            djay.toggleState("Sync", into) == false && ownsPair() &&
            a.confidence(at: .now) > 0 && b.confidence(at: .now) > 0
        return PhraseDrift(offsetMs: estimate.offsetMs, rateMsPerSecond: estimate.rateMsPerSecond,
                           uncertaintyMs: estimate.uncertaintyMs, confidence: estimate.confidence, canCorrect: safe)
    }

    func cleanUpPhrase() async { await restoreQuantize() }

    func performPhrase(_ step: MoveStep, _ ctx: StepContext) async throws {
        guard step.action == "phrase.check" else { throw BridgeIssue("Unknown phrase step \(step.action).") }
        var record: [String: Any] = ["to": ctx.to + 1, "beat": step.beat, "source": "display grid"]
        if let drift = phraseDrift(from: ctx.from, to: ctx.to) {
            record["offsetMs"] = drift.offsetMs
            record["uncertaintyMs"] = drift.uncertaintyMs
            record["rateMsPerSecond"] = drift.rateMsPerSecond
            record["confidence"] = drift.confidence
            record["canCorrect"] = drift.canCorrect
            evidence?.feature("phrase", ctx.to, "estimated")
        } else {
            record["confidence"] = 0
            record["canCorrect"] = false
            evidence?.feature("phrase", ctx.to, "insufficient grid evidence")
        }
        phraseState.checks.append(record)
        evidence?.extra["phraseChecks"] = phraseState.checks
    }

    func extrasPhrase(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {
        try await attempt("Quantize on both decks and restore") {
            guard let djay else { throw CancellationError() }
            let paths = [1, 2].map { ["Deck \($0)", "Quantize"] }
            let before = paths.map(djay.menuChecked)
            guard !before.contains(nil) else { throw BridgeIssue("Quantize is unreadable.") }
            await quantizeOn()
            let enabled = caps["quantize"] == true
            await restoreQuantize()
            guard enabled, paths.map(djay.menuChecked) == before else {
                throw BridgeIssue("Could not confirm Quantize and its original settings.")
            }
        }
    }
}
