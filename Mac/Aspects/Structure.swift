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
    var lastLiveCheck: ContinuousClock.Instant?
    var lastSeek = ""
}

/// A changed label is recoverable only after the same, masked deck is
/// positively back at its start. Transport and ownership errors never qualify.
struct CueMismatch: LocalizedError {
    let deck: Int
    let detail: String
    var errorDescription: String? { "Deck \(deck + 1) cue changed · \(detail)" }
}

enum CueProof {
    static func atStart(_ r: DeckReading) -> Bool {
        guard r.playKnown, !r.playing, let elapsed = r.elapsed, let left = r.remaining,
              let duration = r.duration, (0...1).contains(elapsed), left > 0,
              duration.isFinite, abs(duration - left - elapsed) <= 1 else { return false }
        return true
    }

    static func jumped(from: Double, to: Double, section: SongSection, bpm: Double, changed: Bool) -> Bool {
        guard from.isFinite, to.isFinite, to > 0, from >= to, (40...250).contains(bpm) else { return false }
        let expected = Double(section.bars) * 240 / bpm
        let distance = from - to
        if SectionRole(section.name) == .trim {
            return changed && distance <= max(6, expected + 1.5)
        }
        return section.bars > 0 && distance >= 0.9 && abs(distance - expected) <= max(1.5, expected * 0.025)
    }

    /// The bar count on a Trim lead-in varies between visits (8 or 16, then
    /// 1), so it never tells two songs or two analyses apart.
    static func same(_ a: SongSection?, _ b: SongSection?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a == b || (SectionRole(a.name) == .trim && SectionRole(b.name) == .trim)
    }

    static func describe(_ section: SongSection?) -> String {
        guard let section else { return "unreadable" }
        return "\(SectionRole(section.name).rawValue) \(section.bars)b"
    }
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
        // Some songs show a Trim label with no countdown: a lead-in shorter
        // than a bar. It is still the start of the song, before the first phrase.
        if sectionBars == nil, section.lowercased() == "trim" { return SongSection(name: section, bars: 0) }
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
        try Task.checkCancellation()
        guard let djay, flowState.hasControl, link?.cancelled == false else { throw CancellationError() }
        let r = djay.read(deck)
        let other = 1 - deck
        guard r.playKnown, !r.playing, !r.title.isEmpty, normalized(r.title) == flowState.loadedTitles[deck],
              flowState.live != deck, djay.toggleState("Play / Pause", other) == (flowState.live == other),
              flowState.live == nil || (faderToward(deck).map { (0...0.005).contains($0) } == true) else {
            flowState.hasControl = false
            throw BridgeIssue("Can't confirm deck \(deck + 1) is paused and silent.")
        }
        if let track, track != StructureState.Track(r) {
            flowState.hasControl = false
            throw BridgeIssue("The song changed during section preparation.")
        }
        return r
    }

    private func checkSourceDuringSeek() async throws {
        guard let live = flowState.live else { return }
        if let last = structureState.lastLiveCheck, seconds(since: last) < 0.45 { return }
        try await checkLive(live)
        structureState.lastLiveCheck = .now
        sampleGrid(live)
    }

    /// Cleanup has a separate, short allowance. An expired scan still has to
    /// undo its last seek. Cancellation and the link's hard deadline always win.
    /// `settled`: also wait until the bar count shown belongs to the start.
    private func rewindSections(_ deck: Int, track: StructureState.Track?, settled: Bool = true) async throws {
        guard let djay, let link else { throw CancellationError() }
        let left = try pausedReading(deck, track: track)
        try djay.menu(["Deck \(deck + 1)", "Go to Beginning"])
        var prior: DeckReading?
        let began = ContinuousClock.now
        while seconds(since: began) < 1.65 {
            try await link.wait(0.05)
            try await checkSourceDuringSeek()
            let r = try pausedReading(deck, track: track)
            guard CueProof.atStart(r) else { prior = nil; continue }
            if prior?.remaining == r.remaining, prior?.mappedSection == r.mappedSection {
                // The count on screen may belong to where the deck was, or was
                // before that. A full redraw at the start makes it this section's.
                if !settled || CueProof.atStart(left) || seconds(since: began) >= 1.15 { return }
            }
            prior = r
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
            try await checkSourceDuringSeek()
            let r = try pausedReading(deck, track: track)
            guard canPrepareSection, seconds(since: began) < timeout else { break }
            let newSection = leaving.map { r.mappedSection != nil && r.mappedSection != $0 &&
                SectionRole(r.section) != .trim && (r.remaining ?? .infinity) <= (left ?? 0) } ?? false
            guard let now = r.remaining, now.isFinite, let elapsed = r.elapsed,
                  (left.map { now < $0 - 0.5 } ?? (elapsed <= 1 && CueProof.atStart(r))) || newSection,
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

    /// djay redraws a section's label first and its bar count up to a second
    /// later. Read on, without another seek, until the count is believable.
    private func lateCount(_ deck: Int, _ reading: DeckReading, until ready: (SongSection) -> Bool) async throws -> DeckReading {
        guard let link else { throw CancellationError() }
        let track = StructureState.Track(reading), began = ContinuousClock.now
        var last = reading
        while canPrepareSection, seconds(since: began) < 1.2 {
            if let section = last.mappedSection, ready(section) { return last }
            try await link.wait(0.055)
            try await checkSourceDuringSeek()
            let r = try pausedReading(deck, track: track)
            // Only the count may still change. The position and label may not.
            guard r.remaining == reading.remaining, r.section == reading.section else { return last }
            last = r
        }
        return last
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
        let cached = structureState.cache[key].flatMap { CueProof.same($0.sections.first, opening) ? $0 : nil }
        if cached == nil { structureState.cache[key] = nil }
        // A map scanned before djay's labels (all plain phrases) is re-scanned.
        let plain = cached?.sections.allSatisfy { ["phrase", "trim"].contains($0.name.lowercased()) } ?? true
        let hit = cached?.complete == true && !plain
        var complete = hit
        var usedPrefix = false
        if hit, let cached {
            sections = cached.sections
        } else if canPrepareSection, phraseReady(deck) {
            var r = first
            for _ in 0..<32 {
                guard canPrepareSection, var after = try await jumpSection(deck, from: r.remaining, expected: r) else { break }
                // The first phrase showing exactly the lead-in's count is
                // most likely the lead-in's count.
                if let left = r.mappedSection, SectionRole(left.name) == .trim {
                    after = try await lateCount(deck, after) { $0.bars != left.bars }
                }
                guard let next = after.mappedSection else { break }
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
            try await rewindSections(deck, track: track, settled: false)
        }
        // A longer prefix from an earlier, verified scan of the same song
        // beats a shorter one cut off by this scan's budget.
        if !complete, let cached, cached.sections.count > sections.count,
           zip(cached.sections, sections).allSatisfy({ CueProof.same($0, $1) }) {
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
        structureState.lastSeek = "preparation time expired"
        guard canPrepareSection, let left, left > 0 else { return nil }
        try await checkSourceDuringSeek()
        let before = try pausedReading(deck, track: expected.flatMap(StructureState.Track.init))
        structureState.lastSeek = "before jump \(CueProof.describe(before.mappedSection))"
        if let expected, !CueProof.same(before.mappedSection, expected.mappedSection) { return nil }
        guard phraseReady(deck) else {
            flowState.hasControl = false
            throw BridgeIssue("Beat Jump changed during cueing. Control released.")
        }
        guard let track = StructureState.Track(before), before.remaining == left,
              let current = before.mappedSection, canPrepareSection else { return nil }
        try link.press(.beatJump(deck, forward: true))
        let began = ContinuousClock.now
        guard let r = try await stableSection(deck, track: track, from: left, timeout: 1.65,
                                              leaving: current.name.lowercased() == "trim" ? current : nil),
              let remaining = r.remaining else {
            structureState.lastSeek = "no stable redraw after \(Int(seconds(since: began) * 1000)) ms"
            return nil
        }
        // A phrase jump should cover the previous countdown. Trim can be
        // shorter than a bar and AX clocks are rounded to whole seconds.
        structureState.lastSeek = "\(CueProof.describe(current)) → \(CueProof.describe(r.mappedSection)), \(Int(left - remaining)) s in \(Int(seconds(since: began) * 1000)) ms"
        guard CueProof.jumped(from: left, to: remaining, section: current, bpm: track.bpm,
                              changed: current != r.mappedSection && SectionRole(r.section) != .trim) else { return nil }
        return r
    }

    func settleJump(_ deck: Int, from left: Double?) async throws -> DeckReading? {
        guard let left else { return nil }
        return try await stableSection(deck, track: nil, from: left, timeout: 1.3)
    }

    /// Invalidate all derived positions on a failed path. Only a verified
    /// rewind returns a CueMismatch that the set runner can retry.
    private func rejectCue(_ deck: Int, track: StructureState.Track, reason: String) async throws -> Never {
        structureState.cache[track.key] = nil
        structureState.completedMaps[deck] = nil
        structureState.loaded[deck] = nil
        maps[deck] = []
        evidence?.feature("cueMismatch", deck, reason)
        note("Deck \(deck + 1) · \(reason)")
        try await rewindSections(deck, track: track)
        refresh()
        throw CueMismatch(deck: deck, detail: reason)
    }

    /// Verify every occurrence along the path. Two sections named Drop
    /// are interchangeable only after their positions have been checked.
    func cueSection(_ deck: Int, _ index: Int) async throws {
        let before = try pausedReading(deck)
        guard let track = StructureState.Track(before), track == structureState.loaded[deck] else {
            throw BridgeIssue("The loaded song no longer matches the section map.")
        }
        let map = maps[deck]
        guard map.indices.contains(index), SectionRole(map[index].name) != .trim, canPrepareSection else {
            try await rejectCue(deck, track: track, reason: "Section \(index) unavailable")
        }
        if index > 0, !phraseReady(deck) {
            flowState.hasControl = false
            throw BridgeIssue("Deck \(deck + 1)'s Beat Jump length changed. Control released.")
        }
        let limit = min(14, 2.1 + 1.8 * Double(index), max(0, preparationTimeAvailable()))
        structureState.deadline = .now.advanced(by: .seconds(limit))
        defer { structureState.deadline = nil }
        if !CueProof.atStart(before) || !CueProof.same(before.mappedSection, map.first) {
            try await rewindSections(deck, track: track)
        }
        guard let opening = try await stableSection(deck, track: track, from: nil, timeout: 1.1),
              case var current = try await lateCount(deck, opening, until: { CueProof.same($0, map.first) }),
              CueProof.same(current.mappedSection, map.first) else {
            try await rejectCue(deck, track: track, reason: "Opening changed · expected \(CueProof.describe(map.first))")
        }
        for i in 0..<index {
            guard let jumped = try await jumpSection(deck, from: current.remaining, expected: current),
                  case let r = try await lateCount(deck, jumped, until: { $0 == map[i + 1] }),
                  CueProof.same(r.mappedSection, map[i + 1]) else {
                let reason = "Jump \(i + 1) of \(index) · wanted \(CueProof.describe(map[i + 1])) · \(structureState.lastSeek)"
                try await rejectCue(deck, track: track, reason: reason)
            }
            current = r
        }
        evidence?.feature("sectionCue", deck, "verified \(index) · \(CueProof.describe(current.mappedSection))")
        refresh()
    }

    /// For an opening track, djay may still be analysing. The parked start
    /// can be checked without assigning an unobserved musical downbeat.
    func cueFirstBeat(_ deck: Int) async throws {
        guard canPrepareSection, let link else { throw BridgeIssue("No time to verify the opening cue.") }
        var r = try pausedReading(deck)
        let track = StructureState.Track(r)
        if !CueProof.atStart(r) {
            try await rewindSections(deck, track: track)
            r = try pausedReading(deck, track: track)
        }
        try await link.wait(0.075)
        let confirmed = try pausedReading(deck, track: track)
        guard CueProof.atStart(confirmed), r.remaining == confirmed.remaining else {
            throw BridgeIssue("Deck \(deck + 1) did not stay at the start.")
        }
        r = confirmed
        var opening = [SongSection]()
        if let first = r.mappedSection { opening.append(first) }
        if SectionRole(r.section) == .trim {
            guard let track, phraseReady(deck), r.mappedSection != nil else {
                throw BridgeIssue("The Trim on deck \(deck + 1) has no verified phrase jump.")
            }
            // A Trim can be a long beatless lead-in (10 bars seen live), so the
            // first phrase may start well after 6 s. jumpSection already checked
            // that the jump covered the Trim's own length.
            let trimSeconds = Double(r.mappedSection?.bars ?? 0) * 240 / max(60, r.bpm ?? 120)
            guard let after = try await jumpSection(deck, from: r.remaining, expected: r),
                  let first = after.mappedSection, (after.elapsed ?? .infinity) <= max(6, trimSeconds + 2),
                  SectionRole(first.name) != .trim else {
                try await rewindSections(deck, track: track)
                throw BridgeIssue("Could not confirm the first playable phrase on deck \(deck + 1).")
            }
            opening.append(first)
            r = after
        }
        if let track, !opening.isEmpty {
            if track != structureState.loaded[deck] || Array(maps[deck].prefix(opening.count)) != opening {
                maps[deck] = opening
                structureState.loaded[deck] = track
                structureState.completedMaps[deck] = nil
            }
            evidence?.feature("sectionCue", deck, "verified first phrase · \(CueProof.describe(r.mappedSection))")
        } else {
            guard flowState.live == nil else {
                throw BridgeIssue("No stable opening phrase for the incoming song. Playback withheld.")
            }
            maps[deck] = []
            structureState.loaded[deck] = nil
            structureState.completedMaps[deck] = nil
            evidence?.feature("sectionCue", deck, "verified parked start · awaiting phrase analysis")
        }
        refresh()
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
        // Bar positions below skip the leading Trim; the clock includes it.
        let lead = map.first.map { $0.name.lowercased() == "trim" ? Double($0.bars) : 0 } ?? 0
        var start = 0
        var best: (index: Int, error: Double)?
        for (i, s) in map.enumerated() {
            defer { if s.name.lowercased() != "trim" { start += s.bars } }
            guard s.bars >= left else { continue }
            // A section scanned before djay labelled it is a plain "Phrase".
            if !r.section.isEmpty && s.name != r.section && s.name != "Phrase" { continue }
            let at = Double(start + s.bars - left)
            // Never match a later, identically named section back into a
            // truncated map. Trim and whole-second clocks add some skew.
            let error = r.elapsed.map { bar > 0 ? abs(at + lead - $0 / bar) : 0 } ?? 0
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
            keyOut = plan.gridTarget ?? (plan.target ?? position(out)?.index).flatMap { startBar(out, $0 + 1) }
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
