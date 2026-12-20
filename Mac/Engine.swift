import AppKit
import JavaScriptCore
import Combine

// Relay's performance engine. Every control goes through DjayLink's guard
// (djay frontmost, same window, no dialog or text field, deadline) and every
// action is confirmed by reading djay's own controls back.
@MainActor
final class Engine: ObservableObject, DeckOps {
    enum Mode: Equatable { case scan, set(String), check, extras }
    struct Options {
        var minutes = 10
        var shape = "arc"
        var style = "auto"          // auto, hypnotic, techno, latin, festival, edit, native, cut
        var eq = true
        var loops = true
        var fx = true
        var sync = true
        var favorites = false
        var drops = true
        var background = false      // keep mixing while djay sits behind other apps
    }

    @Published private(set) var busy = false
    @Published private(set) var status = "Ready."
    @Published private(set) var mix = LiveMix()
    @Published private(set) var plan = [PlanStep]()
    @Published private(set) var planSummary = ""
    @Published private(set) var log = [String]()
    @Published private(set) var playlists = [String]()
    @Published private(set) var selectedPlaylist: String?
    @Published private(set) var capabilities = [String]()
    @Published private(set) var until: Date?
    @Published private(set) var result = ""

    private var link: DjayLink?
    private var djay: DjayControls?
    private var js: JSContext?
    private var task: Task<Void, Never>?
    private let hud = StatusPanel()
    private var observers = [NSObjectProtocol]()
    private var options = Options()
    private(set) var evidence: CheckEvidence?
    private var originalEQ: [[Double?]] = [[nil, nil, nil], [nil, nil, nil]]   // knob value before a kill
    private var filterTouched: Set<Int> = []
    private var maps: [[SongSection]] = [[], []]     // each loaded song's sections, from djay's labels
    private var glideDeck: Int?                       // live deck easing back to its own tempo
    private var grids: [BarGrid?] = [nil, nil]        // each playing deck's bar grid in wall-clock time
    private var lastPress: [ContinuousClock.Instant?] = [nil, nil]
    private var initialQuantize: [Bool?] = [nil, nil]
    private var ownedSync: Set<Int> = []
    private var initialSync: [Bool]?        // SYNC per deck as Relay found it; put back at the end
    private var ownedLoop: Set<Int> = []
    private var ownedFX: Set<Int> = []
    private var loopLength: [Double?] = [nil, nil]
    private var faderPath = [[Double]]()
    private var started = ContinuousClock.now
    private var caps = [String: Bool]()
    private var fxNames = ["", ""]
    private var recentMoves = [String]()
    private var stepDisplay = [Int]()
    private var holdUI = false                 // true in the last moments before a timed step
    private var heldLog = [String]()
    private var heldStep: Int?
    private var heldStates = [Int: String]()
    private var lastStepLabel = ""
    private var slamSent: ContinuousClock.Instant?

    // MARK: lifecycle
    func start(_ mode: Mode, _ options: Options) {
        guard !busy else { return }
        self.options = options
        busy = true; result = ""; log = []; mix = LiveMix(); evidence = nil
        originalEQ = [[nil, nil, nil], [nil, nil, nil]]; filterTouched = []; maps = [[], []]; glideDeck = nil; initialQuantize = [nil, nil]
        grids = [nil, nil]; lastPress = [nil, nil]
        ownedSync = []; ownedLoop = []; ownedFX = []; loopLength = [nil, nil]
        recentMoves = []; caps = [:]; initialSync = nil
        switch mode {
        case .check: evidence = CheckEvidence(kind: "handoff")
        case .extras: evidence = CheckEvidence(kind: "extras")
        case .set: evidence = CheckEvidence(kind: "set", style: options.style)
        case .scan: break
        }
        if case .set = mode {
            plan = []; planSummary = ""; recentArtists = []; favoriteArtists = []; favoriteRows = []
            analysed = [:]
        }
        say("Connecting to djay…")
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.run(mode)
            } catch {
                let cancelled = self.link?.cancelled == true || error is CancellationError
                self.say(cancelled ? "Control released. Music may still be playing in djay." : error.localizedDescription)
                self.evidence?.failure = cancelled ? "released" : error.localizedDescription
                if !cancelled { await self.cleanUp(after: true) }
            }
            self.finish()
        }
    }
    func stop() {
        link?.cancel()
        task?.cancel()
    }

    private func finish() {
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers = []
        if var e = evidence {
            e.history = log
            e.djayVersion = link?.app.bundleURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String } ?? ""
            e.sent = link?.sent ?? []
            let verdict = e.verdict(js)
            e.result = verdict
            result = verdict
            do { try e.write() } catch { say("Couldn't write the check report: " + error.localizedDescription) }
            say(verdict + " · " + status)
            evidence = e
        }
        hud.finish(status)
        busy = false; until = nil; link = nil; djay = nil; task = nil
    }

    private func say(_ text: String) {
        status = text
        hud.show(text)
        note(text)
    }
    private func note(_ text: String) {
        let t = ContinuousClock.now - started
        let s = Double(t.components.seconds) + Double(t.components.attoseconds) / 1e18
        let line = String(format: "%6.1f  ", s) + text
        if (heldLog.last ?? log.last)?.hasSuffix(text) == true { return }
        if holdUI { heldLog.append(line); return }
        log.append(line)
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }
    /// Shows what was held back during a timing-critical moment.
    private func releaseUI() {
        holdUI = false
        if !heldLog.isEmpty { log.append(contentsOf: heldLog); heldLog = []; if log.count > 400 { log.removeFirst(log.count - 400) } }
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
    private func loadPlanner() throws -> JSContext {
        guard let engine = JSContext(), let url = Bundle.main.url(forResource: "Planner", withExtension: "js") else {
            throw BridgeIssue("Relay's planner is missing from the app bundle.")
        }
        engine.evaluateScript(try String(contentsOf: url, encoding: .utf8))
        guard engine.exception == nil else { throw BridgeIssue("Relay's planner failed to load.") }
        return engine
    }
    private func call(_ name: String, _ args: [Any]) throws -> JSValue {
        guard let js, let f = js.objectForKeyedSubscript(name), let r = f.call(withArguments: args), js.exception == nil else {
            let message = js?.exception?.toString() ?? name
            js?.exception = nil
            throw BridgeIssue("Planner error: " + message)
        }
        return r
    }

    // MARK: connection
    private func connect(seconds: Double) async throws {
        js = try loadPlanner()
        started = ContinuousClock.now
        let link = try await DjayLink.connect(seconds: seconds, background: options.background)
        link.log = { [weak self] line in self?.note(line) }
        self.link = link
        let controls = DjayControls(link: link)
        controls.rescan()
        djay = controls
        until = Date().addingTimeInterval(seconds)
        let pid = link.pid
        let center = NSWorkspace.shared.notificationCenter
        if !options.background {
            // Let any activation already in flight (Relay's own window after a
            // launch) settle, then require djay in front before taking control.
            for _ in 0..<20 where NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                _ = link.app.activate(options: [])
                try await Task.sleep(for: .milliseconds(100))
            }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                throw BridgeIssue("djay didn't stay in front. Click djay once and try again.")
            }
            observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.processIdentifier != pid {
                    let name = app.localizedName ?? app.bundleIdentifier ?? "another app"
                    Task { @MainActor in
                        self?.note("Released: \(name) became the front app")
                        self?.stop()
                    }
                }
            })
        } else {
            note("Mixing in the background · keep working; Relay only talks to djay")
        }
        observers.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.processIdentifier == pid {
                Task { @MainActor in
                    self?.note("djay quit · control released")
                    self?.stop()
                }
            }
        })
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.stop() }
        })
        hud.begin(pid)
        guard controls.has("Play / Pause, Deck 1"), controls.has("Play / Pause, Deck 2"), controls.has("Crossfader") else {
            throw BridgeIssue("Relay needs djay's Two Decks layout with both decks and the mixer visible.")
        }
        func bothDecks(_ names: [String]) -> Bool {
            (0...1).allSatisfy { d in names.allSatisfy { controls.has(controls.deckName($0, d)) } }
        }
        caps = ["native": true, "step": true, "eq": bothDecks(["Low EQ", "Mid EQ", "High EQ"]),
                "loops": bothDecks(["Loop", "Loop Half", "Loop Double"]), "filter": bothDecks(["Filter"]),
                "rolls": true, "brake": true, "sync": controls.has("Sync, Deck 1") && controls.has("Sync, Deck 2"),
                "fx": controls.menuChecked(["Deck 1", "FX", "FX 1 Enabled"]) != nil]
        playlists = controls.playlistNames()
        selectedPlaylist = controls.selectedPlaylist()
        capabilities = describeCapabilities(controls)
        refresh()
        if caps["sync"] == true {
            initialSync = [decks[0].sync, decks[1].sync]
            evidence?.syncBefore = initialSync
        }
    }

    private func describeCapabilities(_ c: DjayControls) -> [String] {
        var out = [String]()
        let r = c.read(0)
        out.append("Transport · Play / Pause both decks, state readable")
        out.append("Crossfader · " + (c.crossfader().map { "\(Int($0 * 100))% readable, steppable" } ?? "not readable"))
        out.append("EQ · " + (r.eq.allSatisfy { $0 != nil } ? "low, mid, high readable; kill keys" : "not visible"))
        out.append("Filter · " + (r.filter != nil ? "readable, steppable" : "not visible"))
        out.append("Loops · " + (r.loopBeats.map { "length \($0.formatted()) beats; on/off, half, double" } ?? "not visible"))
        out.append("Sync · " + (c.has("Sync, Deck 1") ? "readable" : "not visible"))
        out.append("Sections · " + (c.has("Section, Deck 1") ? "names and bar countdown" : "not visible"))
        out.append("FX · " + (caps["fx"] == true ? "FX 1 on/off via menu state" : "not available"))
        out.append("Library · " + (c.playlistTable != nil ? "song table visible" : "song table hidden") + (c.sourceIsAppleMusic ? ", Apple Music selected" : ""))
        return out
    }

    // MARK: live readout
    private var decks: [DeckReading] = [DeckReading(), DeckReading()]
    @discardableResult
    private func refresh() -> [DeckReading] {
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
                if !d.playing { grids[i] = nil } else if let t = d.tempo, t > 40 { grids[i]!.retime(240 / t, at: .now) }
            }
            view.sections = maps[i]
            view.section = position(i)?.index
            view.sectionName = d.section
            view.barsLeft = d.sectionBars
            view.filter = d.filter
            if let x = m.crossfader { view.live = i == 0 ? x < 0.5 : x >= 0.5 }
            m.decks[i] = view
        }
        if mix != m { mix = m }
        hud.update(mix)
        return decks
    }
    private func setDeckState(_ deck: Int, _ state: String) {
        if holdUI { heldStates[deck] = state; return }
        var m = mix; m.decks[deck].state = state; mix = m
    }

    // MARK: waiting
    private func idle(_ seconds: Double) async throws {
        guard let link else { throw CancellationError() }
        let end = ContinuousClock.now.advanced(by: .seconds(seconds))
        while ContinuousClock.now < end {
            let left = ContinuousClock.now.duration(to: end)
            let s = Double(left.components.seconds) + Double(left.components.attoseconds) / 1e18
            try await link.wait(min(0.25, max(0, s)))
            refresh()
        }
    }
    func waitUntil(_ instant: ContinuousClock.Instant) async throws {
        guard let link else { throw CancellationError() }
        while ContinuousClock.now < instant {
            let left = ContinuousClock.now.duration(to: instant)
            let s = Double(left.components.seconds) + Double(left.components.attoseconds) / 1e18
            try await link.wait(min(0.05, max(0, s)))
            if s > 0.3 { refresh() }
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
    private func seconds(since t: ContinuousClock.Instant) -> Double {
        let c = (ContinuousClock.now - t).components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }

    /// The next downbeat on a playing deck, from djay's section bar countdown.
    private func nextBar(_ deck: Int, timeout: Double = 4.5) async throws -> ContinuousClock.Instant {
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

    // MARK: transport
    private func playing(_ deck: Int) -> Bool { djay?.read(deck).playing == true }

    func play(_ deck: Int) async throws {
        guard let djay else { throw CancellationError() }
        if playing(deck) { return }
        setDeckState(deck, "Starting")
        lastPress[deck] = .now
        try djay.press(djay.deckName("Play / Pause", deck))
        for _ in 0..<20 {
            try await link!.wait(0.05)
            if playing(deck) { setDeckState(deck, "Playing"); note("Deck \(deck + 1) playing"); return }
        }
        throw BridgeIssue("Deck \(deck + 1) didn't start. One Play press was sent.")
    }

    func pause(_ deck: Int) async throws {
        guard let djay else { throw CancellationError() }
        guard playing(deck) else { return }
        grids[deck] = nil
        setDeckState(deck, "Pausing")
        try djay.press(djay.deckName("Play / Pause", deck))
        for _ in 0..<20 {
            try await link!.wait(0.05)
            if !playing(deck) { setDeckState(deck, "Paused"); note("Deck \(deck + 1) paused"); return }
        }
        throw BridgeIssue("Deck \(deck + 1) didn't pause. One Pause press was sent.")
    }

    /// Two readings over 1.2 s: the remaining time must change on a playing
    /// deck and stay fixed on a paused one. djay's clock has one-second steps.
    private func confirmMotion(live: Int?) async throws -> [Bool] {
        guard let djay else { throw CancellationError() }
        let before = [djay.read(0), djay.read(1)]
        try await idle(1.25)
        let after = [djay.read(0), djay.read(1)]
        let moving = (0...1).map { i -> Bool in
            guard let a = before[i].remaining ?? before[i].elapsed, let b = after[i].remaining ?? after[i].elapsed else { return false }
            return abs(a - b) >= 0.9
        }
        evidence?.clocks.append(ClockSample(live: live.map { $0 + 1 } ?? 0,
            before: before.map { $0.remaining ?? -1 }, after: after.map { $0.remaining ?? -1 },
            playing: after.map { $0.playing }, moving: moving))
        if let live {
            guard moving[live], after[live].playing else { throw BridgeIssue("Deck \(live + 1) isn't advancing.") }
            guard !moving[1 - live], !after[1 - live].playing else { throw BridgeIssue("Both decks are running. Relay stopped before the next step.") }
        } else {
            guard !moving[0], !moving[1], !after[0].playing, !after[1].playing else { throw BridgeIssue("A deck is still running.") }
        }
        return moving
    }

    // MARK: crossfader
    private func faderToward(_ deck: Int) -> Double? {
        guard let x = djay?.crossfader() else { return nil }
        return deck == 1 ? x : 1 - x
    }
    private func jump(to deck: Int) async throws {
        guard let link else { throw CancellationError() }
        try link.press(.crossfade(deck == 0 ? .left : .right))
        for _ in 0..<20 {
            try await link.wait(0.04)
            if let p = faderToward(deck), p >= 0.995 { refresh(); return }
        }
        throw BridgeIssue("The crossfader didn't reach deck \(deck + 1).")
    }

    /// Relay's own fade: djay's stepwise crossfader shortcut (2% a step) on a
    /// smooth schedule, with readback after every step.
    func fade(toward deck: Int, from: Double, to: Double, seconds duration: Double) async throws {
        guard let link else { throw CancellationError() }
        let began = ContinuousClock.now
        let key = DjayKey.crossfadeStep(deck == 1 ? .right : .left)
        var lastMove = ContinuousClock.now, lastValue = faderToward(deck) ?? 0
        var path = [lastValue]
        while true {
            guard let p = faderToward(deck) else { throw BridgeIssue("Lost the crossfader reading.") }
            if abs(p - lastValue) > 0.004 { lastMove = .now; lastValue = p; path.append(p) }
            if p >= to - 0.011 { break }
            let t = min(1, seconds(since: began) / max(0.5, duration))
            let s = t * t * (3 - 2 * t)
            let target = from + (to - from) * s
            if p < target - 0.004 || t >= 1 { try link.press(key) }
            if seconds(since: lastMove) > 2.5 { throw BridgeIssue("The crossfader stopped responding.") }
            if seconds(since: began) > duration + 12 { throw BridgeIssue("The fade took too long.") }
            try await link.wait(duration < 6 ? 0.03 : 0.07)
            var m = mix; m.crossfader = djay?.crossfader(); mix = m
        }
        faderPath.append(path)
        refresh()
    }

    /// djay's own transition arrow. It starts the incoming deck and animates the
    /// crossfader at its own pace; a slow animation is finished after a deadline.
    func transition(to deck: Int) async throws {
        guard let link else { throw CancellationError() }
        let began = ContinuousClock.now
        var path = [faderToward(deck) ?? 0]
        try link.press(.transition(deck == 0 ? .left : .right))
        var assisted = false
        while true {
            try await link.wait(0.06)
            guard let p = faderToward(deck) else { throw BridgeIssue("Lost the crossfader reading.") }
            if abs(p - (path.last ?? 0)) > 0.004 { path.append(p) }
            if p >= 0.995 { break }
            let age = seconds(since: began)
            if age > 2.5 && path.count < 2 { throw BridgeIssue("djay didn't start its transition.") }
            if age > 12 && !assisted {
                assisted = true
                evidence?.assisted = true
                note("djay transition is slow · Relay finishes the fade")
                let remaining = 1 - p
                try await fade(toward: deck, from: p, to: 1, seconds: max(2, remaining * 6))
                break
            }
            var m = mix; m.crossfader = djay?.crossfader(); mix = m
        }
        if !assisted { faderPath.append(path) }
        guard playing(deck) else { throw BridgeIssue("djay's transition didn't start deck \(deck + 1).") }
        refresh()
    }

    /// Jumps the crossfader to the outgoing side (0), the centre (0.5) or the
    /// incoming side (1) with djay's instant shortcuts, and reads it back.
    func crossfade(_ position: Double, toward deck: Int) async throws {
        guard let link else { throw CancellationError() }
        let target = position >= 0.99 ? 1.0 : position <= 0.01 ? 0.0 : 0.5
        let before = faderToward(deck) ?? 0
        let side: Side = target == 0.5 ? .middle : ((target == 1) == (deck == 1) ? .right : .left)
        if target == 1 { slamSent = .now }
        try link.press(.crossfade(side))
        for _ in 0..<25 {
            try await link.wait(0.02)
            if let p = faderToward(deck), abs(p - target) < 0.02 {
                faderPath.append([before, p])
                if !holdUI { var m = mix; m.crossfader = djay?.crossfader(); mix = m }
                return
            }
        }
        throw BridgeIssue("The crossfader didn't reach \(target == 0.5 ? "the centre" : "deck \(target == 1 ? deck + 1 : 2 - deck)").")
    }

    // MARK: performance controls (each verified)
    func sync(_ deck: Int) async throws {
        guard let djay else { throw CancellationError() }
        if djay.read(deck).sync { return }
        try djay.press(djay.deckName("Sync", deck))
        try await link!.wait(0.3)
        guard djay.read(deck).sync else { evidence?.feature("sync", deck, "failed"); throw BridgeIssue("SYNC didn't turn on for deck \(deck + 1).") }
        ownedSync.insert(deck)
        evidence?.feature("sync", deck, "on")
    }
    private func unsync(_ deck: Int) async throws {
        guard let djay, ownedSync.contains(deck) else { return }
        if djay.read(deck).sync {
            try djay.press(djay.deckName("Sync", deck))
            try await link!.wait(0.3)
        }
        if !djay.read(deck).sync { ownedSync.remove(deck); evidence?.feature("sync", deck, "restored") }
    }

    /// Puts SYNC back the way Relay found it, reading djay after every press.
    /// djay links the decks: pressing SYNC on one makes it follow the other,
    /// which switches on as the leader. Switching the leader off changes
    /// nothing; switching a follower off returns it to its own tempo. So a
    /// paused deck is always restored, and a playing deck only when its tempo
    /// carries no SYNC offset. Returns the playing decks that had to stay synced.
    @discardableResult
    private func restoreSync() async -> [Int] {
        guard let djay, let link, let initial = initialSync else { return [] }
        var pressed = 0
        for _ in 0..<4 {
            guard (try? link.ensureControl()) != nil else { return [] }
            let r = [djay.read(0), djay.read(1)]
            let wrong = (0...1).filter { r[$0].sync != initial[$0] }
            // Paused decks first: nobody can hear them change.
            let order = wrong.filter { !r[$0].playing } + wrong.filter { r[$0].playing }
            guard let deck = order.first(where: { silentSyncChange(r[$0]) }) else { break }
            do { try djay.press(djay.deckName("Sync", deck)) } catch { break }
            pressed += 1
            try? await link.wait(0.4)
            if djay.read(deck).sync == initial[deck] {
                ownedSync.remove(deck)
                evidence?.feature("sync", deck, "restored")
            }
        }
        let final = [djay.read(0), djay.read(1)]
        let after = final.map(\.sync)
        let kept = (0...1).filter { after[$0] != initial[$0] && final[$0].playing && !silentSyncChange(final[$0]) }
        evidence?.syncAfter = after
        evidence?.syncKept = kept.map { $0 + 1 }
        if pressed > 0, after == initial { note("SYNC put back as Relay found it") }
        for deck in kept {
            note("Deck \(deck + 1) keeps SYNC: switching it off now would change the playing song's speed")
            evidence?.feature("sync", deck, "kept while playing")
        }
        if let deck = (0...1).first(where: { after[$0] != initial[$0] && !kept.contains($0) }) {
            note("djay didn't put SYNC back on deck \(deck + 1)")
        }
        return kept
    }

    /// Whether switching this deck's SYNC can't be heard.
    private func silentSyncChange(_ r: DeckReading) -> Bool {
        guard r.playing else { return true }
        // Switching on would make a playing deck follow the other deck's tempo.
        guard r.sync, let pitch = r.pitch else { return false }
        // Switching off returns it to its own tempo: silent only without an offset.
        return abs(pitch) < 0.0005
    }

    /// Kills or restores one EQ band with djay's kill toggle, read back.
    func eq(_ deck: Int, _ band: Band, _ kill: Bool) async throws {
        guard let djay, let link else { throw CancellationError() }
        let i = Band.allCases.firstIndex(of: band)!
        guard let now = djay.read(deck).eq[i] else { throw BridgeIssue("\(band.rawValue.capitalized) EQ isn't readable.") }
        if kill {
            if now <= 0.01 { return }
            originalEQ[deck][i] = now
            try link.press(.eqKill(deck, band))
            for _ in 0..<10 where (djay.read(deck).eq[i] ?? 1) > 0.01 { try await link.wait(0.03) }
            guard (djay.read(deck).eq[i] ?? 1) <= 0.01 else { evidence?.feature(band.rawValue, deck, "failed"); throw BridgeIssue("\(band.rawValue.capitalized) kill didn't register.") }
            evidence?.feature(band.rawValue, deck, "cut")
        } else {
            guard now <= 0.01 else { return }
            try link.press(.eqKill(deck, band))
            for _ in 0..<10 where (djay.read(deck).eq[i] ?? 0) <= 0.01 { try await link.wait(0.03) }
            let restored = djay.read(deck).eq[i] ?? 0
            guard restored > 0.01 else { evidence?.feature(band.rawValue, deck, "failed"); throw BridgeIssue("\(band.rawValue.capitalized) didn't come back.") }
            if let o = originalEQ[deck][i], abs(o - restored) > 0.02 { note("\(band.rawValue.capitalized) EQ returned to \(Int(restored * 100))%") }
            originalEQ[deck][i] = nil
            evidence?.feature(band.rawValue, deck, "restored")
        }
    }

    /// Moves a deck's filter in 5 % steps (up = high-pass), read back.
    func filterStep(_ deck: Int, _ steps: Int) async throws {
        guard let djay else { throw CancellationError() }
        guard steps != 0, let before = djay.read(deck).filter else { return }
        let goal = max(0, min(1, before + Double(steps) * 0.05))
        if abs(goal - before) < 0.001 { return }
        filterTouched.insert(deck)
        try djay.step(djay.deckName("Filter", deck), up: steps > 0, times: abs(steps))
        try await link!.wait(0.05)
        guard let after = djay.read(deck).filter, abs(after - goal) < 0.026 else { throw BridgeIssue("The filter didn't move.") }
        if evidence?.features.contains(where: { $0["control"] as? String == "filter" && $0["deck"] as? Int == deck + 1 && $0["outcome"] as? String == "moved" }) == false {
            evidence?.feature("filter", deck, "moved")
        }
    }
    func filterReset(_ deck: Int) async throws {
        guard let djay else { throw CancellationError() }
        guard let now = djay.read(deck).filter else { return }
        let steps = Int(((0.5 - now) / 0.05).rounded())
        if steps != 0 { try djay.step(djay.deckName("Filter", deck), up: steps > 0, times: abs(steps)); try await link!.wait(0.05) }
        guard let after = djay.read(deck).filter, abs(after - 0.5) < 0.011 else { throw BridgeIssue("The filter didn't return to neutral.") }
        if filterTouched.remove(deck) != nil { evidence?.feature("filter", deck, "restored") }
    }

    /// Sets the loop length to `beats` with Loop Half / Double, reading the title back.
    private func loopSize(_ deck: Int, _ beats: Double) async throws {
        guard let djay else { throw CancellationError() }
        if loopLength[deck] == nil { loopLength[deck] = djay.read(deck).loopBeats }
        for _ in 0..<8 {
            guard let now = djay.read(deck).loopBeats else { throw BridgeIssue("Loop length isn't readable.") }
            if abs(now - beats) < 0.001 { return }
            try djay.press(djay.deckName(now > beats ? "Loop Half" : "Loop Double", deck))
            try await link!.wait(0.08)
        }
        throw BridgeIssue("Couldn't set a \(beats)-beat loop.")
    }
    func loopSet(_ deck: Int, beats: Double) async throws {
        guard let djay else { throw CancellationError() }
        try await loopSize(deck, beats)
        if !djay.read(deck).loopOn { try djay.press(djay.deckName("Loop", deck)) }
        try await link!.wait(0.06)
        let tag = "loop" + (beats >= 1 ? String(Int(beats)) : "Half")
        guard djay.read(deck).loopOn else { evidence?.feature(tag, deck, "failed"); throw BridgeIssue("The loop didn't engage.") }
        ownedLoop.insert(deck)
        evidence?.feature(tag, deck, "on")
    }
    func loopHalf(_ deck: Int) async throws {
        guard let djay else { throw CancellationError() }
        let before = djay.read(deck).loopBeats ?? 0
        try djay.press(djay.deckName("Loop Half", deck))
        try await link!.wait(0.06)
        let after = djay.read(deck).loopBeats ?? 0
        guard after > 0, abs(after - before / 2) < 0.001, djay.read(deck).loopOn else {
            evidence?.feature("loopHalf", deck, "failed"); throw BridgeIssue("Loop didn't halve.")
        }
        evidence?.feature("loop" + (after >= 1 ? String(Int(after)) : "Half"), deck, "on")
        refresh()
    }
    func loopOff(_ deck: Int) async throws {
        guard let djay else { throw CancellationError() }
        if djay.read(deck).loopOn { try djay.press(djay.deckName("Loop", deck)) }
        try await link!.wait(0.08)
        guard !djay.read(deck).loopOn else { throw BridgeIssue("The loop didn't release.") }
        ownedLoop.remove(deck)
        evidence?.feature("loopExit", deck, "restored")
    }
    private func restoreLoopLength(_ deck: Int) async {
        guard let want = loopLength[deck] else { return }
        try? await loopSize(deck, want)
        loopLength[deck] = nil
    }

    func roll(_ deck: Int, size: Int, seconds: Double) async throws {
        guard let link else { throw CancellationError() }
        try await link.hold(.loopRoll(deck, size), seconds: seconds)
        evidence?.feature("roll", deck, "held")
    }
    func brake(_ deck: Int) async throws {
        guard let link else { throw CancellationError() }
        try link.press(.brake(deck))
        for _ in 0..<20 {
            try await link.wait(0.05)
            if !playing(deck) { evidence?.feature("brake", deck, "stopped"); setDeckState(deck, "Braking"); return }
        }
        evidence?.feature("brake", deck, "failed")
        throw BridgeIssue("Brake didn't stop deck \(deck + 1).")
    }
    func fx(_ deck: Int, _ on: Bool) async throws {
        guard let djay, let link else { throw CancellationError() }
        let path = ["Deck \(deck + 1)", "FX", "FX 1 Enabled"]
        if djay.menuChecked(path) == on { return }
        try link.press(.fx1(deck))
        try await link.wait(0.2)
        guard djay.menuChecked(path) == on else { evidence?.feature("echo", deck, "failed"); throw BridgeIssue("FX 1 didn't switch \(on ? "on" : "off").") }
        if on { ownedFX.insert(deck) } else { ownedFX.remove(deck) }
        evidence?.feature("echo", deck, on ? "on" : "restored")
    }

    /// Returns a deck to neutral after a move: loops, echo, EQ kills and the
    /// filter as they were, and SYNC off on the now silent outgoing deck.
    private func tidy(_ deck: Int) async {
        if ownedLoop.contains(deck) { try? await loopOff(deck) }
        await restoreLoopLength(deck)
        if ownedFX.contains(deck) { try? await fx(deck, false) }
        for band in Band.allCases where originalEQ[deck][Band.allCases.firstIndex(of: band)!] != nil { try? await eq(deck, band, false) }
        if filterTouched.contains(deck) { try? await filterReset(deck) }
        if !playing(deck), let djay, djay.read(deck).sync, initialSync != nil {
            try? djay.press(djay.deckName("Sync", deck))
            try? await link?.wait(0.3)
            ownedSync.remove(deck)
        } else {
            try? await unsync(deck)
        }
    }
    private func cleanUp(after failure: Bool) async {
        guard let link, (try? link.ensureControl()) != nil else { return }
        for deck in 0...1 {
            for band in Band.allCases where originalEQ[deck][Band.allCases.firstIndex(of: band)!] != nil { try? await eq(deck, band, false) }
            if ownedLoop.contains(deck) { try? await loopOff(deck) }
            if ownedFX.contains(deck) { try? await fx(deck, false) }
            if filterTouched.contains(deck) { try? await filterReset(deck) }
            await restoreLoopLength(deck)
            if initialSync == nil, !playing(deck) { try? await unsync(deck) }
        }
        if initialSync != nil { await restoreSync() }
        await restoreQuantize()
    }

    // MARK: quantize
    /// Quantize makes djay start decks, loops and rolls exactly on the beat.
    /// Relay switches it on for a performance and puts it back afterwards.
    private func quantizeOn() async {
        guard let djay, let link else { return }
        for deck in 0...1 {
            let path = ["Deck \(deck + 1)", "Quantize"]
            guard let on = djay.menuChecked(path) else { continue }
            if initialQuantize[deck] == nil { initialQuantize[deck] = on }
            if !on {
                try? djay.menu(path)
                try? await link.wait(0.15)
                if djay.menuChecked(path) == true { evidence?.feature("quantize", deck, "on") }
            }
        }
    }
    private func restoreQuantize() async {
        guard let djay, let link, (try? link.ensureControl()) != nil else { return }
        for deck in 0...1 {
            let path = ["Deck \(deck + 1)", "Quantize"]
            guard let want = initialQuantize[deck], let now = djay.menuChecked(path), now != want else { continue }
            try? djay.menu(path)
            try? await link.wait(0.15)
            if djay.menuChecked(path) == want { evidence?.feature("quantize", deck, "restored") }
        }
        initialQuantize = [nil, nil]
    }

    // MARK: library and loading
    private func waitForTable(_ playlist: String) async throws -> [TrackRow] {
        guard let djay else { throw CancellationError() }
        for _ in 0..<40 {
            djay.rescan()
            if djay.selectedPlaylist() == playlist {
                let rows = djay.tracks(limit: 240)
                if !rows.isEmpty { return rows }
            }
            try await link!.wait(0.25)
        }
        throw BridgeIssue("djay didn't show the songs in “\(playlist)”.")
    }

    private func normalized(_ s: String) -> String {
        s.precomposedStringWithCanonicalMapping.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Loads a library row onto an idle deck, then parks it paused at the very
    /// beginning. djay can be set to start a deck on load; Relay stops it while
    /// the crossfader keeps that deck silent.
    private func load(_ track: TrackRow, on deck: Int) async throws {
        guard let djay, let link else { throw CancellationError() }
        guard !playing(deck) else { throw BridgeIssue("Deck \(deck + 1) is playing. Relay only loads a paused deck.") }
        if playing(1 - deck) {
            guard let p = faderToward(deck), p <= 0.02 else {
                throw BridgeIssue("Can't verify deck \(deck + 1) is silent. Relay won't load it.")
            }
        }
        setDeckState(deck, "Loading")
        guard let table = djay.playlistTable else { throw BridgeIssue("Show djay's song table.") }
        try link.selectRow(track.row, in: table)
        try await link.wait(0.15)
        let selected = elements(table, "AXSelectedRows")
        guard selected.count == 1, CFEqual(selected[0], track.row), normalized(djay.rowTitle(track.row)) == normalized(track.title) else {
            throw BridgeIssue("The song selection changed. Nothing loaded.")
        }
        try link.press(.load(deck))
        let want = normalized(track.title)
        var loaded = false, autoPlayed = false
        let began = ContinuousClock.now
        while seconds(since: began) < 12 {
            try await link.wait(0.1)
            let r = djay.read(deck)
            if normalized(r.title) == want, (r.duration ?? 0) > 0, (r.remaining ?? 0) > 0 { loaded = true }
            if r.playing { autoPlayed = true }
            if loaded && seconds(since: began) > 0.6 { break }
        }
        guard loaded else { throw BridgeIssue("djay didn't show the selected song on deck \(deck + 1).") }
        if playing(deck) {
            autoPlayed = true
            try await pause(deck)
        }
        try djay.menu(["Deck \(deck + 1)", "Go to Beginning"])
        try await link.wait(0.35)
        let r = djay.read(deck)
        let atStart = (r.elapsed ?? 99) <= 1.5
        guard !r.playing else { throw BridgeIssue("Deck \(deck + 1) kept playing after loading.") }
        evidence?.loads.append(LoadSample(deck: deck + 1, titleMatched: true, autoPlayed: autoPlayed, paused: !r.playing, atStart: atStart))
        if autoPlayed { note("djay started deck \(deck + 1) on load · Relay paused it and returned to the start") }
        setDeckState(deck, "Loaded")
        refresh()
    }

    // MARK: song structure
    /// Maps a paused, silent deck's sections. djay's beat jump size is a
    /// phrase: each press lands on the start of the next section, where the
    /// bar countdown shows that section's length in bars.
    @discardableResult
    private func scanStructure(_ deck: Int) async throws -> [SongSection] {
        guard let djay, let link, !playing(deck) else { return [] }
        try djay.menu(["Deck \(deck + 1)", "Go to Beginning"])
        try await link.wait(0.35)
        // djay labels sections once it has analysed a newly loaded song.
        for _ in 0..<100 where link.remaining > 45 {
            let r = djay.read(deck)
            if r.bpm != nil, r.sectionBars != nil, !r.section.isEmpty { break }
            try await link.wait(0.25)
        }
        var out = [SongSection]()
        for attempt in 0..<2 {
            if attempt > 0 {
                try djay.menu(["Deck \(deck + 1)", "Go to Beginning"])
                try await link.wait(2)
            }
            var r = djay.read(deck)
            out = [SongSection(name: r.section, bars: r.sectionBars ?? 0)]
            var left = r.remaining
            for _ in 0..<32 {
                guard !playing(deck) else { throw BridgeIssue("Deck \(deck + 1) started while Relay was reading its sections.") }
                guard let after = try await jumpSection(deck, from: left) else { break }
                r = after
                out.append(SongSection(name: r.section, bars: r.sectionBars ?? 0))
                left = r.remaining
                if (r.remaining ?? 0) < 6 { break }
            }
            if out.filter({ $0.bars > 0 && $0.name.lowercased() != "trim" }).count >= 3 || (r.remaining ?? 99) < 6 { break }
        }
        try djay.menu(["Deck \(deck + 1)", "Go to Beginning"])
        try await link.wait(0.3)
        // The last landing is djay's closing Trim at the end of the song.
        while out.count > 1, let last = out.last, last.name.lowercased() == "trim" || last.bars == 0 { out.removeLast() }
        maps[deck] = out.count >= 3 ? out : []
        if out.count >= 3 {
            note("Deck \(deck + 1) sections · " + out.filter { $0.name.lowercased() != "trim" }.map { "\($0.name) \($0.bars)" }.joined(separator: " · "))
            evidence?.feature("sections", deck, "\(out.count)")
        }
        refresh()
        return maps[deck]
    }

    /// One phrase jump on a paused deck, confirmed by the clock. Pressed once
    /// more if djay hasn't moved at all (it may still be analysing the song).
    private func jumpSection(_ deck: Int, from left: Double?) async throws -> DeckReading? {
        guard let djay, let link else { throw CancellationError() }
        try link.press(.beatJump(deck, forward: true))
        if let r = try await settleJump(deck, from: left) { return r }
        if let now = djay.read(deck).remaining, let before = left, abs(now - before) > 0.5 { return djay.read(deck) }
        try link.press(.beatJump(deck, forward: true))
        return try await settleJump(deck, from: left)
    }

    /// Waits for djay's labels to follow a beat jump on a paused deck: the
    /// clock moves, then the section name and bar count hold for two readings.
    private func settleJump(_ deck: Int, from left: Double?) async throws -> DeckReading? {
        guard let djay, let link else { throw CancellationError() }
        var previous: DeckReading?
        for _ in 0..<25 {
            try await link.wait(0.1)
            let r = djay.read(deck)
            guard let now = r.remaining, let before = left, now < before - 0.5 else { continue }
            if let p = previous, p.section == r.section, p.sectionBars == r.sectionBars, r.sectionBars != nil { return r }
            previous = r
        }
        return previous
    }

    /// Cues a paused, silent deck at the start of mapped section `index`.
    private func cueSection(_ deck: Int, _ index: Int) async throws {
        guard let djay, let link else { throw CancellationError() }
        guard !playing(deck) else { throw BridgeIssue("Deck \(deck + 1) is playing. Relay only cues a paused deck.") }
        let want = maps[deck].indices.contains(index) ? maps[deck][index].name : ""
        for attempt in 0..<2 {
            try djay.menu(["Deck \(deck + 1)", "Go to Beginning"])
            try await link.wait(attempt == 0 ? 0.3 : 1)
            var left = djay.read(deck).remaining
            for _ in 0..<max(0, index) {
                guard let r = try await jumpSection(deck, from: left) else { break }
                left = r.remaining
            }
            if want.isEmpty || djay.read(deck).section == want { break }
        }
        let r = djay.read(deck)
        if !want.isEmpty && r.section != want { note("Deck \(deck + 1) cued at \(r.section.isEmpty ? "an unlabelled section" : r.section) (planned \(want))") }
        else { note("Deck \(deck + 1) cued at its \(want.isEmpty ? "first downbeat" : want)") }
        refresh()
    }

    /// The mapped section a deck is in: djay's label and bar countdown, with
    /// the clock to tell repeated names apart.
    private func locate(_ deck: Int, _ r: DeckReading) -> Int? {
        let map = maps[deck]
        guard !map.isEmpty, let left = r.sectionBars else { return nil }
        let native = (r.tempo ?? r.bpm ?? 0) / (1 + (r.pitch ?? 0))
        let bar = native > 40 ? 240 / native : 0
        var start = 0
        var best: (index: Int, error: Double)?
        for (i, s) in map.enumerated() {
            defer { start += s.bars }
            guard s.bars >= left || i == map.count - 1 else { continue }
            if !r.section.isEmpty && s.name != r.section { continue }
            let at = Double(start + s.bars - left)
            let error = bar > 0 && r.elapsed != nil ? abs(at - r.elapsed! / bar) : Double(i)
            if best == nil || error < best!.error { best = (i, error) }
        }
        return best?.index
    }
    /// Bar number (0 = the first downbeat after djay's Trim) where mapped
    /// section `index` starts; `index == count` is the end of the song.
    private func startBar(_ deck: Int, _ index: Int) -> Double? {
        let map = maps[deck]
        guard let first = map.firstIndex(where: { $0.name.lowercased() != "trim" && $0.bars > 0 }), index >= first, index <= map.count else { return nil }
        return Double(map[first..<index].reduce(0) { $0 + $1.bars })
    }
    private func barPeriod(_ deck: Int) -> Double { 240 / max(60, decks[deck].tempo ?? decks[deck].bpm ?? 120) }

    /// Starts the bar grid of a deck Relay has just started from the start of
    /// mapped section `index`: that bar line sounded right after the press.
    private func anchorGrid(_ deck: Int, at index: Int) {
        guard let pressed = lastPress[deck], let b = startBar(deck, index), playing(deck) else { return }
        grids[deck] = BarGrid(anchor: pressed.advanced(by: .seconds(0.012)), bar: b, period: barPeriod(deck))
    }

    /// Feeds one fast reading of a playing deck's clock and bar countdown to its grid.
    private func sampleGrid(_ deck: Int) {
        guard grids[deck] != nil, let djay else { return }
        let clock = djay.value(djay.deckName("Time", deck)) ?? ""
        let count = djay.value(djay.deckName("Current Section", deck)).flatMap { Int($0.replacingOccurrences(of: "−", with: "-")) }.map(abs)
        grids[deck]!.sample(clock: clock, count: count, at: .now)
    }

    /// The section a playing deck is in and the bars left in it: from the bar
    /// grid when Relay has one, otherwise from djay's (once-a-second) labels.
    private func position(_ deck: Int) -> (index: Int, barsLeft: Double)? {
        let map = maps[deck]
        if let g = grids[deck], let first = map.firstIndex(where: { $0.name.lowercased() != "trim" && $0.bars > 0 }) {
            let b = g.bar(at: .now)
            var end = 0.0
            for i in first..<map.count {
                end += Double(map[i].bars)
                if b < end { return (i, end - b) }
            }
            return nil
        }
        let r = decks[deck]
        guard let i = locate(deck, r), let left = r.sectionBars else { return nil }
        return (i, Double(left))
    }

    private func barsToEnd(of target: Int, deck: Int, index: Int, left: Int) -> Int? {
        let map = maps[deck]
        guard target >= index, target < map.count else { return nil }
        return left + (index < target ? map[(index + 1)...target].reduce(0) { $0 + $1.bars } : 0)
    }

    // MARK: modes
    private func run(_ mode: Mode) async throws {
        switch mode {
        case .scan:
            try await connect(seconds: 30)
            let names = playlists.count
            say(names > 0 ? "Connected · \(names) playlists · both decks readable." : "Connected · show djay's playlists sidebar to choose a source.")
        case .set(let playlist):
            try await connect(seconds: Double(options.minutes) * 60 + 30)
            try await runSet(playlist)
        case .check:
            try await connect(seconds: 330)
            try await runCheck()
        case .extras:
            try await connect(seconds: 330)
            try await runExtras()
        }
    }

    private func requirePausedDecks() throws {
        let r = refresh()
        guard r.allSatisfy({ $0.playKnown }) else { throw BridgeIssue("djay isn't showing both Play buttons.") }
        guard !r[0].playing, !r[1].playing else { throw BridgeIssue("Pause both decks in djay first. Nothing was changed.") }
    }

    private func readSource(_ playlist: String?) async throws -> (String, [TrackRow]) {
        guard let djay else { throw CancellationError() }
        let name = playlist ?? djay.selectedPlaylist()
        guard let name, !name.isEmpty else { throw BridgeIssue("Select an Apple Music playlist in djay.") }
        try djay.selectPlaylist(name)
        let rows = try await waitForTable(name)
        guard rows.count >= 2 else { throw BridgeIssue("“\(name)” needs at least two songs.") }
        return (name, rows)
    }

    private func order(_ rows: [TrackRow], count: Int, favorites: [[String: Any]]) throws -> [TrackRow] {
        let r = try call("planSet", [rows.map { $0.metadata }, favorites, min(200, max(2, count)), options.shape, Int.random(in: 1...2_000_000_000), options.style]).toDictionary() ?? [:]
        guard let idx = r["order"] as? [Int], !idx.isEmpty, idx.allSatisfy({ rows.indices.contains($0) }) else { throw BridgeIssue("No valid set order.") }
        let notes = r["notes"] as? [[String: Any]] ?? []
        let ordered = idx.map { rows[$0] }
        plan = ordered.enumerated().map { i, t in
            let n = notes.indices.contains(i) ? notes[i] : [:]
            let link = [n["harmony"] as? String ?? "", n["tempo"] as? String ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            return PlanStep(id: i, title: t.title, artist: t.artist, bpm: t.bpm, key: n["key"] as? String ?? t.key,
                            energy: (n["energy"] as? Double) ?? 0.5, link: link)
        }
        let shape = ["flow": "Flow", "lift": "Rise", "arc": "Arc", "peak": "Peak"][options.shape] ?? "Flow"
        planSummary = "\(shape) · \(rows.count) read · \(ordered.filter { $0.bpm > 0 }.count) with BPM · \(r["keys"] as? Int ?? 0) with key"
        return ordered
    }

    /// Blends start on the incoming song's first downbeat rather than djay's
    /// silent "Trim" lead-in. One beat jump from the start lands there.
    private func cueFirstBeat(_ deck: Int) async throws {
        guard let djay, let link, !playing(deck) else { return }
        let r = djay.read(deck)
        guard r.section.lowercased() == "trim", (r.elapsed ?? 99) < 2 else { return }
        try link.press(.beatJump(deck, forward: true))
        try await link.wait(0.25)
        let after = djay.read(deck)
        if (after.elapsed ?? 99) > 6 || after.playing {
            try djay.menu(["Deck \(deck + 1)", "Go to Beginning"])
            try await link.wait(0.2)
        } else { note("Incoming deck cued on its first downbeat") }
    }

    // MARK: transitions
    struct HandoffPlan {
        var id: String
        var name: String
        var steps: [MoveStep]
        var target: Int?           // outgoing section whose end is the key moment; nil = the current one
        var entry: Int?            // incoming section to cue; nil = first downbeat
        var entryName = ""
        var lead = 0               // bars the incoming deck plays before the key moment
        var tail = 1               // bars the outgoing deck plays after it
        var tempo = ""
        var harmony = ""
        var exit = ""
        var keyOffset = 0          // bars into the entry section where the incoming is at the key moment
    }

    private func movingCaps() -> [String: Bool] {
        var available = caps
        // Avoid undoing a user's existing kill, loop, filter or FX setting
        // when the move restores the controls it touched.
        if !options.eq || decks.contains(where: { $0.eq.contains(where: { ($0 ?? 0) <= 0.01 }) }) { available["eq"] = false }
        if decks.contains(where: { abs(($0.filter ?? 0) - 0.5) > 0.01 }) { available["filter"] = false }
        if decks.contains(where: { $0.loopBeats == nil || $0.loopOn }) { available["loops"] = false }
        if !options.loops { available["loops"] = false; available["rolls"] = false }
        if !options.fx { available["fx"] = false; available["brake"] = false }
        if available["fx"] == true && (1...2).contains(where: { djay?.menuChecked(["Deck \($0)", "FX", "FX 1 Enabled"]) != false }) {
            available["fx"] = false
        }
        if !options.sync { available["sync"] = false }
        available["drops"] = options.drops
        return available
    }

    /// Plans the next transition from both songs' structure: the key moment
    /// lands on a section boundary inside `window` (bars from now).
    private func planNext(out: Int, index: Int, window: (min: Double, target: Double, max: Double)) throws -> HandoffPlan? {
        refresh()
        let a = decks[out], b = decks[1 - out]
        guard !maps[out].isEmpty, !maps[1 - out].isEmpty, let pos = position(out) else { return nil }
        func side(_ d: Int, _ r: DeckReading, _ energyIndex: Int) -> [String: Any] {
            ["map": maps[d].map { ["name": $0.name, "bars": $0.bars] }, "bpm": r.tempo ?? r.bpm ?? 0, "key": r.key,
             "energy": plan.indices.contains(energyIndex) ? plan[energyIndex].energy : 0.5]
        }
        var outSide = side(out, a, index - 1)
        outSide["index"] = pos.index
        outSide["barsLeft"] = pos.barsLeft
        let ctx: [String: Any] = ["out": outSide, "in": side(1 - out, b, index),
                                  "window": ["min": window.min, "target": window.target, "max": window.max],
                                  "caps": movingCaps(), "style": options.style, "recent": recentMoves, "index": index]
        guard let m = try call("planHandoff", [ctx]).toDictionary(), let id = m["id"] as? String else { return nil }
        let steps = (m["steps"] as? [[String: Any]] ?? []).compactMap(MoveStep.init)
        guard !steps.isEmpty else { return nil }
        func int(_ k: String) -> Int? { (m[k] as? Int) ?? (m[k] as? Double).map { Int($0) } }
        return HandoffPlan(id: id, name: m["name"] as? String ?? id, steps: steps, target: int("boundary"), entry: int("entry"),
                           entryName: m["entryName"] as? String ?? "", lead: int("lead") ?? 0, tail: int("tail") ?? 1,
                           tempo: m["tempo"] as? String ?? "", harmony: m["harmony"] as? String ?? "",
                           exit: [m["exitFrom"] as? String ?? "", m["exitTo"] as? String ?? ""].filter { !$0.isEmpty }.joined(separator: " → "),
                           keyOffset: int("keyOffset") ?? int("lead") ?? 0)
    }

    /// A fixed move (the live check) or the fallback when a song's structure
    /// can't be read: it lands on the end of the playing deck's current section.
    private func fixedPlan(_ id: String?, out: Int, outgoing: TrackRow, incoming: TrackRow, index: Int) throws -> HandoffPlan {
        refresh()
        let a = decks[out], b = decks[1 - out]
        let raw: [String: Any]
        if let id {
            raw = try call("moveSteps", [id, ["sync": caps["sync"] == true && options.sync, "eq": caps["eq"] == true && options.eq,
                                              "fx": caps["fx"] == true, "rolls": caps["rolls"] == true]]).toDictionary() as? [String: Any] ?? [:]
        } else {
            let ctx: [String: Any] = ["bpm": a.tempo ?? a.bpm ?? outgoing.bpm, "nextBpm": b.tempo ?? b.bpm ?? incoming.bpm,
                                      "key": a.key.isEmpty ? outgoing.key : a.key, "nextKey": b.key.isEmpty ? incoming.key : b.key,
                                      "energy": plan.indices.contains(index - 1) ? plan[index - 1].energy : 0.5,
                                      "nextEnergy": plan.indices.contains(index) ? plan[index].energy : 0.5,
                                      "index": index, "caps": movingCaps(), "style": options.style, "room": a.remaining ?? 120, "recent": recentMoves]
            raw = try call("chooseMove", [ctx]).toDictionary() as? [String: Any] ?? [:]
        }
        let move = id ?? (raw["id"] as? String ?? "cut")
        let steps = (raw["steps"] as? [[String: Any]] ?? []).compactMap(MoveStep.init)
        guard !steps.isEmpty else { throw BridgeIssue("No transition planned.") }
        let names = ["native": "djay transition", "blend": "Bass-swap blend", "longBlend": "Hypnotic bass-swap blend"]
        let pos = position(out)
        var target = pos?.index
        if let c = target, let left = pos?.barsLeft, left < 2, c + 1 < maps[out].count { target = c + 1 }
        // Cuts land on the incoming song's drop; blends start on its first downbeat.
        var entry = maps[1 - out].firstIndex { $0.name.lowercased() != "trim" && $0.bars > 0 }
        if options.drops, ["skipBeat", "loopBuild", "rollCut", "echoOut", "brakeDrop", "cut", "switchUp"].contains(move), !maps[1 - out].isEmpty,
           let shape = try? call("songShape", [maps[1 - out].map { ["name": $0.name, "bars": $0.bars] }]).toDictionary() {
            let index = { (k: String) -> Int? in ((shape[k] as? [String: Any])?["index"] as? Int) ?? ((shape[k] as? [String: Any])?["index"] as? Double).map { Int($0) } }
            entry = index("drop") ?? entry
        }
        let tail = (raw["tail"] as? Int) ?? (raw["tail"] as? Double).map { Int($0) } ?? 9
        return HandoffPlan(id: move, name: raw["name"] as? String ?? names[move] ?? move, steps: steps, target: target,
                           entry: entry, entryName: entry.map { maps[1 - out][$0].name } ?? "", lead: 0, tail: tail,
                           tempo: raw["tempo"] as? String ?? "", harmony: raw["harmony"] as? String ?? "", exit: "")
    }

    /// Bars from now to the plan's key moment.
    private func barsToKey(_ p: HandoffPlan, deck: Int) -> Double? {
        if let target = p.target, let g = grids[deck], let end = startBar(deck, target + 1) { return end - g.bar(at: .now) }
        return barsToKeyFromLabels(p, deck: deck).map(Double.init)
    }
    private func barsToKeyFromLabels(_ p: HandoffPlan, deck: Int) -> Int? {
        let r = decks[deck]
        guard let left = r.sectionBars else { return nil }
        guard let target = p.target else { return left }
        guard let index = locate(deck, r) else { return nil }
        if index > target { return -1 }
        return barsToEnd(of: target, deck: deck, index: index, left: left)
    }

    private struct MoveTiming { var key: ContinuousClock.Instant; var slamMs: Int?; var byGrid: Bool; var corrections: Int; var movedMs: Int }

    /// Plays a move on the outgoing deck's bar grid. Beat 0 is the end of
    /// section `target`. With a grid the key moment is computed from it and
    /// kept fitted to djay's display until just before it arrives; without one
    /// (no readable structure) it falls back to djay's bar countdown.
    private func runMove(_ p: HandoffPlan, from out: Int, spb: Double) async throws -> MoveTiming {
        guard let djay, let link else { throw CancellationError() }
        let into = 1 - out
        let runner = MoveRunner(ops: self, from: out, beat: spb)
        let bar = spb * 4
        func count(_ deck: Int) -> Int? {
            djay.value(djay.deckName("Current Section", deck)).flatMap { Int($0.replacingOccurrences(of: "−", with: "-")) }.map(abs)
        }
        // Loop lengths are set ahead so engaging a loop is a single press on the beat.
        for step in p.steps where step.action == "loopSet" {
            try await loopSize(step.deck == "out" ? out : into, step.number ?? 4)
        }
        let endBar = p.target.flatMap { startBar(out, $0 + 1) }
        let byGrid = grids[out] != nil && endBar != nil
        let corrections0 = grids[out]?.corrections ?? 0, moved0 = grids[out]?.moved ?? 0
        var key: ContinuousClock.Instant? = byGrid ? grids[out]!.time(ofBar: endBar!) : nil
        // Fallback: djay's countdown, averaged over the bar lines it shows.
        var index = locate(out, djay.read(out))
        var lastOut = count(out)
        var estimates = [Double]()
        let origin = ContinuousClock.now
        func anchor(_ value: Int, previous: Int?, at t: ContinuousClock.Instant) {
            if let previous, value > previous, index != nil { index! += 1 }
            let left: Int?
            if let target = p.target, let i = index { left = barsToEnd(of: target, deck: out, index: i, left: value) } else { left = value }
            guard let left else { return }
            estimates.append(seconds(since: origin) - seconds(since: t) + Double(left) * bar - 0.5)
            if estimates.count > 3 { estimates.removeFirst() }
            key = origin.advanced(by: .seconds(estimates.reduce(0, +) / Double(estimates.count)))
        }
        var pendingStart: (deck: Int, at: ContinuousClock.Instant)?
        var lastRefresh = ContinuousClock.now
        var lastPoll = ContinuousClock.now
        func poll() {
            let now = ContinuousClock.now
            let fresh = seconds(since: lastPoll) < 0.03
            lastPoll = now
            let before = key.map { now < $0.advanced(by: .seconds(-0.25)) } ?? true
            if byGrid {
                sampleGrid(out)
                if before, let g = grids[out] { key = g.time(ofBar: endBar!) }
            } else if let v = count(out) {
                if let l = lastOut, v != l {
                    if fresh && before { anchor(v, previous: l, at: now) } else if v > l, index != nil { index! += 1 }
                }
                lastOut = v
            }
        }
        func confirmStart(wait: Bool) async throws {
            guard let ps = pendingStart else { return }
            repeat {
                if playing(ps.deck) {
                    pendingStart = nil
                    setDeckState(ps.deck, "Playing")
                    note("Deck \(ps.deck + 1) playing")
                    return
                }
                if seconds(since: ps.at) > 1.6 { throw BridgeIssue("Deck \(ps.deck + 1) didn't start. One Play press was sent.") }
                if wait { try await link.wait(0.03) }
            } while wait
        }
        while key == nil {
            try await link.wait(0.008)
            poll()
            if seconds(since: origin) > 6 { throw BridgeIssue("djay's bar countdown isn't moving on deck \(out + 1).") }
        }
        let ordered = p.steps.enumerated().sorted { ($0.element.beat, $0.offset) < ($1.element.beat, $1.offset) }
        var slamMs: Int?
        for (n, item) in ordered.enumerated() {
            let (offset, step) = item
            func due(_ s: MoveStep) -> ContinuousClock.Instant { key!.advanced(by: .seconds(s.beat * spb - s.lead(spb))) }
            while ContinuousClock.now < due(step) {
                let wait = -seconds(since: due(step))
                if wait > 1.2 { if holdUI { releaseUI() } } else { holdUI = true }
                try await link.wait(min(0.008, max(0, wait)))
                poll()
                if wait > 0.12 { try await confirmStart(wait: false) }
                if wait > 1.5, seconds(since: lastRefresh) > 0.5 { refresh(); lastRefresh = .now; poll() }
            }
            let late = seconds(since: due(step))
            if late > (step.action == "roll" ? 0.75 : 0.5) * spb, ["roll", "loopHalf"].contains(step.action) { note("Skipped a late \(step.label.lowercased())"); continue }
            let holdLimit = n + 1 < ordered.count ? max(0, -seconds(since: due(ordered[n + 1].element)) - 0.05) : nil
            if step.action == "play" {
                // Press on time and move on: the slam on the 1 must not wait for
                // djay to report the start. It is confirmed right after.
                let deck = step.deck == "out" ? out : into
                stepStarted(offset, step.label)
                if !playing(deck) {
                    setDeckState(deck, "Starting")
                    try djay.press(djay.deckName("Play / Pause", deck))
                    pendingStart = (deck, .now)
                }
                continue
            }
            if step.action == "fade" || (step.action == "xfade" && step.beat < 0 && p.lead > 0) {
                try await confirmStart(wait: true)
                guard playing(into) else { throw BridgeIssue("The incoming deck stopped before the layer.") }
                if step.action == "fade" { releaseUI() }
            }
            try await runner.perform(step, index: offset, holdLimit: holdLimit)
            if step.action == "slam", let sent = slamSent, let k = key { slamMs = Int(((seconds(since: k) - seconds(since: sent)) * 1000).rounded()) }
            poll()
        }
        try await confirmStart(wait: true)
        releaseUI()
        // The new live deck inherits the grid: at the key moment it sits on a
        // known bar of its own song (its entry section start plus the lead).
        if let k = key, let entry = p.entry, let sb = startBar(into, entry), playing(into) {
            let period = (p.steps.contains { $0.action == "sync" } ? grids[out]?.period : nil) ?? barPeriod(into)
            grids[into] = BarGrid(anchor: k, bar: sb + Double(p.keyOffset), period: period)
        }
        return MoveTiming(key: key ?? .now, slamMs: slamMs, byGrid: byGrid,
                          corrections: (grids[out]?.corrections ?? corrections0) - corrections0,
                          movedMs: Int((((grids[out]?.moved ?? moved0) - moved0) * 1000).rounded()))
    }

    /// Plays one planned transition from deck `out` to the other deck.
    private func handoff(from out: Int, plan p: HandoffPlan, index: Int, cued: Bool = false) async throws {
        let into = 1 - out
        glideDeck = nil
        refresh()
        let a = decks[out], b = decks[into]
        let bpm = a.tempo ?? a.bpm ?? 120
        let spb = 60 / max(60, bpm)
        let detail = [p.lead > 0 ? "\(p.lead) bars from \(p.entryName)" : p.entryName, p.harmony, p.tempo].filter { !$0.isEmpty }.joined(separator: " · ")
        let ordered = p.steps.enumerated().sorted { ($0.element.beat, $0.offset) < ($1.element.beat, $1.offset) }
        var labels = [String](), display = [Int](repeating: 0, count: p.steps.count)
        for (offset, step) in ordered {
            if labels.last != step.label { labels.append(step.label) }
            display[offset] = labels.count - 1
        }
        stepDisplay = display
        var m = mix
        m.technique = p.name; m.detail = detail; m.steps = labels; m.stepIndex = -1; m.toKey = nil
        mix = m
        say("\(p.name) · deck \(out + 1) → \(into + 1)" + (detail.isEmpty ? "" : " · " + detail))
        if !cued {
            if let e = p.entry, !maps[into].isEmpty { try await cueSection(into, e) } else { try await cueFirstBeat(into) }
        }
        if !p.exit.isEmpty {
            note("Key moment: \(p.exit) on deck \(out + 1)" + (p.lead > 0 ? " · deck \(into + 1) comes in \(p.lead) bars before, from its \(p.entryName)" : ""))
        }
        faderPath = []
        slamSent = nil
        let began = ContinuousClock.now
        let timing = try await runMove(p, from: out, spb: spb)
        for band in Band.allCases where originalEQ[into][Band.allCases.firstIndex(of: band)!] != nil { try? await eq(into, band, false) }
        if filterTouched.contains(into) { try? await filterReset(into) }
        if ownedLoop.contains(into) { try? await loopOff(into) }
        await restoreLoopLength(into)
        // Every move ends with only the incoming deck playing, fader across.
        if let f = faderToward(into), f < 0.99 { try await jump(to: into) }
        if playing(out) { try await pause(out) }
        await tidy(out)
        _ = try await confirmMotion(live: into)
        recentMoves.append(p.id)
        var sample = HandoffSample(from: out + 1, to: into + 1, move: p.id, seconds: seconds(since: began),
                                   paths: faderPath, outgoingPaused: !playing(out), incomingPlaying: playing(into))
        var info: [String: Any] = ["style": options.style, "keyOffset": p.keyOffset, "tail": p.tail,
                                   "bpm": [a.tempo ?? a.bpm ?? 0, b.tempo ?? b.bpm ?? 0], "key": [a.key, b.key], "tempo": p.tempo,
                                   "harmony": p.harmony, "outgoingSection": a.section, "exit": p.exit, "entry": p.entryName, "lead": p.lead]
        if let s = timing.slamMs { info["slamMs"] = s }
        info["timing"] = timing.byGrid ? "grid" : "countdown"
        info["gridCorrections"] = timing.corrections
        info["gridMovedMs"] = timing.movedMs
        sample.info = info
        evidence?.handoffs.append(sample)
        if timing.byGrid { note("Timed on the bar grid" + (timing.corrections > 0 ? " · refined \(timing.corrections)× by \(timing.movedMs) ms" : "")) }
        var done = mix; done.handoffs += 1; done.stepIndex = done.steps.count; mix = done
        say("\(p.name) done · deck \(into + 1) playing, deck \(out + 1) paused")
        if options.sync, let pitch = djay?.read(into).pitch, abs(pitch) >= 0.0005 {
            glideDeck = into
            note("Deck \(into + 1) glides back to its own tempo (\(String(format: "%+.1f", -pitch * 100)) %)")
        }
    }

    /// One step of the tempo glide: 0.1 % toward the live song's own tempo. The
    /// first nudge releases SYNC without a jump; djay keeps the current tempo.
    private func glideStep() async {
        guard let d = glideDeck, let djay, let link else { return }
        guard playing(d), !playing(1 - d) else { glideDeck = nil; return }
        guard let pitch = djay.read(d).pitch else { glideDeck = nil; return }
        if abs(pitch) < 0.0005 {
            glideDeck = nil
            note("Deck \(d + 1) is back at its own tempo")
            evidence?.feature("glide", d, "own tempo")
            return
        }
        try? link.press(.tempo(d, up: pitch < 0))
    }

    // MARK: set
    private var analysed = [String: (bpm: Double, key: String)]()
    private var recentArtists = [[String]]()

    /// Picks and loads the next song onto the silent idle deck, using the live
    /// deck's analysed BPM and key. If djay's analysis of the loaded song shows
    /// a tempo clash, another song is tried while the deck is still inaudible.
    private func loadNext(on deck: Int, against live: Int, rows: [TrackRow], used: inout Set<Int>, progress: Double) async throws -> TrackRow? {
        guard let djay, let link else { throw CancellationError() }
        var excluded = Set<Int>()
        let attempts = ["techno", "hypnotic"].contains(options.style) ? 4 : 3
        for attempt in 0..<attempts {
            refresh()
            let cur = decks[live]
            let pool = rows.filter { !used.contains($0.index) && !excluded.contains($0.index) }
            guard !pool.isEmpty else { return nil }
            let candidates: [[String: Any]] = pool.map { t in
                var meta = t.metadata
                if let known = analysed[t.title] { meta["bpm"] = known.bpm; meta["key"] = known.key }
                return meta
            }
            let current: [String: Any] = ["bpm": cur.tempo ?? cur.bpm ?? 0, "key": cur.key, "artist": cur.artist]
            let ranking = try call("rankNext", [["current": current, "candidates": candidates, "progress": progress, "shape": options.shape,
                                                 "seed": Int.random(in: 1...2_000_000_000), "recentArtists": recentArtists,
                                                 "favoriteArtists": favoriteArtists, "style": options.style]]).toArray() as? [[String: Any]] ?? []
            guard let pick = ranking.first, let i = pick["index"] as? Int, pool.indices.contains(i) else { return nil }
            let track = pool[i]
            try await load(track, on: deck)
            // A song djay hasn't seen before takes a while to analyse; its deck is silent meanwhile.
            for _ in 0..<75 where djay.read(deck).bpm == nil && link.remaining > 60 { try await link.wait(0.2) }
            let got = djay.read(deck)
            if let bpm = got.bpm { analysed[track.title] = (bpm, got.key) }
            let reason = try call("auditionReason", [options.style, cur.tempo ?? cur.bpm ?? 0, got.bpm ?? 0, cur.key, got.key]).toString() ?? ""
            let alternative = ranking.dropFirst().contains { $0["suitable"] as? Bool == true }
            if !reason.isEmpty, alternative, attempt < attempts - 1, link.remaining > 120, (djay.read(live).remaining ?? 0) > 50 {
                note("\(reason) · auditioning another song")
                excluded.insert(track.index)
                continue
            }
            used.insert(track.index)
            try await scanStructure(deck)
            return track
        }
        return nil
    }

    private func publishPlan(_ played: [TrackRow], upcoming: [TrackRow]) {
        let all = played + upcoming.filter { u in !played.contains { $0.index == u.index } }
        plan = all.enumerated().map { i, t in
            let known = analysed[t.title]
            let bpm = known?.bpm ?? t.bpm
            let key = known?.key ?? t.key
            var link = ""
            if i > 0 {
                let prev = all[i - 1]
                let pb = analysed[prev.title]?.bpm ?? prev.bpm, pk = analysed[prev.title]?.key ?? prev.key
                let tempo = (try? call("tempoRelation", [pb, bpm]).toDictionary())?["label"] as? String ?? ""
                let harmony = (try? call("keyRelation", [pk, key]).toDictionary())?["label"] as? String ?? ""
                link = [harmony, tempo].filter { !$0.isEmpty }.joined(separator: " · ")
            }
            let camelot = (try? call("camelotLabel", [key]).toString()) ?? ""
            let energy = bpm > 0 ? max(0.1, min(1, (bpm - 95) / 45)) : 0.5
            return PlanStep(id: i, title: t.title, artist: t.artist, bpm: bpm, key: camelot.isEmpty ? key : camelot, energy: energy, link: link)
        }
    }

    private var favoriteArtists = [String]()
    private var favoriteRows = [[String: Any]]()

    /// Reads djay's Favourite Songs playlist for taste, then returns to the
    /// set's playlist. Only artists and titles are kept, in memory.
    private func readFavorites(returningTo source: String) async throws {
        guard options.favorites, let djay else { return }
        guard let fav = djay.playlistNames().first(where: { ["favourite songs", "favorite songs"].contains($0.lowercased()) }),
              fav != source else { return }
        say("Reading \(fav) for taste…")
        try djay.selectPlaylist(fav)
        let rows = try await waitForTable(fav)
        favoriteRows = rows.prefix(150).map { ["title": $0.title, "artist": $0.artist] }
        favoriteArtists = rows.prefix(150).flatMap { artistsOf($0.artist) }
        try djay.selectPlaylist(source)
        note("Learned \(Set(favoriteArtists).count) favourite artists")
    }

    private func runSet(_ playlist: String) async throws {
        guard let link else { throw CancellationError() }
        try requirePausedDecks()
        guard let source = playlist.isEmpty ? djay?.selectedPlaylist() : playlist, !source.isEmpty else {
            throw BridgeIssue("Select an Apple Music playlist in djay.")
        }
        try await readFavorites(returningTo: source)
        let (name, rows) = try await readSource(source)
        selectedPlaylist = name
        note("Read \(rows.count) songs in \(Int(seconds(since: started))) s")
        let total = Double(options.minutes) * 60
        let pace = (try? call("trackShare", [total, 1, 600, options.style]).toDouble()) ?? 120
        let estimate = max(3, Int((total / max(45, pace)).rounded(.up)) + 1)
        let ordered = try order(rows, count: min(rows.count, estimate + 4), favorites: favoriteRows)
        guard ordered.count >= 2 else { throw BridgeIssue("Not enough distinct songs.") }
        var used = Set([ordered[0].index])
        var played = [ordered[0]]
        try await load(ordered[0], on: 0)
        if let bpm = djay?.read(0).bpm { analysed[ordered[0].title] = (bpm, djay?.read(0).key ?? "") }
        try await scanStructure(0)
        recentArtists = [artistsOf(ordered[0].artist)]
        publishPlan(played, upcoming: Array(ordered.dropFirst(1)))
        await quantizeOn()
        // The set opens on the first song's first downbeat.
        let opening = maps[0].firstIndex(where: { $0.name.lowercased() != "trim" && $0.bars > 0 })
        if let opening { try await cueSection(0, opening) } else { try await cueFirstBeat(0) }
        try await jump(to: 0)
        var live = 0, liveIndex = 0
        var m = mix; m.nowIndex = 0; mix = m
        try await play(0)
        if let opening { anchorGrid(0, at: opening) }
        _ = try await confirmMotion(live: 0)
        var liveFrom = ContinuousClock.now
        // The set's length counts from its first beat, not from setting up.
        link.extend(by: max(0, seconds(since: started) - 25))
        say("Set started on deck 1")
        // The second song loads and is mapped while the first plays: its deck
        // is paused and the crossfader is fully on deck 1, so nobody hears it.
        guard let second = try await loadNext(on: 1, against: 0, rows: rows, used: &used, progress: 1 / Double(estimate)) else {
            throw BridgeIssue("No second song could be loaded.")
        }
        played.append(second)
        publishPlan(played, upcoming: Array(ordered.dropFirst(2)))
        while played.count > liveIndex + 1 {
            let outgoing = played[liveIndex], incoming = played[liveIndex + 1]
            refresh()
            let r = decks[live]
            let barSeconds = 240 / max(60, r.tempo ?? r.bpm ?? 120)
            let share = (try? call("trackShare", [total, estimate, r.duration ?? outgoing.seconds, options.style]).toDouble()) ?? 120
            let lived = seconds(since: liveFrom)
            let budget = link.remaining - 20                   // seconds this move may still use
            guard budget > 40 else { break }
            let latest = max(6, budget / barSeconds - 10)
            let window = (min: max(2, (share * 0.6 - lived) / barSeconds), target: max(4, (share - lived) / barSeconds),
                          max: max(6, min((share * 1.7 - lived) / barSeconds, latest)))
            var chosen = try planNext(out: live, index: liveIndex + 1, window: window)
            if chosen == nil { chosen = try planNext(out: live, index: liveIndex + 1, window: (min: 2, target: window.target, max: latest)) }
            var p = try chosen ?? fixedPlan(nil, out: live, outgoing: outgoing, incoming: incoming, index: liveIndex + 1)
            // Cue while the other deck is still alone. A slow phrase jump
            // can eat the preparation bars. Never rush a late loop or start
            // the layer off-grid. Keep this cue and cut at the same boundary.
            if let e = p.entry, !maps[1 - live].isEmpty { try await cueSection(1 - live, e) } else { try await cueFirstBeat(1 - live) }
            if p.lead > 0, let left = barsToKey(p, deck: live), left < Double(p.lead) + 2 {
                note("Cue ran late · keeping the incoming deck silent until the phrase cut")
                let cut = try fixedPlan("cut", out: live, outgoing: outgoing, incoming: incoming, index: liveIndex + 1)
                p = HandoffPlan(id: "cut", name: "Phrase cut", steps: cut.steps.filter { $0.action != "sync" },
                                target: left > 0 ? p.target : cut.target, entry: p.entry, entryName: p.entryName,
                                tempo: p.tempo, harmony: p.harmony, exit: left > 0 ? p.exit : "")
            }
            var shown = mix
            shown.technique = ""; shown.steps = []; shown.stepIndex = -1
            shown.next = p.name + (p.exit.isEmpty ? "" : " · " + p.exit)
            shown.detail = [p.entryName, p.lead > 0 ? "\(p.lead)-bar lead" : "", p.harmony, p.tempo].filter { !$0.isEmpty }.joined(separator: " · ")
            mix = shown
            note("Next: \(p.name)" + (p.exit.isEmpty ? "" : " on \(p.exit)") + (p.entryName.isEmpty ? "" : " · incoming from its \(p.entryName)"))
            // The move begins with its first step in reach: bars before the key moment.
            let needBars = Int((-(p.steps.map(\.beat).min() ?? 0) / 4).rounded(.up)) + 2
            // Ride the live song to the move, reading its clock every 10 ms so
            // its bar grid stays fitted, gliding its tempo home meanwhile.
            var lastCheck = ContinuousClock.now.advanced(by: .seconds(-1)), lastGlide = ContinuousClock.now
            while true {
                if seconds(since: lastCheck) >= 0.5 {
                    lastCheck = .now
                    refresh()
                    guard decks[live].playing else { throw BridgeIssue("The live deck stopped. Control released.") }
                    if let f = faderToward(live), f < 0.95 { throw BridgeIssue("The crossfader moved. Relay released control.") }
                }
                guard let toKey = barsToKey(p, deck: live) else { break }
                let shown = Int(toKey.rounded(.up))
                if mix.toKey != shown { var mm = mix; mm.toKey = shown; mix = mm }
                if toKey <= Double(max(p.lead + 3, needBars)) { break }
                if glideDeck != nil, seconds(since: lastGlide) >= 0.9 { lastGlide = .now; await glideStep() }
                try await link.wait(0.01)
                sampleGrid(live)
            }
            try await handoff(from: live, plan: p, index: liveIndex + 1, cued: true)
            live = 1 - live; liveIndex += 1
            liveFrom = ContinuousClock.now
            recentArtists = Array((recentArtists + [artistsOf(incoming.artist)]).suffix(4))
            var now = mix; now.nowIndex = liveIndex; now.next = ""; now.toKey = nil; mix = now
            if link.remaining > 75, let next = try await loadNext(on: 1 - live, against: live, rows: rows, used: &used,
                                                                    progress: min(1, Double(liveIndex + 1) / Double(estimate))) {
                played.append(next)
                publishPlan(played, upcoming: [])
            }
        }
        // Let the last song settle at its own tempo before handing back.
        while glideDeck != nil, link.remaining > 4 {
            await glideStep()
            try await idle(0.9)
        }
        await restoreSync()
        await restoreQuantize()
        evidence?.completed = true
        evidence?.finalPaused = !playing(0) && !playing(1)
        say("Set complete · \(mix.handoffs) transitions. The last song keeps playing.")
    }

    private func artistsOf(_ name: String) -> [String] {
        ((try? call("artistList", [name]).toArray()) as? [String]) ?? [name.lowercased()]
    }

    private func runCheck() async throws {
        guard let link else { throw CancellationError() }
        try requirePausedDecks()
        let (name, rows) = try await readSource(nil)
        selectedPlaylist = name
        let ordered = try order(rows.filter { $0.seconds == 0 || $0.seconds > 75 }, count: 3, favorites: [])
        guard ordered.count >= 3 else { throw BridgeIssue("The check needs three songs over 75 seconds.") }
        evidence?.titles = 3
        try await load(ordered[0], on: 0)
        try await scanStructure(0)
        try await load(ordered[1], on: 1)
        try await scanStructure(1)
        await quantizeOn()
        let opening = maps[0].firstIndex(where: { $0.name.lowercased() != "trim" && $0.bars > 0 })
        if let opening { try await cueSection(0, opening) }
        try await jump(to: 0)
        evidence?.faderStart = djay?.crossfader()
        try await play(0)
        if let opening { anchorGrid(0, at: opening) }
        _ = try await confirmMotion(live: 0)
        try await idle(5)
        try await handoff(from: 0, plan: try fixedPlan("blend", out: 0, outgoing: ordered[0], incoming: ordered[1], index: 1), index: 1)
        try await load(ordered[2], on: 0)
        try await scanStructure(0)
        _ = try await confirmMotion(live: 1)
        try await idle(4)
        try await handoff(from: 1, plan: try fixedPlan("native", out: 1, outgoing: ordered[1], incoming: ordered[2], index: 2), index: 2)
        try await idle(3)
        // As at the end of a set: put SYNC back while the last song still plays.
        await restoreSync()
        try await pause(0)
        _ = try await confirmMotion(live: nil)
        await cleanUp(after: false)
        evidence?.finalPaused = true
        evidence?.completed = true
        say("Check finished · 3 loads, 2 handoffs, both decks paused.")
        _ = link
    }

    private func runExtras() async throws {
        guard let djay, let link else { throw CancellationError() }
        try requirePausedDecks()
        let (name, rows) = try await readSource(nil)
        selectedPlaylist = name
        let ordered = try order(rows.filter { $0.seconds == 0 || $0.seconds > 90 }, count: 2, favorites: [])
        guard ordered.count >= 2 else { throw BridgeIssue("The feature check needs two songs.") }
        try await load(ordered[0], on: 0)
        try await load(ordered[1], on: 1)
        try await jump(to: 0)
        try await play(0)
        _ = try await confirmMotion(live: 0)
        // Each feature is independent, but losing control ends the whole check.
        func attempt(_ label: String, _ body: () async throws -> Void) async throws {
            do { try await body(); note("✓ " + label) }
            catch {
                if link.cancelled || error is CancellationError || (try? link.ensureControl()) == nil { throw error }
                note("✗ " + label + " · " + error.localizedDescription); evidence?.feature(label, 0, "failed")
            }
        }
        try await attempt("sync") { try await sync(1); try await unsync(1) }
        try await attempt("sections") {
            let map = try await scanStructure(1)
            guard map.count >= 3 else { throw BridgeIssue("djay showed no sections for deck 2.") }
        }
        try await attempt("bass kill") { try await eq(0, .low, true); try await idle(1.5); try await eq(0, .low, false) }
        try await attempt("mid and high kills") {
            try await eq(0, .mid, true); try await idle(1); try await eq(0, .mid, false)
            try await eq(0, .high, true); try await idle(1); try await eq(0, .high, false)
        }
        try await attempt("crossfader centre and back") { try await crossfade(0.5, toward: 1); try await idle(1); try await jump(to: 0) }
        try await attempt("filter rise") {
            for _ in 0..<6 { try await filterStep(0, 1); try await idle(0.25) }
            try await filterReset(0)
        }
        try await attempt("tempo nudge and glide back") {
            let before = djay.read(0).pitch ?? 0
            for _ in 0..<3 { try link.press(.tempo(0, up: true)); try await idle(0.25) }
            guard (djay.read(0).pitch ?? before) > before + 0.002 else { throw BridgeIssue("The tempo nudge didn't move deck 1.") }
            glideDeck = 0
            for _ in 0..<12 where glideDeck != nil { await glideStep(); try await idle(0.3) }
            guard abs(djay.read(0).pitch ?? 1) < 0.0005 else { throw BridgeIssue("Deck 1 didn't glide back to its own tempo.") }
            evidence?.feature("tempo", 0, "restored")
        }
        try await attempt("16-beat loop released on the bar") {
            let bar = try await nextBar(0)
            try await waitUntil(bar)
            try await loopSet(0, beats: 16)
            try await idle(60 / (decks[0].tempo ?? 120) * 20)
            try await loopOff(0)
            await restoreLoopLength(0)
        }
        try await attempt("filter sweep") {
            let before = djay.read(0).filter ?? 0.5
            try djay.step(djay.deckName("Filter", 0), up: true, times: 4); try await idle(1.2)
            let mid = djay.read(0).filter ?? before
            try djay.step(djay.deckName("Filter", 0), up: false, times: 4); try await idle(0.3)
            guard mid > before + 0.15, abs((djay.read(0).filter ?? 0) - before) < 0.011 else { throw BridgeIssue("Filter didn't sweep and return.") }
            evidence?.feature("filter", 0, "restored")
        }
        try await attempt("loop build 4 → 2 → 1") {
            let bar = try await nextBar(0)
            try await waitUntil(bar)
            try await loopSet(0, beats: 4); try await idle(60 / ((decks[0].tempo ?? 120)) * 4)
            try await loopHalf(0); try await idle(60 / ((decks[0].tempo ?? 120)) * 2)
            try await loopHalf(0); try await idle(60 / ((decks[0].tempo ?? 120)) * 2)
            try await loopOff(0)
            await restoreLoopLength(0)
            evidence?.feature("build", 0, "restored")
        }
        try await attempt("echo") { try await fx(0, true); try await idle(1.5); try await fx(0, false) }
        try await attempt("beat jump") {
            let before = djay.read(0).remaining ?? 0
            try link.press(.beatJump(0, forward: true)); try await idle(0.6)
            let after = djay.read(0).remaining ?? before
            guard before - after > 4 else { throw BridgeIssue("Beat jump didn't move the playhead.") }
            evidence?.feature("jump", 0, "seek")
            try link.press(.beatJump(0, forward: false)); try await idle(0.4)
        }
        try await attempt("loop roll") { try await roll(0, size: 3, seconds: 60 / (decks[0].tempo ?? 120)) }
        try await attempt("bass-swap blend") {
            try await handoff(from: 0, plan: try fixedPlan("blend", out: 0, outgoing: ordered[0], incoming: ordered[1], index: 1), index: 1)
        }
        try await attempt("brake stop") { try await brake(1); try await idle(2.5) }
        if playing(0) { try await pause(0) }
        if playing(1) { try await pause(1) }
        await cleanUp(after: false)
        evidence?.finalPaused = !playing(0) && !playing(1)
        evidence?.completed = true
        say("Feature check finished.")
    }
}
