import Foundation

struct PhraseState {
    // Only undo toggles we sent, including an unconfirmed toggle after a redraw.
    var changed = Set<Int>()
    var checks = [[String: Any]]()
}

extension Engine {
    /// Quantize is a per-deck menu toggle. Read it before touching it and
    /// verify the mark afterwards. Never toggle an unreadable setting.
    func quantizeOn() async {
        caps["quantize"] = false
        guard let djay, let link else { return }
        var ready = true
        for deck in 0...1 {
            let path = ["Deck \(deck + 1)", "Quantize"]
            guard let on = djay.menuChecked(path) else {
                evidence?.feature("quantize", deck, "unreadable")
                ready = false
                continue
            }
            if initialQuantize[deck] == nil { initialQuantize[deck] = on }
            if !on {
                do {
                    try djay.menu(path)
                    phraseState.changed.insert(deck)
                    try await link.wait(0.15)
                } catch {
                    evidence?.feature("quantize", deck, "not confirmed")
                    ready = false
                    continue
                }
            }
            let verified = djay.menuChecked(path) == true
            ready = ready && verified
            evidence?.feature("quantize", deck, verified ? "on" : "not confirmed")
        }
        caps["quantize"] = ready
    }

    func restoreQuantize() async {
        caps["quantize"] = false
        guard let djay, let link, (try? link.ensureControl()) != nil else { return }
        for deck in 0...1 {
            guard phraseState.changed.contains(deck) else { initialQuantize[deck] = nil; continue }
            let path = ["Deck \(deck + 1)", "Quantize"]
            guard let want = initialQuantize[deck], let now = djay.menuChecked(path) else {
                evidence?.feature("quantize", deck, "restore unreadable")
                continue
            }
            if now != want {
                try? djay.menu(path)
                try? await link.wait(0.15)
            }
            if djay.menuChecked(path) == want {
                evidence?.feature("quantize", deck, "restored")
                phraseState.changed.remove(deck)
                initialQuantize[deck] = nil
            } else {
                evidence?.feature("quantize", deck, "restore failed")
            }
        }
    }

    func barPeriod(_ deck: Int) -> Double { 240 / max(60, decks[deck].tempo ?? decks[deck].bpm ?? 120) }

    /// Opening track. The historical 12 ms press allowance is a seed only.
    func anchorGrid(_ deck: Int, at index: Int) {
        guard let pressed = lastPress[deck], playing(deck) else { return }
        anchorIncomingGrid(deck, entry: index, at: pressed.advanced(by: .seconds(0.012)), period: barPeriod(deck))
    }

    /// After confirming Play, pass the intended downbeat (not the early
    /// quantized keypress) and the period after any tempo preparation.
    func anchorIncomingGrid(_ deck: Int, entry: Int, at t: ContinuousClock.Instant, period: Double) {
        guard maps[deck].indices.contains(entry), maps[deck][entry].bars > 0,
              let bar = startBar(deck, entry), period.isFinite, period > 0.5 else {
            grids[deck] = nil
            return
        }
        grids[deck] = BarGrid(anchor: t, bar: bar, period: period)
    }

    func sampleGrid(_ deck: Int) {
        guard grids[deck] != nil, let djay else { return }
        let clock = djay.value(djay.deckName("Time", deck)) ?? ""
        let time = ContinuousClock.now
        let raw = djay.value(djay.deckName("Current Section", deck))
        let count = raw.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "−", with: "-")) }.flatMap { (-10000...10000).contains($0) ? abs($0) : nil }
        grids[deck]?.sample(clock: clock, count: count, at: time)
    }

    /// Only make a jog decision from two independent, fresh fits. Confirm
    /// current transport and tempo before suggesting a correction.
    func phraseDrift(from out: Int, to into: Int) -> PhraseDrift? {
        guard out != into, let a = grids[out], let b = grids[into], let djay,
              a.drift(to: b, at: .now) != nil else { return nil }
        let left = djay.read(out), right = djay.read(into)
        guard left.playing, right.playing, !left.loopOn, !right.loopOn,
              !ownedLoop.contains(out), !ownedLoop.contains(into),
              let estimate = a.drift(to: b, at: .now) else { return nil }
        func current(_ reading: DeckReading, _ grid: BarGrid) -> Bool {
            guard let bpm = reading.tempo else { return false }
            return reading.sectionBars != nil && abs(grid.period * bpm / 240 - 1) < 0.001
        }
        let safe = estimate.canCorrect && !left.sync && !right.sync && current(left, a) && current(right, b)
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
