// Appended to the production load, start and opening code by start.test.js.
// A pretend djay with a virtual clock: time passes only during a wait. Songs
// arrive late, start by themselves or are refused, as seen live on 22 Dec.
struct ContinuousClock {
    struct Instant: Comparable {
        var time: Duration
        nonisolated(unsafe) static var now = Instant(time: .zero)
        static func < (a: Self, b: Self) -> Bool { a.time < b.time }
        static func - (a: Self, b: Self) -> Duration { a.time - b.time }
        func duration(to other: Self) -> Duration { other - self }
        func advanced(by d: Duration) -> Self { Instant(time: time + d) }
    }
    static var now: Instant { .now }
}
typealias AXUIElement = Int
enum DjayKey { case load(Int), beatJump(Int, forward: Bool), crossfade(Side), crossfadeStep(Side) }
struct CheckEvidence {
    static let token: String? = "test"
    var loads = [LoadSample](), clocks = [ClockSample](), extra = [String: Any]()
    func feature(_ name: String, _ d: Int, _ result: String) {}
}
struct Song { let title: String; var bars = [8, 16, 8, 16, 16]; var names = ["Intro", "Verse", "Buildup", "Drop", "Outro"] }
/// What djay does with one load. `auto`: seconds from arrival until it starts by itself.
struct Delivery { var after = 0.3; var auto: Double? = 0.85; var refused = false; var once = false }
struct Deck {
    var song: Song?, at = 0.0, playing = false
    var length: Double { Double(song?.bars.reduce(0, +) ?? 0) * 2 }     // 120 BPM
}
func CFEqual(_ a: AXUIElement, _ b: AXUIElement) -> Bool { a == b }
func elements(_ table: AXUIElement, _ key: String) -> [AXUIElement] { Sim.current.selected.map { [$0] } ?? [] }

final class Sim {
    nonisolated(unsafe) static var current: Sim!
    var decks = [Deck(), Deck()], fader = 0.0, selected: Int?
    var library = [Song]()
    var deliveries = [String: Delivery]()
    var arriving = [(deck: Int, song: Song, due: Double, plan: Delivery)]()
    var starting = [(deck: Int, title: String, due: Double)]()
    var loadAlerts = 0, cancelled = false, sessionGate: (() throws -> Void)?
    var time = 0.0, toggles = [Int](), jumps = 0, heard = [Double](), events = [(at: Double, run: (Sim) -> Void)]()
    var remaining: Double { 900 - time }
    var djayVersion = "", playlistTable: AXUIElement? = 1
    var sourceSelection: Bool? = true, playlist: String? = "set"
    var sourceIsAppleMusic: Bool { sourceSelection == true }
    var scans = 0, selections = 0, loads = 0, rowOffset = 0, rowHidden = false
    var artistOverride: String?, onScan: ((Sim) -> Void)?
    var rowCost = 0.01, rowsRead = [Int]()              // a busy Mac needs 0.26 s for one row
    var playlistCount: Int { library.count }
    /// Spread over the table like the real reader (table.test.js), in a simple order.
    func tracks(limit: Int, skipping known: Set<Int>, checkpoint: () async throws -> Bool) async throws -> [TrackRow] {
        var out = [TrackRow]()
        let take = min(limit, library.count)
        for step in [8, 4, 2, 1] {
            for i in stride(from: 0, to: take, by: step) where step == 8 || !i.isMultiple(of: step * 2) {
                if known.contains(i * library.count / take) { continue }
                guard try await checkpoint() else { return out }
                advance(rowCost)
                rowsRead.append(i)
                if let row = track(at: i * library.count / take) { out.append(row) }
            }
        }
        return out.sorted { $0.index < $1.index }
    }
    func rescan() { scans += 1; onScan?(self) }
    func track(at index: Int) -> TrackRow? {
        guard !rowHidden, library.indices.contains(index) else { return nil }
        return TrackRow(row: rowOffset + index, index: index, title: library[index].title,
                        artist: artistOverride ?? "a\(index)", bpm: 0, key: "", seconds: 0, genre: "")
    }
    init() { Sim.current = self; ContinuousClock.Instant.now = .init(time: .zero) }

    func advance(_ s: Double) {
        let end = time + s
        while time < end - 1e-9 {
            let dt = min(0.01, end - time)
            time += dt
            for d in 0...1 where decks[d].playing {
                decks[d].at = min(decks[d].length, decks[d].at + dt)
            }
            // Two songs heard at once would be the worst failure of a start.
            if decks[0].playing && decks[1].playing && fader > 0.005 && fader < 0.995 { heard.append(time) }
            for a in arriving where a.due <= time {
                if a.plan.refused {
                    loadAlerts += 1
                    if a.plan.once { deliveries[a.song.title] = Delivery(after: a.plan.after, auto: a.plan.auto) }
                    continue
                }
                decks[a.deck] = Deck(song: a.song)
                if let auto = a.plan.auto { starting.append((a.deck, a.song.title, time + auto)) }
            }
            arriving.removeAll { $0.due <= time }
            for s in starting where s.due <= time && decks[s.deck].song?.title == s.title { decks[s.deck].playing = true }
            starting.removeAll { $0.due <= time }
            for e in events where e.at <= time { e.run(self) }
            events.removeAll { $0.at <= time }
        }
        ContinuousClock.Instant.now = .init(time: .seconds(time))
    }
    func wait(_ s: Double) async throws { try sessionGate?(); advance(s); try sessionGate?() }
    func ensureControl() throws { try sessionGate?() }
    func recoveringWindow<T>(_ body: () throws -> T) async throws -> T { try sessionGate?(); return try body() }
    func songLoaded() {}
    func selectRow(_ row: AXUIElement, in table: AXUIElement) throws {
        precondition(playlistTable == table && sourceIsAppleMusic && playlist == "set" && row >= rowOffset)
        selections += 1
        selected = row
    }
    func rowTitle(_ row: AXUIElement) -> String { library[row - rowOffset].title }
    func selectedPlaylist() -> String? { playlist }
    func playlistMatches(_ name: String) -> Bool? { playlist.map { $0 == name } }

    func section(_ d: Deck) -> (name: String, left: Int)? {
        guard let song = d.song else { return nil }
        var end = 0.0
        for (i, bars) in song.bars.enumerated() {
            end += Double(bars) * 2
            if d.at < end - 1e-6 { return (song.names[i], Int(((end - d.at) / 2).rounded(.up))) }
        }
        return nil
    }
    func read(_ i: Int) -> DeckReading {
        let d = decks[i]
        guard let song = d.song else { return DeckReading(playKnown: true) }
        let s = section(d)
        return DeckReading(title: song.title, artist: "artist " + song.title, bpm: 120, tempo: 120,
                           remaining: floor(d.length - d.at), elapsed: floor(d.at), duration: d.length,
                           section: s?.name ?? "", sectionBars: s?.left, playing: d.playing, playKnown: true, loopBeats: 4)
    }
    func deckName(_ key: String, _ d: Int) -> String { "\(key)\(d)" }
    func toggleState(_ key: String, _ d: Int) -> Bool? { key == "Loop" ? false : decks[d].playing }
    func value(_ name: String) -> String? {
        if name.hasPrefix("Title") { return read(name.last!.wholeNumberValue!).title }
        return name.hasPrefix("Beat Jump Forward") ? "Phrase" : nil
    }
    func crossfader() -> Double? { (fader * 100).rounded() / 100 }
    func press(_ name: String) throws {
        let d = name.last!.wholeNumberValue!
        precondition(name == deckName("Play / Pause", d))
        toggles.append(d)
        decks[d].playing.toggle()
    }
    func menu(_ path: [String]) throws {
        let d = path[0] == "Deck 1" ? 0 : 1
        precondition(path[1] == "Go to Beginning" && !decks[d].playing, "a playing deck was sent to its start")
        decks[d].at = 0
    }
    func press(_ key: DjayKey) throws {
        switch key {
        case .load(let d):
            precondition(!decks[d].playing && (d == 0 ? 1 - fader : fader) <= 0.005, "loaded a playing or audible deck")
            loads += 1
            let song = library[selected! - rowOffset], plan = deliveries[song.title] ?? Delivery()
            // Measured on 22 Dec: a newer request for a deck cancels the older one.
            arriving.removeAll { $0.deck == d }
            starting.removeAll { $0.deck == d }
            arriving.append((d, song, time + plan.after, plan))
        case .beatJump(let d, true):
            precondition(!decks[d].playing, "jumped a playing deck")
            jumps += 1
            var start = 0.0
            for bars in decks[d].song?.bars ?? [] {
                start += Double(bars) * 2
                if start > decks[d].at + 1e-6, start < decks[d].length { decks[d].at = start; return }
            }
        case .beatJump: fatalError("jumped back")
        case .crossfade(let side): fader = Double(side.rawValue) / 2
        case .crossfadeStep(let side): fader = min(1, max(0, fader + (side == .right ? 0.02 : -0.02)))
        }
    }
}

struct Board { var crossfader: Double? }
final class Engine {
    let sim = Sim()
    var djay: Sim? { sim }
    var link: Sim? { sim }
    var flowState = FlowState(), structureState = StructureState(), movesState = (running: false, startedIncoming: false, out: Int?.none, outgoingPauseSeconds: Double?.none)
    var options = (pauseAtEnd: false, userInitiatedSet: true, style: "techno")
    var evidence: CheckEvidence? = CheckEvidence()
    var decks = [DeckReading(), DeckReading()], maps: [[SongSection]] = [[], []]
    var grids: [Int?] = [nil, nil], lastPress: [ContinuousClock.Instant?] = [nil, nil]
    var ownedLoop = Set<Int>(), notes = [String](), mix = Board()
    var selectedPlaylist: String? = "set"
    var refusals = [Int]()
    let started = ContinuousClock.now
    @discardableResult func refresh() -> [DeckReading] { decks = [sim.read(0), sim.read(1)]; return decks }
    func preparationTimeAvailable() -> Double { flowState.live == nil ? .infinity : 120 }
    func note(_ s: String) { notes.append(s) }
    func say(_ s: String) {}
    func barPeriod(_ d: Int) -> Double { 2 }
    func runway(_ d: Int) -> Double { sim.decks[d].length - sim.decks[d].at }
    func setDeckState(_ d: Int, _ s: String) {}
    func recoverPads(_ d: Int) async {}
    var caps = [String: Bool]()
    // Run-ups and fast loops belong to later mixes (cues.test.js, loops.test.js).
    func startBar(_ d: Int, _ i: Int) -> Double? { fatalError() }
    func setJumpSize(_ d: Int, beats: Int?) async throws -> Bool { fatalError() }
    func rollHidesClock(_ d: Int) -> Bool { false }
    func prepareJumpSize() async throws {}
    func sampleGrid(_ d: Int) {}
    func sampleIncomingClock(_ d: Int, force: Bool) throws { fatalError() }
    func followPartialMap(_ d: Int) {}
    func observeLiveSection(_ d: Int, reading: DeckReading) {}
    func idle(_ s: Double) async throws { try await sim.wait(s) }
    enum Channel { case volume(Int) }
    func laneValue(_ c: Channel) -> Double? { 1 }
    var rampsActive: Bool { false }
    var recalled = 0
    func recallAnalysis(_ rows: [TrackRow]) { recalled += rows.count }
    func rememberLoad(_ t: TrackRow, refused: Bool) { if refused { refusals.append(t.index) } }
    func pairUnreadable() throws -> Bool { false }
    func ownsPair(orEmpty empty: Int? = nil) -> Bool {
        flowState.hasControl && (0...1).allSatisfy { d in
            if d == empty, flowState.loadedTitles[d] == "" { return normalized(sim.read(d).title).isEmpty }
            return
            flowState.loadedTitles[d].map { !$0.isEmpty && normalized(sim.read(d).title) == $0 } ?? false
        }
    }
    func seconds(since t: ContinuousClock.Instant) -> Double {
        let c = (ContinuousClock.now - t).components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
    func row(_ i: Int) -> TrackRow {
        TrackRow(row: i, index: i, title: sim.library[i].title, artist: "a\(i)", bpm: 0, key: "", seconds: 0, genre: "")
    }

    /// The steps of runSet, from Start until the second song is ready.
    func open(reading: Double = 3.5) async throws -> (music: Double, ready: Double) {
        _ = try await verifyStart(allowAdoption: false)
        try await sim.wait(reading)                                     // the playlist
        var next = 0
        func load(on deck: Int) async throws -> Bool {
            next += 1
            return try await tryLoad(row(next - 1), on: deck)
        }
        while try await !load(on: 0) {}
        var paired = false
        if seconds(since: started) < 10.6 {
            flowState.loadDeadline = started.advanced(by: .seconds(12.8))
            try requirePausedDecks()
            paired = try await load(on: 1)
            if paired { try requirePausedDecks() }
            flowState.loadDeadline = nil
        }
        try await playOpening(0)
        let music = seconds(since: started)
        _ = try await confirmMotion(live: 0)
        while !paired {
            try await checkLive(0)
            paired = try await load(on: 1)
        }
        let ready = seconds(since: started)
        // Map and cue it, as loadNext and mixNext do.
        try await checkLive(0)
        try await mapForSet(1, budget: 10)
        try await settling { try await cueSection(1, 3) }
        return (music, ready)
    }
    func verifySet(_ label: String) {
        let state = "\(label)\n\(decks[1])\n" + notes.joined(separator: "\n")
        precondition(flowState.hasControl && sim.decks[0].playing && !sim.decks[1].playing, state)
        precondition(sim.fader == 0 && sim.heard.isEmpty && sim.section(sim.decks[1])!.name == "Drop", state)
        precondition(flowState.live == 0 && ownsPair(), label)
        // A song that hasn't started by itself yet is still expected to.
        precondition(flowState.pendingStream == nil || flowState.pendingStream == 1 && flowState.pendingTitle == flowState.loadedTitles[1], label)
        precondition(evidence!.loads.filter { $0.deck == 2 }.count == 1, label)
    }
}
func library() -> [Song] { (0..<8).map { Song(title: "Song \($0)") } }
func fresh() -> Engine { let e = Engine(); e.sim.library = library(); return e }

// Set 30: the Mac was busy, 8 of 25 songs were read before the music, and the
// set ran dry after three. The others are read while the first song plays.
do {
    let e = Engine(), s = e.sim
    s.library = (0..<25).map { Song(title: "Song \($0)") }
    s.rowCost = 0.26
    _ = try await e.verifyStart(allowAdoption: false)
    let began = s.time
    var rows = try await e.waitForTable("set", limit: 24)
    precondition(rows.count >= 8 && rows.count < 12 && s.time - began < 3.2, "\(rows.count) rows in \(s.time - began) s")
    let first = Set(rows.map(\.index))
    s.rowsRead = []
    s.decks[0] = Deck(song: s.library[0], at: 20, playing: true)
    _ = try await e.verifyStart(allowAdoption: true)
    let before = s.time
    let done = try await e.readMore(&rows, of: "set", within: 8)
    precondition(done && rows.map(\.index) == Array(0..<25) && e.recalled == 25 - first.count, "\(rows.map(\.index))")
    precondition(first.isDisjoint(with: s.rowsRead), "read a song twice")
    precondition(s.time - before < 5, "\(s.time - before) s")
    precondition(e.flowState.hasControl && e.notes.contains { $0.contains("25 of 25") })
    // Nothing left to read costs nothing.
    let again = s.time
    let still = try await e.readMore(&rows, of: "set", within: 8)
    precondition(still && rows.count == 25 && s.time - again < 0.1)
}
// Out of time, or the owner clicks on another playlist meanwhile: keep what is
// known, take nothing from the wrong list and go on.
for fault in ["time", "browse", "leave", "blank"] {
    let e = Engine(), s = e.sim
    s.library = (0..<25).map { Song(title: "Song \($0)") }
    s.decks[0] = Deck(song: s.library[0], at: 20, playing: true)
    _ = try await e.verifyStart(allowAdoption: true)
    s.rowCost = 0.26
    var rows = [0, 8, 16].compactMap(s.track(at:))
    switch fault {
    case "browse": s.events = [(s.time + 1, { $0.playlist = "other" })]
    case "leave": s.events = [(s.time + 1, { $0.sourceSelection = false })]
    case "blank": s.onScan = { $0.library = [] }
    default: break
    }
    let done = try await e.readMore(&rows, of: "set", within: 2)
    precondition(!done && e.flowState.hasControl && !s.cancelled, fault)
    precondition(fault == "time" ? rows.count > 8 && rows.count < 14 : rows.count == 3, "\(fault) \(rows.count)")
}
// The first handoff can leave the Apple Music controls temporarily
// blank. A fresh row reference is usable only for the same exact row.
for fault in ["source", "playlist", "table", "row", "after selection"] {
    let e = fresh(), s = e.sim
    s.decks[0] = Deck(song: s.library[0], at: 20, playing: true)
    _ = try await e.verifyStart(allowAdoption: true)
    switch fault {
    case "source": s.sourceSelection = nil
    case "playlist": s.playlist = nil
    case "table": s.playlistTable = nil
    case "row": s.rowHidden = true
    default: s.events = [(s.time + 0.08, { $0.playlistTable = nil })]
    }
    s.onScan = { sim in
        sim.sourceSelection = true; sim.playlist = "set"; sim.rowHidden = false
        sim.playlistTable = 2; sim.rowOffset = 100
        if sim.selected != nil { sim.selected = 102 }
    }
    try await e.load(e.row(2), on: 1)
    precondition(s.scans == 1 && s.selections == 1 && s.loads == 1 && s.selected == 102, fault)
    precondition(e.flowState.hasControl && s.decks[1].song?.title == "Song 2" && !s.decks[1].playing)
}
for fault in ["artist", "title", "unreadable", "fader", "playing", "release", "after selection", "live changed", "changed on scan"] {
    let e = fresh(), s = e.sim
    s.decks[0] = Deck(song: s.library[0], at: 20, playing: true)
    _ = try await e.verifyStart(allowAdoption: true)
    let target = e.row(2), began = s.time
    switch fault {
    case "artist": s.artistOverride = "different"
    case "title": s.library.swapAt(2, 3)
    case "after selection": s.events = [(s.time + 0.08, { $0.selected = 3 })]
    default:
        s.sourceSelection = nil
        s.onScan = { sim in
            if fault == "unreadable" { return }
            sim.sourceSelection = true
            if fault == "release" { e.flowState.hasControl = false }
            if fault == "live changed" { sim.decks[0].song = sim.library[3] }
            if fault == "changed on scan" { sim.playlist = "different" }
            if fault == "fader" { sim.fader = 0.5 }
            if fault == "playing" { sim.decks[1] = Deck(song: sim.library[0], playing: true) }
        }
    }
    do { try await e.load(target, on: 1); fatalError("loaded despite " + fault) }
    catch {
        precondition(!e.flowState.hasControl && s.loads == 0 && s.selections == (fault == "after selection" ? 1 : 0), fault)
        let scans = fault == "unreadable" ? 2 : ["playing", "fader", "release", "live changed", "changed on scan"].contains(fault) ? 1 : 0
        precondition(s.scans == scans && s.time - began < 0.5, fault)
    }
}

// Live 22 Dec: the owner opened another playlist, or another music source,
// right after a mix. Relay presses nothing, waits, and loads the next song as
// soon as the set's playlist is back. If the song that plays is nearly over,
// it stops waiting.
for view in ["playlist", "source"] {
    for back in [true, false] {
        let e = fresh(), s = e.sim
        s.decks[0] = Deck(song: s.library[0], at: 20, playing: true)
        _ = try await e.verifyStart(allowAdoption: true)
        if view == "playlist" { s.playlist = "different" } else { s.sourceSelection = false }
        let away = s.time
        if back { s.events = [(away + 25, { $0.playlist = "set"; $0.sourceSelection = true })] }
        do {
            try await e.load(e.row(2), on: 1)
            precondition(back && s.time >= away + 25 && s.loads == 1 && s.decks[1].song?.title == "Song 2", view)
            precondition(e.flowState.hasControl && e.notes.contains { $0.contains("playlist is back") }, view)
        } catch let error as BridgeIssue {
            precondition(!back && s.loads == 0 && s.selections == 0 && s.toggles.isEmpty, "\(view) \(error)")
            precondition(s.decks[0].playing && e.runway(0) >= 40, "\(e.runway(0))")
        }
    }
}

// A normal start, with djay starting each song as it loads.
do {
    let e = fresh()
    let (music, ready) = try await e.open()
    e.verifySet("normal")
    precondition(music < 12 && ready < 15, "music at \(music), pair at \(ready)")
    print(String(format: "normal: music %.1f s, pair ready %.1f s", music, ready))
}
// The second song arrives at any moment, from at once to long after Play:
// while Relay settles the deck, cues the opener, presses Play, reads the
// clocks, or loads another song. It is never taken for the owner.
var slowest = 0.0, runs = 0, reused = 0
for step in 0...96 {
    for auto in [nil, 0.0, 0.4, 0.85, 2.4] as [Double?] {
        for reading in [3.5, 6.2] {
            let e = fresh(), delay = 0.2 + Double(step) * 0.17
            e.sim.deliveries["Song 1"] = Delivery(after: delay, auto: auto)
            let label = "second song after \(delay) s, auto \(String(describing: auto)), playlist \(reading) s"
            let (music, _): (Double, Double)
            do { (music, _) = try await e.open(reading: reading) }
            catch { fatalError("\(label): \(error)\n" + e.notes.joined(separator: "\n")) }
            // A stream that never came before the next load may still follow it.
            for _ in 0..<40 where !e.sim.arriving.isEmpty || !e.sim.starting.isEmpty { try await e.sim.wait(0.25) }
            if e.flowState.pendingStream != nil { try await e.settleSilentDeck(1) }
            e.verifySet(label)
            slowest = max(slowest, music); runs += 1
            if e.decks[1].title == "Song 1" { reused += 1 }
        }
    }
}
print(String(format: "late second song: %d starts, latest music %.1f s, %d kept the late song", runs, slowest, reused))
precondition(slowest < 24)
// The opener itself is slow or refused: another one is chosen.
for plan in [Delivery(after: 15, auto: 0.1), Delivery(refused: true), Delivery(after: 11.9, auto: 0)] {
    let e = fresh()
    e.sim.deliveries["Song 0"] = plan
    _ = try await e.open()
    e.verifySet("opener \(plan)")
}
// Several songs refused in a row, on either deck.
do {
    let e = fresh()
    for i in [0, 1, 3] { e.sim.deliveries["Song \(i)"] = Delivery(after: 0.5, refused: true) }
    _ = try await e.open()
    e.verifySet("refusals")
    precondition(e.flowState.loadSkips == 3, "\(e.flowState.loadSkips)")
    precondition(e.refusals == [0, 1, 3], "\(e.refusals)")
}
// djay turns down one load and takes the next: the same song is used.
for deck in 0...1 {
    let e = fresh()
    e.sim.deliveries["Song \(deck)"] = Delivery(after: 0.5, refused: true, once: true)
    _ = try await e.open()
    e.verifySet("refused once on deck \(deck + 1)")
    precondition(e.flowState.loadRetries == 1 && e.flowState.loadSkips == 0 && e.refusals.isEmpty)
    precondition((0...1).allSatisfy { e.sim.decks[$0].song?.title == "Song \($0)" })
}
// A set opens in the build before the first drop, not in a long intro.
func section(_ names: String, _ bars: [Int]) -> Int? {
    OpeningCue.entry(zip(names.split(separator: " "), bars).map { SongSection(name: String($0), bars: $1) })
}
precondition(section("Trim Intro Verse Buildup Drop Groove Outro", [2, 8, 16, 8, 32, 32, 16]) == 3)
precondition(section("Intro Verse Chorus Break Chorus Drop Groove Outro", [16, 8, 8, 8, 8, 8, 48, 8]) == 4)
precondition(section("Intro Drop Groove Outro", [16, 32, 48, 16]) == nil)                 // soon enough
precondition(section("Intro Verse Buildup Drop Outro", [8, 16, 8, 16, 16]) == nil)        // too little left
precondition(section("Intro Verse Breakdown Drop Groove", [8, 16, 32, 32, 64]) == nil)    // no way in on 8 or 16
precondition(section("Intro Verse Chorus Groove Outro", [16, 16, 16, 48, 16]) == 1)       // no drop: the chorus
precondition(section("", []) == nil)
let party = Song(title: "Song 0", bars: [8, 16, 8, 32, 32, 16], names: ["Intro", "Verse", "Buildup", "Drop", "Groove", "Outro"])
for style in ["techno", "hypnotic"] {
    let e = fresh()
    e.options.style = style
    e.sim.library[0] = party
    let (music, _) = try await e.open()
    e.verifySet("opening in the build, \(style)")
    precondition(music < 12.5, "\(music)")
    precondition(e.flowState.openingEntry == (style == "techno" ? 2 : nil))
    precondition((e.sim.decks[0].at > 48) == (style == "techno"), "\(e.sim.decks[0].at)")
}
// djay renames a section at any moment of the start: the set still opens.
for step in 0...60 {
    let e = fresh()
    e.sim.library[0] = party
    e.sim.events = [(3.5 + Double(step) * 0.1, { s in
        if s.decks[0].song?.title == "Song 0" { s.decks[0].song!.names[1] = "Break"; s.decks[0].song!.names[2] = "Verse" }
    })]
    _ = try await e.open()
    precondition(e.sim.decks[0].playing && e.flowState.hasControl && e.sim.heard.isEmpty, "renamed at \(step)")
}
// Whatever the owner does during a start still ends Relay's control at once.
for step in 0...60 {
    for action in ["other song", "fader", "play opener"] {
        let e = fresh(), at = 4.2 + Double(step) * 0.17
        e.sim.deliveries["Song 1"] = Delivery(after: 6, auto: 0.1)
        var acted = false
        e.sim.events = [(at, { s in
            switch action {
            case "other song":
                s.decks[1] = Deck(song: Song(title: "Owner's song"), at: 0, playing: true)
            case "fader":
                s.fader = 0.5
            default:
                guard s.decks[0].song != nil, !s.decks[0].playing else { return }
                s.decks[0].playing = true
                s.decks[0].at = 40
            }
            acted = true
        })]
        do {
            _ = try await e.open()
            // Nothing to notice only if the action changed nothing that
            // Relay relies on: the opener's own start, or a fader Relay
            // was about to set for the first load.
            precondition(!acted || (action == "fader" && e.sim.fader == 0) || (action == "play opener" && e.sim.decks[0].playing),
                         "\(action) at \(at) went unnoticed")
        } catch {
            precondition(acted, "\(action) at \(at): \(error)")
            if action == "other song" {
                precondition(!e.flowState.hasControl, "\(at): kept control, \(error)")
                precondition(e.sim.decks[1].playing, "\(at): touched the owner's song")
            }
        }
    }
}
// Pressing Start while music plays.
func adopting(_ playing: [Bool], _ fader: Double) async throws -> (Engine, Int?) {
    let e = fresh()
    e.sim.fader = fader
    for d in 0...1 { e.sim.decks[d] = Deck(song: Song(title: "Owner \(d)"), at: 20, playing: playing[d]) }
    return (e, try await e.verifyStart(allowAdoption: true))
}
for live in 0...1 {
    let away = Double(live)
    for start in [away, 0.5, live == 0 ? 0.3 : 0.7] {
        let (e, joined) = try await adopting([live == 0, live == 1], start)
        precondition(joined == live && e.flowState.hasControl && e.sim.toggles.isEmpty && e.sim.fader == away)
    }
    // The other deck plays unheard: park it, and join the song that is heard.
    let (both, joined) = try await adopting([true, true], away)
    precondition(joined == live && both.sim.toggles == [1 - live] && !both.sim.decks[1 - live].playing)
    // Only an unheard song plays: park it and start as usual.
    let (muted, none) = try await adopting([live == 1, live == 0], away)
    precondition(none == nil && muted.sim.toggles == [1 - live] && muted.flowState.hasControl)
}
do {
    _ = try await adopting([true, true], 0.5)
    fatalError("joined two heard songs")
} catch let issue as BridgeIssue {
    precondition(issue.message.contains("Two songs are playing"), issue.message)
}
print("Start replay passed")
