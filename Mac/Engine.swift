import AppKit
import JavaScriptCore
import Combine

// Relay's performance engine. Every control goes through DjayLink's guard
// (djay frontmost, same window, no dialog or text field, deadline) and every
// action is confirmed by reading djay's own controls back.
@MainActor
final class Engine: ObservableObject, DeckOps {
    /// The one engine: the window, the menu bar and the check launcher share it.
    static let shared = Engine()
    enum Mode: Equatable { case scan, set(String), check, extras }
    struct Options {
        var minutes = 10
        var shape = "arc"
        var style = "mainstage"
        var eq = true
        var loops = true
        var fx = true
        var sync = true
        var favorites = false
        var drops = true
        var userInitiatedSet = false // only the Start button may adopt an already playing deck
        var startupTest = false
        var pauseAtEnd = false
        var background = false      // keep mixing while djay sits behind other apps
    }

    @Published var busy = false
    @Published var status = "Ready."
    // The runner always sees the latest state. SwiftUI and the HUD get one
    // coalesced snapshot, even when several lanes move on the same tick.
    var mix = LiveMix() { didSet { if mix != oldValue { scheduleDisplay() } } }
    @Published private(set) var displayMix = LiveMix()
    private var displayTask: Task<Void, Never>?
    var checkStarted = false
    var checkWindowHidden = false
    private var activity: NSObjectProtocol?
    @Published var plan = [PlanStep]()
    @Published var planSummary = ""
    @Published var log = [String]()
    @Published var playlists = [String]()
    @Published var selectedPlaylist: String?
    @Published var capabilities = [String]()
    @Published var until: Date?
    @Published var result = ""

    var link: DjayLink?
    var djay: DjayControls?
    var js: JSContext?
    var task: Task<Void, Never>?
    let hud = StatusPanel()
    var observers = [NSObjectProtocol]()
    var options = Options()
    var evidence: CheckEvidence?
    var originalEQ: [[Double?]] = [[nil, nil, nil], [nil, nil, nil]]   // knob value before a kill
    var filterTouched: Set<Int> = []
    var maps: [[SongSection]] = [[], []]     // each loaded song's sections, from djay's labels
    var glideDeck: Int?                       // live deck easing back to its own tempo
    var grids: [BarGrid?] = [nil, nil]        // each playing deck's bar grid in wall-clock time
    var lastPress: [ContinuousClock.Instant?] = [nil, nil]
    var initialQuantize: [Bool?] = [nil, nil]
    var ownedSync: Set<Int> = []
    var initialSync: [Bool]?        // SYNC per deck as Relay found it; put back at the end
    var ownedLoop: Set<Int> = []
    var loopLength: [Double?] = [nil, nil]
    var faderPath = [[Double]]()
    var started = ContinuousClock.now
    var caps = [String: Bool]()
    var recentMoves = [String]()
    var stepDisplay = [Int]()
    var holdUI = false                 // true in the last moments before a timed step
    var heldLog = [String]()
    var heldStep: Int?
    var heldStates = [Int: String]()
    var lastStepLabel = ""
    var slamSent: ContinuousClock.Instant?

    // Moved here from later sections: stored properties must live in the class body.
    var decks: [DeckReading] = [DeckReading(), DeckReading()]
    var analysed = [String: (bpm: Double, key: String)]()
    /// Tempo and key learned in earlier sets (hashed, local), see AnalysisCache.
    var analysisCache = AnalysisCache()
    /// Songs djay refused twice in a row lately (hashed, local).
    var refusedSongs = RefusedSongs()
    var recentArtists = [[String]]()
    var favoriteArtists = [String]()
    var favoriteRows = [[String: Any]]()

    // Per-aspect state. Each struct is declared in its aspect's own file
    // (Aspects/*.swift, Engine+*.swift) so each part can add fields without
    // touching this file. All are reset when a session starts.
    var crossfaderState = CrossfaderState()
    var eqState = EQState()
    var knobsState = KnobsState()
    var songFXState = SongFXState()
    var phraseState = PhraseState()
    var structureState = StructureState()
    var loopsState = LoopsState()
    var tempoState = TempoState()
    var padsState = PadsState()
    var jogState = JogState()
    var fadersState = FadersState()
    var flowState = FlowState()
    var movesState = MovesState()
    var soloState = SoloState()
    var automation = Automation()

    // MARK: lifecycle
    func start(_ mode: Mode, _ options: Options) {
        guard !busy else { return }
        self.options = options
        started = .now
        // One activity spans the whole session, from Connect to finish():
        // no App Nap, no timer coalescing and no idle system sleep (which
        // would end a set) while the owner works in other apps. The display
        // stays on too: once it sleeps the screen can lock, and a locked
        // screen hides djay's window.
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
        if mode != .scan {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical, .idleSystemSleepDisabled, .idleDisplaySleepDisabled],
                reason: "Keep Relay's DJ controls on the beat during a performance")
        }
        holdUI = false; heldStep = nil; heldStates = [:]; heldLog = []; lastStepLabel = ""
        decks = [DeckReading(), DeckReading()]
        busy = true; result = ""; log = []; mix = LiveMix(); evidence = nil
        originalEQ = [[nil, nil, nil], [nil, nil, nil]]; filterTouched = []; maps = [[], []]; glideDeck = nil; initialQuantize = [nil, nil]
        grids = [nil, nil]; lastPress = [nil, nil]
        ownedSync = []; ownedLoop = []; loopLength = [nil, nil]
        recentMoves = []; caps = [:]; initialSync = nil
        crossfaderState = CrossfaderState(); eqState = EQState(); knobsState = KnobsState(); songFXState = SongFXState(); phraseState = PhraseState()
        structureState = StructureState(); loopsState = LoopsState(); tempoState = TempoState(); padsState = PadsState()
        jogState = JogState(); fadersState = FadersState(); flowState = FlowState(); movesState = MovesState(); soloState = SoloState(); automation = Automation()
        switch mode {
        case .check: evidence = CheckEvidence(kind: "handoff")
        case .extras: evidence = CheckEvidence(kind: "extras")
        case .set: evidence = CheckEvidence(kind: options.startupTest ? "startup" : "set", style: options.style)
        case .scan: break
        }
        evidence?.extra["startedUnixSeconds"] = Date().timeIntervalSince1970 - seconds(since: started)
        evidence?.extra["background"] = options.background
        evidence?.extra["requestedSeconds"] = options.minutes * 60
        if case .set = mode {
            plan = []; planSummary = ""; recentArtists = []; favoriteArtists = []; favoriteRows = []
            analysed = [:]
        }
        say("Connecting to djay…")
        task = Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                try await self.run(mode)
                await self.restoreJumpSize()
            } catch {
                let cancelled = self.link?.cancelled == true || error is CancellationError
                let reason = !cancelled && error is WindowUnavailable && screenIsLocked()
                    ? "Control released. The Mac's screen was locked, which hides djay from Relay. The current song keeps playing."
                    : error.localizedDescription
                self.say(cancelled ? "Control released. Music may still be playing in djay." : reason)
                self.evidence?.failure = cancelled ? "released" : reason
                if !cancelled, self.flowState.hasControl {
                    await self.cleanUp(after: true)
                    await self.restoreJumpSize()
                }
            }
            self.finish()
        }
    }
    func stop() {
        link?.cancel()
        task?.cancel()
    }

    func finish() {
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
        link?.releaseKeys()
        holdUI = false
        flushDisplay()
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers = []
        if var e = evidence {
            e.history = log
            e.extra["windowRecoveries"] = link?.windowRecoveries ?? 0
            e.extra["loadSkips"] = flowState.loadSkips
            e.extra["loadAlertsClosed"] = link?.loadAlerts ?? 0
            e.extra["runwayMoves"] = flowState.runwayMoves
            e.extra["hiddenWindow"] = checkWindowHidden
            e.extra["elapsedSeconds"] = seconds(since: started)
            if !automation.work.percentiles.isEmpty { e.extra["tickWorkMs"] = automation.work.percentiles }
            let jitter = tickJitter()
            if !jitter.isEmpty { e.extra["tickJitterMs"] = jitter }
            if let late = link?.lateness.percentiles, !late.isEmpty { e.extra["wakeLatenessMs"] = late }
            if let active = link?.activeLateness.percentiles, !active.isEmpty { e.extra["activeWakeLatenessMs"] = active }
            if let idle = link?.idleLateness.percentiles, !idle.isEmpty { e.extra["idleWakeLatenessMs"] = idle }
            e.extra["hudRenders"] = hud.renders
            if !phraseState.changed.isEmpty, e.failure == nil {
                e.failure = "Could not confirm the original Quantize setting."
            }
            e.extra["jumpSizeChanged"] = flowState.jumpPrepared.count
            e.extra["jumpSizeUnrestored"] = flowState.jumpChanged.count
            if !flowState.jumpChanged.isEmpty, e.failure == nil {
                e.failure = "Could not verify the original beat jump size."
            }
            e.extra["lanes"] = ["finished": automation.finished, "corrected": automation.corrected, "failed": automation.failed]
            e.djayVersion = link?.djayVersion ?? ""
            e.sent = link?.sent ?? []
            let verdict = e.verdict(js)
            e.result = verdict
            result = verdict
            do { try e.write() } catch { say("Couldn't write the check report: " + error.localizedDescription) }
            say(verdict + " · " + status)
            evidence = e
        }
        flushDisplay()
        hud.finish(status)
        busy = false; until = nil; link = nil; djay = nil; task = nil
    }

    func say(_ text: String) {
        status = text
        hud.show(text)
        note(text)
    }
    func note(_ text: String) {
        let t = ContinuousClock.now - started
        let s = Double(t.components.seconds) + Double(t.components.attoseconds) / 1e18
        let line = String(format: "%6.1f  ", s) + text
        if (heldLog.last ?? log.last)?.hasSuffix(text) == true { return }
        CheckEvidence.appendProgress(line)
        heldLog.append(line)
        scheduleDisplay()
    }
    private func scheduleDisplay() {
        guard !holdUI, displayTask == nil else { return }
        displayTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard let self else { return }
            self.displayTask = nil
            if !self.holdUI { self.flushDisplay() }
        }
    }
    private func flushDisplay() {
        displayTask?.cancel()
        displayTask = nil
        if !heldLog.isEmpty {
            log = Array((log + heldLog).suffix(400))
            heldLog.removeAll(keepingCapacity: true)
        }
        if displayMix != mix {
            displayMix = mix
            hud.update(mix)
        }
    }
    /// Shows what was held back during a timing-critical moment.
    func releaseUI() {
        holdUI = false
        scheduleDisplay()
        if heldStep != nil || !heldStates.isEmpty {
            var m = mix
            if let index = heldStep {
                m.stepIndex = index
                if m.steps.indices.contains(index) { m.detail = m.steps[index] }
            }
            for (deck, state) in heldStates { m.decks[deck].state = state }
            m.crossfader = djay?.crossfader()
            mix = m
            heldStep = nil; heldStates = [:]
        }
    }

    // MARK: planner bridge
    func loadPlanner() throws -> JSContext {
        guard let engine = JSContext(), let url = Bundle.main.url(forResource: "Planner", withExtension: "js") else {
            throw BridgeIssue("Relay's planner is missing from the app bundle.")
        }
        // Technique modules (one per aspect) register on RelayTechniques before the planner runs.
        let modules = (Bundle.main.urls(forResourcesWithExtension: "js", subdirectory: "techniques") ?? [])
            .filter { $0.lastPathComponent != "index.js" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for module in modules {
            let code = try String(contentsOf: module, encoding: .utf8)
            engine.evaluateScript(code, withSourceURL: module)
            if let e = engine.exception { throw BridgeIssue("Technique \(module.lastPathComponent) failed to load: \(e)") }
        }
        engine.evaluateScript(try String(contentsOf: url, encoding: .utf8))
        guard engine.exception == nil else { throw BridgeIssue("Relay's planner failed to load.") }
        return engine
    }
    func call(_ name: String, _ args: [Any]) throws -> JSValue {
        guard let js, let f = js.objectForKeyedSubscript(name), let r = f.call(withArguments: args), js.exception == nil else {
            let message = js?.exception?.toString() ?? name
            js?.exception = nil
            throw BridgeIssue("Planner error: " + message)
        }
        return r
    }

    // MARK: live readout
    func gridSnapshot(_ deck: Int) -> (bar: Double, period: Double)? {
        guard let grid = grids[deck] else { return nil }
        return (grid.bar(at: .now), grid.period)
    }

    @discardableResult
    func refresh() -> [DeckReading] {
        guard let djay else { return decks }
        decks = [djay.read(0), djay.read(1)]
        var m = mix
        m.crossfader = djay.crossfader()
        for i in 0...1 {
            let d = decks[i]
            var view = m.decks[i]
            view.title = d.title; view.artist = d.artist
            view.bpm = d.tempo ?? d.bpm
            view.key = d.key.isEmpty ? "" : ((try? call("camelotLabel", [d.key]).toString()).flatMap { $0.isEmpty ? nil : $0 } ?? d.key)
            view.elapsed = d.elapsed; view.remaining = d.remaining
            if ["Idle", "Paused", "Playing", "Loaded"].contains(view.state) || view.state.isEmpty {
                view.state = d.playing ? "Playing" : (d.title.isEmpty ? "Idle" : "Paused")
            }
            view.sync = d.sync
            view.loop = d.loopOn ? (d.loopBeats.map { $0 >= 1 ? "\(Int($0))" : "1/\(Int((1 / $0).rounded()))" } ?? "ON") : ""
            view.eq = d.eq
            if grids[i] != nil {
                // A transient redraw is not a pause. Explicit pauses, loads
                // and confirmed standstills invalidate a grid.
                if d.playing, let t = d.tempo, t > 40 { grids[i]!.retime(240 / t, at: .now) }
            }
            observeLiveSection(i, reading: d)
            view.sections = maps[i]
            view.mapComplete = mapIsComplete(i)
            view.section = position(i)?.index
            view.sectionName = d.section
            view.barsLeft = d.sectionBars
            view.filter = d.filter
            view.playKnown = d.playKnown
            view.volume = d.volume
            if let x = m.crossfader { view.live = i == 0 ? x < 0.5 : x >= 0.5 }
            view.updateGrid(gridSnapshot(i))
            m.decks[i] = view
        }
        if mix != m { mix = m }
        return decks
    }
    func setDeckState(_ deck: Int, _ state: String) {
        if holdUI { heldStates[deck] = state; return }
        var m = mix; m.decks[deck].state = state; mix = m
    }

    // MARK: waiting
    func idle(_ seconds: Double) async throws {
        guard let link else { throw CancellationError() }
        let end = ContinuousClock.now.advanced(by: .seconds(seconds))
        var lastRefresh = ContinuousClock.now.advanced(by: .seconds(-1))
        while ContinuousClock.now < end {
            let left = ContinuousClock.now.duration(to: end)
            let s = Double(left.components.seconds) + Double(left.components.attoseconds) / 1e18
            try await link.wait(min(0.25, max(0, s)))
            if !rampsActive, self.seconds(since: lastRefresh) >= 0.24 { refresh(); lastRefresh = .now }
        }
    }
    func waitUntil(_ instant: ContinuousClock.Instant) async throws {
        guard let link else { throw CancellationError() }
        var lastRefresh = ContinuousClock.now
        while ContinuousClock.now < instant {
            let left = ContinuousClock.now.duration(to: instant)
            let s = Double(left.components.seconds) + Double(left.components.attoseconds) / 1e18
            try await link.wait(min(0.05, max(0, s)))
            if s > 0.3 && !rampsActive && self.seconds(since: lastRefresh) >= 0.24 { refresh(); lastRefresh = .now }
        }
    }
    func stepStarted(_ index: Int, _ label: String) {
        let shown = stepDisplay.indices.contains(index) ? stepDisplay[index] : index
        if holdUI { heldStep = shown } else {
            var m = mix
            m.stepIndex = shown
            m.detail = label
            mix = m
        }
        if label != lastStepLabel { note("▸ " + label) }
        lastStepLabel = label
    }
    func seconds(since t: ContinuousClock.Instant) -> Double {
        let c = (ContinuousClock.now - t).components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }

    /// The next downbeat on a playing deck, from djay's section bar countdown.
    func nextBar(_ deck: Int, timeout: Double = 4.5) async throws -> ContinuousClock.Instant {
        guard let djay, let link else { throw CancellationError() }
        let name = djay.deckName("Current Section", deck)
        let first = djay.value(name)
        let began = ContinuousClock.now
        while seconds(since: began) < timeout {
            try await link.wait(0.012)
            if djay.value(name) != first { return .now }
        }
        return .now
    }

}

/// macOS hides every app's window from accessibility behind the lock screen
/// (seen live on 22 Dec), so a missing window then says nothing about djay.
func screenIsLocked() -> Bool {
    (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
}
