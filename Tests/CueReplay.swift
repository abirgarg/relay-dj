// Appended to the production seek and cue methods by cues.test.js.
// No AppKit imports or actual djay controls.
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
    var title = "b", jump = "Phrase"
    var remaining = 100.0
    var bars = [0, 8, 8, 8, 8]
    /// djay redraws the label first and its bar count up to a second later.
    var lateReads = 0, staleBars = 0, readsLeft = 0
    var afterPress: (() -> Void)?
    var beforeRewind: (() throws -> Void)?
    func read(_ d: Int) -> DeckReading {
        let elapsed = Double(max(0, (at - 1) * 16))
        let count = readsLeft > 0 ? staleBars : bars[at]
        readsLeft = max(0, readsLeft - 1)
        return DeckReading(title: title, artist: "Test", bpm: 120, remaining: clockKnown ? 64 - elapsed : nil,
                           elapsed: elapsed, duration: 64, section: labels[at], sectionBars: count,
                           playing: playing, playKnown: true)
    }
    func toggleState(_ key: String, _ d: Int) -> Bool? { d == 0 ? live : playing }
    func value(_ key: String) -> String? { jump }
    func deckName(_ key: String, _ d: Int) -> String { key }
    func press(_ key: Key) throws {
        guard case .beatJump(1, forward: true) = key else { fatalError("unsafe seek") }
        jumps += 1
        staleBars = bars[at]; readsLeft = lateReads
        if !frozen { at = min(at + 1, labels.count - 1) }
        afterPress?()
    }
    func wait(_ seconds: Double) async throws { try await Task.sleep(for: .milliseconds(1)) }
    func menu(_ path: [String]) throws {
        precondition(path == ["Deck 2", "Go to Beginning"])
        try beforeRewind?()
        rewinds += 1
        staleBars = bars[at]; readsLeft = lateReads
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
    func note(_ s: String) {}
}
let e = Engine(), d = e.deck
let full = try await e.scanStructure(1)
precondition(full.count == 5 && d.at == 0 && d.jumps == 4 && e.liveChecks > 0)
let cached = try await e.scanStructure(1)
precondition(cached == full && d.jumps == 4)
try await e.cueSection(1, 4)
precondition(d.at == 4 && d.jumps == 8) // repeated Drop, same clock across Trim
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
d.labels[2] = "Build"
d.beforeRewind = { if d.at == 2 { throw BridgeIssue("rewind refused") } }
do {
    try await e.cueSection(1, 3)
    fatalError("accepted failed rewind")
} catch let problem as BridgeIssue {
    precondition(problem.message == "rewind refused" && d.at == 2)
}
// Set 11 threw away correct maps: the Trim count and the count after a jump
// were still the previous section's. Neither is a changed song.
do {
    let s = Engine(), late = s.deck
    late.bars = [1, 8, 8, 8, 8]
    late.lateReads = 6
    let map = try await s.scanStructure(1)
    precondition(map.dropFirst().allSatisfy { $0.bars == 8 }, "stale count mapped: \(map)")
    for stale in [8, 16] {
        s.maps[1][0] = SongSection(name: "Trim", bars: stale)          // the lead-in as an earlier read had it
        try await s.cueSection(1, 1)
        precondition(late.at == 1 && s.maps[1].count == 5)
    }
    // A count that stays different is a changed map and is still refused.
    late.bars[1] = 4
    do {
        try await s.cueSection(1, 1)
        fatalError("accepted a changed first phrase")
    } catch is CueMismatch {}
}
// After a rewind the opening may still show the count of the place it left.
do {
    let s = Engine(), late = s.deck
    late.labels[0] = "Intro"
    late.bars = [16, 8, 8, 8, 9]
    late.lateReads = 6
    let map = try await s.scanStructure(1)
    late.at = 4
    s.structureState.cache = [:]
    let again = try await s.scanStructure(1)
    precondition(map.first?.bars == 16 && again.first?.bars == 16, "stale opening: \(again)")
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
