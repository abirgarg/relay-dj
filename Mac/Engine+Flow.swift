import AppKit
import JavaScriptCore

// App flow: connecting to djay, reading the playlist, loading songs and the set runner.
extension Engine {
    // MARK: connection
    func connect(seconds: Double) async throws {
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
    func waitForTable(_ playlist: String) async throws -> [TrackRow] {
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

    func normalized(_ s: String) -> String {
        s.precomposedStringWithCanonicalMapping.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Loads a library row onto an idle deck, then parks it paused at the very
    /// beginning. djay can be set to start a deck on load; Relay stops it while
    /// the crossfader keeps that deck silent.
    func load(_ track: TrackRow, on deck: Int) async throws {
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
            try await runCheck()
        case .extras:
            try await connect(seconds: 330)
            try await runExtras()
        }
    }

    func requirePausedDecks() throws {
        let r = refresh()
        guard r.allSatisfy({ $0.playKnown }) else { throw BridgeIssue("djay isn't showing both Play buttons.") }
        guard !r[0].playing, !r[1].playing else { throw BridgeIssue("Pause both decks in djay first. Nothing was changed.") }
    }

    func readSource(_ playlist: String?) async throws -> (String, [TrackRow]) {
        guard let djay else { throw CancellationError() }
        let name = playlist ?? djay.selectedPlaylist()
        guard let name, !name.isEmpty else { throw BridgeIssue("Select an Apple Music playlist in djay.") }
        try djay.selectPlaylist(name)
        let rows = try await waitForTable(name)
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

    /// Blends start on the incoming song's first downbeat rather than djay's
    /// silent "Trim" lead-in. One beat jump from the start lands there.
    // MARK: set

    /// Picks and loads the next song onto the silent idle deck, using the live
    /// deck's analysed BPM and key. If djay's analysis of the loaded song shows
    /// a tempo clash, another song is tried while the deck is still inaudible.
    func loadNext(on deck: Int, against live: Int, rows: [TrackRow], used: inout Set<Int>, progress: Double) async throws -> TrackRow? {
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
        let rows = try await waitForTable(fav)
        favoriteRows = rows.prefix(150).map { ["title": $0.title, "artist": $0.artist] }
        favoriteArtists = rows.prefix(150).flatMap { artistsOf($0.artist) }
        try djay.selectPlaylist(source)
        note("Learned \(Set(favoriteArtists).count) favourite artists")
    }

    func runSet(_ playlist: String) async throws {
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
                try automationTick()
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

    func artistsOf(_ name: String) -> [String] {
        ((try? call("artistList", [name]).toArray()) as? [String]) ?? [name.lowercased()]
    }
}

/// App flow state (part 1 adds fields here).
struct FlowState {}
