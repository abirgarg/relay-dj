import Foundation

/// Session only. Metadata never leaves memory. A prefix can be used immediately
/// but only a scan that reached the end can replace a later scan.
struct StructureState {
    struct Track: Hashable {
        let title: String
        let artist: String
        let duration: Double
        let bpm: Double

        init?(_ reading: DeckReading) {
            guard !reading.title.isEmpty, let seconds = reading.duration, seconds.isFinite, seconds > 0,
                  let tempo = reading.bpm, tempo.isFinite, tempo > 0 else { return nil }
            title = reading.title
            artist = reading.artist
            duration = seconds
            bpm = tempo
        }
    }

    var cache = [Track: [SongSection]]()
    var loaded = [Int: Track]()
    var deadline: ContinuousClock.Instant?
}

private extension DeckReading {
    var mappedSection: SongSection? {
        guard !section.isEmpty, let count = sectionBars, (1...4096).contains(count) ||
                (count == 0 && section.lowercased() == "trim") else { return nil }
        return SongSection(name: section, bars: count)
    }
}

extension Engine {
    var structurePreparationExpired: Bool { flowPreparationExpired }

    private var canPrepareSection: Bool {
        !structurePreparationExpired && (link?.remaining ?? 0) > 1 &&
            (structureState.deadline.map { .now < $0 } ?? true)
    }

    /// Check just before *each* seek, including rewinds. With both transports
    /// parked (opening pair), either side is silent regardless of mixer position.
    private func pausedReading(_ deck: Int, track: StructureState.Track? = nil) throws -> DeckReading {
        guard let djay else { throw CancellationError() }
        let r = djay.read(deck)
        guard r.playKnown, !r.playing,
              (faderToward(deck).map { (0...0.02).contains($0) } == true ||
               djay.toggleState("Play / Pause", 1 - deck) == false) else {
            throw BridgeIssue("Can't confirm deck \(deck + 1) is paused and silent.")
        }
        if let track, track != StructureState.Track(r) {
            throw BridgeIssue("The song changed during section preparation.")
        }
        return r
    }

    /// Cleanup has a separate, short allowance. An expired scan still has to
    /// undo its last seek. Cancellation and the link's hard deadline always win.
    private func rewindSections(_ deck: Int, track: StructureState.Track?) async throws {
        guard let djay, let link else { throw CancellationError() }
        _ = try pausedReading(deck, track: track)
        try djay.menu(["Deck \(deck + 1)", "Go to Beginning"])
        var seenStart = false
        for _ in 0..<10 {
            try await link.wait(0.05)
            let r = try pausedReading(deck, track: track)
            let atStart = (r.elapsed ?? .infinity) <= 1 && (r.remaining ?? 0) > 0
            if seenStart && atStart { return }
            seenStart = atStart
        }
        throw BridgeIssue("Couldn't confirm deck \(deck + 1) returned to the beginning.")
    }

    /// Two consecutive matching samples. A moving clock alone can precede
    /// djay's new label, and equal labels on adjacent phrases are common.
    private func stableSection(_ deck: Int, track: StructureState.Track?, from left: Double?,
                               timeout: Double) async throws -> DeckReading? {
        guard let link else { throw CancellationError() }
        let began = ContinuousClock.now
        var previous: DeckReading?
        while canPrepareSection, seconds(since: began) < timeout {
            try await link.wait(0.055)
            guard canPrepareSection else { break }
            let r = try pausedReading(deck, track: track)
            guard let now = r.remaining, now.isFinite, let elapsed = r.elapsed,
                  left.map({ now < $0 - 0.5 }) ?? (elapsed <= 1),
                  StructureState.Track(r) != nil, let section = r.mappedSection else {
                previous = nil
                continue
            }
            if let p = previous, p.remaining == now, p.mappedSection == section,
               StructureState.Track(p) == StructureState.Track(r) { return r }
            previous = r
        }
        return nil
    }

    @discardableResult
    func scanStructure(_ deck: Int) async throws -> [SongSection] {
        guard maps.indices.contains(deck), let djay, link != nil else { return [] }
        let initial = djay.read(deck)
        guard initial.playKnown, !initial.playing else { return [] }
        maps[deck] = []
        structureState.loaded[deck] = nil
        guard canPrepareSection else { return [] }
        let began = ContinuousClock.now
        structureState.deadline = began.advanced(by: .seconds(3.5))
        defer { structureState.deadline = nil }
        if (initial.elapsed ?? .infinity) > 1 {
            try await rewindSections(deck, track: StructureState.Track(initial))
        }
        guard let first = try await stableSection(deck, track: StructureState.Track(initial), from: nil, timeout: 1.1),
              let track = StructureState.Track(first), let opening = first.mappedSection else { return [] }

        var sections = [opening]
        let cached = structureState.cache[track]
        let hit = cached?.first == opening
        var complete = hit
        if hit, let cached {
            sections = cached
        } else if canPrepareSection {
            structureState.cache[track] = nil
            var r = first
            do {
                for _ in 0..<32 {
                    guard canPrepareSection, let after = try await jumpSection(deck, from: r.remaining, expected: r),
                          let next = after.mappedSection else { break }
                    if next.name.lowercased() == "trim" {
                        complete = (after.remaining ?? .infinity) <= 6
                        break
                    }
                    sections.append(next)
                    r = after
                    if let left = r.remaining, abs(left - Double(next.bars) * 240 / track.bpm) <= 1.25 {
                        complete = true
                        break
                    }
                }
            } catch {
                try? await rewindSections(deck, track: track)
                throw error
            }
            try await rewindSections(deck, track: track)
        }
        guard sections.contains(where: { $0.name.lowercased() != "trim" }) else { return [] }
        if complete, !hit { structureState.cache[track] = sections }
        structureState.loaded[deck] = track
        maps[deck] = sections
        let source = hit ? "cached" : (complete ? "mapped" : "prefix")
        let ms = Int(seconds(since: began) * 1000)
        note("Deck \(deck + 1) · \(sections.count) sections · \(source) in \(ms) ms")
        evidence?.feature("sections", deck, "\(source) \(sections.count) in \(ms) ms")
        refresh()
        return sections
    }

    /// No repeat press on a stale reading. A later redraw could otherwise
    /// skip an entire phrase. Never change the user's beat jump length.
    func jumpSection(_ deck: Int, from left: Double?) async throws -> DeckReading? {
        try await jumpSection(deck, from: left, expected: nil)
    }

    private func jumpSection(_ deck: Int, from left: Double?, expected: DeckReading?) async throws -> DeckReading? {
        guard let djay, let link else { throw CancellationError() }
        guard canPrepareSection, let left, left > 0,
              djay.value(djay.deckName("Beat Jump Forward", deck))?.lowercased() == "phrase" else { return nil }
        let before = try pausedReading(deck, track: expected.flatMap(StructureState.Track.init))
        if let expected, before.mappedSection != expected.mappedSection { return nil }
        guard let track = StructureState.Track(before), before.remaining == left,
              let current = before.mappedSection, canPrepareSection else { return nil }
        try link.press(.beatJump(deck, forward: true))
        guard let r = try await stableSection(deck, track: track, from: left, timeout: 0.65),
              let remaining = r.remaining else { return nil }
        // A phrase jump should cover the previous countdown. Trim can be
        // shorter than a bar and AX clocks are rounded to whole seconds.
        if current.name.lowercased() != "trim" {
            let expected = Double(current.bars) * 240 / track.bpm
            guard abs(left - remaining - expected) <= max(1.5, expected * 0.025) else { return nil }
        }
        return r
    }

    func settleJump(_ deck: Int, from left: Double?) async throws -> DeckReading? {
        guard let left else { return nil }
        return try await stableSection(deck, track: nil, from: left, timeout: 0.65)
    }

    /// Cue preparation happens before the runner. The exact path is checked,
    /// so a second occurrence of an identically named section is unambiguous.
    func cueSection(_ deck: Int, _ index: Int) async throws {
        guard maps.indices.contains(deck), maps[deck].indices.contains(index),
              let track = structureState.loaded[deck], canPrepareSection else {
            throw BridgeIssue("The requested section isn't available for cueing.")
        }
        let map = maps[deck]
        let before = try pausedReading(deck, track: track)
        structureState.deadline = .now.advanced(by: .seconds(4))
        defer { structureState.deadline = nil }
        if (before.elapsed ?? .infinity) > 1 || before.mappedSection != map.first {
            try await rewindSections(deck, track: track)
        }
        guard var current = try await stableSection(deck, track: track, from: nil, timeout: 0.5),
              current.mappedSection == map.first else {
            throw BridgeIssue("Couldn't verify the opening section on deck \(deck + 1).")
        }
        do {
            for i in 0..<index {
                guard canPrepareSection, let r = try await jumpSection(deck, from: current.remaining, expected: current),
                      StructureState.Track(r) == track, r.mappedSection == map[i + 1] else {
                    throw BridgeIssue("Couldn't verify the planned cue on deck \(deck + 1).")
                }
                current = r
            }
        } catch {
            structureState.cache[track] = nil
            try? await rewindSections(deck, track: track)
            throw error
        }
        evidence?.feature("sectionCue", deck, "verified \(index)")
        refresh()
    }

    func cueFirstBeat(_ deck: Int) async throws {
        guard canPrepareSection else { return }
        let r = try pausedReading(deck)
        guard r.section.lowercased() == "trim", (r.elapsed ?? .infinity) <= 1,
              let track = StructureState.Track(r) else { return }
        do {
            if let after = try await jumpSection(deck, from: r.remaining, expected: r),
               (after.elapsed ?? .infinity) <= 6, after.section.lowercased() != "trim" {
                evidence?.feature("sectionCue", deck, "verified first downbeat")
                refresh()
                return
            }
        } catch {
            try? await rewindSections(deck, track: track)
            throw error
        }
        try await rewindSections(deck, track: track)
    }

    /// The mapped section a deck is in: djay's label and bar countdown, with
    /// the clock to tell repeated names apart.
    func locate(_ deck: Int, _ r: DeckReading) -> Int? {
        let map = maps[deck]
        guard !map.isEmpty, let left = r.sectionBars else { return nil }
        let native = r.bpm ?? ((r.tempo ?? 0) / (1 + (r.pitch ?? 0)))
        let bar = native > 40 ? 240 / native : 0
        var start = 0
        var best: (index: Int, error: Double)?
        for (i, s) in map.enumerated() {
            defer { start += s.bars }
            guard s.bars >= left else { continue }
            if !r.section.isEmpty && s.name != r.section { continue }
            let at = Double(start + s.bars - left)
            // Never match a later, identically named section back into a
            // truncated map. Trim and whole-second clocks add some skew.
            let error = r.elapsed.map { bar > 0 ? abs(at - $0 / bar) : 0 } ?? 0
            guard error <= 3 else { continue }
            if best == nil || error < best!.error { best = (i, error) }
        }
        return best?.index
    }
    /// Bar number (0 = the first downbeat after djay's Trim) where mapped
    /// section `index` starts; `index == count` is the end of the measured prefix.
    func startBar(_ deck: Int, _ index: Int) -> Double? {
        let map = maps[deck]
        guard let first = map.firstIndex(where: { $0.name.lowercased() != "trim" && $0.bars > 0 }), index >= first, index <= map.count else { return nil }
        return Double(map[first..<index].reduce(0) { $0 + $1.bars })
    }
    func position(_ deck: Int) -> (index: Int, barsLeft: Double)? {
        let map = maps[deck]
        if let g = grids[deck], let first = map.firstIndex(where: { $0.name.lowercased() != "trim" && $0.bars > 0 }) {
            let b = g.bar(at: .now)
            var end = 0.0
            for i in first..<map.count {
                end += Double(map[i].bars)
                if b < end { return (i, end - b) }
            }
            return nil
        }
        let r = decks[deck]
        guard let i = locate(deck, r), let left = r.sectionBars else { return nil }
        return (i, Double(left))
    }

    func barsToEnd(of target: Int, deck: Int, index: Int, left: Int) -> Int? {
        let map = maps[deck]
        guard map.indices.contains(index), target >= index, target < map.count else { return nil }
        return left + (index < target ? map[(index + 1)...target].reduce(0) { $0 + $1.bars } : 0)
    }

    // Seeking during a timed move would block other controls.
    func performStructure(_ step: MoveStep, _ ctx: StepContext) async throws {
        throw BridgeIssue("Unknown structure step \(step.action).")
    }
}

extension Engine {
    /// Store absolute bars so a tempo adjustment, a paused incoming deck or
    /// crossing the fader midpoint cannot move the target to the other deck.
    func markMove(_ plan: HandoffPlan, from out: Int, in mix: inout LiveMix) {
        let incoming = 1 - out
        mix.decks[out].moveBar = (plan.target ?? position(out)?.index).flatMap { startBar(out, $0 + 1) }
        mix.decks[incoming].moveBar = plan.entry.flatMap { startBar(incoming, $0) }.map {
            $0 + Double(plan.keyOffset)
        }
    }
}
