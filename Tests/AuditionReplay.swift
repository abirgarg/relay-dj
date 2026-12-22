// Feed deterministic planner replies and fresh deck readings to production ranked and loadNext.
struct ContinuousClock {
    typealias Instant = Double
    static var now = 0.0
}
extension Double {
    static var now: Double { ContinuousClock.now }
    static func seconds(_ value: Double) -> Double { value }
}
struct Link {
    var cancelled = false
    func wait(_ seconds: Double) async throws { ContinuousClock.now += seconds }
    func recoveringWindow(_ work: () -> Void) async throws { work() }
}
struct Reply {
    let value: Any
    func toString() -> String? { value as? String }
    func toArray() -> [Any]? { value as? [Any] }
    func toDictionary() -> [String: Any]? { value as? [String: Any] }
}
extension TrackRow {
    var analysisID: Int { index }
}
func row(_ i: Int) -> TrackRow {
    TrackRow(row: i, index: i, title: "Track \(i)", artist: "Artist \(i)", bpm: 0,
             key: "", seconds: 0, genre: "")
}
func reading(_ i: Int, _ bpm: Double? = 132) -> DeckReading {
    DeckReading(title: row(i).title, artist: row(i).artist, bpm: bpm, tempo: bpm,
                remaining: 180, elapsed: 0, duration: 180, playKnown: true, key: "8A")
}
final class Engine {
    struct State {
        var search = SongSearch()
        var loadDeadline: Double?
        var hasControl = true
        var live: Int? = 1
        var playedTitles = Set<String>()
        var setStartBpm: Double?
        var loadedTitles: [String?] = [nil, nil]
        var loadSkips = 0
        var pendingStream: Int?
        var pendingTitle = ""
    }
    struct Evidence { var extra = [String: Double]() }
    var evidence: Evidence?
    var flowState = State()
    var recentArtists = [["recent"]], favoriteArtists = [String]()
    var options = (style: "mainstage", shape: "lift")
    var analysed = [Int: (bpm: Double, key: String)]()
    var decks = [DeckReading(), reading(0, 130)]
    var maps = [[Int](), [Int]()]
    var link: Link? = Link()
    var afterLoad: (Engine, Int) throws -> Void = { _, _ in }
    var mapping: (Engine, Int) throws -> Void = { _, _ in }
    let started = ContinuousClock.now
    var loads = [Int](), mapped = [String]()
    var masked = true
    var measure: (Int, Int) throws -> DeckReading? = { i, _ in reading(i) }
    var used = Set<Int>()
    var planner: JSContext?
    var badOrder = false
    func requirePausedDecks() throws { precondition(decks.allSatisfy { !$0.playing }) }

    init() { decks[1].playing = true }
    func sameLane(_ a: Double?, _ b: Double?) -> Bool { FlowPolicy.inLane(a ?? 0, b ?? 0) }
    func learn(_ t: TrackRow, _ bpm: Double, _ key: String) { analysed[t.index] = (bpm, key) }
    func call(_ name: String, _ args: [Any]) throws -> Reply {
        if name == "rankNext" && badOrder { return Reply(value: [["index": 0], ["index": 0]]) }
        if let planner {
            let value = planner.objectForKeyedSubscript(name)!.call(withArguments: args)!
            precondition(planner.exception == nil, name)
            return Reply(value: value.toObject()!)
        }
        switch name {
        case "rankNext":
            let rows = (args[0] as! [String: Any])["candidates"] as! [[String: Any]]
            return Reply(value: rows.indices.map { ["index": $0] })
        case "artistList": return Reply(value: [(args[0] as! String).lowercased()])
        case "keyRelation": return Reply(value: ["score": 0.2])
        case "auditionReason":
            let bpm = args[2] as! Double
            return Reply(value: bpm < 130 ? "Slower by 3%" : bpm == 130 ? "" : "Keys too far apart for a long layer")
        default: fatalError(name)
        }
    }
    func note(_ s: String) {}
    func setDeckState(_ deck: Int, _ state: String) {}
    func checkLive(_ d: Int) async throws { precondition(d == flowState.live && decks[d].playing) }
    func refresh() {}
    func seconds(since start: Double) -> Double { ContinuousClock.now - start }
    func barPeriod(_ d: Int) -> Double { 2 }
    func runway(_ d: Int) -> Double { 180 - seconds(since: started) }
    func ownsPair() -> Bool { flowState.hasControl }
    func pairUnreadable() throws -> Bool { false }
    var refusedSongs = RefusedSongs()
    var glideDeck: Int?, tempoState = (gliding: Int?.none, other: 0), glideGoal: Double?
    func refusedLast(_ rows: [TrackRow]) -> [TrackRow] {
        rows.filter { !refusedSongs.contains("\($0.index)") } + rows.filter { refusedSongs.contains("\($0.index)") }
    }
    func faderToward(_ deck: Int) -> Double? { masked ? (deck == (flowState.live ?? 0) ? 1 : 0) : 0.5 }
    func tryLoad(_ track: TrackRow, on deck: Int) async throws -> Bool {
        precondition(deck != flowState.live && masked && !decks[deck].playing)
        loads.append(track.index)
        precondition(loads.count <= 13)
        flowState.loadedTitles[deck] = nil
        guard let r = try measure(track.index, loads.count) else { return false }
        decks[deck] = r
        try afterLoad(self, track.index)
        flowState.loadedTitles[deck] = normalized(r.title)
        return true
    }
    func mapForSet(_ deck: Int, budget: Double) async throws {
        precondition(budget > 0 && deck != flowState.live && masked && !decks[deck].playing)
        try mapping(self, deck)
        mapped.append(decks[deck].title)
        maps[deck] = [1]
    }
    func choose(_ n: Int, preload: Bool = false) async throws -> Int? {
        if preload {
            decks.swapAt(0, 1)
            flowState.live = 0
            used.insert(1)
        }
        let live = flowState.live!
        let result = try await loadNext(on: 1 - live, against: live, rows: (1...n).map(row),
                                        used: &used, progress: 0.5, preloaded: preload ? row(1) : nil)
        precondition(mapped == (result.map { [$0.title] } ?? []))
        if let result { precondition(used.contains(result.index)) }
        return result?.index
    }
}

func replay() async throws {
    // On the 2 → 1 return, the last library row is unavailable or unsafe under SYNC.
    for streamFailure in [true, false] {
        let e = Engine()
        e.measure = { i, _ in
            if i == 1 { return reading(i) }
            if streamFailure { return nil }
            var r = reading(i, 65)
            r.tempo = 130
            return r
        }
        let result = try await e.choose(2)
        precondition(result == 1 && e.loads == [1, 2, 1])
    }
    // A fresh measurement must override the stored safe reading, even on the last try.
    for fault in ["native", "tempo", "artist", "recent", "duration", "slow", "unknown", "failed"] {
        let e = Engine()
        e.measure = { i, attempt in
            if attempt == 1 { return reading(i) }
            if i == 2 { return nil }
            var r = reading(i)
            switch fault {
            case "native": r.bpm = 65
            case "tempo": r.tempo = 160
            case "artist": r.artist = row(0).artist
            case "recent": r.artist = "Recent"
            case "duration": r.remaining = 60
            case "slow": r = reading(i, 126)
            case "unknown": r.bpm = nil
            default: return nil
            }
            return r
        }
        let result = try await e.choose(2)
        precondition(result == nil && e.loads == [1, 2, 1], fault)
    }
    for fault in ["title", "playing", "unknown"] {
        let e = Engine()
        e.measure = { i, attempt in
            if attempt == 1 { return reading(i) }
            if i == 2 { return nil }
            var r = reading(i)
            if fault == "title" { r.title = "Operator" }
            if fault == "playing" { r.playing = true }
            if fault == "unknown" { r.playKnown = false }
            return r
        }
        do { _ = try await e.choose(2); fatalError(fault) }
        catch is BridgeIssue { precondition(!e.flowState.hasControl && e.mapped.isEmpty) }
    }
    for fault in ["none", "mask", "seek", "title"] {
        let e = Engine()
        e.decks[0] = reading(1, 130)
        if fault == "mask" { e.masked = false }
        if fault == "seek" { e.decks[0].elapsed = 4 }
        if fault == "title" { e.decks[0].title = "Operator" }
        do {
            let result = try await e.choose(2, preload: true)
            precondition(fault == "none" && result == 1)
        } catch is BridgeIssue {
            precondition(fault != "none" && !e.flowState.hasControl && e.mapped.isEmpty)
        }
        precondition(e.loads.isEmpty)
    }
    // The already-used preload may still be the only valid reserve.
    let parked = Engine()
    parked.decks[0] = reading(1)
    parked.measure = { i, _ in i == 1 ? reading(i) : nil }
    let recovered = try await parked.choose(2, preload: true)
    precondition(recovered == 1 && parked.loads == [2, 1])

    let closest = Engine()
    closest.measure = { i, _ in reading(i, [0, 134, 131, 135][i]) }
    let best = try await closest.choose(3)
    precondition(best == 2 && closest.loads == [1, 2, 3, 2])

    let preferred = Engine()
    preferred.measure = { i, _ in reading(i, i == 2 ? 130 : 132) }
    let winner = try await preferred.choose(2)
    precondition(winner == 2 && preferred.loads == [1, 2])

    let bounded = Engine()
    bounded.measure = { i, attempt in attempt == 1 ? reading(i) : nil }
    let exhausted = try await bounded.choose(50)
    precondition(exhausted == nil && bounded.loads.filter { $0 == 1 }.count == 2)
    precondition(Set(bounded.loads).count == 12 && bounded.loads.count == 13)
}
// A song that can't be parked or mapped is left out and the set goes on, as
// long as Relay still has control of a quiet deck with its own song.
func skips() async throws {
    let trouble = BridgeIssue("Can't confirm deck 1 parked at the start.")
    for stage in ["load", "map"] {
        let e = Engine()
        e.measure = { i, _ in reading(i, 130) }
        let fail: (Engine, Int) throws -> Void = { e, _ in if e.loads.last == 1 { throw trouble } }
        if stage == "load" { e.afterLoad = fail } else { e.mapping = fail }
        let result = try await e.choose(3)
        precondition(result == 2 && e.loads == [1, 2] && e.used == [1, 2] && e.flowState.loadSkips == 1, stage)
        precondition(e.flowState.pendingStream == 0 && e.flowState.hasControl, stage)
    }
    for (name, change) in [
        ("still playing", { $0.decks[0].playing = true }), ("unreadable", { $0.decks[0].playKnown = false }),
        ("heard", { $0.masked = false }), ("another song", { $0.decks[0].title = "Operator" }),
        ("control lost", { $0.flowState.hasControl = false }), ("Release", { $0.link?.cancelled = true })
    ] as [(String, (Engine) -> Void)] {
        let e = Engine()
        e.measure = { i, _ in reading(i, 130) }
        e.afterLoad = { e, _ in change(e); throw trouble }
        do { _ = try await e.choose(3); fatalError(name) }
        catch let issue as BridgeIssue { precondition(issue.message == trouble.message && e.loads == [1], name) }
    }
    // Cancelling is never an error to work around.
    let cancelled = Engine()
    cancelled.measure = { _, _ in throw CancellationError() }
    do { _ = try await cancelled.choose(3); fatalError("cancelled") }
    catch is CancellationError { precondition(cancelled.loads == [1]) }
    // Something is wrong with djay, not with a song: stop after five.
    let broken = Engine()
    broken.measure = { i, _ in reading(i, 130) }
    broken.afterLoad = { _, _ in throw trouble }
    do { _ = try await broken.choose(12); fatalError("broken") }
    catch is BridgeIssue { precondition(broken.loads == [1, 2, 3, 4, 5] && broken.flowState.hasControl) }
}
func realPlanner() throws -> JSContext {
    let js = JSContext()!
    let dir = "Mac/techniques"
    let sources = try FileManager.default.contentsOfDirectory(atPath: dir).filter {
        $0.hasSuffix(".js") && $0 != "index.js"
    }.sorted().map { dir + "/" + $0 }
    for file in sources + ["Mac/Planner.js"] {
        js.evaluateScript(try String(contentsOfFile: file, encoding: .utf8))
        precondition(js.exception == nil, file)
    }
    return js
}
// The opener's real tempo is checked while it is still silent.
func openings() async throws {
    let js = try realPlanner()
    // (listed tempos, measured tempo of song 1, stream works, seconds gone) → loads
    let lane: [Double] = [0, 0, 126, 127, 128, 129]
    let cases: [(String, [Double], Double?, Bool, Double, [Int])] = [
        ("isolated 174", lane, 174, true, 0, [1, 2]),
        ("unmeasured", lane, nil, true, 0, [1, 2]),
        ("connected", lane, 127, true, 0, [1]),
        ("replacement won't load", lane, 174, false, 0, [1, 2, 3]),
        ("no time left", lane, 174, true, 9.5, [1]),
        ("nothing better", [0, 0, 100, 120, 140, 160], 174, true, 0, [1]),
        ("only slower ones left", [0, 0, 128, 128.5, 129, 129.5], 135, true, 0, [1, 2])
    ]
    for (name, bpms, measured, streams, gone, expected) in cases {
        let e = Engine()
        e.planner = js
        e.flowState.live = nil
        e.decks[1].playing = false
        ContinuousClock.now = e.started + gone
        let rows = (1...5).map { i -> TrackRow in
            TrackRow(row: i, index: i, title: "Track \(i)", artist: "Artist \(i)", bpm: bpms[i], key: "", seconds: 0, genre: "")
        }
        e.measure = { i, _ in i == 1 ? reading(1, measured) : i == 2 && !streams ? nil : reading(i, bpms[i]) }
        var used = Set<Int>()
        let track = try await e.loadOpening(rows, from: rows, used: &used)
        precondition(e.loads == expected && track.index == expected.last, "\(name): \(e.loads)")
        precondition(ContinuousClock.now - e.started < gone + 1.7, "\(name) waited too long")
    }
}
// Reproduce the early exits with actual JavaScriptCore song scoring and
// the production Swift prefilter. Only djay/time are simulated.
func playlistSearch() async throws {
    let js = try realPlanner()
    func song(_ i: Int, _ artist: String, bpm: Double = 0) -> TrackRow {
        TrackRow(row: i, index: i, title: "Track \(i)", artist: artist, bpm: bpm, key: "8A", seconds: 240, genre: "")
    }
    for variant in ["album", "collaboration", "distinct", "unknown", "bad ranking", "changed", "isolated", "duplicate"] {
        let e = Engine()
        e.planner = js
        e.badOrder = variant == "bad ranking"
        e.decks[1].artist = "Artist Zero feat. Guest"
        e.decks[1].remaining = 233
        e.recentArtists = [e.artistsOf(e.decks[1].artist)]
        e.flowState.playedTitles = [e.normalized(row(0).title)]
        var rows = [song(0, e.decks[1].artist, bpm: 130)]
        for i in 1...23 {
            var credit = variant == "collaboration" ? "Performer \(i) feat. Guest" : "Artist Zero"
            if variant == "distinct" && i == 23 { credit = "Other Performer" }
            if variant == "unknown" { credit = "Unknown Artist" }
            let item = song(i, credit, bpm: variant == "isolated" ? 174 : 0)
            rows.append(item)
            if variant == "duplicate" { e.flowState.playedTitles.insert(e.normalized(item.title)) }
        }
        e.measure = { i, _ in
            var result = reading(i, 131)
            result.artist = variant == "changed" ? "Artist Zero feat. New Guest" : rows[i].artist
            return result
        }
        var used: Set<Int> = [0]
        let selected = try await e.loadNext(on: 0, against: 1, rows: rows, used: &used, progress: 0.1)
        switch variant {
        case "isolated":
            precondition(selected == nil && e.loads.isEmpty && e.flowState.search.scan["outsideTempo"] == 23)
            precondition(e.flowState.search.failure.contains("130 BPM"))
        case "duplicate": precondition(selected == nil && e.loads.isEmpty)
        case "changed": precondition(selected == nil && e.flowState.search.rejected["artistChanged"] == 12)
        case "distinct":
            precondition(e.loads == [23] && selected?.index == 23 && e.flowState.search.sharedIndex == nil)
        default:
            precondition(selected != nil && e.loads.count == 1 && selected!.index > 0, variant)
            if variant != "unknown" {
                precondition(e.flowState.search.sharedIndex == selected!.index && e.flowState.search.scan["shared"] == 23)
            }
            if variant == "bad ranking" { precondition(e.flowState.search.rejected["invalidRanking"] == 1) }
        }
        let record = try JSONSerialization.data(withJSONObject: e.flowState.search.record)
        let text = String(decoding: record, as: UTF8.self)
        precondition(!text.contains("Guest") && !text.contains("Track ") && !text.contains("Zero"))
    }
    // Preloading can happen before the first Play. Reuse that exact
    // verified row after Play instead of issuing a second load.
    let e = Engine()
    e.planner = js
    e.decks.swapAt(0, 1)
    e.decks[0].playing = false
    e.flowState.live = nil
    e.decks[0].artist = "Shared"
    e.flowState.playedTitles = ["track 0"]
    e.recentArtists = [["shared"]]
    let rows = [song(0, "Shared"), song(1, "Shared")]
    e.measure = { i, _ in var r = reading(i, 131); r.artist = "Shared"; return r }
    var used: Set<Int> = [0]
    let ready = try await e.pausedCandidate(rows, used: &used, limit: 1, deadline: e.started + 10, progress: 0.05)
    precondition(ready?.index == 1)
    e.flowState.live = 0
    e.decks[0].playing = true
    let chosen = try await e.loadNext(on: 1, against: 0, rows: rows, used: &used, progress: 0.05, preloaded: ready)
    precondition(chosen?.index == 1 && e.loads == [1] && e.flowState.search.sharedIndex == 1)
}
try await playlistSearch()
try await replay()
try await skips()
try await openings()
// One or two ignored tempo keys are no reason to drop a mix. More are.
precondition(FlowPolicy.missedPresses(shown: 0.010, sent: 0.0108, bpm: 128) && FlowPolicy.missedPresses(shown: -0.021, sent: -0.0194, bpm: 128))
precondition(!FlowPolicy.missedPresses(shown: 0.010, sent: 0.0135, bpm: 128) && !FlowPolicy.missedPresses(shown: 0.01, sent: 0.01, bpm: nil))
// A dry playlist brings back the songs played longest ago, never a recent one.
do {
    func again(_ played: String, _ blocked: String? = nil, sparing: Int = 3) -> String {
        FlowPolicy.encores(played: played.map(String.init), blocked: Set((blocked ?? played).map(String.init)), sparing: sparing).joined()
    }
    // Only two or three songs share this tempo: they take turns. The one playing never repeats.
    precondition(again("abc", sparing: 2) == "a" && again("ab", sparing: 1) == "a" && again("a", sparing: 1) == "" && again("ab", sparing: 0) == "a")
    precondition(again("abc") == "" && again("abcd") == "a" && again("abcdefgh") == "abcd")
    precondition(again("abcdea") == "bc")               // a came back already and is recent
    precondition(again("abcdeabc") == "de")
    precondition(again("abcdefg", "defg") == "d")       // a to c were freed before and not played since
}
// Waiting for the tempo helps only while it is on its way home, and only if a
// new song would fit then.
do {
    let e = Engine()
    e.decks[1].bpm = 134; e.decks[1].tempo = 129.6
    e.analysed = [1: (140, "")]
    precondition(!e.opensLane(1, rows: [row(1)], used: [], progress: 0.5))            // not gliding
    e.glideDeck = 1
    precondition(!e.opensLane(1, rows: [row(1)], used: [], progress: 0.5))           // no ride to wait for
    e.glideGoal = 0
    precondition(e.opensLane(1, rows: [row(1)], used: [], progress: 0.5) && !e.opensLane(1, rows: [row(1)], used: [1], progress: 0.5))
    e.analysed = [1: (150, "")]
    precondition(!e.opensLane(1, rows: [row(1)], used: [], progress: 0.5))
    e.analysed = [1: (130, "")]
    precondition(!e.opensLane(1, rows: [row(1)], used: [], progress: 0.5))            // fits already
    // Slower than the ridden-up tempo, but not than the song's own.
    e.decks[1].bpm = 126; e.decks[1].tempo = 131
    e.analysed = [1: (128, "")]
    let left = try e.ranked([row(1)], against: 1, used: [], progress: 0.5)
    precondition(left.isEmpty && e.flowState.search.scan["slower"] == 1)
    precondition(!e.opensLane(1, rows: [row(1)], used: [], progress: 0.5))           // the stand-in planner's floor is 130
}
// A song that is known to be slower isn't loaded just to be turned down.
do {
    let e = Engine()
    for i in 1...5 { e.analysed[i] = (i == 4 ? 132 : 126, "") }
    e.measure = { i, _ in reading(i, i == 4 ? 132 : 126) }
    let picked = try await e.choose(5)
    precondition(picked == 4 && e.loads == [4], "\(e.loads)")
    precondition(e.flowState.search.scan["slower"] == 4)
}
// Set 26: the ride went up, away from every song. Waiting for that is useless.
do {
    let e = Engine()
    e.planner = try realPlanner()
    e.options.style = "techno"
    e.decks[1].bpm = 134; e.decks[1].tempo = 137
    e.analysed = [1: (134, "")]
    e.glideDeck = 1; e.glideGoal = 0.04
    precondition(!e.opensLane(1, rows: [row(1)], used: [], progress: 0.5))
    e.glideGoal = 0
    precondition(e.opensLane(1, rows: [row(1)], used: [], progress: 0.5))
    // Nothing else is left: the closest song within 5 % plays at this tempo.
    e.decks[1].tempo = 139.4
    for (i, bpm) in [(1, 133.0), (2, 134.0), (3, 70.0), (4, 131.0)] { e.analysed[i] = (bpm, "") }
    e.measure = { i, _ in reading(i, e.analysed[i]!.bpm) }
    let none = try await e.choose(4)
    precondition(none == nil && e.loads.isEmpty)
    e.flowState.search.lastResort = true
    let last = try await e.choose(4)
    precondition(last == 2 && e.loads == [2] && e.flowState.search.record["lastResort"] as? Bool == true)
}
for (reason, change, last, banned) in [("Slower by 4.0%", -0.04, true, false), ("Slower by 4.0%", -0.04, false, true),
                                       ("Slower by 5.4%", -0.054, true, true), ("Half-time song", -0.5, true, true),
                                       ("Outside the tempo lane", -0.03, true, true), ("", 0.01, false, false)] {
    precondition(FlowPolicy.bansTempo(reason, change: change, lastResort: last) == banned, reason)
}
// The planner hears which tempos could still follow: new songs, and the ones
// that may come again. Never the last three.
do {
    let e = Engine()
    let rows = (1...8).map(row)
    for i in 1...7 { e.analysed[i] = (Double(120 + i), "") }          // 8 is unknown
    let tempos = e.tempos(of: rows, used: [1, 2, 3, 4, 5, 6], played: (1...5).map(row))      // djay refused 6
    precondition(tempos == ["fresh": [127], "again": [121, 122]], "\(tempos)")
}
// Songs that djay refused lately are tried last, not dropped.
do {
    let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("relay-refused-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let now = Date(), day = 86400.0
    var songs = RefusedSongs()
    precondition(songs.record("old", refused: true, now: now - 15 * day) && songs.record("new", refused: true, now: now - 13 * day))
    precondition(songs.record("back", refused: true, now: now) && songs.record("back", refused: false) && !songs.record("fine", refused: false))
    songs.save(to: file)
    let kept = RefusedSongs.load(from: file, now: now)
    precondition(kept.contains("new") && !kept.contains("old") && !kept.contains("back") && !kept.contains("fine"))
    precondition(RefusedSongs.load(from: file.appendingPathExtension("missing")).seen.isEmpty)
    let e = Engine()
    let before = try e.ranked((1...6).map(row), against: 1, used: [1], progress: 0.5).map(\.index)
    _ = e.refusedSongs.record("\(before[0])", refused: true)
    let after = try e.ranked((1...6).map(row), against: 1, used: [1], progress: 0.5).map(\.index)
    precondition(after == Array(before.dropFirst()) + [before[0]], "\(before) \(after)")
}
print("Audition replay passed")
