import AppKit
import JavaScriptCore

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
        out.append("FX · " + (caps["fx"] == true ? "FX 1 on/off via menu state" : "not available"))
        out.append("Library · " + (c.playlistTable != nil ? "song table visible" : "song table hidden") + (c.sourceIsAppleMusic ? ", Apple Music selected" : ""))
        return out
    }

    // MARK: library and loading
    func waitForTable(_ playlist: String, limit: Int = 240) async throws -> [TrackRow] {
        guard let djay else { throw CancellationError() }
        for _ in 0..<40 {
            djay.rescan()
            if djay.selectedPlaylist() == playlist {
                let rows = djay.tracks(limit: limit)
                if !rows.isEmpty { return rows }
            }
            try await link!.wait(0.25)
        }
        throw BridgeIssue("djay didn't show the songs in “\(playlist)”.")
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

    func load(_ track: TrackRow, on deck: Int) async throws {
        guard let djay, let link else { throw CancellationError() }
        try await link.recoveringWindow {}
        guard !playing(deck) else { throw BridgeIssue("Deck \(deck + 1) is playing. Relay only loads a paused deck.") }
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
        guard track.index >= 0, djay.sourceIsAppleMusic, let table = djay.playlistTable else {
            throw BridgeIssue("Show djay's Apple Music song table.")
        }
        // djay may auto-play on load. Mask even the opening track, moving
        // the fader only when both decks have been verified idle.
        if !before[other].playing, (faderToward(deck) ?? 1) > 0.005 {
            try await jump(to: other)
        }
        guard let p = faderToward(deck), p <= 0.005 else {
            throw BridgeIssue("Can't verify deck \(deck + 1) is silent. Relay won't load it.")
        }
        setDeckState(deck, "Loading")
        try await link.recoveringWindow { try link.selectRow(track.row, in: table) }
        try await link.wait(0.15)
        let want = normalized(track.title)
        try await link.recoveringWindow {
            let selected = elements(table, "AXSelectedRows")
            guard djay.selectedPlaylist() == selectedPlaylist,
                  selected.count == 1, CFEqual(selected[0], track.row), normalized(djay.rowTitle(track.row)) == want,
                  djay.sourceIsAppleMusic else { throw BridgeIssue("The song selection changed. Nothing loaded.") }
            // Selection and redraws took time. Validate the actual target
            // again immediately before the only Load shortcut.
            let target = djay.read(deck), source = djay.read(other)
            guard target.playKnown, !target.playing, target.remaining == before[deck].remaining,
                  normalized(target.title) == normalized(before[deck].title),
                  source.playKnown, source.playing == before[other].playing,
                  normalized(source.title) == normalized(before[other].title),
                  let muted = faderToward(deck), muted <= 0.005 else {
                flowState.hasControl = false
                throw BridgeIssue("Deck state changed. Nothing loaded.")
            }
            try link.press(.load(deck))
        }
        maps[deck] = []; grids[deck] = nil; lastPress[deck] = nil
        flowState.loadedTitles[deck] = nil
        var stable = 0, autoPlayed = false
        let began = ContinuousClock.now
        let timeout = min(12, max(2, preparationTimeAvailable()))
        while seconds(since: began) < timeout {
            try await link.wait(0.12)
            let r = djay.read(deck)
            guard let silent = faderToward(deck), silent <= 0.005 else {
                flowState.hasControl = false
                throw BridgeIssue("The crossfader moved. Relay released control.")
            }
            if r.playing { autoPlayed = true }
            if r.playKnown, normalized(r.title) == want, (r.duration ?? 0) > 0, (r.remaining ?? 0) > 0 {
                stable += 1
            } else { stable = 0 }
            if stable >= 2, seconds(since: began) >= 0.6 { break }
        }
        try await link.recoveringWindow {}
        let loaded = djay.read(deck)
        guard stable >= 2, loaded.playKnown, normalized(loaded.title) == want else {
            guard loaded.playKnown, !loaded.playing, !autoPlayed,
                  loaded.title.isEmpty || loaded.title == before[deck].title || normalized(loaded.title) == want else {
                flowState.hasControl = false
                throw BridgeIssue("Unexpected song or playback on deck \(deck + 1). Control released.")
            }
            throw StreamUnavailable()
        }
        if playing(deck) {
            autoPlayed = true
            try await pause(deck)
        }
        try await link.recoveringWindow {
            let parked = djay.read(deck)
            guard parked.playKnown, !parked.playing, normalized(parked.title) == want,
                  let p = faderToward(deck), p <= 0.005 else {
                throw BridgeIssue("Can't verify the silent deck before cueing.")
            }
            try djay.menu(["Deck \(deck + 1)", "Go to Beginning"])
        }
        var r = loaded
        for _ in 0..<12 {
            try await link.wait(0.12)
            r = djay.read(deck)
            if r.playKnown, !r.playing, (r.elapsed ?? 99) <= 1.5 { break }
        }
        let atStart = (r.elapsed ?? 99) <= 1.5
        guard normalized(r.title) == want, r.playKnown, !r.playing, atStart else {
            throw BridgeIssue("Can't confirm deck \(deck + 1) parked at the start.")
        }
        evidence?.loads.append(LoadSample(deck: deck + 1, titleMatched: true, autoPlayed: autoPlayed, paused: !r.playing, atStart: atStart, capturedSeconds: seconds(since: started)))
        if autoPlayed { note("djay started deck \(deck + 1) on load · Relay paused it and returned to the start") }
        flowState.loadedTitles[deck] = want
        setDeckState(deck, "Loaded")
        refresh()
    }

    func tryLoad(_ track: TrackRow, on deck: Int) async throws -> Bool {
        do {
            try await load(track, on: deck)
            return true
        } catch is StreamUnavailable {
            flowState.loadSkips += 1
            note("Stream unavailable on deck \(deck + 1) · trying another song")
            return false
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
            try await runCheck()
        case .extras:
            try await connect(seconds: 330)
            _ = try await verifyStart(allowAdoption: false)
            try await runExtras()
        }
    }

    func requirePausedDecks() throws {
        let r = refresh()
        guard r.allSatisfy({ $0.playKnown }) else { throw BridgeIssue("djay isn't showing both Play buttons.") }
        guard !r[0].playing, !r[1].playing else { throw BridgeIssue("Pause both decks in djay first. Nothing was changed.") }
    }

    func readSource(_ playlist: String?, limit: Int = 240) async throws -> (String, [TrackRow]) {
        guard let djay else { throw CancellationError() }
        guard djay.sourceIsAppleMusic else { throw BridgeIssue("Select Apple Music in djay's Library.") }
        let name = playlist ?? djay.selectedPlaylist()
        guard let name, !name.isEmpty else { throw BridgeIssue("Select an Apple Music playlist in djay.") }
        try djay.selectPlaylist(name)
        let rows = try await waitForTable(name, limit: limit)
        guard rows.count >= 2 else { throw BridgeIssue("“\(name)” needs at least two songs.") }
        return (name, rows)
    }

    func order(_ rows: [TrackRow], count: Int, favorites: [[String: Any]]) throws -> [TrackRow] {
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

    // MARK: set preparation

    /// A human-initiated set may join exactly one audible deck. In particular
    /// a runner, check or extras session never takes control of either player.
    func verifyStart(allowAdoption: Bool) async throws -> Int? {
        guard let link, let djay else { throw CancellationError() }
        let before = refresh()
        let decision = FlowPolicy.start(playing: before.map { $0.playKnown ? $0.playing : nil },
                                        fader: djay.crossfader(), allowAdoption: allowAdoption)
        switch decision {
        case .refuse:
            throw BridgeIssue(allowAdoption
                ? "Pause both decks or leave one playing with the crossfader fully on its side."
                : "Pause both decks in djay first. Nothing was changed.")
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
            flowState.hasControl = true
            return nil
        case .adopt(let live):
            let r = before[live]
            guard !r.title.isEmpty, let remaining = r.remaining, remaining > 45,
                  !r.loopOn, (r.tempo ?? r.bpm) != nil else {
                throw BridgeIssue("The live deck needs a readable tempo and clock, with its loop off and time for the next song.")
            }
            try await confirmAdoption(live, before: before)
            flowState.hasControl = true
            flowState.live = live
            flowState.loadedTitles[live] = normalized(r.title)
            return live
        }
    }

    func confirmAdoption(_ live: Int, before: [DeckReading]) async throws {
        guard let link else { throw CancellationError() }
        try await link.wait(1.25)
        try await checkLive(live)
        let after = refresh()
        let other = 1 - live
        guard before[live].title == after[live].title, let now = after[live].remaining, let prior = before[live].remaining,
              now < prior, after[other].playKnown, !after[other].playing, after[other].remaining == before[other].remaining,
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
        let partial = maps[live].count < 3 || mapped < duration * 0.85
        flowState.observeDeck = partial ? live : nil
        flowState.observedIndex = nil
        flowState.lastBars = nil
    }

    /// For a song already in progress, only record sections observed in
    /// playback. Do not seek it to discover future sections.
    func observeLiveSection(_ deck: Int, reading r: DeckReading) {
        guard deck == flowState.observeDeck, r.playKnown, r.playing,
              let left = r.sectionBars, left > 0, !r.section.isEmpty, normalized(r.section) != "trim" else { return }
        if flowState.observedIndex == nil { flowState.observedIndex = locate(deck, r) }
        let previous = flowState.observedIndex
        if previous.map({ maps[deck][$0].name != r.section }) ?? true || left > (flowState.lastBars ?? left) {
            let next = previous.map { $0 + 1 } ?? maps[deck].count
            if next == maps[deck].count {
                maps[deck].append(SongSection(name: r.section, bars: left))
                flowState.observedIndex = next
            } else if maps[deck][next].name == r.section {
                flowState.observedIndex = next
            } else {
                flowState.observedIndex = locate(deck, r)
            }
        }
        flowState.lastBars = left
    }

    var flowPreparationExpired: Bool {
        flowState.preparationDeadline.map { ContinuousClock.now >= $0 } ?? false
    }

    /// Reserve both music and session time for a phrase-aligned handoff,
    /// including eight bars of overlap. Scans never consume the reserve.
    func preparationTimeAvailable() -> Double {
        guard let live = flowState.live else { return .infinity }
        let r = decks[live]
        return max(0, min(r.remaining ?? 0, link?.remaining ?? 0) - FlowPolicy.reserve(bar: barPeriod(live)))
    }

    func mapForSet(_ deck: Int, budget: Double) async throws {
        guard budget > 0.7 else { return }
        flowState.preparationDeadline = .now.advanced(by: .seconds(budget))
        defer { flowState.preparationDeadline = nil }
        try await scanStructure(deck)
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
            && sameLane(live.bpm ?? now, incoming.bpm)
    }

    func loadOpening(_ ordered: [TrackRow], used: inout Set<Int>) async throws -> TrackRow {
        for track in ordered where !used.contains(track.index) {
            used.insert(track.index)
            if try await tryLoad(track, on: 0) {
                guard (decks[0].remaining ?? 0) > 60 else { continue }
                if let bpm = decks[0].bpm { analysed[track.title] = (bpm, decks[0].key) }
                return track
            }
        }
        throw BridgeIssue("No opening song could be loaded.")
    }

    /// Rank only candidates that can follow the current artist and tempo.
    /// Unknown library tempos are eligible for silent analysis, never play.
    func ranked(_ rows: [TrackRow], against live: Int, used: Set<Int>, progress: Double) throws -> [TrackRow] {
        let cur = decks[live], now = cur.tempo ?? cur.bpm
        let previous = Set((recentArtists.last ?? []) + artistsOf(cur.artist))
        let pool = rows.filter { t in
            guard !used.contains(t.index), !flowState.playedTitles.contains(normalized(t.title)),
                  t.seconds == 0 || t.seconds > 60, previous.isDisjoint(with: artistsOf(t.artist)) else { return false }
            let bpm = analysed[t.title]?.bpm ?? t.bpm
            return bpm == 0 || now == nil || (sameLane(now, bpm) && sameLane(cur.bpm ?? now, bpm))
        }
        guard !pool.isEmpty else { return [] }
        let candidates: [[String: Any]] = pool.map { t in
            var meta = t.metadata
            if let known = analysed[t.title] { meta["bpm"] = known.bpm; meta["key"] = known.key }
            return meta
        }
        let current: [String: Any] = ["bpm": now ?? 0, "key": cur.key, "artist": cur.artist]
        let ranking = try call("rankNext", [["current": current, "candidates": candidates, "progress": progress, "shape": options.shape,
                                            "seed": Int.random(in: 1...2_000_000_000), "recentArtists": recentArtists,
                                            "favoriteArtists": favoriteArtists, "style": options.style]]).toArray() as? [[String: Any]] ?? []
        return ranking.compactMap { rank in
            guard let i = rank["index"] as? Int, pool.indices.contains(i) else { return nil }
            return pool[i]
        }
    }

    func loadNext(on deck: Int, against live: Int, rows: [TrackRow], used: inout Set<Int>, progress: Double) async throws -> TrackRow? {
        guard let link else { throw CancellationError() }
        var attempted = Set<Int>()
        while attempted.count < 12 {
            try await checkLive(live)
            refresh()
            let room = min(decks[live].remaining ?? 0, link.remaining)
            guard room >= 14 * barPeriod(live) + 6 else { return nil }
            let choices = try ranked(rows, against: live, used: used.union(attempted), progress: progress)
            guard let track = choices.first else { return nil }
            attempted.insert(track.index)
            guard try await tryLoad(track, on: deck) else { used.insert(track.index); continue }
            let began = ContinuousClock.now
            while decks[deck].bpm == nil || (decks[live].tempo ?? decks[live].bpm) == nil {
                guard seconds(since: began) < 14, preparationTimeAvailable() > 0.8 else { break }
                try await link.wait(0.25)
                refresh()
            }
            let got = decks[deck]
            if let bpm = got.bpm { analysed[track.title] = (bpm, got.key) }
            guard got.playKnown, !got.playing, normalized(got.title) == normalized(track.title) else {
                flowState.hasControl = false
                throw BridgeIssue("The incoming deck changed during analysis.")
            }
            guard safePair(decks[live], got), (got.remaining ?? 0) > 60,
                  Set(artistsOf(got.artist)).isDisjoint(with: recentArtists.last ?? []) else {
                note("Silent audition skipped · tempo, artist or duration unsuitable")
                continue
            }
            let reason = try call("auditionReason", [options.style, decks[live].tempo ?? decks[live].bpm ?? 0, got.bpm ?? 0,
                                                     decks[live].key, got.key]).toString() ?? ""
            if !reason.isEmpty, choices.count > 1, attempted.count < 3, preparationTimeAvailable() > 45 {
                note("Auditioning a closer match")
                continue
            }
            try await checkLive(live)
            refresh()
            try await mapForSet(deck, budget: min(35, preparationTimeAvailable()))
            used.insert(track.index)
            return track
        }
        return nil
    }

    func publishPlan(_ played: [TrackRow], upcoming: [TrackRow]) {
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
        guard let source = playlist.isEmpty ? djay.selectedPlaylist() : playlist, !source.isEmpty,
              djay.sourceIsAppleMusic else { throw BridgeIssue("Select an Apple Music playlist in djay.") }

        // AX reads of a large library can take tens of seconds. Start with
        // rows spread over the playlist and expand it while music is playing.
        if adoption == nil || preparationTimeAvailable() > 30 { try await readFavorites(returningTo: source) }
        let (name, preview) = try await readSource(source, limit: 24)
        selectedPlaylist = name
        note("Read \(preview.count) songs in \(Int(seconds(since: started))) s")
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
            first = try await loadOpening(ordered, used: &used)
        }
        try await prepareTempoSession()
        await quantizeOn()
        if adoption == nil {
            // Use a bounded prefix if analysis is ready. If it isn't, start
            // playback and map labels passively from the first downbeat.
            if decks[live].bpm != nil {
                try await mapForSet(live, budget: min(3.5, 11 - seconds(since: started)))
            }
            try await cueFirstBeat(live)
            try requirePausedDecks()
            try await jump(to: live)
            try await play(live)
        }
        var liveFrom = ContinuousClock.now
        let startup = seconds(since: started)
        evidence?.extra["musicStartSeconds"] = startup
        evidence?.extra["timeToMusicSeconds"] = adoption == nil ? startup : 0
        followPartialMap(live)
        refresh()
        if adoption == nil, let opening = maps[live].firstIndex(where: { normalized($0.name) != "trim" && $0.bars > 0 }) {
            anchorGrid(live, at: opening)
        }
        recentArtists = [artistsOf(first.artist)]
        flowState.playedTitles = [normalized(first.title)]
        var played = [first]
        var m = mix; m.nowIndex = 0; mix = m
        publishPlan(played, upcoming: ordered)
        _ = try await confirmMotion(live: live)
        evidence?.extra["confirmedMotionSeconds"] = seconds(since: started)
        link.extend(by: max(0, startup - 25))
        until = Date().addingTimeInterval(max(0, link.remaining - 5))
        say(adoption == nil ? "Set started on deck \(live + 1)" : "Continuing the song on deck \(live + 1)")

        var rows = preview
        var expanded = preview.count < 24
        while link.remaining > 46 {
            let index = played.count
            let progress = min(1, Double(index) / Double(estimate))
            refresh()
            if !expanded, index > 1, preparationTimeAvailable() > 45 {
                rows = try await waitForTable(name)
                expanded = true
            }
            var next = try await loadNext(on: 1 - live, against: live, rows: rows, used: &used, progress: progress)
            if next == nil, !expanded, preparationTimeAvailable() > 35 {
                rows = try await waitForTable(name)
                expanded = true
                next = try await loadNext(on: 1 - live, against: live, rows: rows, used: &used, progress: progress)
            }
            guard let incoming = next else {
                throw BridgeIssue("No verified song fits the remaining time, tempo and artist spacing. The live song keeps playing.")
            }
            if index == 1 {
                evidence?.extra["bothDecksReadySeconds"] = seconds(since: started)
                evidence?.extra["openingSectionCounts"] = maps.map(\.count)
                if options.startupTest {
                    try await endCheckPlayback(live)
                    await cleanUp(after: false)
                    try Task.checkCancellation()
                    evidence?.completed = true
                    say("Opening check complete · both decks paused.")
                    return
                }
            }
            let outgoing = played[index - 1]
            played.append(incoming)
            publishPlan(played, upcoming: [])
            try await mixNext(out: live, outgoing: outgoing, incoming: incoming, index: index,
                              total: total, estimate: estimate, liveFrom: liveFrom)
            live = 1 - live
            flowState.live = live
            followPartialMap(live)
            liveFrom = .now
            flowState.playedTitles.insert(normalized(incoming.title))
            recentArtists = Array((recentArtists + [artistsOf(incoming.artist)]).suffix(4))
            var now = mix; now.nowIndex = index; now.next = ""; now.toKey = nil; mix = now
            if link.remaining < 75 { break }
        }
        // Let the last song settle at its own tempo before handing back.
        while glideDeck != nil, link.remaining > 6 {
            try await checkLive(live)
            await glideStep()
            try await idle(0.9)
        }
        if options.pauseAtEnd {
            try await endCheckPlayback(live)
        } else {
            _ = try await confirmMotion(live: live)
            evidence?.extra["musicEndSeconds"] = seconds(since: started)
        }
        await cleanUp(after: false)
        try Task.checkCancellation()
        evidence?.completed = true
        say("Set complete · \(mix.handoffs) transitions. " + (options.pauseAtEnd ? "Both decks paused." : "The last song keeps playing."))
    }

    // Only automated checks pause their own final track. Never touch a
    // replacement song, an adopted session, or an operator's second deck.
    func endCheckPlayback(_ live: Int) async throws {
        let current = refresh()
        guard flowState.hasControl, CheckEvidence.token != nil,
              !options.userInitiatedSet, flowState.live == live, current[live].playKnown,
              current[live].playing, current[1 - live].playKnown, !current[1 - live].playing,
              (faderToward(live) ?? 0) >= 0.995,
              normalized(current[live].title) == flowState.loadedTitles[live] else {
            flowState.hasControl = false
            throw BridgeIssue("Deck state changed at the end of the check. Control released.")
        }
        evidence?.extra["musicEndSeconds"] = seconds(since: started)
        try await pause(live)
        _ = try await confirmMotion(live: nil)
        evidence?.finalPaused = true
    }

    func runway(_ live: Int) -> Double {
        min(decks[live].remaining ?? 0, link?.remaining ?? 0)
    }

    /// Keep the grid fitted during a ride. Slow controls and complete deck
    /// snapshots are kept off the fast path.
    func ride(_ live: Int, plan p: HandoffPlan? = nil, until end: ContinuousClock.Instant? = nil) async throws {
        guard let link else { throw CancellationError() }
        var lastCheck = ContinuousClock.now.advanced(by: .seconds(-1)), lastGlide = ContinuousClock.now
        while true {
            if seconds(since: lastCheck) >= 0.5 {
                lastCheck = .now
                try await checkLive(live)
                refresh()
                if runway(live) <= FlowPolicy.reserve(bar: barPeriod(live)) { return }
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
            try automationTick()
        }
    }

    func fitsRunway(_ plan: HandoffPlan, live: Int) -> Bool {
        guard let left = barsToKey(plan, deck: live) else { return false }
        let first = plan.steps.map(\.beat).min() ?? 0
        let last = plan.steps.map(\.beat).max() ?? 0
        let tail = max(plan.tail, Int((last / 4).rounded(.up)))
        return FlowPolicy.fits(left: left, firstBeat: first, tail: tail, bar: barPeriod(live), room: runway(live))
    }

    func mixNext(out live: Int, outgoing: TrackRow, incoming: TrackRow, index: Int,
                 total: Double, estimate: Int, liveFrom: ContinuousClock.Instant) async throws {
        let into = 1 - live
        defer { flowState.emergencyKey = nil }
        try await checkLive(live)
        refresh()
        let share = (try? call("trackShare", [total, estimate, decks[live].duration ?? outgoing.seconds, options.style]).toDouble()) ?? 120
        // A partial opening map has only the label currently playing. Wait
        // for the intended portion of the song before choosing a nearby exit.
        if flowState.observeDeck == live {
            let wait = share - seconds(since: liveFrom) - 18 * barPeriod(live)
            if wait > 0 { try await ride(live, until: .now.advanced(by: .seconds(wait))) }
        }
        let bar = barPeriod(live)
        let lived = seconds(since: liveFrom)
        let latest = runway(live) / bar - 12
        let window = (min: max(2, (share * 0.6 - lived) / bar), target: max(4, (share - lived) / bar),
                      max: min(max(6, (share * 1.7 - lived) / bar), latest))
        var chosen: HandoffPlan?
        if runway(live) > FlowPolicy.reserve(bar: bar) {
            chosen = try planNext(out: live, index: index, window: window)
            if chosen == nil { chosen = try planNext(out: live, index: index, window: (min: 2, target: window.target, max: latest)) }
            if chosen == nil { chosen = try fixedPlan(nil, out: live, outgoing: outgoing, incoming: incoming, index: index) }
        }
        var prepared: HandoffPlan?
        if let p = chosen, fitsRunway(p, live: live) {
            if let e = p.entry, maps[into].indices.contains(e) { try await cueSection(into, e) }
            else { try await cueFirstBeat(into) }
            var shown = mix
            shown.technique = ""; shown.steps = []; shown.stepIndex = -1
            shown.next = p.name + (p.exit.isEmpty ? "" : " · " + p.exit)
            shown.detail = [p.entryName, p.lead > 0 ? "\(p.lead)-bar lead" : "", p.harmony, p.tempo].filter { !$0.isEmpty }.joined(separator: " · ")
            markMove(p, from: live, in: &shown)
            mix = shown
            note("Next: \(p.name)" + (p.exit.isEmpty ? "" : " on \(p.exit)") + (p.entryName.isEmpty ? "" : " · incoming from its \(p.entryName)"))
            prepared = p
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
            if prepared == nil { try await cueFirstBeat(into) }
            var urgent = try fixedPlan("emergency", out: live, outgoing: outgoing, incoming: incoming, index: index)
            if let p = prepared { urgent.entry = p.entry; urgent.entryName = p.entryName }
            urgent.target = nil
            urgent.lead = 0; urgent.tail = 9; urgent.keyOffset = 0
            let now = ContinuousClock.now
            let current = grids[live]?.bar(at: now) ?? decks[live].sectionBars.map { -Double($0) }
            guard let current, let bars = FlowPolicy.emergencyBars(current: current, bar: barPeriod(live), room: runway(live)) else {
                throw BridgeIssue("Insufficient verified bars for a safe overlap. The live deck keeps playing.")
            }
            flowState.emergencyKey = now.advanced(by: .seconds(bars * barPeriod(live)))
            flowState.runwayMoves += 1
            note("Short runway · starting an eight-bar blend on the next phrase")
            move = urgent
        }
        try await checkLive(live)
        refresh()
        if let due = flowState.emergencyKey {
            guard -seconds(since: due) >= 2 * barPeriod(live) else {
                throw BridgeIssue("The next phrase is too close for a safe blend.")
            }
        } else if !fitsRunway(move, live: live) {
            throw BridgeIssue("Time changed before the handoff. The live deck keeps playing.")
        }
        let a = decks[live], b = decks[into]
        guard normalized(a.title) == normalized(outgoing.title), normalized(b.title) == normalized(incoming.title),
              b.playKnown, !b.playing, (b.remaining ?? 0) > Double(move.lead + move.tail + 2) * barPeriod(live),
              Set(artistsOf(a.artist)).isDisjoint(with: artistsOf(b.artist)), safePair(a, b) else {
            throw BridgeIssue("The queued song no longer has a safe handoff. The live deck keeps playing.")
        }
        try await handoff(from: live, plan: move, index: index, cued: true)
    }

    func artistsOf(_ name: String) -> [String] {
        ((try? call("artistList", [name]).toArray()) as? [String]) ?? [name.lowercased()]
    }
}

struct FlowState {
    var hasControl = false
    var live: Int?
    var observeDeck: Int?
    var observedIndex: Int?
    var lastBars: Int?
    var loadedTitles: [String?] = [nil, nil]
    var playedTitles = Set<String>()
    var preparationDeadline: ContinuousClock.Instant?
    var emergencyKey: ContinuousClock.Instant?
    var loadSkips = 0
    var runwayMoves = 0
}

/// Pure decisions shared by the runner and its offline simulations.
enum FlowPolicy {
    enum Opening: Equatable { case paused, adopt(Int), refuse }

    static func start(playing: [Bool?], fader: Double?, allowAdoption: Bool) -> Opening {
        guard playing.count == 2, playing.allSatisfy({ $0 != nil }) else { return .refuse }
        if playing == [false, false] { return .paused }
        guard allowAdoption, let position = fader, (0...1).contains(position) else { return .refuse }
        if playing == [true, false], position <= 0.005 { return .adopt(0) }
        if playing == [false, true], position >= 0.995 { return .adopt(1) }
        return .refuse
    }

    static func inLane(_ current: Double, _ incoming: Double) -> Bool {
        (40...250).contains(current) && (40...250).contains(incoming)
            && incoming > current * 0.94 + 1e-8 && incoming <= current * 1.06 + 1e-8
    }

    static func reserve(bar: Double) -> Double { max(62, 25 * bar + 6) }

    static func fits(left: Double, firstBeat: Double, tail: Int, bar: Double, room: Double) -> Bool {
        left >= max(0, -firstBeat / 4) + 1 && (left + Double(tail) + 2) * bar + 3 <= room
    }

    static func emergencyBars(current: Double, bar: Double, room: Double) -> Double? {
        let bars = ((current + 3) / 8).rounded(.up) * 8 - current
        return fits(left: bars, firstBeat: -8, tail: 9, bar: bar, room: room) ? bars : nil
    }
}
