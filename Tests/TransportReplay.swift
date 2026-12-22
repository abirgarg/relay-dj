// Compiled with production sources by transport.test.js. Virtual time advances
// only during a wait. No hardware, application objects or real key events.
struct ContinuousClock {
    struct Instant: Comparable {
        var time: Duration
        static var now = Instant(time: .zero)
        static func < (a: Self, b: Self) -> Bool { a.time < b.time }
        static func - (a: Self, b: Self) -> Duration { a.time - b.time }
        func duration(to other: Self) -> Duration { other - self }
        func advanced(by d: Duration) -> Self { Instant(time: time + d) }
    }
    static var now: Instant { .now }
    @MainActor static weak var active: Engine?
    @MainActor func sleep(until wake: Instant, tolerance: Duration) async throws {
        let engine = Self.active!
        Instant.now = max(Instant.now, wake).advanced(by: engine.oversleep)
        engine.oversleep = .zero
        engine.advanceDecks()
    }
}

enum DjayKey: Equatable { case transition(Side), crossfade(Side), crossfadeStep(Side), tempo(Int, up: Bool) }
enum TempoState { static func live(_ r: DeckReading) -> Double? { r.tempo } }
struct CheckEvidence {
    static let token: String? = nil
    var assisted = false, extra = [String: Any]()
    func feature(_ name: String, _ d: Int, _ result: String) {}
    var clocks = [ClockSample](), handoffs = [HandoffSample](), loads = [LoadSample]()
}
struct Board {
    var crossfader: Double?, toKey: Double?
    var technique = "", detail = "", steps = [String](), stepIndex = -1, handoffs = 0
}

final class Engine: DeckOps {
    var flowState = FlowState()
    var movesState = MovesState()
    var started = ContinuousClock.now
    var lastPress: [ContinuousClock.Instant?] = [nil, nil]
    var grids: [BarGrid?] = [nil, nil]
    var loopsState = LoopsState(), loopEnds: Double?, notes = [String]()
    var ownedLoop = Set<Int>(), filterTouched = Set<Int>()
    var evidence: CheckEvidence? = CheckEvidence()
    var decks = [DeckReading(), DeckReading()]
    var maps: [[SongSection]] = [[], []]
    var structureState = (starts: [Int: [Double]](), unused: 0)
    var originalEQ = [[Double?]](repeating: [nil, nil, nil], count: 2)
    var mix = Board(), stepDisplay = [Int](), recentMoves = [String]()
    var faderPath = [[Double]](), slamSent: ContinuousClock.Instant?
    var crossfaderState = CrossfaderState(), automation = Automation(), holdUI = false
    let options = (style: "test", pauseAtEnd: false, userInitiatedSet: true)
    var djay: Engine? { self }
    var link: Engine? { self }
    var mixing: (() -> Bool)?, resumed: ((Double) -> Void)?
    var cancelled = false
    var automationActive: (() -> Bool)?
    var loadExpected: (() -> Bool)?
    var automationPulse: (() throws -> Void)?
    var lateness = TickHistogram(), activeLateness = TickHistogram(), idleLateness = TickHistogram()
    var pulses = PulseSchedule()
    var remaining: Double { 60 - time }

    var out: Int
    var into: Int { 1 - out }
    var fader: Double?
    var time: Double { seconds(since: started) }
    var toggles = [Int](), keys = [DjayKey]()
    var activeDelay = 0.15, pauseDelay = 0.05
    var nativeDuration = 3.0, nativeStopsSource = false
    var oversleep = Duration.zero
    var recovering = false, recoveryPause: Double?, tidied = [String]()
    var requested: Double?, pauseAt: Double?, arrowAt: Double?
    var frozen = false, elapsedMode = false, jammed = false
    var sourceStart = 0.0
    var unreadable = Set<Int>()
    var onRead: ((Int, inout DeckReading) -> Void)?
    var afterWait: ((Engine) -> Void)?
    var onRecovery: ((Engine) -> Void)?

    init(_ out: Int) {
        self.out = out
        fader = Double(out)
        flowState.live = out
        flowState.hasControl = true
        flowState.loadedTitles = ["a", "b"]
        ContinuousClock.active = self
        installPulse()
        for d in 0...1 {
            decks[d] = DeckReading(title: d == 0 ? "A" : "B", bpm: 120, remaining: 180, duration: 200,
                                   playing: d == out, playKnown: true, volume: 1)
        }
    }

    func read(_ d: Int) -> DeckReading {
        var r = decks[d]
        if unreadable.contains(d) { r.remaining = nil }
        onRead?(d, &r)
        return r
    }
    func deckName(_ key: String, _ d: Int) -> String { "\(key)\(d)" }
    func toggleState(_ key: String, _ d: Int) -> Bool? {
        if key == "Loop" { return decks[d].loopOn }
        precondition(key == "Play / Pause")
        return decks[d].playKnown ? decks[d].playing : nil
    }
    func value(_ name: String) -> String? {
        let d = name.last!.wholeNumberValue!
        switch name.dropLast() {
        case "Title": return decks[d].title
        case "Current Section": return decks[d].sectionBars.map(String.init)
        case "Line volume": return decks[d].volume.map { "\($0 * 100)%" }
        case "Time":
            guard !unreadable.contains(d), let remaining = decks[d].remaining else { return nil }
            let t = Int(elapsedMode ? 200 - remaining : remaining)
            return String(format: "%@%02d:%02d", elapsedMode ? "" : "-", t / 60, t % 60)
        default: fatalError("Unexpected read \(name)")
        }
    }
    func crossfader() -> Double? { fader }
    func press(_ name: String) throws {
        let d = name.last!.wholeNumberValue!
        precondition(name == deckName("Play / Pause", d))
        toggles.append(d)
        if recovering, d == into, decks[d].playing {
            precondition(recoveryPause == nil, "Duplicate Pause")
            recoveryPause = time
        } else if decks[d].playing {
            precondition(d == out && pauseAt == nil, "Unexpected or duplicate Pause")
            pauseAt = time
        } else {
            precondition(d == into && requested == nil, "Unexpected or duplicate Play")
            requested = time
        }
    }
    func press(_ key: DjayKey) throws {
        keys.append(key)
        switch key {
        case .tempo: fatalError()
        case .transition(let side):
            precondition(requested == nil, "Duplicate native start")
            precondition(side == (into == 1 ? .right : .left))
            requested = time
            arrowAt = time
        case .crossfade(let side):
            if !jammed { fader = Double(side.rawValue) / 2 }
        case .crossfadeStep(let side):
            if jammed { return }
            fader = min(1, max(0, fader! + (side == .right ? 0.02 : -0.02)))
            arrowAt = nil
        }
    }
    func advanceDecks() {
        precondition(time < 60, "Unbounded transport wait")
        if let requested, time - requested >= activeDelay {
            decks[into].playing = true
            let played = time - requested - activeDelay
            // An 8-bar loop at 120 BPM is 16 s. It repeats only while it is on.
            let jumps = loopEnds.map { floor(min(played, $0) / 16) * 16 } ?? 0
            if let loopEnds { decks[into].loopOn = played < loopEnds }
            if !frozen { decks[into].remaining = 180 - floor(played - jumps) }
        }
        if let arrowAt, !jammed {
            let p = min(1, (time - arrowAt) / nativeDuration)
            fader = into == 1 ? p : 1 - p
            if nativeStopsSource && p == 1 { decks[out].playing = false }
        }
        if let pauseAt, time - pauseAt >= pauseDelay { decks[out].playing = false }
        if let recoveryPause, time - recoveryPause >= pauseDelay { decks[into].playing = false; decks[into].remaining = 170 }
        if decks[out].playing { decks[out].remaining = 180 - floor(time - sourceStart) }
        afterWait?(self)
    }
    func recoveringWindow(_ body: () throws -> Void) async throws {
        onRecovery?(self)
        try body()
    }
    // No other namespaces or non-fader controls belong in this replay.
    func step(_ name: String, up: Bool) throws { fatalError() }
    func songFXValue(_ d: Int, slot: Int, parameter: SongFXParameter) -> Double? { fatalError() }
    func stepSongFX(_ d: Int, slot: Int, parameter: SongFXParameter, up: Bool) throws { fatalError() }
    func sendFaderStep(_ lane: Lane, up: Bool) throws { fatalError() }
    func performXFCurve(_ step: MoveStep, _ ctx: StepContext) async { fatalError() }
    func performEQ(_ step: MoveStep, _ ctx: StepContext) async throws { fatalError() }
    func performKnobs(_ step: MoveStep, _ ctx: StepContext) async throws { fatalError() }
    func performSongFX(_ step: MoveStep, _ ctx: StepContext) async throws { fatalError() }
    func songFXLaneLost(_ d: Int, slot: Int, _ error: Error) { fatalError() }
    // A held roll freezes djay's display of the old song. The test sets when.
    var rolling: ClosedRange<Double>?, rollsEnded = 0
    func rollHidesClock(_ d: Int) -> Bool { d == out && rolling?.contains(time) == true }
    func rollOff(_ d: Int) { rollsEnded += 1 }
    func settleRolls() throws {}
    func performPhrase(_ step: MoveStep, _ ctx: StepContext) async throws { fatalError() }
    func performStructure(_ step: MoveStep, _ ctx: StepContext) async throws { fatalError() }
    // The release finds the loop already off: same state loopOff leaves.
    func performLoops(_ step: MoveStep, _ ctx: StepContext) async throws {
        precondition(step.action == "loop.release" && loopEnds != nil && !decks[ctx.deck].loopOn)
        ownedLoop.remove(ctx.deck)
        loopsState.endedEarly.insert(ctx.deck)
    }
    func performTempo(_ step: MoveStep, _ ctx: StepContext) async throws { fatalError() }
    func performPads(_ step: MoveStep, _ ctx: StepContext) async throws { fatalError() }
    func performJog(_ step: MoveStep, _ ctx: StepContext) async throws { fatalError() }
    func performFaders(_ step: MoveStep, _ ctx: StepContext) async throws { fatalError() }
    func performLane(_ step: MoveStep, _ ctx: StepContext) async throws { fatalError() }

    // These plans use an explicit key time and already cued, matching tempos.
    func retireGlide() {}
    func quantizeReady() -> Bool { true }
    func validateTempoLane(from: Int) throws {}
    func prepareLoops(_ steps: [MoveStep], from: Int) async throws {}
    func finishEQMoves() async throws {}
    func finishFaderMoves() async throws {}
    func awaitPendingSync() async throws {}  // timing covered by SyncReplay
    func tidy(_ d: Int) async { tidied.append("all \(d)") }
    func tidyLoops(_ d: Int) async { tidied.append("loops \(d)") }
    func tidyKnobs(_ d: Int) async { tidied.append("knobs \(d)") }
    func tidySongFX(_ d: Int) async { tidied.append("effects \(d)") }
    func tidyEQ(_ d: Int) async { tidied.append("eq \(d)") }
    func tidyFaders(_ d: Int) async { tidied.append("faders \(d)") }
    func requireFadersRestored(_ d: Int) throws {}
    func restoreLoopLength(_ d: Int) async {}
    func markMove(_ p: HandoffPlan, from: Int, in m: inout Board) {}
    func stepStarted(_ index: Int, _ label: String) {}
    func setDeckState(_ d: Int, _ s: String) {}
    func refresh() {}
    func releaseUI() { holdUI = false }
    func note(_ s: String) { notes.append(s) }
    func say(_ s: String) {}
    func cueSection(_ d: Int, _ i: Int, back: Int) async throws { fatalError() }
    func cueFirstBeat(_ d: Int) async throws { fatalError() }
    func settleSilentDeck(_ d: Int) async throws { fatalError() }
    func sync(_ d: Int) async throws { fatalError() }
    func eq(_ d: Int, _ b: Band, _ kill: Bool) async throws { fatalError() }
    func filterStep(_ d: Int, _ n: Int) async throws { fatalError() }
    func filterReset(_ d: Int) async throws { fatalError() }
    func loopSet(_ d: Int, beats: Double) async throws { fatalError() }
    func loopHalf(_ d: Int) async throws { fatalError() }
    func loopOff(_ d: Int) async throws { fatalError() }
    func roll(_ d: Int, size: Int, seconds: Double) async throws { fatalError() }
    func brake(_ d: Int) async throws { fatalError() }
    func fx(_ d: Int, _ on: Bool) async throws { fatalError() }

    // Short, precued schedules isolate the transport boundary. The negative
    // play beat leaves enough time for a whole-second redraw before the drop.
    enum Move: String { case slam, ramp, native, drop = "switchUp" }
    func prepareDrop() {
        maps[out] = [SongSection(name: "Build", bars: 16)]
        maps[into] = [SongSection(name: "Intro", bars: 10), SongSection(name: "Drop", bars: 16)]
        structureState.starts[into] = [200, 180]
        decks[into].section = "Drop"
        decks[into].sectionBars = 10        // a parked deck can keep the Intro's count
        decks[into].elapsed = 20
        decks[into].loopBeats = 4
        grids[out] = BarGrid(anchor: .now, bar: 15, period: 2)
    }
    func run(_ move: Move) async throws {
        var steps = [MoveStep(["beat": move == .drop ? 0 : -4, "do": "play", "deck": "in"])!]
        switch move {
        case .native:
            steps = [MoveStep(["beat": 0, "do": "transition", "deck": "mix"])!]
        case .slam, .drop:
            steps.append(MoveStep(["beat": 0, "do": "xf.slam", "deck": "mix"])!)
            steps.append(MoveStep(["beat": 1, "do": "pause", "deck": "out"])!)
        case .ramp:
            steps.append(MoveStep(["beat": 0, "do": "xf.ramp", "deck": "mix", "arg": ["to": 1, "beats": 8]])!)
            steps.append(MoveStep(["beat": 9, "do": "pause", "deck": "out"])!)
        }
        var plan = HandoffPlan(id: move.rawValue, name: "Replay", steps: steps)
        if move == .drop {
            plan.target = 0
            plan.entry = 1
            plan.designedDrop = true
            plan.caps["quantize"] = true
        } else {
            flowState.emergencyKey = .now.advanced(by: .seconds(move == .native ? 0.25 : 2.25))
        }
        try await handoff(from: out, plan: plan, index: mix.handoffs + 1, cued: true)
    }

    var side: Side { into == 1 ? .right : .left }
    func verify(_ move: Move, assisted: Bool = false) async throws {
        let index = mix.handoffs
        try await run(move)
        precondition(flowState.hasControl && flowState.live == into && flowState.pausePending.isEmpty)
        precondition(!movesState.running && !rampsActive && crossfaderState.pending == nil)
        precondition(decks[into].playing && !decks[out].playing && abs(fader! - Double(into)) < 0.005)
        switch move {
        case .slam, .drop:
            precondition(toggles == [into, out] && keys == [.crossfade(side)])
        case .ramp:
            precondition(toggles == [into, out] && keys == Array(repeating: .crossfadeStep(side), count: 50))
        case .native:
            precondition(toggles == (nativeStopsSource ? [] : [out]))
            precondition(evidence?.assisted == assisted && keys.first == .transition(side))
            precondition(assisted == (keys.count > 1) && keys.dropFirst().allSatisfy { $0 == .crossfadeStep(side) })
        }
        let report = evidence!
        precondition(report.handoffs.count == index + 1 && report.clocks.count == index + 1 && mix.handoffs == index + 1)
        let h = report.handoffs[index], c = report.clocks[index]
        precondition(h.from == out + 1 && h.to == into + 1 && h.outgoingPaused && h.incomingPlaying)
        precondition(h.move == move.rawValue && h.paths.first?.first == 0 && h.paths.last!.last! >= 0.995)
        let start = h.info["incomingStartSeconds"] as! Double
        let motion = h.info["incomingMotionSeconds"] as! Double
        let stop = h.info["outgoingPauseSeconds"] as! Double
        precondition(start >= requested! + activeDelay && start < motion && motion <= (pauseAt ?? stop))
        precondition((pauseAt ?? motion) <= stop && stop < c.capturedSeconds)
        precondition(h.info["incomingClockBefore"] as? Double == 180 && h.info["incomingClockAfter"] as? Double == 179)
        precondition(c.live == into + 1 && c.moving == [into == 0, into == 1] && c.playing == c.moving)
        precondition(c.before[into] > c.after[into] && c.before[out] == c.after[out])
    }

    // Simulate a new load only on the parked deck. Keep the same engine, live
    // transport, progress history, pending flags and evidence across moves.
    func reload() {
        sourceStart = requested! + activeDelay
        out = into
        decks[into].title = "Next \(mix.handoffs)"
        decks[into].remaining = 180
        flowState.loadedTitles[into] = normalized(decks[into].title)
        requested = nil
        pauseAt = nil
        arrowAt = nil
        toggles.removeAll()
        keys.removeAll()
    }

    // Only a transport rejection or measured takeover is expected. Propagate
    // any other error so an unrelated failure cannot silently pass the test.
    func withheld(_ move: Move, _ label: String, started: Bool = true, released: Bool = false) async throws {
        do {
            try await run(move)
            fatalError("Unexpected handoff for \(label)")
        } catch is BridgeIssue {
        } catch is CrossfaderTakeover {
            precondition(released, label)
        }
        precondition(decks[out].playing && pauseAt == nil, label)
        precondition(evidence!.handoffs.isEmpty && mix.handoffs == 0 && !movesState.running, label)
        precondition(toggles == (started && move != .native ? [into] : []), label)
        if move == .native { precondition(keys == (started ? [.transition(side)] : []), label) }
        if released { precondition(!flowState.hasControl, label) }
    }
}

// A mix that fails leaves one song playing with its own settings, and the
// next mix works. After a takeover nothing is touched any more.
extension Engine {
    func interrupted(_ move: Move, keeps deck: Int?, _ label: String) async throws {
        var problem: Error?
        do { try await run(move) } catch { problem = error }
        guard let problem else { fatalError("\(label): the mix didn't fail") }
        recovering = true
        let pressed = toggles.count + keys.count
        let keep = await recoverMix(after: problem, from: out)
        recovering = false
        precondition(keep == deck && evidence!.handoffs.isEmpty, "\(label): \(String(describing: keep)) \(notes.suffix(3))")
        guard let deck else {
            precondition(toggles.count + keys.count == pressed && tidied.isEmpty, label)
            return
        }
        precondition(flowState.hasControl && flowState.live == deck && flowState.failedMixes == 1, label)
        precondition(!movesState.running && !movesState.startedIncoming && !rampsActive && crossfaderState.pending == nil, label)
        precondition(decks[deck].playing && !decks[1 - deck].playing && abs(fader! - Double(deck)) < 0.005, label)
        precondition(tidied == ["all \(1 - deck)", "loops \(deck)", "knobs \(deck)", "effects \(deck)", "eq \(deck)", "faders \(deck)"], label)
        precondition(evidence!.extra["recoveredMixes"] as? Int == 1 && rollsEnded >= 2, label)
    }
    /// The same song again, from its start.
    func again() {
        requested = nil; recoveryPause = nil; arrowAt = nil; afterWait = nil; onRead = nil
        jammed = false; unreadable = []; activeDelay = 0.15; frozen = false
        decks[into].remaining = 180
        toggles = []; keys = []
    }
}
for out in 0...1 {
    for (label, spoil) in [
        ("no clock before Play", { (e: Engine) in e.unreadable.insert(e.into) }),
        ("a Play that takes effect late", { $0.activeDelay = 2 }),
        ("a crossfader that doesn't move", { $0.jammed = true }),
        ("a frozen song", { $0.frozen = true })
    ] as [(String, (Engine) -> Void)] {
        for move: Engine.Move in [.ramp, .slam] {
            let e = Engine(out)
            spoil(e)
            try await e.interrupted(move, keeps: out, label)
            e.again()
            // The set mixes the same song again.
            try await e.run(move)
            precondition(e.flowState.live == e.into && !e.decks[out].playing && e.evidence!.handoffs.count == 1, label)
        }
    }
    // Live 23 Dec: djay started the parked song just after the SYNC press.
    // Nobody hears it. Relay stops it and mixes the same song again. If it
    // starts a second time, somebody else is at the controls.
    for repeated in [false, true] {
        let stray = Engine(out)
        stray.flowState.strayStarts = repeated ? 1 : 0
        stray.afterWait = { e in
            guard !e.recovering, e.requested == nil, e.toggles.isEmpty else { return }
            e.decks[e.into].playing = true
        }
        try await stray.interrupted(.slam, keeps: repeated ? nil : out, "a parked song that starts by itself")
        precondition(stray.flowState.hasControl == !repeated && stray.toggles == (repeated ? [] : [stray.into]))
        if repeated { continue }
        stray.again()
        stray.recoveryPause = nil
        try await stray.run(.slam)
        precondition(stray.flowState.live == stray.into && stray.evidence!.handoffs.count == 1)
    }
    // djay redraws a deck in the middle of a fade: hold still, then go on.
    let blink = Engine(out)
    var hidden: Double?
    blink.afterWait = { e in
        if abs(e.fader! - Double(e.out)) > 0.3, hidden == nil { hidden = e.time }
        e.decks[e.into].playKnown = hidden.map { e.time - $0 > 0.35 } ?? true
    }
    try await blink.run(.ramp)
    precondition(hidden != nil && blink.flowState.hasControl && blink.flowState.live == blink.into && blink.evidence!.handoffs.count == 1)
    // Past the middle, the new song is the one that is heard.
    let past = Engine(out)
    var lost: Double?
    past.afterWait = { e in
        if abs(e.fader! - Double(e.out)) > 0.6, lost == nil { lost = e.time }
        if let lost, e.time - lost < 1.6 { e.unreadable = [e.into] } else { e.unreadable = [] }
    }
    try await past.interrupted(.ramp, keeps: past.into, "past the middle")
    precondition(past.flowState.handoffStart != nil && past.toggles == [past.into, out])

    let taken = Engine(out)
    taken.afterWait = { e in if e.keys.count == 1 { e.fader = 0.75 } }
    try await taken.interrupted(.ramp, keeps: nil, "manual fader takeover")
    let released = Engine(out)
    released.activeDelay = 30
    released.afterWait = { if $0.recovering { $0.cancelled = true } }
    try await released.interrupted(.slam, keeps: nil, "Release while it recovers")
    // Not for ever: the third failure in a row ends the set.
    let stubborn = Engine(out)
    stubborn.flowState.failedMixes = 3
    stubborn.jammed = true
    try await stubborn.interrupted(.slam, keeps: nil, "three failures")
}
for out in 0...1 {
    // Set 14: an 8-bar intro loop planned for two passes ends on its own.
    for (ends, bar) in [(5.0, 16.0), (20, 8)] {
        let e = Engine(out)
        e.maps[e.into] = [SongSection(name: "Intro", bars: 32)]
        e.decks[e.into].loopOn = true
        e.loopEnds = ends
        e.ownedLoop = [e.into]
        var plan = Engine.HandoffPlan(id: "layerBlend", name: "Replay", steps: [
            MoveStep(["beat": -64, "do": "play", "deck": "in"])!,
            MoveStep(["beat": -4, "do": "loop.release", "deck": "in", "arg": ["at": 0, "beats": 32]])!,
            MoveStep(["beat": 0, "do": "xf.slam", "deck": "mix"])!,
            MoveStep(["beat": 1, "do": "pause", "deck": "out"])!])
        plan.entry = 0; plan.lead = 16; plan.keyOffset = 8
        let key = ContinuousClock.now.advanced(by: .seconds(32.25))
        e.flowState.emergencyKey = key
        try await e.handoff(from: out, plan: plan, index: 1, cued: true)
        precondition(e.flowState.live == e.into && e.toggles == [e.into, out] && e.ownedLoop.isEmpty)
        let grid = e.grids[e.into]!
        precondition(abs(grid.bar(at: key) - bar) < 0.1, "bar \(grid.bar(at: key)), wanted \(bar)")
        precondition(e.notes.filter { $0.contains("is off before its release") }.count == 1)
    }
    let series = Engine(out)
    for move: Engine.Move in [.ramp, .slam, .native, .ramp, .slam, .native] {
        if series.mix.handoffs > 0 { series.reload() }
        series.elapsedMode = series.into == 1
        try await series.verify(move)
    }
    let parked = Engine(out)
    parked.nativeStopsSource = true
    try await parked.verify(.native)

    let slow = Engine(out)
    slow.nativeDuration = 20
    try await slow.verify(.native, assisted: true)

    for move: Engine.Move in [.slam, .native, .ramp] {
        let redraw = Engine(out)
        redraw.oversleep = .milliseconds(600)
        try await redraw.withheld(move, "redraw before start", started: false)
        precondition(redraw.keys.isEmpty)

        let missing = Engine(out)
        missing.unreadable.insert(missing.into)
        try await missing.withheld(move, "no initial clock", started: false)
        precondition(missing.keys.isEmpty)

        let late = Engine(out)
        late.activeDelay = 3
        try await late.withheld(move, "late Play")
        if move != .native { precondition(late.keys.isEmpty) }

        let jam = Engine(out)
        jam.jammed = true
        try await jam.withheld(move, "stationary fader")
        precondition(!jam.keys.isEmpty && jam.fader == Double(out))

        let changed = Engine(out)
        changed.afterWait = { e in
            if e.requested != nil { e.decks[e.into].title = "Changed" }
        }
        try await changed.withheld(move, "replaced incoming song", released: true)
        if move != .native { precondition(changed.keys.isEmpty) }

        let unreadable = Engine(out)
        unreadable.afterWait = { e in
            if e.movesState.incomingMotionSeconds != nil { e.unreadable.insert(e.into) }
        }
        try await unreadable.withheld(move, "clock lost after motion")
        precondition(unreadable.unreadable.contains(unreadable.into))

        let frozen = Engine(out)
        frozen.frozen = true
        try await frozen.withheld(move, "lit Play with frozen counter")
        if move == .slam { precondition(frozen.keys.isEmpty) }
    }
}
for out in 0...1 {
    let drop = Engine(out)
    drop.prepareDrop()
    try await drop.verify(.drop)
    let downbeat = drop.started.advanced(by: .seconds(2))
    precondition(drop.grids[drop.into]?.anchor == downbeat && drop.grids[drop.into]?.bar == 10)
    precondition(abs(drop.seconds(since: drop.slamSent!) - drop.seconds(since: downbeat)) < 0.04)
    precondition(drop.pauseAt! >= 3.0)

    let lateDrop = Engine(out)
    lateDrop.prepareDrop()
    lateDrop.activeDelay = 0.6  // Play confirms, but the cut deadline has passed.
    try await lateDrop.withheld(.drop, "delayed Play confirmation")
    precondition(lateDrop.decks[lateDrop.into].playing && lateDrop.keys.isEmpty)

    let lostDrop = Engine(out)
    lostDrop.prepareDrop()
    lostDrop.decks[lostDrop.into].remaining = 178
    try await lostDrop.withheld(.drop, "changed drop cue", started: false)
    precondition(lostDrop.keys.isEmpty)

    let ambiguous = Engine(out)
    ambiguous.prepareDrop()
    ambiguous.decks[ambiguous.into].section = "Pre Drop"
    ambiguous.maps[ambiguous.into][1] = SongSection(name: "Pre Drop", bars: 16)
    try await ambiguous.withheld(.drop, "ambiguous section role", started: false)
    precondition(ambiguous.keys.isEmpty)

    let frozenDrop = Engine(out)
    frozenDrop.prepareDrop()
    frozenDrop.frozen = true
    try await frozenDrop.withheld(.drop, "no progress after drop")
    precondition(frozenDrop.keys == [.crossfade(frozenDrop.side)])

    let manual = Engine(out)
    manual.afterWait = { e in
        if e.keys.count == 1 { e.fader = 0.75 }
    }
    try await manual.withheld(.ramp, "manual fader takeover", released: true)
    precondition(manual.keys == [.crossfadeStep(manual.side)])

    let reversed = Engine(out)
    reversed.afterWait = { e in
        if e.time > 1.5 { e.fader = Double(e.out) }
    }
    try await reversed.withheld(.native, "native arrow reversed", released: true)

    let stopped = Engine(out)
    stopped.afterWait = { e in
        if e.movesState.incomingMotionSeconds != nil { e.decks[e.into].playing = false }
    }
    try await stopped.withheld(.slam, "incoming transport stopped", released: true)
    precondition(stopped.keys.isEmpty)

    let seek = Engine(out)
    seek.afterWait = { e in
        if e.movesState.incomingMotionSeconds != nil { e.decks[e.into].remaining = 80 }
    }
    try await seek.withheld(.slam, "incoming seek", released: true)
    precondition(seek.keys.isEmpty)

    // The first unexpected start may be djay's own. The mix stops either way,
    // and a start that comes back is the owner's: control is released.
    for again in [false, true] {
        let early = Engine(out)
        early.flowState.strayStarts = again ? 1 : 0
        early.afterWait = { e in e.decks[e.into].playing = true }
        try await early.withheld(.slam, "manual Play before scheduled start", started: false, released: again)
        precondition(early.keys.isEmpty && early.flowState.hasControl == !again)
    }

    // The arrival check has passed. A window recovery just before the
    // toggle invalidates the old readings, including the other deck's song.
    for fault in ["source", "destination", "fader", "mute", "clock"] {
        let e = Engine(out)
        var altered = false
        e.onRead = { [weak e] d, _ in
            guard d == out, let e, e.fader == Double(e.into) else { return }
            e.onRecovery = { deck in
                altered = true
                switch fault {
                case "source": deck.decks[deck.out].title = "Changed"
                case "destination": deck.decks[deck.into].title = "Changed"
                case "fader": deck.fader = 0.5
                case "mute": deck.decks[deck.into].volume = 0
                default: deck.unreadable.insert(deck.into)
                }
            }
        }
        try await e.withheld(.slam, "changed \(fault) before pause", released: fault != "clock")
        precondition(altered && e.keys == [.crossfade(e.side)])
    }

    // djay shows Relay's own Pause before pause() confirms it. A lane still
    // moving in that gap must not read it as the owner taking over.
    let gap = Engine(out)
    var seen = 0
    gap.afterWait = { e in
        guard e.pauseAt != nil, !e.decks[e.out].playing, e.movesState.running, e.movesState.outgoingPauseSeconds == nil else { return }
        seen += 1
        do { try e.guardMixInput() } catch { fatalError("Relay's own Pause released control") }
    }
    try await gap.verify(.ramp)
    precondition(seen > 0, "The Pause gap was never exercised")
    // The same reading without a Pause from Relay is a takeover.
    let taken = Engine(out)
    taken.afterWait = { e in
        guard e.movesState.running, e.movesState.incomingMotionSeconds != nil, e.pauseAt == nil else { return }
        e.decks[e.out].playing = false
    }
    do {
        try await taken.run(.ramp)
        fatalError("An owner's Pause was accepted")
    } catch is BridgeIssue {}
    precondition(!taken.flowState.hasControl && taken.toggles == [1 - out] && taken.evidence!.handoffs.isEmpty)

    // While Relay holds a fast loop on the old song, djay's display of it
    // stands still. That is no reason to stop, and every roll ends with the
    // move, also when the move fails.
    let rolled = Engine(out)
    var held: Double?
    rolled.rolling = 0...2.4
    rolled.onRead = { [weak rolled] d, reading in
        guard d == out, let rolled else { return }
        if rolled.rollHidesClock(out) { held = held ?? reading.remaining; reading.remaining = held }
    }
    try await rolled.verify(.slam)
    precondition(held != nil && rolled.rollsEnded == 1)
    let failed = Engine(out)
    failed.jammed = true
    try await failed.withheld(.slam, "stationary fader after a roll")
    precondition(failed.rollsEnded == 1)

    let delayed = Engine(out)
    delayed.pauseDelay = 10
    do {
        try await delayed.run(.slam)
        fatalError("Pending Pause accepted")
    } catch is BridgeIssue {}
    precondition(delayed.flowState.pausePending == [out] && delayed.toggles == [1 - out, out])
    do {
        try await delayed.pause(out)
        fatalError("Repeated Pause accepted")
    } catch is BridgeIssue {}
    precondition(delayed.toggles == [1 - out, out] && delayed.evidence!.handoffs.isEmpty)

    // Hide both parked readings in the first pair, then restore the display
    // on the next read (even at the same instant). Reusing either endpoint
    // makes the second attempt fail. Verify the new live baseline too.
    let retry = Engine(out)
    var parkedReads = 0
    retry.onRead = { d, reading in
        if d != out {
            parkedReads += 1
            if parkedReads <= 2 { reading.remaining = nil }
        }
    }
    let moving = try await retry.confirmMotion(live: out)
    precondition(moving == [out == 0, out == 1] && retry.evidence!.clocks.count == 1)
    let sample = retry.evidence!.clocks[0]
    precondition(sample.capturedSeconds == 2.5 && sample.before[out] == 179 && sample.after[out] == 178)
    precondition(sample.before[1 - out] == 180 && sample.after[1 - out] == 180 && retry.toggles.isEmpty)

    // djay leaves a deck empty after refusing a song. That is no takeover,
    // but a song that Relay didn't put there still is.
    let bare = Engine(out)
    bare.decks[bare.into].title = ""
    bare.flowState.loadedTitles[bare.into] = ""
    precondition(!bare.ownsPair() && bare.ownsPair(orEmpty: bare.into) && !bare.ownsPair(orEmpty: out))
    bare.decks[bare.into].title = "Other"
    precondition(!bare.ownsPair(orEmpty: bare.into))
    bare.decks[bare.into].title = ""
    bare.flowState.loadedTitles[bare.into] = "b"
    precondition(!bare.ownsPair(orEmpty: bare.into))

    let absent = Engine(out)
    absent.unreadable.insert(absent.into)
    do {
        _ = try await absent.confirmMotion(live: out)
        fatalError("Missing parked clock accepted")
    } catch is BridgeIssue {}
    precondition(!absent.flowState.hasControl && absent.time == 3.75 && absent.toggles.isEmpty)
}
print("Transport replay passed")
