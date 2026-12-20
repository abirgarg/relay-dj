import AppKit
import JavaScriptCore

// Waveforms and structure: song maps from djay's section labels, cueing at a section.
extension Engine {
    // MARK: song structure
    /// Maps a paused, silent deck's sections. djay's beat jump size is a
    /// phrase: each press lands on the start of the next section, where the
    /// bar countdown shows that section's length in bars.
    @discardableResult
    func scanStructure(_ deck: Int) async throws -> [SongSection] {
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
    func jumpSection(_ deck: Int, from left: Double?) async throws -> DeckReading? {
        guard let djay, let link else { throw CancellationError() }
        try link.press(.beatJump(deck, forward: true))
        if let r = try await settleJump(deck, from: left) { return r }
        if let now = djay.read(deck).remaining, let before = left, abs(now - before) > 0.5 { return djay.read(deck) }
        try link.press(.beatJump(deck, forward: true))
        return try await settleJump(deck, from: left)
    }

    /// Waits for djay's labels to follow a beat jump on a paused deck: the
    /// clock moves, then the section name and bar count hold for two readings.
    func settleJump(_ deck: Int, from left: Double?) async throws -> DeckReading? {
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
    func cueSection(_ deck: Int, _ index: Int) async throws {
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
    func locate(_ deck: Int, _ r: DeckReading) -> Int? {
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
    func startBar(_ deck: Int, _ index: Int) -> Double? {
        let map = maps[deck]
        guard let first = map.firstIndex(where: { $0.name.lowercased() != "trim" && $0.bars > 0 }), index >= first, index <= map.count else { return nil }
        return Double(map[first..<index].reduce(0) { $0 + $1.bars })
    }
    func position(_ deck: Int) -> (index: Int, barsLeft: Double)? {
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

    func barsToEnd(of target: Int, deck: Int, index: Int, left: Int) -> Int? {
        let map = maps[deck]
        guard target >= index, target < map.count else { return nil }
        return left + (index < target ? map[(index + 1)...target].reduce(0) { $0 + $1.bars } : 0)
    }

    func cueFirstBeat(_ deck: Int) async throws {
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
}

/// Structure aspect state (part 6 adds fields here, e.g. a per-session map cache).
struct StructureState {}

extension Engine {
    /// Namespaced steps `struct.*`.
    func performStructure(_ step: MoveStep, _ ctx: StepContext) async throws {
        throw BridgeIssue("Unknown structure step \(step.action).")
    }
}
