import AppKit
import JavaScriptCore

private extension TrackRow {
    var analysisID: String { AnalysisCache.id(title: title, artist: artist) }
}

// App flow: connecting to djay, reading the playlist, loading songs and the set runner.
extension Engine {
    // MARK: connection
    func connect(seconds: Double) async throws {
        js = try loadPlanner()
        let link = try await DjayLink.connect(seconds: seconds, background: options.background)
        link.log = { [weak self] line in self?.note(line) }
        self.link = link
        let controls = DjayControls(link: link)
        link.windowRebound = { [weak controls] in controls?.rescan() }
        link.automationActive = { [weak self] in self?.rampsActive == true || self?.crossfaderState.pending != nil }
        link.automationPulse = { [weak self] in try self?.automationTick() }
        link.mixing = { [weak self] in
            guard let moves = self?.movesState else { return true }
            return moves.running && !moves.solo
        }
        link.resumed = { [weak self] pause in self?.holdTempoRide(for: pause) }
        link.loadExpected = { [weak self] in
            guard let flow = self?.flowState else { return false }
            return flow.hasControl && (flow.loadingTitle != nil || flow.pendingStream != nil)
        }
        controls.rescan()
        djay = controls
        structureState.cache = SectionStore.load(djay: link.djayVersion)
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
                    Task { @MainActor in
                        self?.note("Released when djay left the foreground")
                        self?.stop()
                    }
                }
            })
        } else {
            note("Mixing in the background · Relay only controls djay")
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
            guard let a = controls.toggleState("Sync", 0), let b = controls.toggleState("Sync", 1) else {
                caps["sync"] = false
                return
            }
            initialSync = [a, b]
            evidence?.syncBefore = initialSync
        }
    }

    func describeCapabilities(_ c: DjayControls) -> [String] {
        var out = [String]()
        let r = c.read(0)
        out.append("Transport · Play / Pause both decks, state readable")
        out.append("Crossfader · " + (c.crossfader().map { "\(Int($0 * 100))% readable, steppable" } ?? "not readable"))
        out.append("EQ · " + (r.eq.allSatisfy { $0 != nil } ? "low, mid, high readable; kill keys" : "not visible"))
        out.append("Filter · " + (r.filter != nil ? "readable, steppable" : "not visible"))
        out.append("Loops · " + (r.loopBeats.map { "length \($0.formatted()) beats; on/off, half, double" } ?? "not visible"))
        out.append("Sync · " + (c.has("Sync, Deck 1") ? "readable" : "not visible"))
        out.append("Sections · " + (c.has("Section, Deck 1") ? "names and bar countdown" : "not visible"))
        out.append("FX · " + (caps["fx"] == true ? "Echo, Flanger and Gate in djay's FX bar, proven when a set starts" : "not available"))
        out.append("Library · " + (c.playlistTable != nil ? "song table visible" : "song table hidden") + (c.sourceIsAppleMusic ? ", Apple Music selected" : ""))
        return out
    }

    // MARK: library and loading
    /// The owner may look around in djay's library while a song plays. The
    /// next load needs the set's playlist, so wait for it as long as the song
    /// allows. Nothing is pressed or selected for them.
    func waitForPlaylist() async throws {
        guard let djay, let link, let live = flowState.live, let name = selectedPlaylist else { return }
        var asked = false
        while djay.sourceSelection == false || djay.playlistMatches(name) == false {
            guard runway(live) > FlowPolicy.reserve(bar: barPeriod(live)) else { return }    // load() says what is missing
            if !asked {
                asked = true
                evidence?.feature("library.wait", live, "another view is open")
                note("Another library view is open · waiting for the set's playlist")
            }
            say("Open the set's playlist in djay again, so Relay can load the next song")
            try await link.wait(0.4)
            try await checkLive(live)
        }
        if asked { note("The set's playlist is back"); djay.rescan() }
    }

    func waitForTable(_ playlist: String, limit: Int = 240, skipping known: Set<Int> = [],
                      within budget: Double = .infinity) async throws -> [TrackRow] {
        guard let djay, let link else { throw CancellationError() }
        let reading = ContinuousClock.now
        let preview = limit == 24 && flowState.live == nil
        // Adding to a list that already works: whatever goes wrong here, the
        // set goes on with the songs it knows.
        let adding = !known.isEmpty
        for _ in 0..<(adding ? 4 : 40) {
            djay.rescan()
            if djay.selectedPlaylist() == playlist {
                var count = 0, moved = false
                var inspected = ContinuousClock.now
                let rows = try await djay.tracks(limit: limit, skipping: known) {
                    defer { count += 1 }
                    if self.rampsActive {
                        // Yield to the same guarded mixer pulse between rows.
                        try await link.wait(0.001)
                    } else if count.isMultiple(of: 8) { await Task.yield() }
                    guard self.flowState.hasControl, !link.cancelled else { throw CancellationError() }
                    if self.seconds(since: inspected) > 0.35 {
                        try await link.recoveringWindow {}
                        guard djay.sourceIsAppleMusic, djay.selectedPlaylist() == playlist else {
                            if adding { moved = true; return false }
                            self.flowState.hasControl = false
                            throw BridgeIssue("The playlist changed while reading songs.")
                        }
                        if let live = self.flowState.live {
                            try await self.checkLive(live)
                            self.refresh()
                            guard self.preparationTimeAvailable() > (adding ? 6 : 18) else { return false }
                        }
                        inspected = .now
                    }
                    // Leave time for both loads. The sample is distributed
                    // over the whole table even when the budget ends early.
                    if preview && count >= 8 && self.seconds(since: reading) > 2.1 { return false }
                    return self.seconds(since: reading) < budget
                }
                // Rows of another playlist must never join this one.
                if adding { return !moved && djay.sourceIsAppleMusic && djay.selectedPlaylist() == playlist ? rows : [] }
                if !rows.isEmpty {
                    guard djay.sourceIsAppleMusic, djay.selectedPlaylist() == playlist else {
                        flowState.hasControl = false
                        throw BridgeIssue("The source changed before the next load.")
                    }
                    return rows
                }
            }
            try await link.wait(0.25)
        }
        if adding { return [] }
        throw BridgeIssue("djay didn't show the songs in “\(playlist)”.")
    }

    /// Adds songs that Relay hasn't read yet, spread over the playlist, for at
    /// most `budget` seconds. True once every song is known.
    func readMore(_ rows: inout [TrackRow], of playlist: String, within budget: Double) async throws -> Bool {
        guard let djay else { throw CancellationError() }
        try await waitForPlaylist()
        let more = try await waitForTable(playlist, skipping: Set(rows.map(\.index)), within: budget)
        let total = min(240, djay.playlistCount)
        if !more.isEmpty {
            recallAnalysis(more)
            rows = (rows + more).sorted { $0.index < $1.index }
            note("Read \(more.count) more songs · \(rows.count) of \(total)")
        }
        return total > 0 && rows.count >= total
    }

    func normalized(_ s: String) -> String {
        s.precomposedStringWithCanonicalMapping.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Only a verified stream timeout is recoverable. A changed selection,
    /// lost window or a takeover must never fall through to the next row.
    struct StreamUnavailable: LocalizedError {
        var errorDescription: String? { "djay couldn't load that song on the silent deck." }
    }

    /// The silent deck changed on its own after a stream timeout: the late
    /// stream arrived. Nothing was loaded; settle and choose again.
    struct DeckSettling: LocalizedError {
        var errorDescription: String? { "The silent deck was still loading an earlier song." }
    }

    /// djay can deliver a slow song after Relay stopped waiting for it, and it
    /// starts some songs as they load. The song Relay itself asked for, on the
    /// deck the crossfader mutes, is Relay's own late delivery: nobody hears
    /// it, and it is not the owner taking over.
    func isLateSong(_ deck: Int, _ r: DeckReading) -> Bool {
        flowState.pendingStream == deck && flowState.live != deck && !flowState.pendingTitle.isEmpty &&
            normalized(r.title) == flowState.pendingTitle && (faderToward(deck) ?? 1) <= 0.005
    }

    /// Throws DeckSettling while a late song plays by itself. Called right
    /// before a check that would take a second playing deck for the owner.
    func yieldToLateSong() throws {
        guard let deck = flowState.pendingStream, let r = djay?.read(deck), r.playKnown, r.playing,
              isLateSong(deck, r) else { return }
        throw DeckSettling()
    }

    /// Silent work on the parked decks. If a late song starts by itself
    /// meanwhile, pause it and do the work again from the beginning.
    func settling<T>(_ work: () async throws -> T) async throws -> T {
        for _ in 0..<2 {
            do { return try await work() } catch is DeckSettling {
                guard let deck = flowState.pendingStream else { throw DeckSettling() }
                try await settleSilentDeck(deck)
            }
        }
        return try await work()
    }

    func load(_ requested: TrackRow, on deck: Int) async throws {
        guard let djay, let link else { throw CancellationError() }
        try await link.recoveringWindow {}
        try await waitForPlaylist()
        if flowState.pendingStream == deck { try yieldToLateSong() }
        guard !playing(deck) else {
            flowState.hasControl = false
            throw BridgeIssue("Deck \(deck + 1) is playing. Relay only loads a paused deck.")
        }
        let other = 1 - deck
        if let live = flowState.live {
            guard live == other else { throw BridgeIssue("Relay won't replace the live deck.") }
            try await checkLive(live)
        }
        let before = refresh()
        guard before.allSatisfy({ $0.playKnown }), !before[deck].playing,
              before[other].playing == (flowState.live == other) else {
            flowState.hasControl = false
            throw BridgeIssue("Transport changed before loading. Control released.")
        }
        guard requested.index >= 0, !normalized(requested.title).isEmpty,
              let name = selectedPlaylist, !name.isEmpty else {
            flowState.hasControl = false
            throw BridgeIssue("Show the selected Apple Music playlist in djay.")
        }
        if let expected = flowState.loadedTitles[deck], normalized(before[deck].title) != expected {
            if isLateSong(deck, before[deck]) { throw DeckSettling() }
            flowState.hasControl = false
            throw BridgeIssue("The silent song changed. Control released.")
        }
        // An FX or library redraw can temporarily remove the AX tables.
        // Only retry missing readings. Never reselect a playlist, search
        // by title, or replay a selection or Load shortcut.
        func libraryRow(selected: Bool) async throws -> (AXUIElement, TrackRow) {
            let position = faderToward(deck)
            let began = ContinuousClock.now
            for attempt in 0...2 {
                if attempt > 0 {
                    try await link.wait(0.08)
                    try await link.recoveringWindow { djay.rescan() }
                }
                guard flowState.hasControl, !link.cancelled, !Task.isCancelled else { throw CancellationError() }
                let source = djay.sourceSelection, playlist = djay.playlistMatches(name)
                guard source != false, playlist != false, selectedPlaylist == name else {
                    flowState.hasControl = false
                    throw BridgeIssue("The music source or playlist changed. Control released.")
                }
                if let table = djay.playlistTable, let current = djay.track(at: requested.index) {
                    let rows = selected ? elements(table, "AXSelectedRows") : []
                    guard current.index == requested.index, current.title == requested.title,
                          current.artist.isEmpty || current.artist == requested.artist,
                          rows.isEmpty || (rows.count == 1 && CFEqual(rows[0], current.row)) else {
                        flowState.hasControl = false
                        throw BridgeIssue("The playlist row or selection changed. Nothing loaded.")
                    }
                    // Without an artist we can only trust the original AX row.
                    if source == true, playlist == true, current.artist == requested.artist,
                       !current.artist.isEmpty || CFEqual(current.row, requested.row), !selected || !rows.isEmpty {
                        if attempt > 0 { note("Apple Music playlist verified after a redraw.") }
                        return (table, current)
                    }
                }
                if seconds(since: began) >= 0.8 { break }
                try checkBeforeSelection(position)
            }
            flowState.hasControl = false
            throw BridgeIssue("Can't verify the selected Apple Music playlist and song. Nothing loaded.")
        }
        func checkBeforeSelection(_ position: Double?) throws {
            let target = djay.read(deck), source = djay.read(other)
            guard let position, faderToward(deck) == position,
                  source.playKnown, source.playing == before[other].playing,
                  normalized(source.title) == normalized(before[other].title) else {
                flowState.hasControl = false
                throw BridgeIssue("The crossfader or other deck changed. Nothing loaded.")
            }
            guard target.playKnown, !target.playing, target.remaining == before[deck].remaining,
                  normalized(target.title) == normalized(before[deck].title) else {
                if target.playKnown, isLateSong(deck, target) { throw DeckSettling() }
                flowState.hasControl = false
                throw BridgeIssue("Deck state changed. Nothing selected.")
            }
        }
        let position = faderToward(deck)
        var binding = try await libraryRow(selected: false)
        // djay may auto-play on load. Mask even the opening track, moving
        // the fader only when both decks have been verified idle.
        if !before[other].playing, (position ?? 1) > 0.005 {
            try checkBeforeSelection(position)
            try await jump(to: other)
            binding = try await libraryRow(selected: false)
        }
        guard let p = faderToward(deck), p <= 0.005 else {
            flowState.hasControl = false
            throw BridgeIssue("Can't verify deck \(deck + 1) is silent. Relay won't load it.")
        }
        setDeckState(deck, "Loading")
        let alerts = link.loadAlerts
        // djay refused this song and Relay closed the alert: choose another.
        func checkAccepted() throws {
            guard link.loadAlerts != alerts else { return }
            flowState.pendingTitle = normalized(requested.title)
            flowState.previousTitle = normalized(before[deck].title)
            throw StreamUnavailable()
        }
        try await link.recoveringWindow {
            try checkBeforeSelection(p)
            guard let current = djay.playlistTable, CFEqual(current, binding.0),
                  djay.sourceIsAppleMusic, djay.selectedPlaylist() == name else {
                flowState.hasControl = false
                throw BridgeIssue("The song list changed. Nothing selected.")
            }
            try link.selectRow(binding.1.row, in: current)
        }
        try await link.wait(0.15)
        let (table, track) = try await libraryRow(selected: true)
        let want = normalized(track.title)
        try await link.recoveringWindow {
            let selected = elements(table, "AXSelectedRows")
            guard let current = djay.playlistTable, CFEqual(current, table), djay.selectedPlaylist() == name,
                  selected.count == 1, CFEqual(selected[0], track.row), normalized(djay.rowTitle(track.row)) == want,
                  djay.sourceIsAppleMusic else {
                flowState.hasControl = false
                throw BridgeIssue("The song selection changed. Nothing loaded.")
            }
            // Selection and redraws took time. Validate the actual target
            // again immediately before the only Load shortcut.
            let target = djay.read(deck), source = djay.read(other)
            guard source.playKnown, source.playing == before[other].playing,
                  normalized(source.title) == normalized(before[other].title),
                  let muted = faderToward(deck), muted <= 0.005 else {
                flowState.hasControl = false
                throw BridgeIssue("Deck state changed. Nothing loaded.")
            }
            guard target.playKnown, !target.playing, target.remaining == before[deck].remaining,
                  normalized(target.title) == normalized(before[deck].title) else {
                // Only Relay's own timed-out stream may still change this
                // masked deck. Any other change is a takeover.
                if target.playKnown, isLateSong(deck, target) { throw DeckSettling() }
                flowState.hasControl = false
                throw BridgeIssue("Deck state changed. Nothing loaded.")
            }
            try link.press(.load(deck))
        }
        flowState.loadingTitle = want
        defer { flowState.loadingTitle = nil }
        flowState.progress[deck] = PlaybackProgress()
        maps[deck] = []; grids[deck] = nil; lastPress[deck] = nil
        flowState.observedBoundary[deck] = 0
        flowState.loadedTitles[deck] = nil
        var stable = 0, autoPlayed = false
        var duration: Double?, arrival: ContinuousClock.Instant?
        let began = ContinuousClock.now
        let startupRoom = flowState.loadDeadline.map { max(0, -seconds(since: $0)) } ?? .infinity
        let timeout = min(12, max(2, min(startupRoom, preparationTimeAvailable())))
        while seconds(since: began) < timeout {
            try await link.wait(0.12)
            try checkAccepted()
            let r = djay.read(deck)
            guard let silent = faderToward(deck), silent <= 0.005 else {
                flowState.hasControl = false
                throw BridgeIssue("The crossfader moved. Relay released control.")
            }
            let arrived = normalized(r.title) == want
            if arrived, arrival == nil { arrival = .now }
            if r.playing {
                guard arrived || isLateSong(deck, r) else {
                    flowState.hasControl = false
                    throw BridgeIssue("Unexpected playback during loading. Control released.")
                }
                if arrived { autoPlayed = true }
            }
            if r.playKnown, normalized(r.title) == want, (r.duration ?? 0) > 0, (r.remaining ?? 0) > 0 {
                stable = duration == r.duration ? stable + 1 : 1
                duration = r.duration
            } else { stable = 0 }
            // djay starts each song by itself, 0.75 to 0.9 s after its title
            // appears. Wait for that, so it is paused here and not in the
            // middle of cueing.
            if stable >= 2, seconds(since: began) >= 0.6,
               autoPlayed || arrival.map({ seconds(since: $0) >= 1.5 }) ?? false { break }
        }
        try await link.recoveringWindow {}
        try checkAccepted()
        let loaded = djay.read(deck)
        let source = djay.read(other)
        guard let muted = faderToward(deck), muted <= 0.005, source.playKnown,
              source.playing == before[other].playing, normalized(source.title) == normalized(before[other].title) else {
            flowState.hasControl = false
            throw BridgeIssue("The mixer changed while a song loaded. Control released.")
        }
        guard stable >= 2, loaded.playKnown, normalized(loaded.title) == want,
              loaded.duration == duration, (loaded.remaining ?? 0) > 0 else {
            // Slow, not taken over: the deck shows the old song, nothing yet, or
            // one that Relay asked for, which djay may have started already.
            let selected = elements(table, "AXSelectedRows")
            let title = normalized(loaded.title), own = title == want || isLateSong(deck, loaded)
            guard seconds(since: began) >= timeout || title == want, loaded.playKnown, !loaded.playing || own,
                  selected.count == 1, CFEqual(selected[0], track.row), normalized(djay.rowTitle(track.row)) == want,
                  own || FlowPolicy.settlingTitle(title, requested: want, previous: normalized(before[deck].title)) else {
                flowState.hasControl = false
                throw BridgeIssue("Unexpected song or playback on deck \(deck + 1). Control released.")
            }
            flowState.pendingTitle = want
            flowState.previousTitle = normalized(before[deck].title)
            throw StreamUnavailable()
        }
        try await parkLoaded(deck, want: want, autoPlayed: autoPlayed, checkAccepted: checkAccepted)
    }

    /// The requested song is on the muted deck. Pause it if djay started it,
    /// return it to the start and hand the deck to the set.
    private func parkLoaded(_ deck: Int, want: String, autoPlayed early: Bool, checkAccepted: () throws -> Void) async throws {
        guard let djay, let link else { throw CancellationError() }
        flowState.loadingTitle = want
        defer { flowState.loadingTitle = nil }
        var autoPlayed = early
        var r = djay.read(deck)
        for _ in 0..<3 {
            if playing(deck) {
                autoPlayed = true
                try await pause(deck)
            }
            let parked = try await link.recoveringWindow {
                let now = djay.read(deck)
                guard now.playKnown, normalized(now.title) == want, let p = faderToward(deck), p <= 0.005 else {
                    throw BridgeIssue("Can't verify the silent deck before cueing.")
                }
                // djay started it only now: pause it first.
                if now.playing { return false }
                try djay.menu(["Deck \(deck + 1)", "Go to Beginning"])
                return true
            }
            guard parked else { continue }
            for _ in 0..<12 {
                try await link.wait(0.12)
                try checkAccepted()
                r = djay.read(deck)
                if r.playKnown, r.playing || (r.elapsed ?? 99) <= 1.5 { break }
            }
            if !r.playing || normalized(r.title) != want { break }
        }
        let atStart = (r.elapsed ?? 99) <= 1.5
        guard normalized(r.title) == want, r.playKnown, !r.playing, atStart else {
            throw BridgeIssue("Can't confirm deck \(deck + 1) parked at the start.")
        }
        evidence?.loads.append(LoadSample(deck: deck + 1, titleMatched: true, autoPlayed: autoPlayed, paused: !r.playing, atStart: atStart, capturedSeconds: seconds(since: started)))
        if autoPlayed { note("djay started deck \(deck + 1) on load · Relay paused it and returned to the start") }
        flowState.loadedTitles[deck] = want
        structureState.loadedAt[deck] = .now
        link.songLoaded()
        await recoverPads(deck)
        if autoPlayed {
            if flowState.pendingStream == deck { flowState.pendingStream = nil }
            flowState.pendingTitle = ""
        } else {
            // djay starts every song it loads (303 of 303 so far), and this
            // one hasn't started yet: keep expecting it.
            flowState.pendingStream = deck
            flowState.pendingTitle = want
        }
        flowState.previousTitle = ""
        setDeckState(deck, "Loaded")
        if flowState.jumpOriginal[deck] == nil { try await prepareJumpSize() }
        refresh()
    }

    /// djay turns down about one load in twelve, often right after a mix, and
    /// has taken the next one every time so far. A song that it turned down in
    /// one set loaded normally in the next. So the same song gets a second try.
    func tryLoad(_ track: TrackRow, on deck: Int, again: Bool = false) async throws -> Bool {
        guard let link else { throw CancellationError() }
        let alerts = link.loadAlerts, want = normalized(track.title)
        var slow = false
        do {
            try await load(track, on: deck)
            rememberLoad(track, refused: false)
            return true
        } catch is StreamUnavailable {
            flowState.pendingStream = deck
            slow = link.loadAlerts == alerts          // djay didn't refuse it
            if !slow, again { rememberLoad(track, refused: true) }
            note(slow ? "Deck \(deck + 1) is slow to load · giving it a moment"
                      : "djay refused a song for deck \(deck + 1) · " + (again ? "trying another song" : "asking once more"))
        } catch is DeckSettling {
            note("A late song arrived on deck \(deck + 1) · choosing again")
        }
        let started = try await settleSilentDeck(deck)
        if slow, link.loadAlerts == alerts, flowState.loadedTitles[deck] == want,
           (decks[deck].duration ?? 0) > 0, (decks[deck].remaining ?? 0) > 0 {
            do {
                try await parkLoaded(deck, want: want, autoPlayed: started) {
                    if link.loadAlerts != alerts { throw StreamUnavailable() }
                }
                note("The slow song arrived on deck \(deck + 1)")
                return true
            } catch is StreamUnavailable {
                try await settleSilentDeck(deck)
            }
        }
        if !slow, !again, link.loadAlerts != alerts {
            flowState.loadRetries += 1
            evidence?.extra["loadRetries"] = flowState.loadRetries
            return try await tryLoad(track, on: deck, again: true)
        }
        flowState.loadSkips += 1
        setDeckState(deck, decks[deck].title.isEmpty ? "Idle" : "Paused")
        return false
    }

    /// After a timeout, Apple Music may still deliver the song, and djay may
    /// start it. Pause it if so, and wait until the masked deck is unchanged
    /// for three readings (bounded), so the next load sees a still deck.
    /// Returns true if djay had started the late song.
    @discardableResult
    func settleSilentDeck(_ deck: Int) async throws -> Bool {
        guard let djay, let link else { throw CancellationError() }
        var last: (title: String, remaining: Double?)?
        var still = 0, limit = 4.0, started = false
        let began = ContinuousClock.now
        while seconds(since: began) < limit, still < 3 {
            try await link.wait(0.41)
            guard let muted = faderToward(deck), muted <= 0.005 else {
                flowState.hasControl = false
                throw BridgeIssue("The crossfader moved. Relay released control.")
            }
            if let live = flowState.live {
                try await checkLive(live)
            } else {
                let source = djay.read(1 - deck)
                guard source.playKnown, !source.playing, normalized(source.title) == flowState.loadedTitles[1 - deck] else {
                    flowState.hasControl = false
                    throw BridgeIssue("The other deck changed after a timeout. Control released.")
                }
            }
            let r = djay.read(deck)
            guard r.playKnown else { still = 0; continue }
            guard flowState.pendingStream == deck else {
                flowState.hasControl = false
                throw BridgeIssue("No pending load on this deck. Control released.")
            }
            if r.playing, isLateSong(deck, r) {
                // The song is Relay's own request and the deck is muted, so
                // this can't be music that anybody hears or chose to start.
                flowState.loadedTitles[deck] = nil
                flowState.loadingTitle = flowState.pendingTitle
                defer { flowState.loadingTitle = nil }
                try await pause(deck)
                try await link.recoveringWindow {
                    guard isLateSong(deck, djay.read(deck)), djay.toggleState("Play / Pause", deck) == false else { return }
                    try djay.menu(["Deck \(deck + 1)", "Go to Beginning"])
                }
                started = true
                note("djay started a late song on deck \(deck + 1) · Relay paused it and returned to the start")
                last = nil
                still = 0
                limit = max(limit, seconds(since: began) + 4)
                continue
            }
            guard !r.playing, djay.sourceIsAppleMusic, djay.selectedPlaylist() == selectedPlaylist,
                  isLateSong(deck, r) || FlowPolicy.settlingTitle(normalized(r.title), requested: flowState.pendingTitle, previous: flowState.previousTitle) else {
                // Another song, or one that Relay didn't start: the owner's.
                flowState.hasControl = false
                throw BridgeIssue("Playback or selection changed after a timeout. Control released.")
            }
            let now = (title: normalized(r.title), remaining: r.remaining)
            if let l = last, l.title == now.title, l.remaining == now.remaining { still += 1 } else {
                still = 0
                // A title that just arrived still gets its clock and length.
                if last != nil { limit = min(8, max(limit, seconds(since: began) + 2.5)) }
            }
            last = now
        }
        guard still >= 3, let last else {
            flowState.hasControl = false
            throw BridgeIssue("The silent deck didn't settle. Control released.")
        }
        flowState.loadedTitles[deck] = last.title
        // The song came and has had its self-start: nothing more is expected.
        if started, last.title == flowState.pendingTitle { flowState.pendingStream = nil }
        refresh()
        return started
    }

    // MARK: beat jump size
    /// Relay's silent section jumps (mapping and cueing) need djay's beat
    /// jump at Phrase. The size is the owner's setting: record it, step to
    /// Phrase through the deck's own menu with a read-back after every press,
    /// and put it back at the end. A missing menu leaves the size alone.
    func jumpSize(_ deck: Int) -> String? {
        guard let djay, let raw = djay.value(djay.deckName("Beat Jump Forward", deck)) else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ["loop size", "phrase"].contains(value.lowercased()) || Parse.beats(value) != nil else { return nil }
        return value
    }

    /// One Increase or Decrease Length press. Returns the new reading, the
    /// same reading at the end of djay's ladder, or nil if the menu is absent.
    func stepJumpSize(_ deck: Int, up: Bool, from current: String) async throws -> String? {
        guard let djay, let link else { throw CancellationError() }
        let path = ["Deck \(deck + 1)", "Beat Jump", up ? "Increase Length" : "Decrease Length"]
        // djay sometimes reports this menu unavailable for a moment.
        var available = djay.menuAvailable(path)
        for _ in 0..<5 where !available {
            try await link.wait(0.2)
            available = djay.menuAvailable(path)
        }
        guard available else { return nil }
        try await link.recoveringWindow {
            guard flowState.hasControl, jumpSize(deck) == current else {
                flowState.hasControl = false
                throw BridgeIssue("Beat jump size changed. Control released.")
            }
            try djay.menu(path)
        }
        // Record the dispatch before a redraw can interrupt the readback.
        flowState.jumpChanged.insert(deck)
        for _ in 0..<8 {
            try await link.wait(0.1)
            if let now = jumpSize(deck), now != current { return now }
        }
        return jumpSize(deck) == current ? current : nil
    }

    /// Walk down djay's ladder to a length in beats, or back up to Phrase
    /// (nil), with every press read back. The way is remembered, so cleanup can
    /// undo it from any rung.
    func setJumpSize(_ deck: Int, beats: Int?) async throws -> Bool {
        for _ in 0..<8 {
            guard let now = jumpSize(deck) else { return false }
            if beats.map({ Parse.beats(now) == Double($0) }) ?? (now.lowercased() == "phrase") { return true }
            if beats != nil {
                guard let next = try await stepJumpSize(deck, up: false, from: now), next != now else { return false }
                flowState.jumpSteps[deck].append((from: now, to: next, up: false))
            } else {
                guard let last = flowState.jumpSteps[deck].last, last.to == now,
                      try await stepJumpSize(deck, up: !last.up, from: now) == last.from else { return false }
                flowState.jumpSteps[deck].removeLast()
                if last.from == flowState.jumpOriginal[deck] { flowState.jumpChanged.remove(deck) }
            }
        }
        return false
    }

    func prepareJumpSize() async throws {
        for deck in 0...1 where flowState.jumpOriginal[deck] == nil {
            guard djay?.toggleState("Play / Pause", deck) == false, let original = jumpSize(deck) else { continue }
            flowState.jumpOriginal[deck] = original
            guard original.lowercased() != "phrase" else { continue }
            var current = original
            var reached = false
            search: for up in [true, false] {
                for _ in 0..<12 {
                    guard djay?.toggleState("Play / Pause", deck) == false else {
                        flowState.hasControl = false
                        throw BridgeIssue("A deck started during beat jump preparation. Control released.")
                    }
                    guard let next = try await stepJumpSize(deck, up: up, from: current) else {
                        if jumpSize(deck) == current { break } // menu unavailable at this end
                        break search
                    }
                    if next == current { break }
                    flowState.jumpSteps[deck].append((from: current, to: next, up: up))
                    current = next
                    if current.lowercased() == "phrase" {
                        reached = true
                        break search
                    }
                }
            }
            if reached {
                flowState.jumpPrepared.insert(deck)
                evidence?.feature("beatJump", deck, "Phrase from " + original)
                note("Deck \(deck + 1) beat jump set to Phrase for this set")
            } else {
                evidence?.feature("beatJump", deck, "Phrase unavailable")
                note("Deck \(deck + 1) beat jump couldn't reach Phrase · song maps may be partial")
                if jumpSize(deck) == original { flowState.jumpChanged.remove(deck) }
            }
        }
        caps["phraseJump"] = (0...1).allSatisfy { jumpSize($0)?.lowercased() == "phrase" }
    }

    /// Put the owner's size back. Never after a takeover, Release or a failed guard.
    func restoreJumpSize() async {
        guard !flowState.jumpChanged.isEmpty, flowState.hasControl, let link, !link.cancelled,
              !Task.isCancelled, (try? link.ensureControl()) != nil else { return }
        for deck in flowState.jumpChanged.sorted() {
            guard let original = flowState.jumpOriginal[deck] else { continue }
            do {
                // Only reverse steps whose preceding and resulting values
                // have both been measured. Never search blindly on cleanup.
                for step in flowState.jumpSteps[deck].reversed() {
                    guard let current = jumpSize(deck), current != original, current == step.to,
                          try await stepJumpSize(deck, up: !step.up, from: current) == step.from else { break }
                }
            } catch {
                note("Beat jump size not restored · control ended")
                return
            }
            if jumpSize(deck) == original {
                flowState.jumpChanged.remove(deck)
                evidence?.feature("beatJump", deck, "restored")
                note("Deck \(deck + 1) beat jump size restored")
            } else {
                evidence?.feature("beatJump", deck, "restore failed")
                note("Deck \(deck + 1) beat jump size could not be restored · set it in djay")
            }
        }
    }

    // MARK: modes
    func run(_ mode: Mode) async throws {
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
            _ = try await verifyStart(allowAdoption: false)
            try await prepareJumpSize()
            try await runCheck()
        case .extras:
            try await connect(seconds: 330)
            _ = try await verifyStart(allowAdoption: false)
            try await prepareJumpSize()
            try await runExtras()
        }
    }

    func requirePausedDecks() throws {
        try yieldToLateSong()
        let r = refresh()
        guard r.allSatisfy({ $0.playKnown }) else { throw BridgeIssue("djay isn't showing both Play buttons.") }
        guard !r[0].playing, !r[1].playing else {
            guard flowState.hasControl else { throw BridgeIssue("Pause both decks in djay first. Nothing was changed.") }
            flowState.hasControl = false
            throw BridgeIssue("A deck started while Relay was preparing both. Control released.")
        }
    }

    /// Remembers djay's measured tempo and key for this set and for later sets.
    func learn(_ track: TrackRow, _ bpm: Double, _ key: String) {
        guard (40...250).contains(bpm), !track.title.isEmpty else { return }
        let id = track.analysisID
        if let known = analysed[id], known.bpm == bpm, known.key == key { return }
        analysed[id] = (bpm, key)
        analysisCache.record(title: track.title, artist: track.artist, bpm: bpm, key: key)
        analysisCache.save()
    }

    /// A song that djay refused twice in a row is tried last for two weeks.
    /// Each refusal costs about three seconds of the song that is playing.
    func rememberLoad(_ track: TrackRow, refused: Bool) {
        if refusedSongs.record(track.analysisID, refused: refused) { refusedSongs.save() }
    }

    func refusedLast(_ rows: [TrackRow]) -> [TrackRow] {
        rows.filter { !refusedSongs.contains($0.analysisID) } + rows.filter { refusedSongs.contains($0.analysisID) }
    }

    func recallAnalysis(_ rows: [TrackRow]) {
        if refusedSongs.seen.isEmpty { refusedSongs = RefusedSongs.load() }
        if analysisCache.entries.isEmpty { analysisCache = AnalysisCache.load() }
        var known = 0
        for row in rows {
            let id = row.analysisID
            if analysed[id] == nil, let hit = analysisCache.entries[id] {
                analysed[id] = (hit.bpm, hit.key)
                known += 1
            }
        }
        if known > 0 { note("Tempo and key already known for \(known) songs from earlier sets") }
    }

    func readSource(_ playlist: String?, limit: Int = 240) async throws -> (String, [TrackRow]) {
        guard let djay else { throw CancellationError() }
        guard djay.sourceIsAppleMusic else { throw BridgeIssue("Select Apple Music in djay's Library.") }
        let name = playlist ?? djay.selectedPlaylist()
        guard let name, !name.isEmpty else { throw BridgeIssue("Select an Apple Music playlist in djay.") }
        try djay.selectPlaylist(name)
        let rows = try await waitForTable(name, limit: limit)
        guard rows.count >= 2 else { throw BridgeIssue("“\(name)” needs at least two songs.") }
        recallAnalysis(rows)
        return (name, rows)
    }

    func order(_ rows: [TrackRow], count: Int, favorites: [[String: Any]]) throws -> [TrackRow] {
        let metadata = rows.map { row -> [String: Any] in
            var meta = row.metadata
            if let known = analysed[row.analysisID] { meta["bpm"] = known.bpm; meta["key"] = known.key }
            return meta
        }
        let r = try call("planSet", [metadata, favorites, min(200, max(2, count)), options.shape, Int.random(in: 1...2_000_000_000), options.style]).toDictionary() ?? [:]
        guard let idx = r["order"] as? [Int], !idx.isEmpty, idx.allSatisfy({ rows.indices.contains($0) }) else { throw BridgeIssue("No valid set order.") }
        let notes = r["notes"] as? [[String: Any]] ?? []
        let ordered = idx.map { rows[$0] }
        plan = ordered.enumerated().map { i, t in
            let n = notes.indices.contains(i) ? notes[i] : [:]
            let link = [n["harmony"] as? String ?? "", n["tempo"] as? String ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            let hit = analysed[t.analysisID]
            return PlanStep(id: i, title: t.title, artist: t.artist, bpm: hit?.bpm ?? t.bpm, key: n["key"] as? String ?? hit?.key ?? t.key,
                            energy: (n["energy"] as? Double) ?? 0.5, link: link)
        }
        let shape = ["flow": "Flow", "lift": "Rise", "arc": "Arc", "peak": "Peak"][options.shape] ?? "Flow"
        planSummary = "\(shape) · \(rows.count) read · \(plan.filter { $0.bpm > 0 }.count) with BPM · \(r["keys"] as? Int ?? 0) with key"
        return ordered
    }

    // MARK: set preparation

    /// A set that the owner starts joins the one song they are hearing. A deck
    /// that the crossfader mutes is only parked first. A runner, check or
    /// extras session never takes control of a playing deck.
    func verifyStart(allowAdoption: Bool) async throws -> Int? {
        guard let link, let djay else { throw CancellationError() }
        func takeControl() {
            flowState.hasControl = true
            link.sessionGate = { [weak self] in
                guard self?.flowState.hasControl == true else { throw CancellationError() }
            }
        }
        for _ in 0..<3 {
            let before = refresh()
            let decision = FlowPolicy.start(playing: before.map { $0.playKnown ? $0.playing : nil },
                                            fader: djay.crossfader(), allowAdoption: allowAdoption)
            switch decision {
            case .refuse:
                throw BridgeIssue(!allowAdoption ? "Pause both decks in djay first. Nothing was changed."
                    : before.allSatisfy { $0.playKnown && $0.playing } ? "Two songs are playing at once. Pause one in djay, then start again."
                    : "Relay can't read djay's Play buttons and crossfader. Show both decks in djay, then start again.")
            case .quiet(let muted):
                takeControl()
                try await parkMutedDeck(muted)
            case .ease(let live):
                takeControl()
                try await bringFader(to: live)
            case .paused:
                // Protect a playing deck even if its first Play reading was stale.
                try await link.wait(1.2)
                try requirePausedDecks()
                for i in 0...1 {
                    guard before[i].title == decks[i].title, before[i].remaining == decks[i].remaining,
                          decks[i].title.isEmpty || decks[i].remaining != nil else {
                        throw BridgeIssue("A deck changed during startup. Nothing was changed.")
                    }
                }
                takeControl()
                flowState.loadedTitles = decks.map { normalized($0.title) }
                return nil
            case .adopt(let live):
                let r = before[live]
                guard !r.title.isEmpty, let remaining = r.remaining, remaining > 45,
                      !r.loopOn, djay.toggleState("Loop", live) == false, (r.tempo ?? r.bpm) != nil else {
                    throw BridgeIssue("The live deck needs a readable tempo and clock, with its loop off and time for the next song.")
                }
                // Control may be held already, after parking a muted deck.
                flowState.loadedTitles = before.map { normalized($0.title) }
                try await confirmAdoption(live, before: before)
                takeControl()
                flowState.live = live
                flowState.loadedTitles = decks.map { normalized($0.title) }
                followPartialMap(live)
                observeLiveSection(live, reading: decks[live])
                return live
            }
        }
        flowState.hasControl = false
        throw BridgeIssue("djay's decks kept changing while Relay started. Pause both, then start again.")
    }

    /// The owner pressed Start while a deck plays that the crossfader fully
    /// mutes. One Pause press, checked again right before it.
    private func parkMutedDeck(_ deck: Int) async throws {
        guard let djay, let link else { throw CancellationError() }
        let title = djay.read(deck).title, other = djay.toggleState("Play / Pause", 1 - deck)
        try await link.recoveringWindow {
            guard djay.toggleState("Play / Pause", deck) == true, let share = faderToward(deck), share <= 0.005,
                  other != nil, djay.toggleState("Play / Pause", 1 - deck) == other, djay.read(deck).title == title else {
                flowState.hasControl = false
                throw BridgeIssue("The decks changed as Relay started. Nothing was changed.")
            }
            try djay.press(djay.deckName("Play / Pause", deck))
        }
        for _ in 0..<30 {
            try await link.wait(0.05)
            if djay.toggleState("Play / Pause", deck) == false {
                note("Deck \(deck + 1) was playing with the crossfader away from it · Relay paused it")
                return
            }
        }
        flowState.hasControl = false
        throw BridgeIssue("Deck \(deck + 1) didn't pause. One Pause press was sent.")
    }

    /// One song plays with the crossfader part-way: bring the fader over to it
    /// in djay's own 2% steps, so its level only rises, and smoothly.
    private func bringFader(to live: Int) async throws {
        guard let djay, let link else { throw CancellationError() }
        for _ in 0..<60 {
            guard let share = faderToward(live), djay.toggleState("Play / Pause", live) == true,
                  djay.toggleState("Play / Pause", 1 - live) == false else {
                flowState.hasControl = false
                throw BridgeIssue("The decks changed as Relay started. Control released.")
            }
            if share >= 0.995 {
                note("Crossfader brought over to deck \(live + 1)")
                return
            }
            try link.press(.crossfadeStep(live == 1 ? .right : .left))
            for _ in 0..<12 {
                try await link.wait(0.03)
                if let now = faderToward(live), now > share + 0.001 { break }
            }
        }
        flowState.hasControl = false
        throw BridgeIssue("The crossfader didn't follow. Move it fully to the playing deck, then start again.")
    }

    func confirmAdoption(_ live: Int, before: [DeckReading]) async throws {
        guard let link else { throw CancellationError() }
        try await link.wait(1.25)
        try await checkLive(live)
        let after = refresh()
        let other = 1 - live
        guard before[live].title == after[live].title, let now = after[live].remaining, let prior = before[live].remaining,
              now < prior, now > 45, !after[live].loopOn, before[other].title == after[other].title,
              after[other].playKnown, !after[other].playing, after[other].remaining == before[other].remaining,
              let fader = faderToward(live), fader >= 0.995 else {
            throw BridgeIssue("Can't confirm one live deck and one silent deck. Nothing was changed.")
        }
    }

    /// An adopted song may not be in the chosen playlist. Its plan entry is
    /// display-only (negative row index) and can never be sent to load().
    func adoptedRow(_ live: Int) throws -> TrackRow {
        let r = decks[live]
        guard let djay, let title = djay.element(djay.deckName("Title", live)) else {
            throw BridgeIssue("Can't identify the song already playing.")
        }
        return TrackRow(row: title, index: -1, title: r.title, artist: r.artist,
                        bpm: r.bpm ?? r.tempo ?? 0, key: r.key, seconds: r.duration ?? 0, genre: "")
    }

    func followPartialMap(_ live: Int) {
        let mapped = Double(maps[live].reduce(0) { $0 + $1.bars }) * barPeriod(live)
        let duration = decks[live].duration ?? 0
        let partial = grids[live] == nil || maps[live].count < 3 || mapped < duration * 0.85
        if partial, flowState.observeDeck == live { return }
        flowState.observeDeck = partial ? live : nil
        flowState.observedIndex = nil
        flowState.lastBars = nil
        flowState.observedReading = nil
        flowState.observedLength = nil
    }

    /// For a song already in progress, only record sections observed in
    /// playback. Do not seek it to discover future sections.
    func observeLiveSection(_ deck: Int, reading r: DeckReading) {
        guard deck == flowState.observeDeck, r.playKnown, r.playing, !r.loopOn,
              normalized(r.title) == flowState.loadedTitles[deck],
              let left = r.sectionBars, left > 0, normalized(r.section) != "trim" else { return }
        let label = r.section.isEmpty ? "Phrase" : r.section
        // djay redraws the name and the count separately, so one reading can
        // pair a new name with the old count. Act on a change only when two
        // readings in a row agree on it.
        let prior = flowState.observedReading
        flowState.observedReading = (label, left)
        let steady = prior.map { $0.label == label && (0...2).contains($0.left - left) } ?? false
        if !maps[deck].indices.contains(flowState.observedIndex ?? -1) {
            flowState.observedIndex = locate(deck, r)
        }
        if let i = flowState.observedIndex {
            let reset = left > (flowState.lastBars ?? left)
            // A label can arrive mid-phrase. Keep the measured boundary,
            // even if djay briefly hides it again during analysis.
            if !reset, maps[deck][i].name == "Phrase", !r.section.isEmpty {
                maps[deck][i] = SongSection(name: label, bars: maps[deck][i].bars)
            }
            if reset || (!r.section.isEmpty && maps[deck][i].name != label) {
                guard steady, let prior else { return }
                let next = i + 1
                if next == maps[deck].count {
                    let shown = max(prior.left, left)
                    let counted = countedBars(deck, next, left: left).flatMap { (shown...shown + 2).contains($0) ? $0 : nil }
                    maps[deck].append(SongSection(name: label, bars: counted ?? shown))
                    flowState.observedIndex = next
                } else if maps[deck][next].name == label || r.section.isEmpty || maps[deck][next].name == "Phrase" {
                    if maps[deck][next].name == "Phrase", !r.section.isEmpty {
                        maps[deck][next] = SongSection(name: label, bars: maps[deck][next].bars)
                    }
                    flowState.observedIndex = next
                } else {
                    flowState.observedIndex = locate(deck, r)
                }
                flowState.observedLength = nil
            } else if steady, i == maps[deck].count - 1, !mapIsComplete(deck),
                      let bars = countedBars(deck, i, left: left), bars != maps[deck][i].bars {
                // A scan that stopped early has only djay's paused count for
                // its last section. The live countdown is right.
                if let seen = flowState.observedLength, seen.index == i, seen.bars == bars {
                    maps[deck][i] = SongSection(name: maps[deck][i].name, bars: bars)
                } else { flowState.observedLength = (i, bars) }
            }
        } else if maps[deck].isEmpty {
            flowState.observedBoundary[deck] = Double(left)
            maps[deck] = [SongSection(name: label, bars: left)]
            flowState.observedIndex = 0
        }
        // Otherwise an unlocated reading on a mapped song: not a new section.
        flowState.lastBars = left
        // An adopted track has no Relay Play press. Use a relative bar
        // coordinate within the observed prefix. sampleGrid refines phase
        // from clock edges and the countdown as the track continues.
        if grids[deck] == nil, let i = flowState.observedIndex, let end = startBar(deck, i + 1),
           let bpm = r.tempo ?? r.bpm, bpm > 0 {
            let bar = end - Double(left) + 0.5
            grids[deck] = BarGrid(anchor: .now, bar: bar, period: 240 / bpm, provisional: true)
        }
    }

    /// A live section's length: from where it starts on the grid to where
    /// djay's countdown says it ends. nil until the grid has found its bar.
    private func countedBars(_ deck: Int, _ index: Int, left: Int) -> Int? {
        guard let grid = grids[deck], !grid.provisional, let start = startBar(deck, index) else { return nil }
        // The countdown includes the bar that is playing.
        let bars = Int((grid.bar(at: .now) + Double(left) - 0.5 - start).rounded())
        return (left...left + 64).contains(bars) ? bars : nil
    }

    var flowPreparationExpired: Bool {
        flowState.preparationDeadline.map { ContinuousClock.now >= $0 } ?? false
    }

    /// Reserve both music and session time for a phrase-aligned handoff,
    /// including eight bars of overlap. Scans never consume the reserve.
    func preparationTimeAvailable() -> Double {
        guard let live = flowState.live else { return .infinity }
        return max(0, runway(live) - FlowPolicy.reserve(bar: barPeriod(live)))
    }

    func mapForSet(_ deck: Int, budget: Double) async throws {
        guard budget > 0.7 else { return }
        flowState.preparationDeadline = .now.advanced(by: .seconds(budget))
        defer { flowState.preparationDeadline = nil }
        try await settling { _ = try await scanStructure(deck) }
        if flowPreparationExpired { note("Map time reserved for the next transition") }
    }

    func sameLane(_ bpm: Double?, _ next: Double?) -> Bool {
        guard let bpm, let next, FlowPolicy.inLane(bpm, next) else { return false }
        if let techniques = js?.objectForKeyedSubscript("RelayTechniques"), !techniques.isUndefined,
           let tempo = techniques.objectForKeyedSubscript("tempo"), !tempo.isUndefined, let fn = tempo.objectForKeyedSubscript("inLane"), !fn.isUndefined {
            guard let answer = fn.call(withArguments: [bpm, next, 0.06]), js?.exception == nil else {
                js?.exception = nil
                return false
            }
            return answer.isBoolean && answer.toBool()
        }
        return true
    }

    /// Never fold half/double-time. A synced deck can display a matching
    /// tempo while hiding an unsafe change when SYNC later disengages.
    func safePair(_ live: DeckReading, _ incoming: DeckReading) -> Bool {
        let now = live.tempo ?? live.bpm
        return sameLane(now, incoming.bpm) && sameLane(now, incoming.tempo ?? incoming.bpm)
            && sameLane(live.bpm, incoming.bpm)
    }

    // A repeated credit is allowed only for the particular row selected
    // after the distinct alternatives ran out. The loaded credits must
    // still agree with the library. A changed reserve gets no exception.
    func artistFits(_ row: TrackRow, measured: String, previous: Set<String>, allowShared: Bool) -> Bool {
        let actual = Set(artistsOf(measured))
        let listed = Set(artistsOf(row.artist))
        if previous.isDisjoint(with: actual) && previous.isDisjoint(with: listed) { return true }
        return allowShared && !actual.isEmpty && actual == listed && !previous.isDisjoint(with: listed)
    }

    /// How many songs with a known tempo could follow this one.
    func followers(of track: TrackRow, bpm: Double, in rows: [TrackRow]) -> Int {
        let artists = Set(artistsOf(track.artist))
        return rows.filter { other in
            guard other.index != track.index, other.seconds == 0 || other.seconds > 60 else { return false }
            let next = analysed[other.analysisID]?.bpm ?? other.bpm
            return next > 0 && sameLane(bpm, next) && tempoBan(bpm, native: bpm, next: next, progress: 0).isEmpty &&
                artists.isDisjoint(with: artistsOf(other.artist))
        }.count
    }

    /// Loads the opener on deck 1. An opener whose measured tempo leaves the
    /// set nowhere to go is swapped once, still silent, for a connected song.
    func loadOpening(_ ordered: [TrackRow], from rows: [TrackRow], used: inout Set<Int>) async throws -> TrackRow {
        guard let link else { throw CancellationError() }
        var queue = refusedLast(ordered), swapped = false
        while !queue.isEmpty {
            let track = queue.removeFirst()
            guard !used.contains(track.index) else { continue }
            used.insert(track.index)
            guard try await tryLoad(track, on: 0), (decks[0].remaining ?? 0) > 60 else { continue }
            let listed = analysed[track.analysisID]?.bpm ?? track.bpm
            // Only an unlisted tempo is worth a short wait for djay's analysis.
            let asked = ContinuousClock.now
            while decks[0].bpm == nil, listed == 0, seconds(since: asked) < 1.5 {
                try await link.wait(0.15)
                refresh()
            }
            if let bpm = decks[0].bpm { learn(track, bpm, decks[0].key) }
            let bpm = decks[0].bpm ?? listed
            if !swapped, seconds(since: started) < 9, bpm == 0 || followers(of: track, bpm: bpm, in: rows) < 3,
               let better = (queue + rows).first(where: { t in
                   let known = analysed[t.analysisID]?.bpm ?? t.bpm
                   return !used.contains(t.index) && known > 0 && (t.seconds == 0 || t.seconds > 60) &&
                       followers(of: t, bpm: known, in: rows) >= 3
               }) {
                swapped = true
                note("Opening song has too few tempo matches · choosing a connected one")
                queue.insert(better, at: 0)
                continue
            }
            return track
        }
        throw BridgeIssue("No opening song could be loaded.")
    }

    /// Rank only candidates that can follow the current artist and tempo.
    /// Unknown library tempos are eligible for silent analysis, never play.
    func ranked(_ rows: [TrackRow], against live: Int, used: Set<Int>, progress: Double) throws -> [TrackRow] {
        let cur = decks[live], now = cur.tempo ?? cur.bpm
        let previous = Set((recentArtists.last ?? []) + artistsOf(cur.artist))
        var distinct = [TrackRow](), shared = [TrackRow]()
        var counts = ["rows": rows.count]
        for t in rows {
            guard !used.contains(t.index) else { counts["used", default: 0] += 1; continue }
            let title = normalized(t.title)
            guard !title.isEmpty, title != normalized(cur.title), !flowState.playedTitles.contains(title) else {
                counts["repeat", default: 0] += 1; continue
            }
            guard t.seconds == 0 || t.seconds > 60 else { counts["short", default: 0] += 1; continue }
            let bpm = analysed[t.analysisID]?.bpm ?? t.bpm
            if bpm == 0 { counts["unknownTempo", default: 0] += 1 }
            guard bpm == 0 || now == nil || (sameLane(now, bpm) && sameLane(cur.bpm ?? now, bpm)) else {
                counts["outsideTempo", default: 0] += 1; continue
            }
            // Known before loading it: four such songs cost 8 s of a live turn.
            if bpm > 0, let now, !tempoBan(now, native: cur.bpm ?? now, next: bpm, progress: progress).isEmpty {
                counts["slower", default: 0] += 1; continue
            }
            if previous.isDisjoint(with: artistsOf(t.artist)) { distinct.append(t) } else { shared.append(t) }
        }
        counts["distinct"] = distinct.count
        counts["shared"] = shared.count
        flowState.search.scan = counts
        flowState.search.tempo = now
        flowState.search.native = cur.bpm
        let pool = distinct.isEmpty ? shared : distinct
        guard !pool.isEmpty else { return [] }
        let candidates: [[String: Any]] = pool.map { t in
            var meta = t.metadata
            if let known = analysed[t.analysisID] { meta["bpm"] = known.bpm; meta["key"] = known.key }
            return meta
        }
        let current: [String: Any] = ["bpm": now ?? 0, "nativeBpm": cur.bpm ?? 0, "key": cur.key, "artist": cur.artist]
        let ranking = try call("rankNext", [["current": current, "candidates": candidates, "progress": progress, "shape": options.shape,
                                            "seed": Int.random(in: 1...2_000_000_000), "recentArtists": recentArtists,
                                            "favoriteArtists": favoriteArtists, "style": options.style,
                                            "start": flowState.setStartBpm ?? now ?? 0]]).toArray() as? [[String: Any]] ?? []
        let order = ranking.compactMap { $0["index"] as? Int }
        guard order.count == pool.count, Set(order) == Set(pool.indices) else {
            // Only the preferred order is lost. Every candidate still has
            // to pass the same live deck and tempo checks before a mix.
            flowState.search.reject("invalidRanking")
            return refusedLast(pool)
        }
        if flowState.search.lastResort, let now {
            func gap(_ t: TrackRow) -> Double { abs((analysed[t.analysisID]?.bpm ?? t.bpm) / now - 1) }
            return refusedLast(pool.filter { analysed[$0.analysisID] != nil || $0.bpm > 0 }.sorted { gap($0) < gap($1) })
        }
        return refusedLast(order.map { pool[$0] })
    }

    /// The owner's rule: never a slower, half-time or out-of-lane switch, even
    /// when few songs are left. The planner's reason, or "" if the song may follow.
    func tempoBan(_ live: Double, native: Double, next: Double, progress: Double) -> String {
        let reason = (try? call("auditionReason", [options.style, live, next, "", "",
                                                   ["nativeBpm": native, "live": live, "progress": progress,
                                                    "start": flowState.setStartBpm ?? live]]).toString()) ?? ""
        return FlowPolicy.bansTempo(reason, change: next / live - 1, lastResort: flowState.search.lastResort) ? reason : ""
    }

    /// The tempos that the set could go on with after this mix: songs it hasn't
    /// played, and the earliest ones, which may come again if those run out.
    func tempos(of rows: [TrackRow], used: Set<Int>, played: [TrackRow]) -> [String: [Double]] {
        let done = Set(played.map { normalized($0.title) })
        let again = Set(FlowPolicy.encores(played: played.map { normalized($0.title) }, blocked: done))
        var out: [String: [Double]] = ["fresh": [], "again": []]
        for t in rows {
            let bpm = analysed[t.analysisID]?.bpm ?? t.bpm, title = normalized(t.title)
            guard bpm > 0, t.seconds == 0 || t.seconds > 60 else { continue }
            if again.contains(title) { out["again"]!.append(bpm) }
            else if !used.contains(t.index), !done.contains(title) { out["fresh"]!.append(bpm) }
        }
        return out
    }

    /// True if songs wait outside the lane only because the live song's tempo
    /// is still on its way to where this mix wants it.
    func opensLane(_ live: Int, rows: [TrackRow], used: Set<Int>, progress: Double) -> Bool {
        guard glideDeck != nil || tempoState.gliding != nil, let now = decks[live].tempo, let own = decks[live].bpm,
              let goal = glideGoal.map({ own * (1 + $0) }), abs(now / goal - 1) > 0.004 else { return false }
        func fits(_ tempo: Double, _ bpm: Double) -> Bool {
            sameLane(tempo, bpm) && sameLane(own, bpm) && tempoBan(tempo, native: own, next: bpm, progress: progress).isEmpty
        }
        return rows.contains { t in
            let bpm = analysed[t.analysisID]?.bpm ?? t.bpm
            return bpm > 0 && !used.contains(t.index) && !flowState.playedTitles.contains(normalized(t.title)) &&
                (t.seconds == 0 || t.seconds > 60) && !fits(now, bpm) && fits(goal, bpm)
        }
    }

    /// The only path that preloads before the first Play. Both players are
    /// parked. A failed or slow masked load never becomes a guessed match.
    func pausedCandidate(_ rows: [TrackRow], used: inout Set<Int>, limit: Int,
                         deadline: ContinuousClock.Instant, progress: Double) async throws -> TrackRow? {
        guard let link else { throw CancellationError() }
        try requirePausedDecks()
        flowState.loadDeadline = deadline
        defer { flowState.loadDeadline = nil }
        for _ in 0..<limit {
            guard -seconds(since: deadline) > 2.1, let candidate = try ranked(rows, against: 0, used: used, progress: progress).first else { break }
            used.insert(candidate.index)
            guard try await tryLoad(candidate, on: 1) else { continue }
            try requirePausedDecks()
            let analysis = min(deadline, .now.advanced(by: .seconds(7)))
            while (decks[0].bpm == nil || decks[1].bpm == nil), ContinuousClock.now < analysis {
                try await link.wait(0.15)
                try requirePausedDecks()
            }
            guard ownsPair(), (faderToward(0) ?? 0) >= 0.995 else {
                flowState.hasControl = false
                throw BridgeIssue("The parked decks changed during analysis.")
            }
            let r = decks[1]
            if let bpm = r.bpm { learn(candidate, bpm, r.key) }
            guard (r.remaining ?? 0) > 60, safePair(decks[0], r),
                  artistFits(candidate, measured: r.artist, previous: Set(artistsOf(decks[0].artist)),
                             allowShared: flowState.search.onlyShared) else {
                flowState.search.reject("preloadRejected")
                continue
            }
            flowState.search.sharedIndex = flowState.search.onlyShared ? candidate.index : nil
            return candidate
        }
        return nil
    }

    func loadNext(on deck: Int, against live: Int, rows: [TrackRow], used: inout Set<Int>, progress: Double,
                  preloaded: TrackRow? = nil) async throws -> TrackRow? {
        guard let link else { throw CancellationError() }
        var attempted = Set<Int>()
        var queued = preloaded
        // Keep at most one measured in-lane alternative. After testing the
        // other candidates, reload it once and repeat every hard check.
        var reserve: (track: TrackRow, cost: Double, shared: Bool)?
        var preferReserve = false
        var skipped = 0
        while attempted.count < 12 || reserve != nil {
            try await checkLive(live)
            refresh()
            let room = runway(live)
            guard room >= 14 * barPeriod(live) + 6 else { flowState.search.reject("shortRunway"); return nil }
            let choices = try ranked(rows, against: live, used: used.union(attempted), progress: progress)
            let returning = queued == nil && reserve != nil &&
                (preferReserve || choices.isEmpty || attempted.count >= 3 || preparationTimeAvailable() <= 30 ||
                    (flowState.search.onlyShared && reserve?.shared == false))
            guard let track = returning ? reserve?.track : queued ?? choices.first else { return nil }
            let acceptsShared = returning ? reserve?.shared == true
                : (queued == nil ? flowState.search.onlyShared : flowState.search.sharedIndex == track.index)
            if returning {
                reserve = nil
                preferReserve = false
                note("Rechecking the closest measured song on the parked deck")
            }
            attempted.insert(track.index)
            do {
                if queued != nil {
                    queued = nil
                    guard ownsPair(), decks[deck].playKnown, !decks[deck].playing,
                          normalized(decks[deck].title) == normalized(track.title),
                          CueProof.atStart(decks[deck]), (faderToward(deck) ?? 1) <= 0.005 else {
                        flowState.hasControl = false
                        throw BridgeIssue("The prepared second song changed before playback. Control released.")
                    }
                } else {
                    guard try await tryLoad(track, on: deck) else {
                        flowState.search.reject("unavailable"); used.insert(track.index); continue
                    }
                }
                let began = ContinuousClock.now
                while decks[deck].bpm == nil || (decks[live].tempo ?? decks[live].bpm) == nil {
                    guard seconds(since: began) < 14, preparationTimeAvailable() > 0.8 else { break }
                    try await link.wait(0.25)
                    try await checkLive(live)
                    refresh()
                }
                let got = decks[deck]
                if let bpm = got.bpm { learn(track, bpm, got.key) }
                guard got.playKnown, !got.playing, normalized(got.title) == normalized(track.title) else {
                    flowState.hasControl = false
                    throw BridgeIssue("The incoming deck changed during analysis.")
                }
                let prior = Set((recentArtists.last ?? []) + artistsOf(decks[live].artist))
                flowState.search.auditions += 1
                guard safePair(decks[live], got) else {
                    let missing = decks[live].bpm == nil || got.bpm == nil
                    flowState.search.reject(missing ? "tempoMissing" : "tempoMismatch")
                    note(missing ? "Silent audition skipped · waiting for measured BPM" : "Silent audition skipped · tempo outside the lane")
                    continue
                }
                guard (got.remaining ?? 0) > 60, !flowState.playedTitles.contains(normalized(got.title)),
                      normalized(got.title) != normalized(decks[live].title) else {
                    flowState.search.reject("shortOrRepeated")
                    note("Silent audition skipped · song too short or already played")
                    continue
                }
                guard artistFits(track, measured: got.artist, previous: prior, allowShared: acceptsShared) else {
                    flowState.search.reject("artistChanged")
                    note("Silent audition skipped · artist credit changed")
                    continue
                }
                let liveTempo = decks[live].tempo ?? decks[live].bpm ?? 0
                var reason = try call("auditionReason", [options.style, liveTempo, got.bpm ?? 0, decks[live].key, got.key,
                                                         ["nativeBpm": decks[live].bpm ?? 0, "live": liveTempo,
                                                          "progress": progress, "start": flowState.setStartBpm ?? liveTempo]]).toString() ?? ""
                // The same rule on the tempo that djay measured. Those songs are
                // skipped, not settled for.
                if FlowPolicy.bansTempo(reason, change: (got.bpm ?? 0) / max(1, liveTempo) - 1, lastResort: flowState.search.lastResort) {
                    flowState.search.reject("tempoPolicy")
                    note("Silent audition skipped · \(reason.lowercased())")
                    continue
                }
                if flowState.search.lastResort { reason = "" }
                if !returning, !reason.isEmpty, let native = got.bpm, liveTempo > 0 {
                    let harmony = (try? call("keyRelation", [decks[live].key, got.key]).toDictionary())?["score"] as? Double ?? 0.5
                    let cost = abs(native / liveTempo - 1) * 100 + 2 * (1 - harmony)
                    if reserve == nil || cost < reserve!.cost { reserve = (track, cost, acceptsShared) }
                    if choices.contains(where: { $0.index != track.index }), attempted.count < 3, preparationTimeAvailable() > 45 {
                        note("Auditioning a closer match")
                        continue
                    }
                    // A weaker second choice should not displace a better first
                    // one when there is still time for one bounded recheck.
                    if let best = reserve, best.track.index != track.index, preparationTimeAvailable() > 18 {
                        preferReserve = true
                        continue
                    }
                    reserve = nil
                }
                try await checkLive(live)
                refresh()
                let initialBudget = 14.65 - seconds(since: started)
                if evidence?.extra["bothDecksReadySeconds"] == nil, initialBudget > 0.8 {
                    try await mapForSet(deck, budget: min(initialBudget, preparationTimeAvailable()))
                } else {
                    try await mapForSet(deck, budget: min(35, preparationTimeAvailable()))
                }
                // djay labels sections a little after the BPM. While the live song
                // has runway, wait for the labels and map again (silent deck), so
                // the first move is planned from the incoming song's structure.
                let mapWait = ContinuousClock.now
                var lastReport = -10.0, tries = 0
                while maps[deck].isEmpty, seconds(since: mapWait) < 25, preparationTimeAvailable() > 40 {
                    try await link.wait(seconds(since: started) < 15 ? 0.25 : 0.75)
                    try await checkLive(live)
                    refresh()
                    let waited = seconds(since: mapWait)
                    // djay names this song's sections, but no jump could be proven.
                    if tries >= 3, preparationTimeAvailable() > 60, attempted.count < 4 { break }
                    if waited - lastReport >= 6 {
                        lastReport = waited
                        let d = decks[deck]
                        note("Deck \(deck + 1) waiting for djay · BPM \(d.bpm == nil ? "no" : "yes") · label \(d.section.isEmpty ? "none" : d.section) \(d.sectionBars.map(String.init) ?? "–") · clock \(d.remaining == nil ? "no" : "yes") · at \(Int(d.elapsed ?? -1)) s")
                    }
                    if decks[deck].sectionName != nil {
                        tries += 1
                        try await mapForSet(deck, budget: min(35, preparationTimeAvailable() - 30))
                    }
                }
                // A song whose phrases can't be verified can't be cued on the beat.
                // While the live song has runway, try another one on the silent deck.
                if maps[deck].isEmpty, preparationTimeAvailable() > 60, attempted.count < 4 {
                    flowState.search.reject("missingPhrases")
                    note("Deck \(deck + 1) shows no verifiable phrases · trying another song")
                    used.insert(track.index)
                    continue
                }
                if maps[deck].isEmpty { note("Deck \(deck + 1) has no section labels yet · the move falls back to the bar countdown") }
                used.insert(track.index)
                flowState.search.sharedIndex = acceptsShared ? track.index : nil
                if acceptsShared { note("Shared artist credit · different song, tempo checked on deck \(deck + 1)") }
                return track
            } catch {
                guard skipped < 4, try await skipSong(track, on: deck, live: live, after: error) else { throw error }
                flowState.search.reject("preparationFailed")
                skipped += 1
                used.insert(track.index)
            }
        }
        return nil
    }

    /// A song that can't be parked or mapped must not end the night. The live
    /// song plays on and the other deck is silent, so leave that song and let
    /// the caller choose another one. False if the set really has to end.
    private func skipSong(_ track: TrackRow, on deck: Int, live: Int, after error: Error) async throws -> Bool {
        guard !(error is CancellationError), !Task.isCancelled, flowState.hasControl, let link, !link.cancelled else { return false }
        try await link.recoveringWindow {}
        refresh()
        let want = normalized(track.title), title = normalized(decks[deck].title)
        // Only a still, muted deck with the song that Relay put there.
        guard decks[deck].playKnown, !decks[deck].playing, (faderToward(deck) ?? 1) <= 0.005,
              title == flowState.loadedTitles[deck] ?? want else { return false }
        flowState.loadedTitles[deck] = title
        if title == want {
            // djay may start this song by itself until the next one replaces it.
            flowState.pendingStream = deck
            flowState.pendingTitle = want
        }
        try await checkLive(live)
        note("Deck \(deck + 1) · another song instead · \(error.localizedDescription)")
        flowState.loadSkips += 1
        setDeckState(deck, "Paused")
        return true
    }

    func publishPlan(_ played: [TrackRow], upcoming: [TrackRow]) {
        let all = played + upcoming.filter { u in !played.contains { $0.index == u.index } }
        let metadata = all.map { row -> [String: Any] in
            var record = row.metadata
            if let hit = analysed[row.analysisID] { record["bpm"] = hit.bpm }
            return record
        }
        let energies = (try? call("estimateEnergy", [metadata]).toArray()) as? [[String: Any]] ?? []
        plan = all.enumerated().map { i, t in
            let known = analysed[t.analysisID]
            let bpm = known?.bpm ?? t.bpm
            let key = known?.key ?? t.key
            var link = ""
            if i > 0 {
                let prev = all[i - 1]
                let previous = analysed[prev.analysisID]
                let pb = previous?.bpm ?? prev.bpm, pk = previous?.key ?? prev.key
                let tempo = (try? call("tempoRelation", [pb, bpm]).toDictionary())?["label"] as? String ?? ""
                let harmony = (try? call("keyRelation", [pk, key]).toDictionary())?["label"] as? String ?? ""
                link = [harmony, tempo].filter { !$0.isEmpty }.joined(separator: " · ")
            }
            let camelot = (try? call("camelotLabel", [key]).toString()) ?? ""
            let energy = energies.indices.contains(i) ? energies[i]["value"] as? Double ?? 0.5 : 0.5
            return PlanStep(id: i, title: t.title, artist: t.artist, bpm: bpm, key: camelot.isEmpty ? key : camelot, energy: energy, link: link)
        }
    }


    /// Reads djay's Favourite Songs playlist for taste, then returns to the
    /// set's playlist. Only artists and titles are kept, in memory.
    func readFavorites(returningTo source: String) async throws {
        guard options.favorites, let djay else { return }
        guard let fav = djay.playlistNames().first(where: { ["favourite songs", "favorite songs"].contains($0.lowercased()) }),
              fav != source else { return }
        say("Reading \(fav) for taste…")
        try djay.selectPlaylist(fav)
        let rows = try await waitForTable(fav, limit: 36)
        favoriteRows = rows.prefix(150).map { ["title": $0.title, "artist": $0.artist] }
        favoriteArtists = rows.prefix(150).flatMap { artistsOf($0.artist) }
        try djay.selectPlaylist(source)
        note("Learned \(Set(favoriteArtists).count) favourite artists")
    }

    func runSet(_ playlist: String) async throws {
        guard let link, let djay else { throw CancellationError() }
        let adoption = try await verifyStart(allowAdoption: options.userInitiatedSet && CheckEvidence.token == nil)
        try await prepareJumpSize()
        guard let source = playlist.isEmpty ? djay.selectedPlaylist() : playlist, !source.isEmpty,
              djay.sourceIsAppleMusic else { throw BridgeIssue("Select an Apple Music playlist in djay.") }

        // AX reads of a large library can take tens of seconds. Start with
        // rows spread over the playlist and expand it while music is playing.
        if adoption == nil || preparationTimeAvailable() > 30 { try await readFavorites(returningTo: source) }
        let (name, preview) = try await readSource(source, limit: 24)
        selectedPlaylist = name
        let listed = djay.playlistCount
        note("Read \(preview.count)" + (listed > preview.count ? " of \(listed)" : "") + " songs in \(Int(seconds(since: started))) s")
        let total = Double(options.minutes) * 60
        let pace = (try? call("trackShare", [total, 1, 600, options.style]).toDouble()) ?? 120
        let estimate = max(3, Int((total / max(45, pace)).rounded(.up)) + 1)
        let eligible = preview.filter { $0.seconds == 0 || $0.seconds > 60 }
        guard eligible.count >= 2 else { throw BridgeIssue("Choose a playlist with at least two full-length songs.") }
        let ordered = try order(eligible, count: min(eligible.count, estimate + 4), favorites: favoriteRows)
        var live = adoption ?? 0
        var used = Set<Int>()
        let first: TrackRow
        if adoption != nil {
            try await checkLive(live)
            refresh()
            first = try adoptedRow(live)
            evidence?.extra["adoptedDeck"] = live + 1
        } else {
            guard ordered.count >= 2 else { throw BridgeIssue("Not enough distinct songs.") }
            first = try await loadOpening(ordered, from: eligible, used: &used)
        }
        recentArtists = [artistsOf(first.artist)]
        flowState.playedTitles = [normalized(first.title)]
        var openingPair: TrackRow?
        if adoption == nil, seconds(since: started) < 10.6 {
            // One masked load only. Reuse the measured pair after Play.
            openingPair = try await pausedCandidate(eligible, used: &used, limit: 1,
                deadline: started.advanced(by: .seconds(12.8)), progress: 1 / Double(estimate))
        }
        try await prepareTempoSession()
        await quantizeOn()
        if adoption == nil {
            try await playOpening(live)
        }
        var liveFrom = ContinuousClock.now
        let startup = seconds(since: started)
        evidence?.extra["musicStartSeconds"] = startup
        evidence?.extra["timeToMusicSeconds"] = adoption == nil ? startup : 0
        followPartialMap(live)
        refresh()
        if adoption == nil, flowState.observedBoundary[live] == 0, let opening = flowState.openingEntry ?? maps[live].firstIndex(where: { normalized($0.name) != "trim" && $0.bars > 0 }) {
            anchorGrid(live, at: opening)
            if flowState.openingEntry != nil {
                evidence?.extra["openingEntry"] = maps[live][opening].name
                note("Opening in the \(maps[live][opening].name), \(maps[live][opening].bars) bars before the \(maps[live].indices.contains(opening + 1) ? maps[live][opening + 1].name : "drop")")
            }
        }
        var played = [first]
        var m = mix; m.nowIndex = 0; mix = m
        publishPlan(played, upcoming: ordered)
        _ = try await confirmMotion(live: live)
        evidence?.extra["confirmedMotionSeconds"] = seconds(since: started)
        // Measure music from Play, then leave separate time for the parked
        // clock proof, readback and restoring settings. No move may borrow it.
        flowState.musicDeadline = liveFrom.advanced(by: .seconds(total))
        link.extend(by: max(0, musicRemaining + 60 - link.remaining))
        until = Date().addingTimeInterval(max(0, musicRemaining))
        say(adoption == nil ? "Set started on deck \(live + 1)" : "Continuing the song on deck \(live + 1)")
        flowState.setStartBpm = decks[live].tempo ?? decks[live].bpm

        var rows = preview
        var expanded = false
        var selectionHistory = [[String: Any]]()
        /// A busy Mac reads only a few songs before the music starts. Set 30
        /// chose from 8 of 25 and ran out after three. Read the rest while a
        /// song plays alone. A long playlist is read on when the choice is thin.
        func readOn() async throws {
            guard !expanded, !options.startupTest, glideDeck == nil else { return }
            let time = preparationTimeAvailable()
            if rows.count < min(24, max(listed, djay.playlistCount)) {
                guard time > 25 else { return }
                expanded = try await readMore(&rows, of: name, within: 8)
            } else if played.count > 1, time > 45 {
                let progress = min(1, max(1 / Double(estimate), 1 - musicRemaining / total))
                guard try ranked(rows, against: live, used: used, progress: progress).count < 6 else { return }
                expanded = try await readMore(&rows, of: name, within: time - 20)
            }
        }
        while options.startupTest || musicRemaining > 46 {
            let index = played.count
            if openingPair == nil && index > 1 { flowState.search = SongSearch() }
            let progress = min(1, max(1 / Double(estimate), 1 - musicRemaining / total))
            refresh()
            if openingPair == nil { try await readOn() }
            var next = try await loadNext(on: 1 - live, against: live, rows: rows, used: &used,
                                          progress: progress, preloaded: openingPair)
            openingPair = nil
            if next == nil, !expanded, preparationTimeAvailable() > 12 {
                if preparationTimeAvailable() > 35 { try await finishTempoForPlanning(live) }
                expanded = try await readMore(&rows, of: name, within: min(30, preparationTimeAvailable() - 8))
                next = try await loadNext(on: 1 - live, against: live, rows: rows, used: &used, progress: progress)
            }
            // A playlist can run out of songs that fit. The set goes on while
            // the live song has time: first with the songs that its own tempo
            // brings into the lane, then with the ones played longest ago.
            if next == nil, index > 1, opensLane(live, rows: rows, used: used, progress: progress) {
                note("Letting the tempo settle · more songs fit then")
                let asked = ContinuousClock.now
                while glideDeck != nil || tempoState.gliding != nil, seconds(since: asked) < 40, preparationTimeAvailable() > 12 {
                    try await ride(live, until: .now.advanced(by: .seconds(1)))
                }
                next = try await loadNext(on: 1 - live, against: live, rows: rows, used: &used, progress: progress)
            }
            func encore(sparing recent: Int) async throws {
                guard next == nil, index > recent, preparationTimeAvailable() > 4 else { return }
                let again = Set(FlowPolicy.encores(played: played.map { normalized($0.title) }, blocked: flowState.playedTitles, sparing: recent))
                guard !again.isEmpty else { return }
                flowState.playedTitles.subtract(again)
                used.subtract(rows.filter { again.contains(normalized($0.title)) }.map(\.index))
                flowState.encores += 1
                evidence?.extra["encores"] = flowState.encores
                note("Every song that fits has been played · the earliest ones may come again")
                next = try await loadNext(on: 1 - live, against: live, rows: rows, used: &used, progress: progress)
            }
            try await encore(sparing: 3)
            if next == nil, index > 1, preparationTimeAvailable() > 4 {
                flowState.search.lastResort = true
                note("Nothing faster is left · looking for a song to play at this tempo")
                next = try await loadNext(on: 1 - live, against: live, rows: rows, used: &used, progress: progress)
            }
            // Two or three songs in this tempo: they take turns, the music doesn't stop.
            try await encore(sparing: 2)
            try await encore(sparing: 1)
            selectionHistory.append(flowState.search.record)
            evidence?.extra["songSearches"] = selectionHistory
            guard let incoming = next else {
                let left = FlowPolicy.runway(track: decks[live].remaining, pitch: decks[live].pitch,
                                             session: link.remaining, music: .infinity)
                if !options.startupTest, index > 1, musicRemaining < 90, left > musicRemaining + 5 { break }
                let why = flowState.search.failure
                if options.pauseAtEnd {
                    try await endCheckPlayback(live)
                    throw BridgeIssue(why + " Both decks paused.")
                }
                throw BridgeIssue(why + " The live song keeps playing.")
            }
            flowState.tempos = tempos(of: rows, used: used, played: played + [incoming])
            if index == 1, evidence?.extra["bothDecksReadySeconds"] == nil {
                // Allow a late first label to appear without seeking the live deck.
                for _ in 0..<8 where maps[live].isEmpty && preparationTimeAvailable() > 1 {
                    try await link.wait(0.25)
                    refresh()
                }
                try await checkLive(live)
                let pair = refresh()
                guard pair[1 - live].playKnown, !pair[1 - live].playing,
                      normalized(pair[1 - live].title) == flowState.loadedTitles[1 - live] else {
                    flowState.hasControl = false
                    throw BridgeIssue("The incoming deck changed during preparation.")
                }
                evidence?.extra["bothDecksReadySeconds"] = seconds(since: started)
                evidence?.extra["openingSectionCounts"] = maps.map(\.count)
                if options.startupTest {
                    try await endCheckPlayback(live)
                    await cleanUp(after: false)
                    try Task.checkCancellation()
                    try requirePausedDecks()
                    evidence?.completed = true
                    say("Opening check complete · both decks paused.")
                    return
                }
                // The first song plays alone and the next one is parked: time
                // to open djay's FX bar and prove the free effects.
                try await prepareEffects()
                try await readOn()
            }
            let outgoing = played[index - 1]
            played.append(incoming)
            publishPlan(played, upcoming: [])
            flowState.handoffStart = nil
            var playing = live
            repeat {
                do {
                    try await mixNext(out: live, outgoing: outgoing, incoming: incoming, index: index,
                                      total: total, estimate: estimate, liveFrom: liveFrom)
                    playing = 1 - live
                    flowState.failedMixes = 0
                    flowState.strayStarts = 0
                } catch {
                    guard let deck = await recoverMix(after: error, from: live) else { throw error }
                    playing = deck
                }
            } while playing == live && flowState.failedMixes == 1     // once more with the same song
            guard playing != live else {
                played.removeLast()                                   // then with another one
                continue
            }
            live = playing
            flowState.live = live
            followPartialMap(live)
            guard let onset = flowState.handoffStart else { throw BridgeIssue("No confirmed start for the new track.") }
            liveFrom = started.advanced(by: .seconds(onset))
            flowState.playedTitles.insert(normalized(incoming.title))
            recentArtists = Array((recentArtists + [artistsOf(incoming.artist)]).suffix(4))
            var now = mix; now.nowIndex = index; now.next = ""; now.toKey = nil; mix = now
            let tail = musicRemaining
            let available = FlowPolicy.runway(track: decks[live].remaining, pitch: decks[live].pitch,
                                               session: link.remaining, music: .infinity)
            if tail < 75, available > tail + 5 { break }
        }
        // A timed check measures the whole requested music interval, not
        // just the time until there is no room for another full handoff.
        while musicRemaining > 0 {
            try await checkLive(live)
            let pair = refresh()
            guard pair[1 - live].playKnown, !pair[1 - live].playing,
                  normalized(pair[1 - live].title) == flowState.loadedTitles[1 - live] else {
                flowState.hasControl = false
                throw BridgeIssue("The other deck changed during the final song. Control released.")
            }
            guard (pair[live].remaining ?? 0) > 3 else {
                if options.pauseAtEnd { try await endCheckPlayback(live) }
                throw BridgeIssue("The last song has too little time left to finish the requested interval.")
            }
            if glideDeck != nil { await glideStep() }
            try await performSoloIfReady(live, window: musicRemaining)
            try await idle(min(0.9, max(0, musicRemaining)))
        }
        _ = try await confirmMotion(live: live)
        if options.pauseAtEnd {
            try await endCheckPlayback(live)
        } else {
            evidence?.extra["musicEndSeconds"] = seconds(since: started)
        }
        await cleanUp(after: false)
        try Task.checkCancellation()
        if options.pauseAtEnd { try requirePausedDecks() }
        evidence?.completed = true
        say("Set complete · \(mix.handoffs) transitions. " + (options.pauseAtEnd ? "Both decks paused." : "The last song keeps playing."))
    }

    /// The build before the first drop, if there is time to jump there: about
    /// a third of a second per section. Hypnotic sets keep their long intro.
    private func openingEntry(_ live: Int) -> Int? {
        guard !["hypnotic", "native"].contains(options.style), mapIsComplete(live), let entry = OpeningCue.entry(maps[live]),
              seconds(since: started) + 0.6 + 0.35 * Double(entry) < 12.6 else { return nil }
        return entry
    }

    /// Map, cue and start the opening song. A slow song can arrive on the
    /// other deck, and start by itself, at any point until Play. The
    /// crossfader mutes it, so pause it and carry on.
    private func playOpening(_ live: Int) async throws {
        var mapped = false
        try await settling {
            try yieldToLateSong()
            // The first mix can only aim at a drop if the song is mapped.
            // If djay isn't ready, follow its labels from the first downbeat.
            if !mapped, decks[live].bpm != nil {
                mapped = true
                try await mapForSet(live, budget: min(3.5, 13.4 - seconds(since: started)))
            }
            flowState.openingEntry = nil
            if let entry = openingEntry(live) {
                do {
                    try await cueSection(live, entry)
                    flowState.openingEntry = entry
                } catch is CueMismatch {
                    note("Opening from the first beat")
                }
            }
            if flowState.openingEntry == nil { try await cueFirstBeat(live) }
            try requirePausedDecks()
            try await jump(to: live)
            try yieldToLateSong()
            try await play(live)
        }
    }

    // Only automated checks pause their own final track. Never touch a
    // replacement song, an adopted session, or an operator's second deck.
    func endCheckPlayback(_ live: Int) async throws {
        guard let link else { throw CancellationError() }
        try await link.recoveringWindow {}
        try await checkLive(live)
        let current = refresh()
        guard flowState.hasControl, CheckEvidence.token != nil, options.pauseAtEnd,
              !options.userInitiatedSet, flowState.live == live, current[live].playKnown,
              current[live].playing, current[1 - live].playKnown, !current[1 - live].playing,
              (faderToward(live) ?? 0) >= 0.995,
              !current[live].title.isEmpty, normalized(current[live].title) == flowState.loadedTitles[live],
              normalized(current[1 - live].title) == flowState.loadedTitles[1 - live] else {
            flowState.hasControl = false
            throw BridgeIssue("Deck state changed at the end of the check. Control released.")
        }
        evidence?.extra["musicEndSeconds"] = seconds(since: started)
        try await pause(live)
        _ = try await confirmMotion(live: nil)
        evidence?.finalPaused = true
    }

    var musicRemaining: Double {
        flowState.musicDeadline.map { -seconds(since: $0) } ?? .infinity
    }

    func runway(_ live: Int) -> Double {
        let r = decks[live]
        return FlowPolicy.runway(track: r.remaining, pitch: r.pitch, session: link?.remaining ?? 0, music: musicRemaining)
    }

    /// Keep the grid fitted during a ride. Slow controls and complete deck
    /// snapshots are kept off the fast path.
    func ride(_ live: Int, plan p: HandoffPlan? = nil, until end: ContinuousClock.Instant? = nil) async throws {
        guard let link else { throw CancellationError() }
        var lastCheck = ContinuousClock.now.advanced(by: .seconds(-1)), lastGlide = ContinuousClock.now
        var lastRefresh = ContinuousClock.now.advanced(by: .seconds(-3))
        while true {
            if seconds(since: lastCheck) >= 0.5 {
                lastCheck = .now
                try await checkLive(live)
                // A full snapshot is ~200 AX calls: every 2 s while ramps tick.
                if !rampsActive || seconds(since: lastRefresh) >= 2 { refresh(); lastRefresh = .now }
                if runway(live) <= FlowPolicy.reserve(bar: barPeriod(live)) { return }
                var window = end.map { -seconds(since: $0) } ?? 0
                if let p, let toKey = barsToKey(p, deck: live) {
                    let lead = max(Double(p.lead), -(p.steps.map(\.beat).min() ?? 0) / 4)
                    window = (toKey - lead - 3) * barPeriod(live)
                }
                try await performSoloIfReady(live, window: window)
            }
            if let end, ContinuousClock.now >= end { return }
            if let p {
                guard let toKey = barsToKey(p, deck: live) else { return }
                let shown = Int(toKey.rounded(.up))
                if mix.toKey != shown { var mm = mix; mm.toKey = shown; mix = mm }
                let prep = -(p.steps.map(\.beat).min() ?? 0) / 4
                if toKey <= max(Double(p.lead), prep) + 3 { return }
            }
            if glideDeck != nil, seconds(since: lastGlide) >= 0.9 {
                lastGlide = .now
                await glideStep()
            }
            try await link.wait(0.01)
            sampleGrid(live)
        }
    }

    func fitsRunway(_ plan: HandoffPlan, live: Int) -> Bool {
        guard let left = barsToKey(plan, deck: live) else { return false }
        let first = plan.steps.map(\.beat).min() ?? 0
        let last = plan.steps.map(\.beat).max() ?? 0
        let tail = max(plan.tail, Int((last / 4).rounded(.up)))
        return FlowPolicy.fits(left: left, firstBeat: first, tail: tail, bar: barPeriod(live), room: runway(live))
    }

    /// Freeze the measured tempo before sizing a manual ride or a linked
    /// meeting. A queued last nudge still needs its own readback.
    func finishTempoForPlanning(_ live: Int) async throws {
        guard glideDeck != nil || tempoState.gliding != nil else { return }
        guard let link, ownsPair() else { throw BridgeIssue("The songs changed before tempo planning.") }
        if !rampActive(.tempo(live)) { await glideStep() }
        guard let ramp = automation.ramps[.tempo(live)], tempoState.gliding == live else { return }
        retireGlide()
        var shown: Double?, still = 0
        for i in 0...55 {
            try Task.checkCancellation()
            let reading = laneValue(.tempo(live))
            still = reading != nil && reading == shown ? still + 1 : 0
            shown = reading
            if let value = reading, abs(value - ramp.sent) < Lane.tempo(live).displayError + 0.0001 {
                try await checkLive(live)
                guard ownsPair() else { throw BridgeIssue("The song changed during the tempo ride.") }
                tempoState.targets[live] = value
                evidence?.feature("glide", live, "held at measured tempo for next plan")
                return
            }
            if i < 55 { try await link.wait(0.02) }
        }
        // djay ignores 1 to 2 % of keys. After a second the display is right:
        // plan from the tempo it shows if only the last presses are missing.
        if let value = shown, still >= 25, FlowPolicy.missedPresses(shown: value, sent: ramp.sent, bpm: djay?.read(live).bpm) {
            try await checkLive(live)
            guard ownsPair() else { throw BridgeIssue("The song changed during the tempo ride.") }
            tempoState.targets[live] = value
            evidence?.feature("glide", live, "held at the shown tempo")
            return
        }
        throw BridgeIssue("The final pitch step was not confirmed. Entry withheld.")
    }

    func mixNext(out live: Int, outgoing: TrackRow, incoming: TrackRow, index: Int,
                 total: Double, estimate: Int, liveFrom: ContinuousClock.Instant) async throws {
        let into = 1 - live
        defer { flowState.emergencyKey = nil }
        try await checkLive(live)
        refresh()
        let initialBar = barPeriod(live)
        let share = try call("turnSeconds", [total, estimate, decks[live].duration ?? outgoing.seconds, options.style,
            240 / initialBar, index, max(0, 1 - musicRemaining / total), options.shape, recentMoves]).toDouble()
        guard share.isFinite, share > 0 else { throw UnavailableWindow() }
        // Give the first eight-bar answer a real slot before seeking the
        // parked song. A late load or short runway always takes priority.
        let firstPhrase = index == 1 && options.style != "native" ? min(10.5 * initialBar, share - 14 * initialBar) : 0
        let lead = options.style == "hypnotic" ? 42.0 : 32.0
        let scanAt = flowState.observeDeck == live ? share - lead * initialBar : 0
        let wait = min(max(firstPhrase, scanAt) - seconds(since: liveFrom), preparationTimeAvailable() - 15)
        if wait > 0 { try await ride(live, until: .now.advanced(by: .seconds(wait))) }
        // A scan made before analysis can consist entirely of plain phrases.
        // Give later labels one chance, on the masked deck only.
        if !mapIsComplete(into) || maps[into].allSatisfy({ ["phrase", "trim"].contains(normalized($0.name)) }),
           preparationTimeAvailable() > 40, decks[into].playKnown, !decks[into].playing {
            try await mapForSet(into, budget: min(10, preparationTimeAvailable() - 30))
        }
        try await finishTempoForPlanning(live)
        var prepared: HandoffPlan?
        for attempt in 0...1 {
            try await checkLive(live)
            refresh()
            guard ownsPair(), decks[into].playKnown, !decks[into].playing else {
                flowState.hasControl = false
                throw BridgeIssue("Deck changed while preparing a cue. Control released.")
            }
            let bar = barPeriod(live)
            let lived = seconds(since: liveFrom)
            let latest = runway(live) / bar - 12
            guard runway(live) > FlowPolicy.reserve(bar: bar), latest > 2 else { break }
            guard let budget = try call("turnWindow", [share, lived, bar, latest]).toDictionary() as? [String: Double],
                  let earliest = budget["min"], let target = budget["target"], let last = budget["max"],
                  let retry = budget["retry"], earliest <= target, target <= last, last <= retry, retry <= latest else { break }
            let window = (min: earliest, target: target, max: last)
            var chosen = try planNext(out: live, index: index, window: window)
            if chosen == nil {
                chosen = try planNext(out: live, index: index, window: (min: max(2, earliest - 4), target: target, max: retry))
            }
            if chosen == nil, let wide = budget["wide"], wide > retry {
                chosen = try planNext(out: live, index: index, window: (min: max(2, earliest - 4), target: target, max: wide))
            }
            if chosen == nil {
                do { chosen = try fixedPlan(nil, out: live, outgoing: outgoing, incoming: incoming, index: index, window: window) }
                catch is UnavailableWindow { break }
            }
            guard let candidate = chosen, fitsRunway(candidate, live: live) else { break }
            do {
                try await settling {
                    if let entry = candidate.entry { try await cueSection(into, entry, back: -candidate.entryOffset) }
                    else { try await cueFirstBeat(into) }
                }
                // Cued and still. From here on its Play button is Relay's.
                if flowState.pendingStream == into { flowState.pendingStream = nil }
                prepared = candidate
                break
            } catch let mismatch as CueMismatch {
                guard mismatch.deck == into, flowState.hasControl, link?.cancelled == false,
                      ownsPair(), !Task.isCancelled else { throw mismatch }
                try await checkLive(live)
                refresh()
                let budget = min(12, preparationTimeAvailable() - 20)
                guard attempt == 0, budget > 1.5 else { break }
                note("Cue changed · mapping deck \(into + 1) again")
                try await mapForSet(into, budget: budget)
            }
        }
        if let p = prepared, fitsRunway(p, live: live) {
            var shown = mix
            shown.technique = ""; shown.steps = []; shown.stepIndex = -1
            shown.next = p.name + (p.exit.isEmpty ? "" : " · " + p.exit)
            shown.detail = [p.entryText, p.lead > 0 ? "\(p.lead)-bar lead" : "", p.harmony, p.tempo].filter { !$0.isEmpty }.joined(separator: " · ")
            markMove(p, from: live, in: &shown)
            mix = shown
            let toKey = (barsToKey(p, deck: live) ?? 0) * barPeriod(live)
            let planned = Int((seconds(since: liveFrom) + toKey).rounded())
            note("Next: \(p.name)" + (p.exit.isEmpty ? "" : " on \(p.exit)") + (p.entryName.isEmpty ? "" : " · incoming \(p.entryText)") +
                 " · swap at \(planned) s of this turn (aim \(Int(share.rounded())) s)")
            try await ride(live, plan: p)
        }
        try await checkLive(live)
        refresh()
        let move: HandoffPlan
        if let p = prepared, fitsRunway(p, live: live) {
            move = p
        } else {
            // The old plan cannot fit. Preserve a confirmed cue, never rush
            // its negative-beat steps or fall back to an unplanned hard cut.
            if prepared == nil { try await settling { try await cueFirstBeat(into) } }
            try await checkLive(live)
            refresh()
            var urgent = try fixedPlan("emergency", out: live, outgoing: outgoing, incoming: incoming, index: index)
            urgent.target = nil
            guard urgent.lead == 0, urgent.keyOffset == 0, !urgent.designedDrop,
                  let firstBeat = urgent.steps.map(\.beat).min(),
                  let grid = grids[live], !grid.provisional else {
                throw BridgeIssue("No verified grid for a first-beat blend. The live deck keeps playing.")
            }
            let now = ContinuousClock.now
            let current = grid.bar(at: now) - flowState.observedBoundary[live]
            guard let bars = FlowPolicy.emergencyBars(current: current, bar: grid.period, room: runway(live),
                                                       firstBeat: firstBeat, tail: urgent.tail) else {
                throw BridgeIssue("Insufficient verified bars for a safe overlap. The live deck keeps playing.")
            }
            if let p = prepared { urgent = urgent.cued(like: p) }
            flowState.emergencyKey = now.advanced(by: .seconds(bars * grid.period))
            flowState.runwayMoves += 1
            note("Short runway · starting an eight-bar blend on the next phrase")
            move = urgent
        }
        try await checkLive(live)
        refresh()
        if let due = flowState.emergencyKey {
            let setupBars = max(0, -(move.steps.map(\.beat).min() ?? 0) / 4)
            guard -seconds(since: due) >= (setupBars + 0.5) * barPeriod(live) else {
                throw BridgeIssue("The next phrase is too close for a safe blend.")
            }
        } else if !fitsRunway(move, live: live) {
            throw BridgeIssue("Time changed before the handoff. The live deck keeps playing.")
        }
        let a = decks[live], b = decks[into]
        guard normalized(a.title) == normalized(outgoing.title), normalized(b.title) == normalized(incoming.title),
              b.playKnown, !b.playing, (b.remaining ?? 0) > Double(move.lead + move.tail + 2) * barPeriod(live),
              artistFits(incoming, measured: b.artist, previous: Set(artistsOf(a.artist)),
                         allowShared: flowState.search.sharedIndex == incoming.index), safePair(a, b) else {
            throw BridgeIssue("The queued song no longer has a safe handoff. The live deck keeps playing.")
        }
        try await handoff(from: live, plan: move, index: index, cued: true)
    }

    func artistsOf(_ name: String) -> [String] {
        let artists = ((try? call("artistList", [name]).toArray()) as? [String]) ?? [normalized(name)]
        return artists.filter { !["", "unknown artist", "various artists", "—", "-"].contains($0) }
    }
}

struct FlowState {
    var search = SongSearch()
    var encores = 0, loadRetries = 0
    var openingEntry: Int?
    var tempos = [String: [Double]]()
    var hasControl = false
    var live: Int?
    var observeDeck: Int?
    var observedIndex: Int?
    var lastBars: Int?
    var observedReading: (label: String, left: Int)?
    var observedLength: (index: Int, bars: Int)?
    var observedBoundary = [0.0, 0.0]
    var loadedTitles: [String?] = [nil, nil]
    var loadingTitle: String?
    var pausePending = Set<Int>()
    var progress = [PlaybackProgress(), PlaybackProgress()]
    var playedTitles = Set<String>()
    var musicDeadline: ContinuousClock.Instant?
    var handoffStart: Double?
    var preparationDeadline: ContinuousClock.Instant?
    var loadDeadline: ContinuousClock.Instant?
    var emergencyKey: ContinuousClock.Instant?
    var loadSkips = 0
    var failedMixes = 0                      // in a row
    var strayStarts = 0                      // parked songs that djay started, in a row
    var recoveredMixes = 0
    var runwayMoves = 0
    /// The deck whose last load timed out; a late stream may still arrive there.
    var pendingStream: Int?
    var pendingTitle = ""
    var previousTitle = ""
    /// The owner's beat jump size per deck, as found at the start.
    var jumpOriginal: [String?] = [nil, nil]
    var jumpSteps: [[(from: String, to: String, up: Bool)]] = [[], []]
    var jumpPrepared = Set<Int>()            // decks Relay moved to Phrase
    var jumpChanged = Set<Int>()             // decks not yet back at the owner's size
    /// The live tempo when the set began: the tempo lane ramps up from here.
    var setStartBpm: Double?
}

/// Only anonymous counts leave the selector. The index is an in-memory
/// authorization for one incoming row, never a general artist override.
struct SongSearch {
    var scan = [String: Int]()
    var rejected = [String: Int]()
    var tempo: Double?
    var native: Double?
    var sharedIndex: Int?
    var auditions = 0
    var lastResort = false
    var onlyShared: Bool { scan["distinct"] == 0 && (scan["shared"] ?? 0) > 0 }
    mutating func reject(_ kind: String) { rejected[kind, default: 0] += 1 }
    var record: [String: Any] {
        var row: [String: Any] = ["scan": scan, "rejected": rejected, "auditions": auditions,
                                  "sharedCredit": sharedIndex != nil]
        if let tempo { row["playingBpm"] = tempo }
        if let native { row["nativeBpm"] = native }
        if lastResort { row["lastResort"] = true }
        return row
    }
    var failure: String {
        if rejected["shortRunway"] != nil { return "The next blend needs more time than this song has left." }
        if rejected["tempoMissing"] != nil && tempo == nil { return "djay didn’t report the live tempo." }
        let checked = (scan["outsideTempo"] ?? 0) + (scan["slower"] ?? 0) + (rejected["tempoMismatch"] ?? 0) + (rejected["tempoPolicy"] ?? 0)
        if checked > 0, let tempo {
            return "No remaining song matched \(Int(tempo.rounded())) BPM after \(auditions) silent auditions."
        }
        if rejected["missingPhrases"] != nil { return "djay didn’t return usable phrase markers on the parked deck." }
        if rejected["artistChanged"] != nil { return "The loaded credits differed from the selected songs." }
        if rejected["preparationFailed"] != nil || rejected["unavailable"] != nil || rejected["preloadRejected"] != nil {
            return "The remaining songs couldn’t be prepared on the parked deck."
        }
        return "No unused full-length song remains in the \(scan["rows"] ?? 0) playlist rows checked."
    }
}

/// Pure decisions shared by the runner and its offline simulations.
enum FlowPolicy {
    enum Opening: Equatable {
        case paused
        /// Join the one song that is heard.
        case adopt(Int)
        /// One song plays, with the crossfader not fully on its side.
        case ease(Int)
        /// A deck plays that the crossfader fully mutes. Pause it, then look again.
        case quiet(Int)
        case refuse
    }

    /// The section a song is in `offset` bars after `entry` starts (before it,
    /// if negative), or nil outside the map.
    static func landing(_ map: [SongSection], entry: Int, offset: Int) -> Int? {
        guard map.indices.contains(entry) else { return nil }
        var entry = entry, offset = offset
        while offset < 0, entry > 0, map[entry - 1].name.lowercased() != "trim" {
            entry -= 1
            offset += map[entry].bars
        }
        guard offset >= 0 else { return nil }
        var bar = 0
        for i in entry..<map.count {
            if i > entry, map[i].name.lowercased() == "trim" { return nil }
            bar += map[i].bars
            if offset < bar { return i }
        }
        return nil
    }

    private static func has(_ name: String, _ words: [String]) -> Bool {
        words.contains { name.lowercased().hasPrefix($0) }
    }

    /// Where the incoming song starts. The bass is handed over `offset` bars
    /// later, so don't let that land in a mapped break, a long intro or the thin verse
    /// after it (sets 31 and 32 lost 8 to 16 dB for half a minute) when a nearby section
    /// lands on the beat. An unmapped landing is no reason to move.
    static func entry(_ map: [SongSection], offset: Int, maxSkip: Int = 32) -> Int? {
        guard let first = map.firstIndex(where: { $0.name.lowercased() != "trim" && $0.bars > 0 }) else { return nil }
        guard let normal = landing(map, entry: first, offset: offset),
              has(map[normal].name, ["intro", "break", "bridge", "interlude", "build", "outro"]) ||
              // The verse after an intro is often one voice over very little.
              has(map[normal].name, ["verse"]) && normal > 0 && has(map[normal - 1].name, ["intro"]) else { return first }
        var skipped = 0
        for i in first..<map.count {
            guard map[i].name.lowercased() != "trim", skipped <= maxSkip else { break }
            // Eight more bars of the same section, so the new bass can settle.
            if skipped % 8 == 0, let l = landing(map, entry: i, offset: offset), landing(map, entry: i, offset: offset + 7) == l,
               has(map[l].name, ["drop", "chorus", "hook", "peak", "groove", "drum", "percussion", "instrumental"]) { return i }
            skipped += map[i].bars
        }
        return first
    }

    static func start(playing: [Bool?], fader: Double?, allowAdoption: Bool) -> Opening {
        guard playing.count == 2, playing.allSatisfy({ $0 != nil }) else { return .refuse }
        if playing == [false, false] { return .paused }
        guard allowAdoption, let position = fader, (0...1).contains(position) else { return .refuse }
        let muted = position <= 0.005 ? 1 : position >= 0.995 ? 0 : nil
        if let muted, playing[muted] == true { return .quiet(muted) }
        if playing == [true, true] { return .refuse }           // both are heard
        let live = playing[0] == true ? 0 : 1
        return muted == nil ? .ease(live) : .adopt(live)
    }

    static func settlingTitle(_ current: String, requested: String, previous: String) -> Bool {
        !requested.isEmpty && (current.isEmpty || current == requested || current == previous)
    }

    static func inLane(_ current: Double, _ incoming: Double) -> Bool {
        (40...250).contains(current) && (40...250).contains(incoming)
            && incoming > current * 0.94 + 1e-8 && incoming <= current * 1.06 + 1e-8
    }

    /// With nothing else left, not even a repeat, a song up to 5 % slower may
    /// come in at the tempo that is playing: the room hears no slowdown, and
    /// the music doesn't stop. Half-time stays banned.
    static func bansTempo(_ reason: String, change: Double, lastResort: Bool) -> Bool {
        if lastResort, reason.hasPrefix("Slower by"), change >= -0.05 { return false }
        return ["Slower by", "Half-time", "Double-time", "Outside the tempo lane", "Tempo unknown"].contains { reason.hasPrefix($0) }
    }

    /// One press is 0.1 BPM. Up to two that djay ignored explain the gap.
    static func missedPresses(shown: Double, sent: Double, bpm: Double?) -> Bool {
        guard let bpm, (40...250).contains(bpm), shown.isFinite, sent.isFinite else { return false }
        return abs(shown - sent) <= 0.2 / bpm + 0.0006
    }

    /// Songs of this set that may be played again once nothing new fits,
    /// longest ago first. Never the last `spared` ones: the one that is playing
    /// and, unless nothing else fits, the two before it.
    static func encores(played: [String], blocked: Set<String>, sparing spared: Int = 3) -> [String] {
        let recent = Set(played.suffix(max(1, spared)))
        var seen = Set<String>(), last = [String]()
        for title in played.reversed() where seen.insert(title).inserted { last.append(title) }
        return Array(last.reversed().filter { !recent.contains($0) && blocked.contains($0) }.prefix(4))
    }

    static func runway(track: Double?, pitch: Double?, session: Double, music: Double) -> Double {
        guard let track, track.isFinite, track > 0, session > 0, music > 0 else { return 0 }
        // A positive pitch offset burns through track time faster than wall time.
        return min(track / max(1, 1 + (pitch ?? 0)), session, music)
    }

    /// The live song's time that belongs to the next mix: about ten bars to
    /// prepare it, eight of overlap and the way out. Loading and mapping the
    /// next song (about 6 s) come before it.
    static func reserve(bar: Double) -> Double { max(45, 25 * bar + 6) }

    /// Absolute grid coordinates are relative to the first observed phrase
    /// boundary. Use an exact line even with fractional bar positions.
    static func phraseAhead(current: Double, earliest: Double, target: Double, latest: Double) -> Double? {
        guard [current, earliest, target, latest].allSatisfy(\.isFinite), latest >= 4 else { return nil }
        let last = ((current + latest) / 8).rounded(.down) * 8
        let preferred = ((current + max(16, earliest, target)) / 8).rounded(.up) * 8
        let left = min(last, preferred) - current
        guard left >= max(4, earliest), left <= latest + 1e-6 else { return nil }
        return left
    }

    static func fits(left: Double, firstBeat: Double, tail: Int, bar: Double, room: Double) -> Bool {
        left >= max(0, -firstBeat / 4) + 1 && (left + Double(tail) + 2) * bar + 3 <= room
    }

    static func emergencyBars(current: Double, bar: Double, room: Double,
                              firstBeat: Double = -8, tail: Int = 9) -> Double? {
        guard current.isFinite, bar.isFinite, bar > 0, firstBeat.isFinite, tail > 0 else { return nil }
        let prep = max(0, -firstBeat / 4) + 1
        let bars = ((current + prep) / 8).rounded(.up) * 8 - current
        return fits(left: bars, firstBeat: firstBeat, tail: tail, bar: bar, room: room) ? bars : nil
    }
}
