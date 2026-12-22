// Production Swift types and the bundled JavaScriptCore planner.
// Deliberately never connect a bridge, start an engine or send input.
import Foundation
import JavaScriptCore

@main
@MainActor
enum RuntimeRunner {
    static func main() throws {
        try verifyParsers()
        try verifyDecisions()
        try verifyBridge()
        print("Runtime checks passed · deck data, recovery, tempo, resources and evidence")
    }

    static func verifyParsers() throws {
        for invalid in ["", "--:--", "1:", "1::2", "-0:61", "NaN:2", "1:inf", "1:-02", "0:60:01"] {
            precondition(Parse.clock(invalid) == nil, invalid)
        }
        precondition(Parse.clock("−03:42")?.seconds == 222 && Parse.clock("-03:42")!.remaining)
        precondition(Parse.clock("1:02:03")?.seconds == 3723 && !Parse.clock("1:02:03")!.remaining)
        precondition(Parse.percent("−0,7%").map { abs($0 + 0.007) < 1e-8 } == true)
        precondition(Parse.percent("NaN%") == nil && Parse.percent("45") == nil && Parse.percent("--%") == nil)
        precondition(Parse.bpm("122,5 BPM") == 122.5 && Parse.bpm("-- BPM") == nil)
        precondition(Parse.beats("1/16 Beat") == 0.0625 && Parse.beats("64 Beats") == 64)
        precondition(Parse.beats("1/0 Beat") == nil && Parse.beats("1//2 Beat") == nil)
        for (value,want) in ["D flat":"Db", "f sharp minor":"F#m", "E♭ major":"Eb", "A minor":"Am",
                             "Bb major":"Bb", "A maj":"A", "c♯m":"C#m", "11a":"11A", "--":"", "active":""] {
            precondition(Parse.key(value) == want, "key \(value)")
        }
        for bad: [String:Any] in [
            ["beat": Double.infinity, "deck": "in", "do": "play"],
            ["beat": 0, "deck": "unknown", "do":"pause"],
            ["beat": 0, "deck":"out", "do":"loop.half", "arg":Double.nan],
            ["beat": 0, "deck":"mix", "do":"lane.ramp", "arg":["to": Double.infinity]],
            ["beat": 0, "deck":"mix", "do":".", "arg":0],
            ["beat": 0, "deck":"mix", "do":"xf.slam", "lead": Double.infinity]
        ] { precondition(MoveStep(bad) == nil) }
    }

    static func verifyDecisions() throws {
        for out in 0...1 {
            for position in 0...100 {
                let p = Double(position) / 100
                func keep(_ playing: [Bool?] = [true,true], _ time: [Double?] = [48,35],
                          _ volume: [Double?] = [0.8,0.75], _ started: Bool = true, _ paused: Bool = false) -> Int? {
                    HandoffRecovery.destination(out: out, playing: playing, remaining: time, volume: volume, fader: p,
                                                startedIncoming: started, pauseConfirmed: paused)
                }
                precondition(keep() == (position == 50 ? out : position > 50 ? 1 : 0))
                for states: [Bool?] in [[nil,true],[true,nil],[false,true],[true,false],[false,false]] {
                    precondition(keep(states) == nil)
                }
                precondition(keep([true,true], [1,2]) == nil)
                precondition(keep([true,true], [12,34], [0,0]) == nil)
                precondition(keep([true,true], [12,34], [1,1], false) == nil)
                precondition(keep([true,true], [12,34], [1,1], true, true) == nil)
                if position == 100 { precondition(keep([true,true],[47,1]) == nil) }
                if position == 0 { precondition(keep([true,true],[1,47]) == nil) }
            }
        }
        for current in stride(from: 60.0, through: 220, by: 1.0) {
            for change in -61...61 {
                let next = current * (1 + Double(change) * 0.001)
                var a = DeckReading(), b = DeckReading()
                a.bpm = current; a.tempo = current; a.pitch = 0
                b.bpm = next; b.tempo = current; b.pitch = 0
                let inside = (-59...60).contains(change)
                precondition(FlowPolicy.inLane(current,next) == inside && TempoState.inLane(current,next) == inside)
                let meet = try? TempoState.meeting(a,b)
                precondition((meet != nil) == inside)
                if let (x,y) = meet {
                    precondition(abs(x) <= 0.06001 && abs(y) <= 0.06001)
                    precondition(abs(current * (1+x) - next * (1+y)) < max(0.2, 0.0015 * current))
                }
            }
        }
    }

    static func verifyBridge() throws {
        let engine = Engine()
        let js = try engine.loadPlanner()
        engine.js = js
        precondition(engine.link == nil && engine.djay == nil)
        let same = AnalysisCache.id(title: "Home", artist: "A")
        precondition(same == AnalysisCache.id(title: " HOME ", artist: "a"))
        precondition(same != AnalysisCache.id(title: "Home", artist: "B"))
        engine.flowState.observeDeck = 0
        engine.flowState.loadedTitles[0] = "test"
        var r = DeckReading(title: "Test", bpm: 128, sectionBars: 8, playing: true, playKnown: true)
        engine.observeLiveSection(0, reading: r)
        precondition(engine.maps[0] == [SongSection(name: "Phrase", bars: 8)])
        precondition(engine.grids[0]?.provisional == true)
        r.sectionBars = 7
        r.section = "Intro"
        engine.observeLiveSection(0, reading: r)
        precondition(engine.maps[0] == [SongSection(name: "Intro", bars: 8)])
        r.section = ""
        r.sectionBars = 6
        engine.observeLiveSection(0, reading: r)
        precondition(engine.maps[0].count == 1)
        // djay redraws the name and the count separately. One odd reading
        // changes nothing; two that agree do.
        r.sectionBars = 16
        engine.observeLiveSection(0, reading: r)
        precondition(engine.maps[0].count == 1)
        engine.observeLiveSection(0, reading: r)
        precondition(engine.maps[0].count == 2 && engine.maps[0].last?.bars == 16)
        // Scanned before djay's labels: a plain phrase takes the live label.
        engine.maps[0] = [SongSection(name: "Intro", bars: 8), SongSection(name: "Phrase", bars: 16)]
        engine.flowState.observedIndex = 0
        engine.flowState.lastBars = 1
        r.section = "Drop"
        r.sectionBars = 16
        engine.observeLiveSection(0, reading: r)
        precondition(engine.flowState.observedIndex == 0)
        engine.observeLiveSection(0, reading: r)
        precondition(engine.flowState.observedIndex == 1)
        precondition(engine.maps[0] == [SongSection(name: "Intro", bars: 8), SongSection(name: "Drop", bars: 16)])
        engine.options.minutes = 12
        engine.flowState.musicDeadline = .now.advanced(by: .seconds(540))
        let quarter = engine.setProgress(1)["progress"] as? Double ?? -1
        precondition((0.249...0.251).contains(quarter))
        let names = js.evaluateScript("Object.keys(globalThis.RelayTechniques)")?.toArray() as? [String] ?? []
        for module in ["tempo", "structure", "eq", "crossfader", "evidence"] {
            precondition(names.contains(module), "Missing \(module) from \(names)")
        }
        // A move is refused without a verified tempo lane, so give it one.
        let lane: [String: Any] = ["bpm": 128, "nextBpm": 128, "nativeBpm": 128, "nextNativeBpm": 128]
        let raw = try engine.call("moveSteps", ["blend", ["eq":true,"sync":true,"step":true], lane]).toDictionary()
        let steps = try engine.decodeMoveSteps(raw?["steps"])
        precondition(steps.contains { $0.action == "play" } && steps.contains { $0.action == "pause" })
        var e = CheckEvidence(kind:"startup", style:"mainstage")
        e.completed = true; e.finalPaused = true
        e.extra = ["lanes":["failed":0],"background":true,"hiddenWindow":true,
                   "openingSectionCounts":[2,5],"bothDecksReadySeconds":19.0,"timeToMusicSeconds":9.0]
        e.loads = (1...2).map { LoadSample(deck:$0, titleMatched:true, autoPlayed:false, paused:true, atStart:true,
                                         capturedSeconds:Double($0*6)) }
        e.clocks = [ClockSample(live:1, before:[121,-1], after:[120,-1], playing:[true,false], moving:[true,false], capturedSeconds:11),
                    ClockSample(live:0, before:[110,126], after:[110,126], playing:[false,false], moving:[false,false], capturedSeconds:21)]
        precondition(JSONSerialization.isValidJSONObject(e.json))
        precondition(e.verdict(js) == "PASS", String(describing: js.exception))
        e.extra["timeToMusicSeconds"] = 23.1
        precondition(e.verdict(js) == "INCONCLUSIVE")
        e.failure = "released"
        precondition(e.verdict(js) == "FAILED")
        precondition(engine.link == nil && engine.djay == nil)
        // The only alert Relay may close, exactly as djay 6.0.2 showed it live.
        typealias N = LoadAlert.Node
        func alert(_ nodes: [N], role: String = "AXWindow", subrole: String = "AXDialog", modal: Bool = true) -> Bool {
            LoadAlert.matches(role: role, subrole: subrole, modal: modal, attached: false, nodes: nodes)
        }
        // Set 20: the same alert, as a sheet on djay's main window.
        func sheet(_ nodes: [N], attached: Bool = true, subrole: String = "") -> Bool {
            LoadAlert.matches(role: "AXSheet", subrole: subrole, modal: false, attached: attached, nodes: nodes)
        }
        let icon = N(role: "AXImage", text: "djay Pro alert"), title = N(role: "AXStaticText", text: "Could not load track")
        let detail = N(role: "AXStaticText", text: "Access to file is temporarily not available. Error Code: -1005")
        let ok = N(role: "AXButton", text: "OK")
        precondition(alert([icon, title, detail, ok]) && alert([title, ok]))
        precondition(alert([N(role: "AXButton", subrole: "AXCloseButton", text: ""), icon, title, detail, ok]))
        let wrong: [[N]] = [
            [], [title], [icon, detail, ok], [detail, title, ok], [title, detail, detail, ok],
            [title, ok, ok], [title, ok, N(role: "AXButton", text: "Cancel")], [title, N(role: "AXButton", text: "Try Again")],
            [title, ok, N(role: "AXButton", text: "")], [title, ok, N(role: "AXTextField", text: "")],
            [title, ok, N(role: "AXCheckBox", text: "Don't show again")], [title, ok, N(role: "AXLink", text: "Subscribe")],
            [N(role: "AXStaticText", text: "Could not load track."), ok], [N(role: "AXStaticText", text: "Start Free Trial"), ok]]
        for nodes in wrong { precondition(!alert(nodes) && !sheet(nodes)) }
        precondition(sheet([title, detail, ok]) && !sheet([title, detail, ok], attached: false) && !sheet([title, ok], subrole: "AXDialog"))
        precondition(!LoadAlert.matches(role: "AXPopover", subrole: "", modal: true, attached: true, nodes: [title, ok]))
        precondition(!alert([title, ok], modal: false) && !alert([title, ok], role: "AXSheet"))
        precondition(!alert([title, ok], subrole: "AXStandardWindow") && !alert([title, ok], subrole: "AXSystemDialog"))
        // A tempo ride that had to wait goes on at its own rate. Without the
        // hold it would make up for the lost time at once.
        for held in [true, false] {
            let zero = ContinuousClock.now
            var ride = Ramp(lane: .tempo(0), from: 0, to: 0.02, start: zero, seconds: 40, curve: .linear, sent: 0, lastSend: nil, lastRead: zero)
            func run(_ range: Range<Int>) -> Int {
                var keys = 0
                for tick in range {
                    let now = zero.advanced(by: .milliseconds(tick * 20)), sent = ride.sent
                    _ = try? ride.advance(at: now, quantum: 0.0008, learn: false, gap: 0.04, sentAt: { now }, read: { sent }, send: { _ in keys += 1 })
                }
                return keys
            }
            precondition(run(0..<500) > 3)                  // 10 s of the ride
            if held { ride.hold(for: 15) }                  // then 15 s without djay
            let burst = run(1250..<1300)                    // the first second back
            precondition(held ? burst <= 2 : burst > 5, "\(held) \(burst)")
        }
        precondition(WindowUnavailable(inUse: true).localizedDescription.contains("search field"))
        precondition(!WindowUnavailable().inUse && WindowUnavailable().localizedDescription.contains("dialog"))
        // Song accents: every four bars in the loud styles, a whole bar before
        // the ride's end, and now and then a full phrase for a bigger one.
        func line(_ current: Double, _ style: String, last: Double? = nil, bars: Double = 40, long: Bool = false) -> Double? {
            SoloState.line(current: current, origin: 16, period: 1.875, window: bars * 1.875, last: last, style: style, long: long)
        }
        precondition(line(16.5, "mainstage") == 20 && line(16.5, "mainstage", long: true) == 24)
        precondition(line(20.2, "mainstage", last: 20) == 24 && line(23, "techno", last: 20) == 28 && line(24.2, "festival", last: 24, long: true) == 32)
        precondition(line(20.2, "latin") == 24 && line(24.2, "edit", last: 24) == 32)
        precondition(line(22.5, "hypnotic", last: 16) == 32 && line(16.5, "hypnotic", last: 16) == nil)
        precondition(line(16.5, "mainstage", bars: 4.4) == nil && line(16.5, "mainstage", bars: 4.5) == 20)
        precondition(line(16.5, "native") == nil && line(.nan, "mainstage") == nil && line(16.5, "mainstage", bars: 0) == nil)
        precondition(SoloState.isHalf(20, origin: 16) && !SoloState.isHalf(24, origin: 16))
        precondition(SoloState.dropLine(current: 10, end: 16, period: 1.875, window: 7 * 1.875, last: nil) == 16)
        precondition(SoloState.dropLine(current: 10, end: 16, period: 1.875, window: 6.9 * 1.875, last: nil) == nil)
        // The bass is handed over `offset` bars after the entry starts.
        func entry(_ s: [(String, Int)], _ offset: Int) -> Int? {
            FlowPolicy.entry(s.map { SongSection(name: $0.0, bars: $0.1) }, offset: offset)
        }
        // Lands in a break: start 16 bars later, so it lands on the drop.
        precondition(entry([("Trim",1),("Intro",16),("Breakdown",16),("Drop",16)], 16) == 2)
        // A good, unknown or unmapped landing keeps the first section.
        precondition(entry([("Trim",1),("Intro",16),("Groove",16),("Drop",16)], 16) == 1)
        precondition(entry([("Intro",16),("Verse",16),("Drop",16)], 16) == 1)
        precondition(entry([("Intro",16),("Verse",48),("Drop",16)], 16) == 0)     // nothing stronger is near
        precondition(entry([("Intro",8),("Groove",8),("Verse",16),("Drop",16)], 16) == 0)
        precondition(entry([("Intro",8),("Intro",8)], 16) == 0)
        // No better start: too far on, off the 8-bar line, or too short a groove.
        precondition(entry([("Intro",16),("Breakdown",32),("Buildup",16),("Drop",16)], 16) == 0)
        precondition(entry([("Intro",12),("Breakdown",16),("Drop",16)], 12) == 0)
        precondition(entry([("Intro",16),("Breakdown",16),("Drop",4)], 16) == 0)
        precondition(entry([("Trim",1)], 16) == nil && entry([], 16) == nil)
        // Set 31: eight bars into a long intro the room heard almost nothing.
        precondition(entry([("Trim",1),("Intro",32),("Drop",16)], 8) == 2)
        precondition(entry([("Intro",16),("Verse",16),("Chorus",16)], 8) == 2)
        precondition(entry([("Intro",48),("Drop",16)], 8) == 0)      // too far to skip
        let m = [SongSection(name:"Intro",bars:16), SongSection(name:"Drop",bars:8), SongSection(name:"Trim",bars:1)]
        precondition(FlowPolicy.landing(m, entry:0, offset:15) == 0 && FlowPolicy.landing(m, entry:0, offset:16) == 1)
        precondition(FlowPolicy.landing(m, entry:0, offset:24) == nil && FlowPolicy.landing(m, entry:5, offset:0) == nil)
    }
}
