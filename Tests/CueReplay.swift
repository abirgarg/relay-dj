// Appended to the production seek and cue methods by cues.test.js.
// No AppKit imports or actual djay controls. Time passes only during a wait,
// so timeouts are exact and take no real time.
struct ContinuousClock {
    struct Instant: Comparable {
        var time: Duration
        nonisolated(unsafe) static var now = Instant(time: .zero)
        static func < (a: Self, b: Self) -> Bool { a.time < b.time }
        static func - (a: Self, b: Self) -> Duration { a.time - b.time }
        func advanced(by d: Duration) -> Self { Instant(time: time + d) }
    }
    static var now: Instant { .now }
}
struct Evidence {
    var lines: [String] = []
    mutating func feature(_ control: String, _ d: Int, _ value: String) { lines.append(control + "/" + value) }
}
enum Key { case beatJump(Int, forward: Bool) }
struct Flow {
    var hasControl = true
    var live: Int? = 0
    var loadedTitles: [String?] = ["a", "b"]
}
final class Deck {
    var labels = ["Trim", "Intro", "Drop", "Groove", "Drop"]
    var at = 0, jumps = 0, rewinds = 0
    var playing = false, live = true, cancelled = false, frozen = false, clockKnown = true
    var title = "b", jump = "Phrase", djayVersion = "", remaining = 100.0
    var bpm = 120.0, unanalysed = 0
    /// True section lengths; the clock follows them. `offset`: where the
    /// first downbeat falls inside a clock second. `tail`: after the last one.
    var bars = [0, 8, 8, 8, 8]
    var offset = 0.0, tail = 0.0
    /// What djay really does on a paused deck (22 Dec): the count goes on
    /// showing the section it came from, for a while or for good, and the
    /// name follows within 165 ms.
    var staleCount = false, lateNames = 0
    private var shown: Int?, oldName: String?, nameLeft = 0
    var afterPress: (() -> Void)?
    var beforeRewind: (() throws -> Void)?
    func start(_ i: Int) -> Double { (i == 0 ? 0 : offset) + Double(bars[0..<i].reduce(0, +)) * 240 / bpm }
    var duration: Double { start(bars.count) + tail }
    func read(_ d: Int) -> DeckReading {
        let elapsed = at < bars.count ? start(at) : duration
        let name = nameLeft > 0 ? oldName! : at < labels.count ? labels[at] : ""
        nameLeft = max(0, nameLeft - 1)
        let known = unanalysed == 0
        unanalysed = max(0, unanalysed - 1)
        // Remaining and elapsed are both cut to whole seconds.
        return DeckReading(title: title, artist: "Test", bpm: known ? bpm : nil,
                           remaining: clockKnown ? floor(duration - elapsed) : nil,
                           elapsed: clockKnown ? floor(elapsed) : nil, duration: floor(duration), section: name,
                           sectionBars: shown ?? (at < bars.count ? bars[at] : nil), playing: playing, playKnown: true)
    }
    func toggleState(_ key: String, _ d: Int) -> Bool? { d == 0 ? live : playing }
    func value(_ key: String) -> String? { jump }
    func deckName(_ key: String, _ d: Int) -> String { key }
    private func leave() {
        oldName = labels[at]
        nameLeft = lateNames
        shown = staleCount ? shown ?? bars[at] : nil
    }
    func press(_ key: Key) throws {
        guard case .beatJump(1, forward: true) = key else { fatalError("unsafe seek") }
        jumps += 1
        if !frozen, at + 1 < labels.count {
            let from = bars[at]
            leave()
            if staleCount { shown = from }
            at += 1
        }
        afterPress?()
    }
    func wait(_ seconds: Double) async throws {
        try Task.checkCancellation()
        ContinuousClock.Instant.now = .now.advanced(by: .seconds(seconds))
    }
    func menu(_ path: [String]) throws {
        precondition(path == ["Deck 2", "Go to Beginning"])
        try beforeRewind?()
        rewinds += 1
        leave()
        at = 0
    }
}
final class Engine {
    let deck = Deck()
    var djay: Deck? { deck }
    var link: Deck? { deck }
    var structureState = StructureState()
    var flowState = Flow()
    var flowPreparationExpired = false
    var decks = [DeckReading(), DeckReading()]
    var maps: [[SongSection]] = [[], []]
    var evidence: Evidence? = Evidence()
    var fader = 0.0
    var liveChecks = 0
    func faderToward(_ d: Int) -> Double? { fader }
    func preparationTimeAvailable() -> Double { 80 }
    func checkLive(_ d: Int) async throws { precondition(d == 0); liveChecks += 1 }
    func sampleGrid(_ d: Int) {}
    func normalized(_ s: String) -> String { s.lowercased() }
    func seconds(since t: ContinuousClock.Instant) -> Double {
        let c = (ContinuousClock.now - t).components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
    func refresh() { decks[1] = deck.read(1) }
    func yieldToLateSong() throws {}
    func note(_ s: String) {}
}
let e = Engine(), d = e.deck
let full = try await e.scanStructure(1)
// The last two sections are equally long, so only a jump that goes nowhere
// tells the end of the song from a count that was left over.
precondition(full.count == 5 && d.at == 0 && d.jumps == 5 && e.liveChecks > 0)
precondition(e.structureState.completedMaps[1] == full)
let cached = try await e.scanStructure(1)
precondition(cached == full && d.jumps == 5)
try await e.cueSection(1, 4)
precondition(d.at == 4 && d.jumps == 9) // repeated Drop, same clock across Trim
for label in ["Verse", "Bridge"] {
    d.labels[3] = label
    do {
        try await e.cueSection(1, 4)
        fatalError("accepted changed path")
    } catch let problem as CueMismatch {
        precondition(problem.deck == 1 && d.at == 0 && e.maps[1].isEmpty)
        precondition(problem.detail.contains("Jump 3 of 4"))
        precondition(e.structureState.cache.isEmpty)
    }
    if label == "Verse" { try await e.scanStructure(1) }
}
try await e.cueFirstBeat(1)
precondition(d.at == 1 && e.maps[1].count == 2 && e.maps[1].last?.name == "Intro")
d.at = 0
d.frozen = true
let count = d.jumps
do {
    try await e.cueFirstBeat(1)
    fatalError("accepted stale Trim")
} catch is BridgeIssue {
    precondition(d.jumps == count + 1 && d.at == 0)
}
d.frozen = false
d.labels = ["Trim", "", "", "", ""]
let plain = try await e.scanStructure(1)
precondition(plain.count == 5 && plain[1].name == "Phrase")
try await e.cueSection(1, 3)
precondition(d.at == 3)
// A label may arrive after the map was made: the clock proves the place.
d.labels[2] = "Build"
try await e.cueSection(1, 2)
precondition(d.at == 2)
// A section that starts at another time is a changed song.
d.bars = [0, 4, 12, 8, 8]
d.beforeRewind = { if d.at == 2 { throw BridgeIssue("rewind refused") } }
do {
    try await e.cueSection(1, 3)
    fatalError("accepted failed rewind")
} catch let problem as BridgeIssue {
    precondition(problem.message == "rewind refused" && d.at == 2)
}
// Four real songs, as measured by the clock on 22 Dec. The old scan trusted
// the bar count and kept 3 to 5 sections of them. With the count stuck for
// good on the section a jump came from, every length must still be right.
let songs: [(bpm: Double, names: [String], bars: [Int], offset: Double, tail: Double)] = [
    (121, ["Trim", "Intro", "Intro", "Groove", "Buildup", "Drop", "Break", "Breakdown", "Buildup", "Drop", "Outro", "Trim"],
     [0, 16, 8, 18, 16, 25, 6, 11, 33, 17, 17, 3], 0.6, 0.4),
    (130, ["Intro", "Verse", "Chorus", "Drop", "Groove", "Chorus", "Buildup", "Drop", "Groove", "Outro"],
     [8, 16, 10, 8, 8, 18, 8, 8, 8, 8], 0, 0.7),
    (115, ["Trim", "Intro", "Intro", "Verse", "Chorus", "Verse", "Pre-Chorus", "Chorus", "Break", "Bridge", "Pre-Chorus", "Chorus", "Outro"],
     [0, 4, 10, 8, 8, 8, 8, 8, 4, 12, 8, 12, 8], 0.1, 0),
    (123, ["Trim", "Intro", "Verse", "Chorus", "Verse", "Chorus", "Instrumental", "Bridge", "Chorus", "Outro", "Outro"],
     [0, 8, 16, 12, 16, 12, 8, 8, 12, 7, 6], 0.3, 0)
]
for song in songs {
    for (stale, late) in [(false, 0), (true, 0), (true, 3)] {
        let s = Engine(), deck = s.deck
        deck.bpm = song.bpm; deck.labels = song.names; deck.bars = song.bars
        deck.offset = song.offset; deck.tail = song.tail
        deck.staleCount = stale; deck.lateNames = late
        let map = try await s.scanStructure(1)
        precondition(map.map(\.name) == song.names, "\(song.bpm) \(stale) \(late): \(map.map(\.name))")
        // A Trim is only a clock distance: under a bar it rounds to nothing.
        for (i, part) in map.enumerated() where part.name != "Trim" {
            precondition(part.bars == song.bars[i], "\(song.bpm) stale \(stale): section \(i) \(part.bars), not \(song.bars[i])")
        }
        precondition(s.structureState.completedMaps[1] == map && deck.at == 0, "\(song.bpm) not complete")
        // Every section can be cued by name and clock, and is where it should be.
        let last = map.lastIndex { $0.name != "Trim" }!
        try await s.cueSection(1, last)
        precondition(deck.at == last)
    }
}
// Any tempo, any place of the downbeat inside a second: whole-second clocks
// alone give the right number of bars, and an odd error never adds up.
do {
    var seed: UInt64 = 7, wrong = 0, total = 0, drift = 0
    func random(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
    for _ in 0..<4000 {
        let bpm = 90 + Double(random(700)) / 10, bar = 240 / bpm
        var ruler = SectionRuler(bpm: bpm), at = 400 + Double(random(1000)) / 1000, sum = 0, truth = 0
        for _ in 0..<14 {
            let bars = [4, 6, 7, 8, 8, 8, 10, 11, 12, 16, 16, 17, 18, 25, 32, 33][random(16)]
            guard at > Double(bars) * bar + 1 else { break }
            let found = ruler.bars(from: floor(at), to: floor(at - Double(bars) * bar), shown: nil)
            at -= Double(bars) * bar
            sum += found; truth += bars; total += 1
            if found != bars { wrong += 1 }
            drift = max(drift, abs(sum - truth))
        }
    }
    precondition(drift <= 1 && Double(wrong) / Double(total) < 0.04, "wrong \(wrong) of \(total), drift \(drift)")
}
// A lead-in shorter than a clock step, and a count that never recovers.
do {
    let s = Engine(), late = s.deck
    late.offset = 0.6; late.staleCount = true; late.lateNames = 2
    let map = try await s.scanStructure(1)
    precondition(map.dropFirst().allSatisfy { $0.bars == 8 }, "stale count mapped: \(map)")
    try await s.cueSection(1, 1)
    precondition(late.at == 1 && s.maps[1].count == 5)
    // Another start time is a changed map and is still refused.
    late.bars = [0, 4, 12, 8, 8]
    do {
        try await s.cueSection(1, 2)
        fatalError("accepted a changed first phrase")
    } catch let problem as CueMismatch { precondition(problem.detail.hasPrefix("Jump 2 of 2"), problem.detail) }
}
// djay may blank its tempo for a moment while it refines a song. The song is
// the same and the deck is parked: neither a takeover nor a wrong map.
do {
    let s = Engine(), deck = s.deck
    deck.afterPress = { if deck.jumps == 2 { deck.unanalysed = 3 } }
    let map = try await s.scanStructure(1)
    precondition(s.flowState.hasControl && map.map(\.bars).dropFirst().allSatisfy { $0 == 8 } && map.count == 5, "\(map)")
}
// A song that is already known starts with its map after one look at its opening.
do {
    let s = Engine(), deck = s.deck
    let map = try await s.scanStructure(1)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("relay-sections-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    SectionStore.save(s.structureState.cache, djay: "6.0.2", to: file)
    let text = try String(contentsOf: file, encoding: .utf8)
    precondition(!text.contains("Test") && text.contains("Groove"), "the file must not name the song's artist")
    precondition(SectionStore.load(djay: "6.1", from: file).isEmpty)
    let next = Engine()
    next.structureState.cache = SectionStore.load(djay: "6.0.2", from: file)
    let known = try await next.scanStructure(1)
    precondition(known == map && next.deck.jumps == 0 && next.structureState.completedMaps[1] == map)
    try await next.cueSection(1, 2)
    precondition(next.deck.at == 2)
    // The same song with another opening is measured again.
    let other = Engine()
    other.structureState.cache = SectionStore.load(djay: "6.0.2", from: file)
    other.deck.labels[0] = "Intro"
    other.deck.bars = [8, 8, 8, 4, 4]
    let fresh = try await other.scanStructure(1)
    precondition(fresh.first?.name == "Intro" && other.deck.jumps == 5)
    _ = deck
}
for scenario in 0...6 {
    let s = Engine()
    let a = s.deck
    a.afterPress = {
        switch scenario {
        case 0: a.playing = true
        case 1: a.title = "replacement"
        case 2: a.live = false
        case 3: s.fader = 0.5
        case 4: a.cancelled = true
        case 5: a.jump = "1 Beat"
        default: s.flowState.hasControl = false
        }
    }
    do { try await s.scanStructure(1); fatalError("seek continued after takeover") }
    catch {
        precondition(!(error is CueMismatch))
        precondition(a.jumps == 1 && a.rewinds == 0)
    }
}
let blank = Engine()
blank.deck.clockKnown = false
do { try await blank.cueFirstBeat(1); fatalError("missing clock") }
catch { precondition(blank.deck.jumps == 0) }
print("Cue replay passed")
