// Feed deterministic planner replies and fresh deck readings to production ranked and loadNext.
struct ContinuousClock {
    typealias Instant = Double
    static var now = 0.0
}
struct Link {
    func wait(_ seconds: Double) async throws { ContinuousClock.now += seconds }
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
        var hasControl = true
        var live: Int? = 1
        var playedTitles = Set<String>()
        var setStartBpm: Double?
    }
    struct Evidence { var extra = [String: Double]() }
    var evidence: Evidence?
    var flowState = State()
    var recentArtists = [["recent"]], favoriteArtists = [String]()
    var options = (style: "mainstage", shape: "lift")
    var analysed = [Int: (bpm: Double, key: String)]()
    var decks = [DeckReading(), reading(0, 130)]
    var maps = [[Int](), [Int]()]
    let link: Link? = Link()
    let started = ContinuousClock.now
    var loads = [Int](), mapped = [String]()
    var masked = true
    var measure: (Int, Int) throws -> DeckReading? = { i, _ in reading(i) }
    var used = Set<Int>()

    init() { decks[1].playing = true }
    func sameLane(_ a: Double?, _ b: Double?) -> Bool { FlowPolicy.inLane(a ?? 0, b ?? 0) }
    func learn(_ t: TrackRow, _ bpm: Double, _ key: String) { analysed[t.index] = (bpm, key) }
    func call(_ name: String, _ args: [Any]) throws -> Reply {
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
    func checkLive(_ d: Int) async throws { precondition(d == flowState.live && decks[d].playing) }
    func refresh() {}
    func seconds(since start: Double) -> Double { ContinuousClock.now - start }
    func barPeriod(_ d: Int) -> Double { 2 }
    func runway(_ d: Int) -> Double { 180 - seconds(since: started) }
    func ownsPair() -> Bool { flowState.hasControl }
    func faderToward(_ deck: Int) -> Double? { masked ? 0 : 0.5 }
    func tryLoad(_ track: TrackRow, on deck: Int) async throws -> Bool {
        precondition(deck != flowState.live && masked && !decks[deck].playing)
        loads.append(track.index)
        precondition(loads.count <= 13)
        guard let r = try measure(track.index, loads.count) else { return false }
        decks[deck] = r
        return true
    }
    func mapForSet(_ deck: Int, budget: Double) async throws {
        precondition(budget > 0 && deck != flowState.live && masked && !decks[deck].playing)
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
// The opener's real tempo is checked while it is still silent.
func openings() async throws {
    // (listed tempos, measured tempo of song 1, stream works, seconds gone) → loads
    let lane: [Double] = [0, 0, 126, 127, 128, 129]
    let cases: [(String, [Double], Double?, Bool, Double, [Int])] = [
        ("isolated 174", lane, 174, true, 0, [1, 2]),
        ("unmeasured", lane, nil, true, 0, [1, 2]),
        ("connected", lane, 127, true, 0, [1]),
        ("replacement won't load", lane, 174, false, 0, [1, 2, 3]),
        ("no time left", lane, 174, true, 9.5, [1]),
        ("nothing better", [0, 0, 100, 120, 140, 160], 174, true, 0, [1])
    ]
    for (name, bpms, measured, streams, gone, expected) in cases {
        let e = Engine()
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
try await replay()
try await openings()
print("Audition replay passed")
