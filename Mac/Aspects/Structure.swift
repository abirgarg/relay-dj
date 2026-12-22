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
        /// djay's clock (seconds left) at the start of each section.
        var starts: [Double]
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
    /// `Entry.starts` of the map loaded on each deck.
    var starts = [Int: [Double]]()
    var deadline: ContinuousClock.Instant?
    var lastLiveCheck: ContinuousClock.Instant?
    var lastSeek = ""
    /// When Relay's own load arrived on each deck.
    var loadedAt = [Int: ContinuousClock.Instant]()
    var repeatedJumps = 0
    /// Measured: a jump lands within 20–45 ms, 192 ms at worst.
    static let jumpPatience = 0.6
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

    /// Names as djay shows them. An unlabelled phrase matches any playable
    /// name: labels can arrive after a map was made, and the clock proves the
    /// place. A lead-in ("Trim") only matches a lead-in.
    static func same(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        if SectionRole(a) == .trim || SectionRole(b) == .trim { return SectionRole(a) == SectionRole(b) }
        return a == b || a == "Phrase" || b == "Phrase"
    }

    static func describe(_ name: String?, _ bars: Int?) -> String {
        guard let name else { return "unreadable" }
        return "\(SectionRole(name).rawValue) \(bars.map(String.init) ?? "?")b"
    }
}

/// Section lengths from djay's clock. On a paused deck djay's bar count can
/// keep another section's value until some later redraw. Measured on 22 Dec,
/// it was wrong after 9 of 11 jumps and stayed wrong, while the clock was
/// right every time. So a section is as long as the clock moved between its
/// start and the next one, and the count only confirms the whole bars.
struct SectionRuler {
    let bar: Double
    private var carry = 0.0

    init(bpm: Double) { bar = 240 / bpm }

    /// Does this many bars take `moved` seconds, by a clock cut to whole seconds?
    func fits(_ shown: Int, _ moved: Double) -> Bool {
        shown > 0 && abs(moved - Double(shown) * bar) <= min(1.3, 0.65 * bar)
    }

    /// Each clock reading is up to a second short. `carry` keeps those
    /// errors from adding up along the song.
    mutating func bars(from: Double, to: Double, shown: Int?) -> Int {
        let moved = from - to
        let count: Int
        if let shown, fits(shown, moved) { count = shown }
        else { count = max(1, Int(((moved + carry) / bar).rounded())) }
        carry = min(1, max(-1, carry + moved - Double(count) * bar))
        return count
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

/// Where the first song of a set comes in. A long intro is no way to open a
/// party: start in the build, eight or sixteen bars before the first drop (or
/// chorus), if enough of the song is left after it for the first mix.
enum OpeningCue {
    static func entry(_ map: [SongSection]) -> Int? {
        let roles = map.map { SectionRole($0.name) }
        guard let first = map.indices.first(where: { roles[$0] != .trim && map[$0].bars > 0 }) else { return nil }
        var starts = [Int](), bar = 0
        for i in map.indices { starts.append(bar); if roles[i] != .trim { bar += map[i].bars } }
        func landing(_ role: SectionRole) -> Int? {
            map.indices.first { $0 > first && roles[$0] == role && starts[$0] >= 24 && bar - starts[$0] >= 64 }
        }
        guard let land = landing(.drop) ?? landing(.hook) else { return nil }
        let ways = map.indices.filter { $0 > first && $0 < land && roles[$0] != .trim && (8...16).contains(starts[land] - starts[$0]) }
        return ways.last { roles[$0] == .build } ?? ways.last
    }
}

extension DeckReading {
    /// djay's name for the section. Songs it hasn't labelled show only a bar
    /// countdown: their phrases are mapped as plain ones (role unknown), so
    /// their boundaries still time moves.
    var sectionName: String? {
        section.isEmpty ? ((sectionBars ?? 0) > 0 ? "Phrase" : nil) : section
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
    /// `track`: nil unless djay still reads this analysis. Its tempo or length
    /// can blank out or be revised while the same song stays loaded, which is
    /// no reason to give up the decks. A different song is.
    private func pausedReading(_ deck: Int, track: StructureState.Track) async throws -> DeckReading? {
        let r = try await pausedReading(deck)
        return StructureState.Track(r) == track ? r : nil
    }

    /// The parked deck, positively paused and muted. djay can blank a control
    /// for a moment while it redraws a deck or takes in a new analysis: wait
    /// for it, pressing nothing. Another song, a deck that plays or an open
    /// crossfader ends Relay's control.
    private func pausedReading(_ deck: Int) async throws -> DeckReading {
        var since: ContinuousClock.Instant?
        while true {
            try Task.checkCancellation()
            guard let djay, let link, flowState.hasControl, !link.cancelled else { throw CancellationError() }
            try yieldToLateSong()
            let r = djay.read(deck)
            guard let fault = parkFault(deck, r) else { return r }
            if fault == .playing, restartedByDjay(deck, r) {
                flowState.pendingStream = deck
                flowState.pendingTitle = normalized(r.title)
                throw DeckSettling()
            }
            let first = since ?? .now
            since = first
            guard fault.mayPass, seconds(since: first) < 1.2 else {
                flowState.hasControl = false
                throw BridgeIssue("Can't confirm deck \(deck + 1) is paused and silent · \(fault.rawValue).")
            }
            try await link.wait(0.04)
        }
    }

    private enum ParkFault: String {
        case unread = "djay hid its controls", other = "the other deck changed"
        case title = "another song is loaded", playing = "it is playing", audible = "the crossfader moved"
        var mayPass: Bool { self == .unread || self == .other }
    }
    private func parkFault(_ deck: Int, _ r: DeckReading) -> ParkFault? {
        let other = 1 - deck
        guard flowState.live != deck else { return .playing }
        guard r.playKnown, !r.title.isEmpty else { return .unread }
        if flowState.live != nil {
            guard let fader = faderToward(deck) else { return .unread }
            guard (0...0.005).contains(fader) else { return .audible }
        }
        if normalized(r.title) != flowState.loadedTitles[deck] { return .title }
        if r.playing { return .playing }
        return djay?.toggleState("Play / Pause", other) == (flowState.live == other) ? nil : .other
    }

    /// djay starts every song as it loads, once in a while a second time.
    /// Seconds after Relay's own load, on a muted deck, that is djay and not
    /// the owner: pause it and do the silent work again. Once for each load.
    private func restartedByDjay(_ deck: Int, _ r: DeckReading) -> Bool {
        guard let loaded = structureState.loadedAt[deck], seconds(since: loaded) < 8, flowState.live != nil,
              (faderToward(deck) ?? 1) <= 0.005 else { return false }
        structureState.loadedAt[deck] = nil
        return true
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
    private func rewindSections(_ deck: Int) async throws {
        guard let djay, let link else { throw CancellationError() }
        let left = try await pausedReading(deck)
        try djay.menu(["Deck \(deck + 1)", "Go to Beginning"])
        var prior: DeckReading?
        var same = 0
        let began = ContinuousClock.now
        while seconds(since: began) < 1.65 {
            try await link.wait(0.05)
            try await checkSourceDuringSeek()
            let r = try await pausedReading(deck)
            guard CueProof.atStart(r) else { prior = nil; same = 0; continue }
            same = prior?.remaining == r.remaining && prior?.section == r.section ? same + 1 : 0
            prior = r
            // The name may still be the one the deck came from.
            if same >= (r.section == left.section && !CueProof.atStart(left) ? 4 : 1) { return }
        }
        throw BridgeIssue("Couldn't confirm deck \(deck + 1) returned to the beginning.")
    }

    /// Two consecutive matching samples of the name and the clock. djay's bar
    /// count is left out: it can belong to another section (see SectionRuler).
    /// `leaving`: the name a jump starts from. A lead-in can be shorter than
    /// one clock step, so leaving it may not move the clock; a new name then
    /// proves the jump. `target`: the name and clock the map has for this place.
    private func stableSection(_ deck: Int, track: StructureState.Track?, from left: Double?, timeout: Double,
                               leaving: String? = nil, target: (name: String, start: Double)? = nil) async throws -> DeckReading? {
        guard let link else { throw CancellationError() }
        let began = ContinuousClock.now
        let leadIn = leaving.map { SectionRole($0) == .trim } ?? false
        var previous: DeckReading?
        var same = 0
        while canPrepareSection, seconds(since: began) < timeout {
            try await link.wait(0.055)
            guard canPrepareSection else { break }
            try await checkSourceDuringSeek()
            let r = try await pausedReading(deck)
            guard canPrepareSection, seconds(since: began) < timeout else { break }
            guard let now = r.remaining, now.isFinite, r.elapsed != nil, let read = StructureState.Track(r),
                  track == nil || track == read, let name = r.sectionName ?? (now <= 1 && left != nil ? "Trim" : nil),
                  leadIn ? SectionRole(name) != .trim && now <= (left ?? 0)
                         : left.map({ now < $0 - 0.5 }) ?? CueProof.atStart(r),
                  target.map({ CueProof.same($0.name, name) && abs($0.start - now) <= 1 }) ?? true else {
                previous = nil
                same = 0
                continue
            }
            same = previous?.remaining == now && previous?.sectionName == name ? same + 1 : 0
            previous = r
            // The same name as before may be the old one, not redrawn yet
            // (165 ms at most when measured). Give it time to change.
            if same >= (target == nil && name == leaving ? 4 : 1) { return r }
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

    /// djay's clock at the start of a mapped section, for the loaded map only.
    func sectionStart(_ deck: Int, _ index: Int) -> Double? {
        guard let starts = structureState.starts[deck], maps.indices.contains(deck), starts.count == maps[deck].count,
              starts.indices.contains(index) else { return nil }
        return starts[index]
    }

    /// Is a parked deck at the start of a mapped section? By name and clock.
    func parkedAt(_ deck: Int, _ index: Int, _ r: DeckReading) -> Bool {
        guard let start = sectionStart(deck, index), let now = r.remaining, maps[deck][index].bars > 0 else { return false }
        return abs(now - start) <= 1 && CueProof.same(r.sectionName, maps[deck][index].name)
    }

    private func adoptMap(_ deck: Int, _ track: StructureState.Track, _ entry: StructureState.Entry) {
        structureState.loaded[deck] = track
        structureState.starts[deck] = entry.starts
        structureState.completedMaps[deck] = entry.complete ? entry.sections : nil
        maps[deck] = entry.sections
    }

    private func forgetMap(_ deck: Int) {
        structureState.loaded[deck] = nil
        structureState.starts[deck] = nil
        structureState.completedMaps[deck] = nil
        maps[deck] = []
    }

    @discardableResult
    func scanStructure(_ deck: Int) async throws -> [SongSection] {
        guard maps.indices.contains(deck), let djay, link != nil else { return [] }
        let initial = djay.read(deck)
        guard initial.playKnown, !initial.playing else { return [] }
        forgetMap(deck)
        guard canPrepareSection else { return [] }
        let began = ContinuousClock.now
        structureState.deadline = began.advanced(by: .seconds(8))
        defer { structureState.deadline = nil }
        // Even one second in would make the first section a bar short.
        if let elapsed = initial.elapsed, elapsed >= 1 {
            try await rewindSections(deck)
        }
        guard let first = try await stableSection(deck, track: StructureState.Track(initial), from: nil, timeout: 1.1),
              let track = StructureState.Track(first), let opening = first.sectionName, let start = first.remaining else { return [] }

        let key = track.key
        func agrees(_ a: StructureState.Entry, _ b: StructureState.Entry) -> Bool {
            zip(zip(a.sections, a.starts), zip(b.sections, b.starts)).allSatisfy {
                CueProof.same($0.0.name, $1.0.name) && abs($0.1 - $1.1) <= 1
            }
        }
        var scan = StructureState.Entry(sections: [SongSection(name: opening, bars: first.sectionBars ?? 0)],
                                        complete: false, starts: [start])
        let cached = structureState.cache[key].flatMap { agrees($0, scan) ? $0 : nil }
        if cached == nil { structureState.cache[key] = nil }
        // A map scanned before djay's labels (all plain phrases) is re-scanned.
        let plain = cached?.sections.allSatisfy { ["phrase", "trim"].contains($0.name.lowercased()) } ?? true
        var source = "cached"
        if let cached, cached.complete, !plain {
            scan = cached
        } else {
            if canPrepareSection, phraseReady(deck) {
                try await measureSections(deck, from: first, bpm: track.bpm, into: &scan)
                try await rewindSections(deck)
            }
            source = scan.complete ? "mapped" : "prefix"
            // Without a jump out of it, the last section has only djay's count.
            // It may be another section's, but it can't outlast the song.
            if !scan.complete, let last = scan.sections.last, let left = scan.starts.last,
               last.bars < 1 || Double(last.bars) * 240 / track.bpm > left + 2, SectionRole(last.name) != .trim {
                scan.sections.removeLast()
                scan.starts.removeLast()
            }
            // A longer prefix from an earlier, verified scan of the same song
            // beats a shorter one cut off by this scan's budget.
            if !scan.complete, let cached, cached.sections.count > scan.sections.count, agrees(cached, scan) {
                scan = cached
                source = "cached prefix"
            }
        }
        guard scan.sections.contains(where: { SectionRole($0.name) != .trim }) else { return [] }
        structureState.cache[key] = scan
        adoptMap(deck, track, scan)
        if source == "mapped" { SectionStore.save(structureState.cache, djay: link?.djayVersion ?? "") }
        let ms = Int(seconds(since: began) * 1000)
        note("Deck \(deck + 1) · \(scan.sections.count) sections · \(source) in \(ms) ms")
        evidence?.feature("sections", deck, "\(source) \(scan.sections.count) in \(ms) ms")
        refresh()
        return scan.sections
    }

    /// Jump through the song, measuring each section by the clock as the
    /// deck leaves it. Ends at djay's closing Trim or at the end of the song.
    private func measureSections(_ deck: Int, from first: DeckReading, bpm: Double,
                                 into scan: inout StructureState.Entry) async throws {
        var ruler = SectionRuler(bpm: bpm)
        var here = first
        for _ in 0..<48 {
            let i = scan.sections.count - 1
            guard let left = here.remaining else { return }
            guard let hop = try await jumpSection(deck, leaving: here), let now = hop.landed.remaining else {
                // There was time and djay didn't move: nothing follows this
                // section. It lasts as long as the song does.
                if canPrepareSection, SectionRole(scan.sections[i].name) != .trim, left <= 64.5 * ruler.bar,
                   try await pausedReading(deck).remaining == left {
                    scan.sections[i] = SongSection(name: scan.sections[i].name,
                                                   bars: ruler.bars(from: left, to: 0, shown: scan.sections[i].bars))
                    scan.complete = true
                }
                return
            }
            let name = hop.landed.sectionName ?? "Trim"
            let leaving = scan.sections[i].name
            scan.sections[i] = SongSection(name: leaving, bars: SectionRole(leaving) == .trim
                ? Int(((left - now) / ruler.bar).rounded()) : ruler.bars(from: left, to: now, shown: hop.shown))
            // A jump out of the last section can stop at the very end.
            guard now > 1 else { scan.complete = true; return }
            if SectionRole(name) == .trim {
                scan.complete = true
                scan.sections.append(SongSection(name: name, bars: Int((now / ruler.bar).rounded())))
                scan.starts.append(now)
                return
            }
            let shown = hop.landed.sectionBars ?? 0
            scan.sections.append(SongSection(name: name, bars: shown))
            scan.starts.append(now)
            here = hop.landed
            // djay's count reaches the end of the song: nothing follows. A
            // count that repeats the last length may be the last section's.
            if ruler.fits(shown, now), shown != scan.sections[i].bars { scan.complete = true; return }
        }
    }

    /// One jump. The key goes out a second time only while the deck has not
    /// moved at all. `shown`: djay's count for the section just left, read as
    /// late as possible. Never changes the owner's jump size.
    private func jumpSection(_ deck: Int, leaving: DeckReading,
                             target: (name: String, start: Double)? = nil) async throws -> (landed: DeckReading, shown: Int?)? {
        guard let link else { throw CancellationError() }
        structureState.lastSeek = "preparation time expired"
        guard canPrepareSection, let left = leaving.remaining, left > 0 else { return nil }
        try await checkSourceDuringSeek()
        guard let track = StructureState.Track(leaving), let before = try await pausedReading(deck, track: track) else {
            structureState.lastSeek = "analysis changed"
            return nil
        }
        let from = CueProof.describe(before.sectionName, before.sectionBars)
        structureState.lastSeek = "moved before the jump · \(from)"
        guard before.remaining == left, CueProof.same(before.sectionName, leaving.sectionName) else { return nil }
        guard phraseReady(deck) else {
            flowState.hasControl = false
            throw BridgeIssue("Beat Jump changed during cueing. Control released.")
        }
        guard let name = before.sectionName, canPrepareSection else { return nil }
        try link.press(.beatJump(deck, forward: true))
        let began = ContinuousClock.now
        var landed = try await stableSection(deck, track: track, from: left, timeout: StructureState.jumpPatience, leaving: name, target: target)
        var again = false
        // djay drops a jump key now and then. A jump lands within a third of
        // a second, so a deck that hasn't moved at all by now never got it.
        // Only the song's last section, where a jump goes nowhere, is left alone.
        let last = target == nil && (before.sectionBars ?? 0) > 0 && left * track.bpm / 240 <= Double(before.sectionBars ?? 0) + 1
        if landed == nil, !last, canPrepareSection, let still = try await pausedReading(deck, track: track),
           still.remaining == left, CueProof.same(still.sectionName, name), phraseReady(deck) {
            again = true
            structureState.repeatedJumps += 1
            try link.press(.beatJump(deck, forward: true))
            landed = try await stableSection(deck, track: track, from: left, timeout: 1.65, leaving: name, target: target)
        }
        var shown = leaving
        if let landed { shown = landed } else { shown = try await pausedReading(deck) }
        structureState.lastSeek = "\(from) → \(CueProof.describe(shown.sectionName, shown.sectionBars)), \(Int(left - (shown.remaining ?? left))) s in \(Int(seconds(since: began) * 1000)) ms" + (again ? " · pressed twice" : "")
        // If the first key was only late, two jumps ran and a section was
        // passed over. A cue proves its landing; a scan has djay's bar count.
        if again, target == nil, let now = landed?.remaining, let bars = before.sectionBars, bars > 0,
           SectionRole(name) != .trim, (left - now) * track.bpm / 240 > Double(bars) + 2 {
            structureState.lastSeek += " · may have passed a section"
            return nil
        }
        return landed.map { ($0, before.sectionBars) }
    }

    /// Invalidate all derived positions on a failed path. Only a verified
    /// rewind returns a CueMismatch that the set runner can retry.
    private func rejectCue(_ deck: Int, track: StructureState.Track?, reason: String) async throws -> Never {
        if let track { structureState.cache[track.key] = nil }
        forgetMap(deck)
        evidence?.feature("cueMismatch", deck, reason)
        note("Deck \(deck + 1) · \(reason)")
        try await rewindSections(deck)
        refresh()
        throw CueMismatch(deck: deck, detail: reason)
    }

    /// Verify every landing along the path by its name and djay's clock. Two
    /// sections named Drop differ by when they start. `back`: park that many
    /// whole bars before the section, so that the song runs up into it.
    func cueSection(_ deck: Int, _ index: Int, back: Int = 0) async throws {
        let before = try await pausedReading(deck)
        // The same song (pausedReading checked). Only djay's analysis can differ.
        guard let track = StructureState.Track(before), track == structureState.loaded[deck] else {
            try await rejectCue(deck, track: structureState.loaded[deck], reason: "djay's analysis changed since the map")
        }
        let map = maps[deck]
        guard map.indices.contains(index), SectionRole(map[index].name) != .trim, let start = sectionStart(deck, 0),
              canPrepareSection else {
            try await rejectCue(deck, track: track, reason: "Section \(index) unavailable")
        }
        if index > 0, !phraseReady(deck) {
            flowState.hasControl = false
            throw BridgeIssue("Deck \(deck + 1)'s Beat Jump length changed. Control released.")
        }
        let limit = min(back > 0 ? 18 : 14, 2.1 + 1.8 * Double(index) + (back > 0 ? 4 : 0), max(0, preparationTimeAvailable()))
        structureState.deadline = .now.advanced(by: .seconds(limit))
        defer { structureState.deadline = nil }
        if !CueProof.atStart(before) || !CueProof.same(before.sectionName, map[0].name) {
            try await rewindSections(deck)
        }
        guard var current = try await stableSection(deck, track: track, from: nil, timeout: 1.1, target: (map[0].name, start)) else {
            let seen = try await pausedReading(deck)
            try await rejectCue(deck, track: track, reason: "Opening changed · expected \(CueProof.describe(map[0].name, map[0].bars)) · shown \(CueProof.describe(seen.sectionName, seen.sectionBars))")
        }
        for i in 0..<index {
            guard let next = sectionStart(deck, i + 1),
                  let hop = try await jumpSection(deck, leaving: current, target: (map[i + 1].name, next)) else {
                let reason = "Jump \(i + 1) of \(index) · wanted \(CueProof.describe(map[i + 1].name, map[i + 1].bars)) · \(structureState.lastSeek)"
                try await rejectCue(deck, track: track, reason: reason)
            }
            current = hop.landed
        }
        if back > 0 {
            guard try await runUp(deck, bars: back, into: index, from: current, track: track) else {
                // Not again in this set. The map itself is still good.
                caps["earlyCue"] = false
                try await rejectCue(deck, track: nil, reason: "No proven run-up of \(back) bars")
            }
        }
        evidence?.feature("sectionCue", deck, "verified \(index) · \(CueProof.describe(map[index].name, map[index].bars))" + (back > 0 ? " · \(back) bars before it" : ""))
        refresh()
    }

    /// One beat jump back from the start of section `index`. djay's jump size
    /// goes to that length and back to Phrase, and the clock and the name of
    /// the section prove the landing.
    private func runUp(_ deck: Int, bars: Int, into index: Int, from here: DeckReading,
                       track: StructureState.Track) async throws -> Bool {
        guard let link, [8, 16, 32].contains(bars), let start = sectionStart(deck, index),
              let line = startBar(deck, index), line >= Double(bars),
              let landing = maps[deck].indices.last(where: { (startBar(deck, $0) ?? .infinity) <= line - Double(bars) }) else { return false }
        let name = maps[deck][landing].name, aim = start + Double(bars) * 240 / track.bpm
        var landed = false
        if canPrepareSection, try await setJumpSize(deck, beats: 4 * bars), canPrepareSection,
           try await pausedReading(deck, track: track)?.remaining == here.remaining {
            try link.press(.beatJump(deck, forward: false))
            let began = ContinuousClock.now
            var previous: DeckReading?
            while !landed, canPrepareSection, seconds(since: began) < 1.65 {
                try await link.wait(0.055)
                try await checkSourceDuringSeek()
                let r = try await pausedReading(deck)
                guard StructureState.Track(r) == track, let now = r.remaining, abs(now - aim) <= 1, CueProof.same(r.sectionName, name) else {
                    previous = nil
                    continue
                }
                landed = previous?.remaining == now && previous?.sectionName == r.sectionName
                previous = r
            }
        }
        // Mapping and cueing need Phrase again, whatever happened here.
        var phrase = try await setJumpSize(deck, beats: nil)
        if !phrase {
            try await link.wait(0.3)
            phrase = try await setJumpSize(deck, beats: nil)
        }
        return phrase && landed
    }

    /// For an opening track, djay may still be analysing. The parked start
    /// can be checked without assigning an unobserved musical downbeat.
    func cueFirstBeat(_ deck: Int) async throws {
        guard canPrepareSection, let link else { throw BridgeIssue("No time to verify the opening cue.") }
        var r = try await pausedReading(deck)
        if !CueProof.atStart(r) {
            try await rewindSections(deck)
            r = try await pausedReading(deck)
        }
        try await link.wait(0.075)
        let confirmed = try await pausedReading(deck)
        guard CueProof.atStart(confirmed), r.remaining == confirmed.remaining else {
            throw BridgeIssue("Deck \(deck + 1) did not stay at the start.")
        }
        r = confirmed
        let track = StructureState.Track(r)
        var opening = StructureState.Entry(sections: [], complete: false, starts: [])
        func add(_ reading: DeckReading) {
            guard let name = reading.sectionName, let left = reading.remaining else { return }
            opening.sections.append(SongSection(name: name, bars: reading.sectionBars ?? 0))
            opening.starts.append(left)
        }
        add(r)
        if SectionRole(r.section) == .trim {
            guard let track, phraseReady(deck), let left = r.remaining else {
                throw BridgeIssue("The Trim on deck \(deck + 1) has no verified phrase jump.")
            }
            // A Trim can be a long beatless lead-in (10 bars seen live). One
            // jump out of it lands on the first phrase, wherever that starts.
            guard let hop = try await jumpSection(deck, leaving: r), let now = hop.landed.remaining,
                  (hop.landed.elapsed ?? .infinity) <= 60, SectionRole(hop.landed.section) != .trim else {
                try await rewindSections(deck)
                throw BridgeIssue("Could not confirm the first playable phrase on deck \(deck + 1).")
            }
            opening.sections[0] = SongSection(name: r.section, bars: Int(((left - now) * track.bpm / 240).rounded()))
            r = hop.landed
            add(r)
        }
        if let track, let last = opening.sections.last, SectionRole(last.name) != .trim {
            // Keep a longer map of the same song. Only a new opening replaces it.
            let known = track == structureState.loaded[deck] && opening.sections.indices.allSatisfy { i in
                guard let start = sectionStart(deck, i) else { return false }
                return abs(start - opening.starts[i]) <= 1 && CueProof.same(maps[deck][i].name, opening.sections[i].name)
            }
            if !known {
                // djay's count may be missing or another section's. Playback
                // corrects it (observeLiveSection).
                if last.bars < 1 { opening.sections[opening.sections.count - 1] = SongSection(name: last.name, bars: 8) }
                adoptMap(deck, track, opening)
            }
            evidence?.feature("sectionCue", deck, "verified first phrase · \(CueProof.describe(r.sectionName, r.sectionBars))")
        } else {
            guard flowState.live == nil else {
                throw BridgeIssue("No stable opening phrase for the incoming song. Playback withheld.")
            }
            forgetMap(deck)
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
        let section = (plan.entry ?? firstIn).flatMap { startBar(incoming, $0) }
        let entry = section.map { $0 + Double(plan.entryOffset) }
        let keyIn = section.map { $0 + Double(plan.keyOffset) }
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
