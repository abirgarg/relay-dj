import Foundation

struct LoopsState {
    // loopLength stores the original preset. Only touch it again while the
    // observed length still matches the last change we sent.
    enum Pending: Equatable {
        case resize(Double), engage, halve, release
    }
    var pending = [Int: Pending]()
    var title = [Int: String]()
    var expected = [Int: Double]()
    var halvings = [Int: Int]()
    /// Loops that were already off when their release was due.
    var endedEarly = Set<Int>()
    var missing = [Int: Int]()
    /// Fast loops: the roll key that is down now, and djay's own loop length.
    struct Roll { var key: DjayKey; let beats: Double }
    var roll = [Int: Roll]()
    /// The last roll of each deck, until its loop reads off again.
    struct RollEnd { let roll: Roll; let at: ContinuousClock.Instant; var tries = 0; var settled = false }
    var rollEnd = [Int: RollEnd]()

    /// Whole loop lengths, in bars, that a song ran past a loop that ended
    /// early. `played` is bars since Play, at the release one bar before the exit.
    static func overrun(played: Double, bars: Double) -> Double {
        guard played.isFinite, bars > 0 else { return 0 }
        return max(0, ((played - (bars - 1)) / bars).rounded()) * bars
    }
}

private extension Double {
    func onLoopGrid(_ spacing: Double) -> Bool {
        truncatingRemainder(dividingBy: spacing) == 0
    }
}

private struct LoopPass {
    var start: Double?
    var beats: Double
    var passes: Double?
    var minimumPasses: Double
    var drop: Double?
    var halves: Double?
}

extension Engine {
    private func readLoop(_ deck: Int) throws -> (active: Bool, beats: Double) {
        guard let djay, (0...1).contains(deck),
              let beats = Parse.beats(djay.title(djay.deckName("Loop", deck))),
              beats >= 1.0 / 64, beats.significand == 1,
              let active = djay.toggleState("Loop", deck) else {
            throw BridgeIssue("Loop length or state is unreadable.")
        }
        return (active, beats)
    }

    private func checkLoop(_ deck: Int, active: Bool, beats: Double) throws {
        let now = try readLoop(deck)
        guard now.active == active, now.beats == beats else {
            throw BridgeIssue("Loop state or length changed unexpectedly.")
        }
    }

    // Poll the two loop attributes only. Never issue a second toggle when AX
    // is still reporting the previous state.
    private func pollLoop(_ deck: Int, active: Bool, beats: Double) async throws -> Bool {
        guard let link else { throw CancellationError() }
        for _ in 0..<30 {
            if (try? checkLoop(deck, active: active, beats: beats)) != nil { return true }
            try await link.wait(0.008)
        }
        return false
    }

    private func confirmLoop(_ deck: Int, active: Bool, beats: Double) async throws {
        if try await pollLoop(deck, active: active, beats: beats) { return }
        try checkLoop(deck, active: active, beats: beats)
    }

    private func forgetLoop(_ deck: Int) {
        ownedLoop.remove(deck)
        loopsState.halvings[deck] = nil
        loopsState.expected[deck] = nil
        loopsState.pending[deck] = nil
        loopsState.title[deck] = nil
        loopLength[deck] = nil
    }

    // Check again after every suspension. A fresh pair can itself be valid
    // while the original loop belongs to a previously loaded song.
    private func beforeLoopPress(_ deck: Int, active: Bool, beats: Double) throws {
        try Task.checkCancellation()
        guard ownsPair(), loopsState.title[deck] == flowState.loadedTitles[deck],
              ownedLoop.contains(deck) == active, loopsState.expected[deck] == beats else {
            throw BridgeIssue("Loop ownership changed.")
        }
        let now = try readLoop(deck)
        guard now.active == active, now.beats == beats else {
            forgetLoop(deck)
            throw BridgeIssue("Loop changed before the press.")
        }
    }

    // A timed-out resize can finish during cleanup. Resolve that specific
    // change before computing the next button, even on a later cleanup pass.
    private func resizePreset(_ deck: Int, to beats: Double) async throws {
        guard let djay, var length = loopsState.expected[deck], !ownedLoop.contains(deck) else {
            throw BridgeIssue("Loop preset is not available.")
        }
        if case let .resize(next) = loopsState.pending[deck] {
            try await confirmLoop(deck, active: false, beats: next)
            loopsState.expected[deck] = next
            loopsState.pending[deck] = nil
            length = next
        }
        guard loopsState.pending[deck] == nil else { throw BridgeIssue("Loop change still pending.") }
        try checkLoop(deck, active: false, beats: length)
        while length != beats {
            let up = length < beats
            let next = up ? length * 2 : length / 2
            try beforeLoopPress(deck, active: false, beats: length)
            try djay.press(djay.deckName(up ? "Loop Double" : "Loop Half", deck))
            loopsState.pending[deck] = .resize(next)
            try await confirmLoop(deck, active: false, beats: next)
            length = next
            loopsState.expected[deck] = length
            loopsState.pending[deck] = nil
        }
    }

    func loopSize(_ deck: Int, _ beats: Double) async throws {
        let current = try readLoop(deck)
        guard !current.active, !ownedLoop.contains(deck), (1...64).contains(beats), beats.significand == 1 else {
            throw BridgeIssue("Choose an inactive loop and a power of two from 1 to 64 beats.")
        }
        if loopLength[deck] == nil {
            loopsState.title[deck] = flowState.loadedTitles[deck]
            loopLength[deck] = current.beats
            loopsState.expected[deck] = current.beats
        }
        try await resizePreset(deck, to: beats)
    }

    /// Called once before the move clock starts. Validate whole passes in
    /// playback time, including the incoming deck's later Play. A loop.prep
    /// step in the timed stream is only a checkpoint.
    func prepareLoops(_ steps: [MoveStep], from: Int) async throws {
        var presets = [Int: Double]()
        var active = [Int: LoopPass]()
        var shortened = Set<Int>()
        var playing = Set([from])
        var exits = [Int: Double]()
        var fills = Set<Double>()
        var rolling = [Int: (size: Double, drop: Double)]()
        let invalid = BridgeIssue("Invalid loop timing, length or phrase exit.")
        let ordered = steps.sorted { $0.beat < $1.beat }
        for (index, step) in ordered.enumerated() {
            let d = step.deck == "out" ? from : 1 - from
            let a = step.options, t = step.beat
            if step.action == "play" || step.action == "cutTo" {
                playing.insert(d)
                if active[d]?.start == nil { active[d]?.start = t }
                continue
            }
            if step.action == "pause" || step.action == "brake" {
                guard active[d] == nil, rolling[d] == nil, t >= (exits[d] ?? -.infinity) else { throw invalid }
                playing.remove(d)
                continue
            }
            guard step.action.hasPrefix("loop") || step.action == "roll" else { continue }
            guard step.deck != "mix", t.onLoopGrid(0.25) else { throw invalid }
            switch step.action {
            case "loop", "loopSet", "loop.prep", "loop.extend", "loop.hold", "loop.build":
                let beats: Double
                switch step.action {
                case "loop.prep": beats = a["beats"] ?? 0
                case "loop.extend", "loop.hold":
                    guard let bars = a["bars"], [4, 8, 16].contains(bars) else { throw invalid }
                    beats = bars * 4
                case "loop.build":
                    guard d == from, let size = a["from"], [2, 4].contains(size),
                          let halves = a["halvings"], [0, 1, 2].contains(halves),
                          let drop = a["drop"], drop.onLoopGrid(32) else { throw invalid }
                    beats = size
                default: beats = step.number ?? 4
                }
                guard active[d] == nil, rolling[d] == nil, !shortened.contains(d), t >= (exits[d] ?? -.infinity), (1...64).contains(beats),
                      beats.significand == 1, (presets[d] ?? beats) == beats else { throw invalid }
                presets[d] = beats
                if step.action == "loop.prep" { continue }
                if playing.contains(d) && !t.onLoopGrid(4) { throw invalid }
                if step.action == "loop.hold" && !playing.contains(d) { throw invalid }
                if step.action == "loop.extend" && (a["passes"] ?? 0) < 2 { throw invalid }
                active[d] = LoopPass(start: playing.contains(d) ? t : nil, beats: beats,
                                     passes: a["passes"], minimumPasses: step.action == "loop.hold" ? 2 : 1,
                                     drop: a["drop"], halves: a["halvings"])
            case "loop.halve", "loopHalf":
                guard var pass = active[d], let start = pass.start, d == from,
                      pass.beats >= 2, t > start, (t - start).onLoopGrid(pass.beats),
                      step.action == "loopHalf" || pass.drop != nil else { throw invalid }
                shortened.insert(d)
                pass.start = t
                pass.beats /= 2
                if let count = pass.halves { pass.halves = count - 1 }
                active[d] = pass
            case "loop.release", "loopOff":
                guard let pass = active.removeValue(forKey: d), let start = pass.start,
                      start.onLoopGrid(4), t > start, !(t - start).onLoopGrid(pass.beats) else { throw invalid }
                let passes = ((t - start) / pass.beats).rounded(.up)
                let exit = start + passes * pass.beats
                guard exit.onLoopGrid(32), passes >= pass.minimumPasses, (pass.passes ?? passes) == passes,
                      (pass.drop ?? exit) == exit, (pass.halves ?? 0) == 0 else { throw invalid }
                if step.action == "loop.release" {
                    guard a["at"] == exit, a["beats"] == pass.beats,
                          t == exit - min(4, pass.beats / 2) else { throw invalid }
                }
                exits[d] = exit
            case "loop.rollTo":
                guard d == from, playing.contains(d), active[d] == nil, t >= (exits[d] ?? -.infinity),
                      let size = a["size"], [3, 4, 5].contains(size), let drop = a["drop"], drop.onLoopGrid(4),
                      (drop - 8..<drop).contains(t), (drop - t).onLoopGrid(pow(2, size - 5)),
                      rolling[d].map({ $0.drop == drop && $0.size > size }) ?? true else { throw invalid }
                rolling[d] = (size, drop)
            case "loop.rollOff":
                guard let last = rolling.removeValue(forKey: d), a["drop"] == last.drop, t == last.drop else { throw invalid }
            case "loop.fill", "loop.roll", "roll":
                let duration = a["beats"] ?? (step.action == "roll" ? 2 : 1)
                let size = a["size"] ?? (step.action == "roll" ? 3 : 4)
                if index + 1 < ordered.count && ordered[index + 1].beat < t + duration { throw invalid }
                guard playing.contains(d), active[d] == nil, rolling[d] == nil, t >= (exits[d] ?? -.infinity),
                      validFill(size, duration, end: t + duration), fills.insert(t + duration).inserted else { throw invalid }
            default: throw invalid
            }
        }
        guard active.isEmpty, rolling.isEmpty else { throw invalid }
        for deck in presets.keys.sorted() {
            if let beats = presets[deck] { try await loopSize(deck, beats) }
        }
    }

    func loopSet(_ deck: Int, beats: Double) async throws {
        guard let djay, loopsState.pending[deck] == nil, loopsState.expected[deck] == beats, !ownedLoop.contains(deck),
              (1...64).contains(beats) else { throw BridgeIssue("Loop was not prepared.") }
        try beforeLoopPress(deck, active: false, beats: beats)
        try djay.press(djay.deckName("Loop", deck))
        loopsState.pending[deck] = .engage
        do {
            try await confirmLoop(deck, active: true, beats: beats)
        } catch {
            // Never claim a loop Relay can't prove it engaged: cleanup must not
            // release a loop the owner may have started.
            evidence?.feature("loopEngage", deck, "unverified")
            throw error
        }
        loopsState.pending[deck] = nil
        loopsState.endedEarly.remove(deck)
        loopsState.missing[deck] = nil
        ownedLoop.insert(deck)
        loopsState.halvings[deck] = 0
        evidence?.feature("loop\(Int(beats))", deck, "on")
    }

    /// Read-only. True once, when an owned loop has read off twice in a row,
    /// so the log shows when it went. loopOff decides what to do about it.
    func loopWentMissing(_ deck: Int) -> Bool {
        guard ownedLoop.contains(deck), loopsState.pending[deck] == nil,
              djay?.toggleState("Loop", deck) == false else {
            if (loopsState.missing[deck] ?? 0) < 2 { loopsState.missing[deck] = nil }
            return false
        }
        loopsState.missing[deck, default: 0] += 1
        return loopsState.missing[deck] == 2
    }

    private func checkBuildRunway(_ deck: Int) throws {
        guard let r = djay?.read(deck), r.playKnown, r.playing,
              let bpm = r.tempo ?? r.bpm, let remaining = r.remaining,
              remaining.isFinite, remaining * bpm / 60 > 64 else {
            throw BridgeIssue("No verified runway for a loop build.")
        }
    }

    func loopHalf(_ deck: Int) async throws {
        guard let djay, ownedLoop.contains(deck), let before = loopsState.expected[deck],
              loopsState.pending[deck] == nil, before >= 2, let count = loopsState.halvings[deck], count < 2 else {
            throw BridgeIssue("Cannot shorten this loop.")
        }
        try checkBuildRunway(deck)
        try beforeLoopPress(deck, active: true, beats: before)
        try djay.press(djay.deckName("Loop Half", deck))
        loopsState.pending[deck] = .halve
        do {
            try await confirmLoop(deck, active: true, beats: before / 2)
        } catch {
            evidence?.feature("loopHalf", deck, "unverified")
            throw error
        }
        loopsState.pending[deck] = nil
        loopsState.expected[deck] = before / 2
        loopsState.halvings[deck] = count + 1
        evidence?.feature("loop\(Int(before / 2))", deck, "on")
    }

    func loopOff(_ deck: Int) async throws {
        guard let djay, ownedLoop.contains(deck), var beats = loopsState.expected[deck] else {
            throw BridgeIssue("No Relay loop to release.")
        }
        if loopsState.pending[deck] == .halve {
            // Allow the redraw to finish. A dropped press leaves the original
            // confirmed size eligible for release, never an arbitrary size.
            _ = try await pollLoop(deck, active: true, beats: beats / 2)
        }
        if loopsState.pending[deck] != .release {
            var now = try readLoop(deck)
            if !now.active, loopsState.pending[deck] == nil {
                // One stray reading must not leave a real loop running.
                try await link?.wait(0.05)
                now = try readLoop(deck)
            }
            if loopsState.pending[deck] == .halve, now.beats == beats / 2 {
                beats = now.beats
                loopsState.expected[deck] = beats
                evidence?.feature("loopHalf", deck, "late")
            }
            // The loop is already off, on our song, at our length, and the song
            // plays on. There is nothing to release, so press nothing.
            if !now.active, now.beats == beats, loopsState.pending[deck] == nil, ownsPair(),
               loopsState.title[deck] == flowState.loadedTitles[deck],
               case let r = djay.read(deck), r.playKnown, r.playing {
                ownedLoop.remove(deck)
                loopsState.halvings[deck] = nil
                loopsState.endedEarly.insert(deck)
                evidence?.feature("loopExit", deck, "already off")
                return
            }
            guard now.active, now.beats == beats else {
                forgetLoop(deck)
                throw BridgeIssue("Loop state or length changed outside Relay.")
            }
            try beforeLoopPress(deck, active: true, beats: beats)
            try djay.press(djay.deckName("Loop", deck))
            loopsState.pending[deck] = .release
        }
        // A timeout leaves release pending. Cleanup can only poll that press.
        try await confirmLoop(deck, active: false, beats: beats)
        loopsState.pending[deck] = nil
        ownedLoop.remove(deck)
        loopsState.halvings[deck] = nil
        evidence?.feature("loopExit", deck, "restored")
    }

    func restoreLoopLength(_ deck: Int) async {
        guard let want = loopLength[deck] else { return }
        do {
            try await resizePreset(deck, to: want)
            forgetLoop(deck)
            evidence?.feature("loopLength", deck, "restored")
        } catch {
            evidence?.feature("loopLength", deck, "restore failed")
        }
    }

    func tidyLoops(_ deck: Int) async {
        rollOff(deck)
        while loopsState.rollEnd[deck]?.settled == false, let link, flowState.hasControl, !link.cancelled {
            do {
                try await link.wait(0.05)
                try settleRolls()
            } catch {
                evidence?.feature("roll", deck, "release failed")
                return
            }
        }
        if ownedLoop.contains(deck) {
            do {
                try await loopOff(deck)
            } catch {
                evidence?.feature("loopExit", deck, "restore failed")
                return
            }
        }
        await restoreLoopLength(deck)
    }

    func cleanUpLoops() async { for deck in 0...1 { await tidyLoops(deck) } }

    private func validFill(_ size: Double, _ beats: Double, end: Double) -> Bool {
        [3, 4, 5].contains(size) && beats > 0 && beats <= 1 &&
        beats.onLoopGrid(pow(2, size - 5)) && end.onLoopGrid(32)
    }

    func roll(_ deck: Int, size: Int, seconds: Double) async throws {
        guard let link, let r = djay?.read(deck), r.playKnown, r.playing,
              let bpm = r.tempo ?? r.bpm, (3...5).contains(size),
              seconds.isFinite, seconds >= 0.05, !ownedLoop.contains(deck), loopsState.pending[deck] == nil, ownsPair() else {
            throw BridgeIssue("Roll fill is unavailable.")
        }
        let before = try readLoop(deck)
        guard !before.active else { throw BridgeIssue("Cannot roll over a loop.") }
        try await link.hold(.loopRoll(deck, size), seconds: min(seconds, 60 / bpm))
        try await confirmLoop(deck, active: false, beats: before.beats)
        evidence?.feature("roll", deck, "held")
    }

    // MARK: Fast loops into a drop

    /// djay's clock, bar count and loop length show the roll, not the song,
    /// while a roll is held and for a moment after it.
    func rollHidesClock(_ deck: Int) -> Bool {
        loopsState.roll[deck] != nil || loopsState.rollEnd[deck].map { seconds(since: $0.at) < 0.3 } ?? false
    }

    /// Holds a roll of this size from now on. The next key goes down before the
    /// last one comes up, or djay drops out of the roll (measured 22 Dec).
    private func rollTo(_ deck: Int, size: Int) async throws {
        guard let link, let djay else { throw CancellationError() }
        let key = DjayKey.loopRoll(deck, size), last = loopsState.roll[deck]?.key
        if last == nil {
            let r = djay.read(deck), before = try readLoop(deck)
            guard r.playKnown, r.playing, !before.active, !ownedLoop.contains(deck), loopsState.pending[deck] == nil,
                  loopsState.rollEnd[deck]?.settled != false, quantizeReady(), ownsPair() else {
                throw BridgeIssue("the deck isn't free for it")
            }
            try link.keyDown(key)
            loopsState.rollEnd[deck] = nil
            loopsState.roll[deck] = .init(key: key, beats: before.beats)
        } else {
            try link.keyDown(key)
            loopsState.roll[deck]?.key = key
        }
        evidence?.feature("roll", deck, "held")
        if let last, last != key {
            defer { link.letGo(last) }
            try await link.wait(0.015)
        }
    }

    /// Never skipped and never late on purpose: the song runs on underneath, so
    /// letting go always lands where it would have been.
    func rollOff(_ deck: Int) {
        guard let roll = loopsState.roll.removeValue(forKey: deck) else { return }
        link?.letGo(roll.key)
        loopsState.rollEnd[deck] = .init(roll: roll, at: .now)
    }

    /// Reads back that djay has left the roll. Called while other steps run.
    func settleRolls() throws {
        for deck in 0...1 {
            guard var end = loopsState.rollEnd[deck], !end.settled,
                  seconds(since: end.at) > 0.3 * Double(end.tries + 1) else { continue }
            if (try? checkLoop(deck, active: false, beats: end.roll.beats)) != nil {
                end.settled = true
                evidence?.feature("roll", deck, "release verified")
            } else {
                end.tries += 1
                // Pressing and letting go of the same key ends a stuck roll.
                if end.tries == 2, djay?.toggleState("Loop", deck) == true { try link?.press(end.roll.key) }
                guard end.tries < 6 else { throw BridgeIssue("The fast loop on deck \(deck + 1) didn't end.") }
            }
            loopsState.rollEnd[deck] = end
        }
    }

    func performLoops(_ step: MoveStep, _ ctx: StepContext) async throws {
        let d = ctx.deck, a = step.options
        guard step.deck != "mix" else { throw BridgeIssue("Choose a deck for the loop.") }
        switch step.action {
        case "loop.prep":
            guard let beats = a["beats"], loopsState.expected[d] == beats else { throw BridgeIssue("Missing loop preset.") }
            try checkLoop(d, active: false, beats: beats)
        case "loop.extend", "loop.hold":
            guard let bars = a["bars"], [4, 8, 16].contains(bars) else { throw BridgeIssue("Invalid loop length.") }
            try await loopSet(d, beats: bars * 4)
        case "loop.build":
            guard d == ctx.from, let size = a["from"], [2, 4].contains(size) else { throw BridgeIssue("Invalid loop build.") }
            try checkBuildRunway(d)
            try await loopSet(d, beats: size)
        case "loop.halve":
            guard d == ctx.from else { throw BridgeIssue("Cannot shorten the incoming loop.") }
            try await loopHalf(d)
        case "loop.release":
            guard let at = a["at"], at.onLoopGrid(32), let beats = a["beats"],
                  loopsState.expected[d] == beats, step.beat == at - min(4, beats / 2) else {
                throw BridgeIssue("Loop exit does not match the phrase.")
            }
            try await loopOff(d)
        case "loop.rollTo":
            guard d == ctx.from, let size = a["size"], [3, 4, 5].contains(size) else { throw BridgeIssue("Invalid fast loop.") }
            // Decoration: a roll that can't start is left out, the mix plays on.
            do { try await rollTo(d, size: Int(size)) } catch {
                guard flowState.hasControl, !Task.isCancelled, link?.cancelled == false else { throw error }
                evidence?.feature("roll", d, "skipped · \(error.localizedDescription)")
                note("Fast loop on deck \(d + 1) skipped")
            }
        case "loop.rollOff": rollOff(d)
        case "loop.fill", "loop.roll":
            let size = a["size"] ?? 4, beats = a["beats"] ?? 1
            guard validFill(size, beats, end: step.beat + beats) else { throw BridgeIssue("Invalid roll fill.") }
            let seconds = min(beats * ctx.beat, ctx.holdLimit ?? .infinity)
            guard seconds >= 0.05 else { evidence?.feature("roll", d, "skipped"); return }
            try await roll(d, size: Int(size), seconds: seconds)
        default: throw BridgeIssue("Unknown loop step \(step.action).")
        }
    }

    /// Never start audio or hold a roll on a paused deck. Exercise the same
    /// preset, engage and release paths on both sides and verify restoration.
    func extrasLoops(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {
        try requirePausedDecks()
        for deck in 0...1 {
            try await attempt("4, 8 and 16 bar loops on deck \(deck + 1)") {
                let original = try readLoop(deck)
                guard !original.active else { throw BridgeIssue("Existing loop left untouched.") }
                do {
                    for size in [16.0, 32, 64] {
                        try requirePausedDecks()
                        try await loopSize(deck, size)
                        try requirePausedDecks()
                        try await loopSet(deck, beats: size)
                        try await loopOff(deck)
                    }
                } catch {
                    await tidyLoops(deck)
                    throw error
                }
                await tidyLoops(deck)
                try checkLoop(deck, active: false, beats: original.beats)
                try requirePausedDecks()
            }
        }
        try requirePausedDecks()
    }
}
