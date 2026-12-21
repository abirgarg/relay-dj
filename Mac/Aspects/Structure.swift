import CryptoKit
import Foundation

/// Session only. Metadata never leaves memory. A prefix can be used immediately
/// but only a scan that reached the end can replace a later scan.
struct StructureState {
    /// A cached map. The cache is keyed by a SHA-256 digest of the song's
    /// metadata, so no title or artist is kept as a key or logged.
    struct Entry {
        var sections: [SongSection]
        var complete: Bool
    }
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

        var key: String {
            let text = [title, artist, String(format: "%.0f", duration), String(format: "%.2f", bpm)]
                .joined(separator: "\u{1f}")
            return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    var cache = [String: Entry]()
    var loaded = [Int: Track]()
    var completedMaps = [Int: [SongSection]]()
    var deadline: ContinuousClock.Instant?
}

/// Role of a djay section label. Mirrors `roles` in techniques/structure.js
/// (same order, same energies; Tests/structure.test.js compares them).
enum SectionRole: String, CaseIterable {
    case trim, build, `break`, drop, intro, outro, hook, verse, groove, unknown

    private static let patterns: [(SectionRole, NSRegularExpression)] = ([
        (.trim, #"\btrim\b"#),
        (.build, #"\b(build(?:up)?|pre ?chorus|rise|riser)\b"#),
        (.break, #"\b(break(?:down)?|bridge|interlude)\b"#),
        (.drop, #"\b(drop|climax)\b"#),
        (.intro, #"\b(intro|opening)\b"#),
        (.outro, #"\b(outro|ending)\b"#),
        (.hook, #"\b(chorus|hook|refrain)\b"#),
        (.verse, #"\b(verse|rap|vocals?)\b"#),
        (.groove, #"\b(groove|instrumental|main|drums?)\b"#)
    ] as [(SectionRole, String)]).map { ($0.0, try! NSRegularExpression(pattern: $0.1)) }

    init(_ name: String) {
        let n = name.lowercased().replacingOccurrences(of: #"[-_]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        let range = NSRange(n.startIndex..., in: n)
        self = Self.patterns.first { $0.1.firstMatch(in: n, range: range) != nil }?.0 ?? .unknown
    }

    /// Role estimate, not a measured level. nil for unknown labels.
    var energy: Double? {
        switch self {
        case .trim: return 0
        case .build: return 0.68
        case .break: return 0.28
        case .drop: return 1
        case .intro: return 0.38
        case .outro: return 0.3
        case .hook: return 0.85
        case .verse: return 0.56
        case .groove: return 0.76
        case .unknown: return nil
        }
    }

    /// Same rule as `vocalRisk` in JS: labelled or possible vocals.
    static func likelyVocal(_ name: String) -> Bool {
        let n = name.lowercased().replacingOccurrences(of: #"[-_]+"#, with: " ", options: .regularExpression)
        func has(_ p: String) -> Bool { n.range(of: p, options: .regularExpression) != nil }
        if has(#"\b(instrumental|no vocals?|non ?vocal|trim)\b"#) { return false }
        return has(#"\b(vocals?|rap|acapella|a cappella|verse|chorus|hook|refrain|prechorus|postchorus)\b"#)
    }
}

private extension DeckReading {
    var mappedSection: SongSection? {
        guard let count = sectionBars else { return nil }
        // Songs djay hasn't labelled show only a bar countdown: map them as
        // plain phrases (role unknown), so their boundaries still time moves.
        if section.isEmpty { return (1...4096).contains(count) ? SongSection(name: "Phrase", bars: count) : nil }
        guard (1...4096).contains(count) || (count == 0 && section.lowercased() == "trim") else { return nil }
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
    /// `leaving`: the section a jump starts from. A Trim lead-in can be
    /// shorter than one clock step, so leaving it may not move djay's
    /// whole-second clock; a new label or countdown then proves the jump.
    private func stableSection(_ deck: Int, track: StructureState.Track?, from left: Double?,
                               timeout: Double, leaving: SongSection? = nil) async throws -> DeckReading? {
        guard let link else { throw CancellationError() }
        let began = ContinuousClock.now
        var previous: DeckReading?
        while canPrepareSection, seconds(since: began) < timeout {
            try await link.wait(0.055)
            guard canPrepareSection else { break }
            let r = try pausedReading(deck, track: track)
            guard canPrepareSection, seconds(since: began) < timeout else { break }
            let newSection = leaving.map { r.mappedSection != nil && r.mappedSection != $0 } ?? false
            guard let now = r.remaining, now.isFinite, let elapsed = r.elapsed,
                  (left.map { now < $0 - 0.5 } ?? (elapsed <= 1)) || newSection,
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

    /// Flow owns the setting. Never seek if the operator changed it.
    private func phraseReady(_ deck: Int) -> Bool {
        guard let djay else { return false }
        return djay.value(djay.deckName("Beat Jump Forward", deck))?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "phrase"
    }

    func mapIsComplete(_ deck: Int) -> Bool {
        guard maps.indices.contains(deck), !maps[deck].isEmpty,
              let track = structureState.loaded[deck],
              StructureState.Track(decks[deck]) == track else { return false }
        return structureState.completedMaps[deck] == maps[deck]
    }

    @discardableResult
    func scanStructure(_ deck: Int) async throws -> [SongSection] {
        guard maps.indices.contains(deck), let djay, link != nil else { return [] }
        let initial = djay.read(deck)
        guard initial.playKnown, !initial.playing else { return [] }
        maps[deck] = []
        structureState.loaded[deck] = nil
        structureState.completedMaps[deck] = nil
        guard canPrepareSection else { return [] }
        let began = ContinuousClock.now
        structureState.deadline = began.advanced(by: .seconds(8))
        defer { structureState.deadline = nil }
        if let elapsed = initial.elapsed, elapsed > 1 {
            guard let track = StructureState.Track(initial) else { return [] }
            try await rewindSections(deck, track: track)
        }
        guard let first = try await stableSection(deck, track: StructureState.Track(initial), from: nil, timeout: 1.1),
              let track = StructureState.Track(first), let opening = first.mappedSection else { return [] }

        var sections = [opening]
        let key = track.key
        let cached = structureState.cache[key].flatMap { $0.sections.first == opening ? $0 : nil }
        if cached == nil { structureState.cache[key] = nil }
        let hit = cached?.complete == true
        var complete = hit
        var usedPrefix = false
        if hit, let cached {
            sections = cached.sections
        } else if canPrepareSection, phraseReady(deck) {
            var r = first
            do {
                for _ in 0..<32 {
                    guard canPrepareSection, let after = try await jumpSection(deck, from: r.remaining, expected: r),
                          let next = after.mappedSection else { break }
                    if next.name.lowercased() == "trim" {
                        complete = sections.contains { $0.name.lowercased() != "trim" } && (after.remaining ?? .infinity) <= 6
                        if complete { sections.append(next) }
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
        // A longer prefix from an earlier, verified scan of the same song
        // beats a shorter one cut off by this scan's budget.
        if !complete, let cached, cached.sections.count > sections.count,
           Array(cached.sections.prefix(sections.count)) == sections {
            sections = cached.sections
            usedPrefix = true
        }
        guard sections.contains(where: { $0.name.lowercased() != "trim" }) else { return [] }
        if !hit, !usedPrefix {
            structureState.cache[key] = StructureState.Entry(sections: sections, complete: complete)
        }
        structureState.loaded[deck] = track
        if complete { structureState.completedMaps[deck] = sections }
        maps[deck] = sections
        let source = hit ? "cached" : usedPrefix ? "cached prefix" : (complete ? "mapped" : "prefix")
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
        guard let link else { throw CancellationError() }
        guard canPrepareSection, let left, left > 0 else { return nil }
        let before = try pausedReading(deck, track: expected.flatMap(StructureState.Track.init))
        if let expected, before.mappedSection != expected.mappedSection { return nil }
        guard let track = StructureState.Track(before), before.remaining == left,
              let current = before.mappedSection, phraseReady(deck), canPrepareSection else { return nil }
        try link.press(.beatJump(deck, forward: true))
        guard let r = try await stableSection(deck, track: track, from: left, timeout: 1.3,
                                              leaving: current.name.lowercased() == "trim" ? current : nil),
              let remaining = r.remaining else { return nil }
        // A phrase jump should cover the previous countdown. Trim can be
        // shorter than a bar and AX clocks are rounded to whole seconds.
        if current.name.lowercased() == "trim" {
            guard left - remaining <= max(6, Double(current.bars) * 240 / track.bpm + 1.5) else { return nil }
        } else {
            let expected = Double(current.bars) * 240 / track.bpm
            guard abs(left - remaining - expected) <= max(1.5, expected * 0.025) else { return nil }
        }
        return r
    }

    func settleJump(_ deck: Int, from left: Double?) async throws -> DeckReading? {
        guard let left else { return nil }
        return try await stableSection(deck, track: nil, from: left, timeout: 1.3)
    }

    /// Cue preparation happens before the runner. The exact path is checked,
    /// so a second occurrence of an identically named section is unambiguous.
    func cueSection(_ deck: Int, _ index: Int) async throws {
        guard maps.indices.contains(deck), maps[deck].indices.contains(index),
              maps[deck][index].name.lowercased() != "trim",
              let track = structureState.loaded[deck], canPrepareSection else {
            throw BridgeIssue("The requested section isn't available for cueing.")
        }
        let map = maps[deck]
        let before = try pausedReading(deck, track: track)
        structureState.deadline = .now.advanced(by: .seconds(4))
        defer { structureState.deadline = nil }
        if index > 0, !phraseReady(deck) {
            throw BridgeIssue("Deck \(deck + 1)'s Beat Jump length isn't Phrase.")
        }
        if (before.elapsed ?? .infinity) > 1 || before.mappedSection != map.first {
            try await rewindSections(deck, track: track)
        }
        guard var current = try await stableSection(deck, track: track, from: nil, timeout: 0.5),
              current.mappedSection == map.first else {
            structureState.cache[track.key] = nil
            structureState.completedMaps[deck] = nil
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
            structureState.cache[track.key] = nil
            structureState.completedMaps[deck] = nil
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
              let track = StructureState.Track(r), phraseReady(deck) else { return }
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
        // Adopted songs start at the first observed countdown, which may
        // be minutes into playback. Their absolute elapsed clock is unrelated.
        if flowState.observeDeck == deck, let i = flowState.observedIndex,
           map.indices.contains(i), map[i].name == r.section, left <= map[i].bars,
           left <= (flowState.lastBars ?? left) { return i }
        let native = r.bpm ?? ((r.tempo ?? 0) / (1 + (r.pitch ?? 0)))
        let bar = native > 40 ? 240 / native : 0
        var start = 0
        var best: (index: Int, error: Double)?
        for (i, s) in map.enumerated() {
            defer { if s.name.lowercased() != "trim" { start += s.bars } }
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
                if map[i].name.lowercased() == "trim" { break }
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
        let firstIn = maps[incoming].firstIndex { $0.name.lowercased() != "trim" && $0.bars > 0 }
        let keyOut: Double?
        if let due = flowState.emergencyKey {
            keyOut = grids[out]?.bar(at: due)
        } else {
            keyOut = (plan.target ?? position(out)?.index).flatMap { startBar(out, $0 + 1) }
        }
        let entry = (plan.entry ?? firstIn).flatMap { startBar(incoming, $0) }
        let keyIn = entry.map { $0 + Double(plan.keyOffset) }
        mix.decks[out].moveBar = keyOut
        mix.decks[out].entryBar = nil
        mix.decks[incoming].moveBar = keyIn
        mix.decks[incoming].entryBar = entry
        // Step beats count from the key moment; four beats to the bar.
        var marks: [[StepMark]] = [[], []]
        for step in plan.steps {
            let kind = StepMark.Kind(action: step.action)
            for (deck, key) in [(out, keyOut), (incoming, keyIn)] {
                guard let key, step.deck == "mix" || step.deck == (deck == out ? "out" : "in") else { continue }
                marks[deck].append(StepMark(bar: key + step.beat / 4, kind: kind))
            }
        }
        for deck in 0...1 {
            mix.decks[deck].stepMarks = Array(Set(marks[deck])).sorted { ($0.bar, $0.kind.rawValue) < ($1.bar, $1.kind.rawValue) }
        }
    }
}
