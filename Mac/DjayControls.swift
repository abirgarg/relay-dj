import AppKit
import ApplicationServices

// djay Pro 6 labels every deck control with an accessibility description such
// as "Title, Deck 1", "Play / Pause, Deck 2" or "Low EQ, Deck 1", and reports
// values as text ("Active", "-03:42", "45%"). Relay reads those exact names.
// Verified against djay 6.0.2 on macOS 27.2. Controls report AXEnabled=false
// even while they work, so enabled state is never used as evidence.

enum Parse {
    /// "-03:42" → (222, remaining) · "1:02:03" → (3723, elapsed)
    static func clock(_ raw: String?) -> (seconds: Double, remaining: Bool)? {
        guard var s = raw?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        s = s.replacingOccurrences(of: "−", with: "-")
        let remaining = s.hasPrefix("-")
        if remaining || s.hasPrefix("+") { s.removeFirst() }
        let parts = s.split(separator: ":", omittingEmptySubsequences: false).map { Double($0) }
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0?.isFinite == true && $0! >= 0 }) else { return nil }
        let v = parts.map { $0! }
        guard v.last! < 60.5, parts.count == 2 || v[1] < 60 else { return nil }
        let total = v.reduce(0) { $0 * 60 + $1 }
        return total.isFinite && total <= 7 * 86400 ? (total, remaining) : nil
    }
    /// "45%" → 0.45 · "-0.7%" → -0.007
    static func percent(_ raw: String?) -> Double? {
        guard let s = raw?.trimmingCharacters(in: .whitespaces), s.hasSuffix("%"),
              let n = Double(s.dropLast().replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")) else { return nil }
        return n.isFinite ? n / 100 : nil
    }
    /// "122 BPM" or "122.0" → 122 · "-- BPM" → nil
    static func bpm(_ raw: String?) -> Double? {
        guard let s = raw?.lowercased().replacingOccurrences(of: "bpm", with: "").trimmingCharacters(in: .whitespaces),
              let n = Double(s.replacingOccurrences(of: ",", with: ".")), n >= 40, n <= 250 else { return nil }
        return n
    }
    /// "4 Beats" → 4 · "1/2 Beat" → 0.5 · "1/16 Beat" → 0.0625
    static func beats(_ raw: String?) -> Double? {
        guard let s = raw?.lowercased().replacingOccurrences(of: "beats", with: "").replacingOccurrences(of: "beat", with: "")
            .trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        let f = parts.compactMap { Double($0) }
        guard f.count == parts.count, f.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        let length = f.count == 2 ? f[0] / f[1] : f.count == 1 ? f[0] : 0
        return length > 0 && length <= 1024 ? length : nil
    }
    /// djay speaks keys as "d flat", "f sharp minor", "Eb", "Am" → "Db", "F#m", "Eb", "Am"
    static func key(_ raw: String?) -> String {
        guard let r = raw?.trimmingCharacters(in: .whitespaces), !r.isEmpty, r != "--" else { return "" }
        let lower = r.lowercased()
        if lower.range(of: #"^0?(1[0-2]|[1-9])\s*[ab]$"#, options: .regularExpression) != nil { return r.uppercased().replacingOccurrences(of: " ", with: "") }
        let spoken = lower.replacingOccurrences(of: "♭", with: " flat").replacingOccurrences(of: "♯", with: " sharp")
            .trimmingCharacters(in: .whitespaces)
        guard let first = spoken.first, "abcdefg".contains(first) else { return "" }
        var out = String(first).uppercased()
        var rest = spoken.dropFirst().trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("flat") { out += "b"; rest = String(rest.dropFirst(4)) }
        else if rest.hasPrefix("sharp") { out += "#"; rest = String(rest.dropFirst(5)) }
        else if rest.hasPrefix("#") { out += "#"; rest = String(rest.dropFirst()) }
        else if rest.hasPrefix("b") { out += "b"; rest = String(rest.dropFirst()) }
        rest = rest.trimmingCharacters(in: .whitespaces)
        if ["m", "min", "minor", "-"].contains(rest) { return out + "m" }
        return ["", "maj", "major"].contains(rest) ? out : ""
    }
}

/// One section of a song as djay labels it, with its length in bars.
struct SongSection: Equatable {
    let name: String
    let bars: Int
}

struct DeckReading: Equatable {
    var title = ""
    var artist = ""
    var bpm: Double?             // analysed track tempo
    var tempo: Double?           // current playing tempo (after pitch or sync)
    var pitch: Double?           // tempo offset from the song's own tempo, e.g. -0.007 while SYNC follows a slower deck
    var remaining: Double?
    var elapsed: Double?
    var duration: Double?
    var section = ""
    var sectionBars: Int?        // bars left in the current section
    var playing = false
    var playKnown = false
    var sync = false
    var loopOn = false
    var loopBeats: Double?
    var key = ""
    var eq: [Double?] = [nil, nil, nil]
    var filter: Double?
    var volume: Double?          // line volume (channel fader) 0…1
    var gain: Double?            // gain knob 0…1, 0.5 = unity
    var keyLock = false
}

struct TrackRow {
    let row: AXUIElement
    let index: Int
    let title: String
    let artist: String
    let bpm: Double
    let key: String
    let seconds: Double
    let genre: String
    var metadata: [String: Any] {
        ["title": title, "artist": artist, "bpm": bpm, "key": key, "seconds": seconds, "genre": genre]
    }
}

@MainActor
final class DjayControls {
    let link: DjayLink
    private var named = [String: [AXUIElement]]()
    private var lastMissRescan: ContinuousClock.Instant?
    private var tempoButtons: [AXUIElement?] = [nil, nil]
    private(set) var playlistTable: AXUIElement?
    private(set) var playlistOutline: AXUIElement?
    private(set) var sourceTable: AXUIElement?
    private(set) var playlistHeader = ""
    private(set) var scans = 0

    init(link: DjayLink) { self.link = link }

    // MARK: scanning
    func rescan() {
        named = [:]; tempoButtons = [nil, nil]; playlistTable = nil; playlistOutline = nil; sourceTable = nil; playlistHeader = ""
        scans += 1
        var budget = 7000
        let deckBPM = try! NSRegularExpression(pattern: #"^\d{2,3}(?:\.\d)?, Deck ([12])$"#)
        func visit(_ e: AXUIElement, _ depth: Int) {
            budget -= 1
            guard budget > 0, depth < 40 else { return }
            let role = axText(e, "AXRole")
            if role == "AXTable" || role == "AXOutline" {
                let title = axText(e, "AXTitle")
                if role == "AXTable", title == "Playlist" { playlistTable = e }
                if role == "AXOutline", title == "Playlists" { playlistOutline = e }
                if role == "AXTable", title == "Library" { sourceTable = e }
                return
            }
            let d = axText(e, "AXDescription")
            if !d.isEmpty {
                named[d, default: []].append(e)
                let range = NSRange(d.startIndex..., in: d)
                if role == "AXButton", let m = deckBPM.firstMatch(in: d, range: range),
                   let r = Range(m.range(at: 1), in: d), let deck = Int(d[r]) {
                    if visible(e) || tempoButtons[deck - 1] == nil { tempoButtons[deck - 1] = e }
                }
            } else if role == "AXStaticText", let id = axValue(e, "AXIdentifier") as? String, id == "_NS:16" {
                playlistHeader = axText(e, "AXValue")
            }
            for child in elements(e, "AXChildren") { visit(child, depth + 1) }
        }
        visit(link.window, 0)
    }

    private func visible(_ e: AXUIElement) -> Bool {
        guard let p = axValue(e, "AXSize") else { return false }
        var size = CGSize.zero
        guard CFGetTypeID(p) == AXValueGetTypeID(), AXValueGetValue(p as! AXValue, .cgSize, &size) else { return false }
        return size.width > 0 && size.height > 0
    }

    /// The visible element with this description; hidden layout duplicates are
    /// only used when nothing visible exists (djay keeps Duration hidden).
    func element(_ name: String) -> AXUIElement? {
        if named.isEmpty { rescan() }
        var list = named[name] ?? []
        // Stale elements (a redraw) rescan at once. A name djay isn't showing
        // rescans at most twice a second: a full walk is thousands of AX calls.
        let stale = !list.isEmpty && !list.contains(where: { axValue($0, "AXRole") != nil })
        let absentDue = list.isEmpty && lastMissRescan.map { $0.duration(to: .now) > .milliseconds(500) } ?? true
        if stale || absentDue {
            if list.isEmpty { lastMissRescan = .now }
            rescan(); list = named[name] ?? []
        }
        return list.first(where: visible) ?? list.first(where: { axValue($0, "AXRole") != nil })
    }
    func indexedElements() -> [String: [AXUIElement]] { named }
    func has(_ name: String) -> Bool { element(name) != nil }
    func value(_ name: String) -> String? { element(name).map { axText($0, "AXValue") } }
    func title(_ name: String) -> String? { element(name).map { axText($0, "AXTitle") } }
    func deckName(_ base: String, _ deck: Int) -> String { "\(base), Deck \(deck + 1)" }

    /// A timed-out AX request is unknown, never a paused or inactive button.
    /// djay reports either no value, an empty string or "Inactive" when unlit,
    /// and "Active" when lit.
    func toggleState(_ base: String, _ deck: Int) -> Bool? {
        guard let button = element(deckName(base, deck)) else { return nil }
        var raw: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(button, "AXValue" as CFString, &raw)
        if result == .noValue {
            var names: CFArray?
            guard AXUIElementCopyAttributeNames(button, &names) == .success,
                  let list = names as? [String], list.contains("AXValue") else { return nil }
            return false
        }
        guard result == .success else { return nil }
        let value = (raw as? String) ?? (raw as? NSAttributedString)?.string
        switch value {
        case "Active": return true
        case "", "Inactive": return false
        default: return nil
        }
    }

    // MARK: reading
    func read(_ deck: Int) -> DeckReading {
        var r = DeckReading()
        func v(_ base: String) -> String? { value(deckName(base, deck)) }
        r.title = v("Title") ?? ""
        r.artist = v("Artist") ?? ""
        r.bpm = Parse.bpm(v("BPM"))
        if let b = tempoButtons[deck] { r.tempo = Parse.bpm(String(axText(b, "AXDescription").split(separator: ",").first ?? "")) }
        r.duration = Parse.clock(v("Duration"))?.seconds
        if let t = Parse.clock(v("Time")) {
            if t.remaining { r.remaining = t.seconds; if let d = r.duration { r.elapsed = max(0, d - t.seconds) } }
            else { r.elapsed = t.seconds; if let d = r.duration { r.remaining = max(0, d - t.seconds) } }
        }
        r.section = v("Section") ?? ""
        if let s = v("Current Section"), let n = Int(s.replacingOccurrences(of: "−", with: "-")),
           (-4096...4096).contains(n) { r.sectionBars = abs(n) }
        if let active = toggleState("Play / Pause", deck) {
            r.playKnown = true
            r.playing = active
        }
        r.sync = v("Sync") == "Active"
        r.pitch = Parse.percent(v("Tempo"))
        if let loop = element(deckName("Loop", deck)) {
            r.loopOn = axText(loop, "AXValue") == "Active"
            r.loopBeats = Parse.beats(axText(loop, "AXTitle"))
        }
        r.key = Parse.key(v("Key"))
        r.eq = ["Low EQ", "Mid EQ", "High EQ"].map { Parse.percent(v($0)) }
        r.filter = Parse.percent(v("Filter"))
        r.volume = Parse.percent(v("Line volume"))
        r.gain = Parse.percent(v("Gain"))
        r.keyLock = v("Toggle Key Lock") == "Active"
        return r
    }
    func crossfader() -> Double? { Parse.percent(value("Crossfader")) }

    // MARK: verified actions on named controls
    func press(_ name: String) throws {
        guard let e = element(name) else { throw BridgeIssue("djay is not showing “\(name)”. Use Two Decks with the full deck controls visible.") }
        try link.perform(e, "AXPress")
    }
    func step(_ name: String, up: Bool, times: Int = 1) throws {
        guard let e = element(name) else { throw BridgeIssue("djay is not showing “\(name)”.") }
        for _ in 0..<max(0, times) { try link.perform(e, up ? "AXIncrement" : "AXDecrement") }
    }

    // Never navigate arbitrary app menus. Only leaf items on the verified
    // deck paths and the two mixer curve menus are eligible (MenuAllowlist).
    // A locked, disabled or ambiguous item is absent.
    func menuNode(_ path: [String]) -> AXUIElement? {
        guard MenuAllowlist.allows(path),
              let bar = asElement(axValue(link.root, "AXMenuBar")), ownerIs(bar, link.pid) else { return nil }
        var node = bar
        for title in path {
            let children = elements(node, "AXChildren")
            let candidates = children + children.filter { axText($0, "AXRole") == "AXMenu" }
                .flatMap { elements($0, "AXChildren") }
            let matches = candidates.filter { axText($0, "AXTitle") == title }
            guard matches.count == 1, let item = matches.first, ownerIs(item, link.pid),
                  ["AXMenuBarItem", "AXMenuItem"].contains(axText(item, "AXRole")),
                  axValue(item, "AXEnabled") as? Bool == true else { return nil }
            let description = [title, axText(item, "AXDescription"), axText(item, "AXHelp")].joined(separator: " ").lowercased()
            guard description.range(of: #"\b(pro|unlock|locked|subscribe|purchase|upgrade|trial)\b|🔒"#,
                                    options: .regularExpression) == nil else { return nil }
            node = item
        }
        return node
    }
    func menuAvailable(_ path: [String]) -> Bool { menuNode(path) != nil }

    func menu(_ path: [String]) throws {
        guard MenuAllowlist.canPress(path), let node = menuNode(path) else { throw BridgeIssue("The requested djay menu control is unavailable.") }
        try link.ensureControl()
        guard AXUIElementPerformAction(node, "AXPress" as CFString) == .success else {
            throw BridgeIssue("djay declined “\(path.last ?? "")”.")
        }
    }

    /// djay omits the mark on a disabled toggle. AX errors such as a
    /// timeout are not proof of an unchecked item.
    func menuChecked(_ path: [String]) -> Bool? {
        guard let node = menuNode(path) else { return nil }
        var raw: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(node, "AXMenuItemMarkChar" as CFString, &raw)
        if status == .noValue { return false }
        guard status == .success, let text = raw as? String else { return nil }
        return !text.isEmpty
    }

    // MARK: library
    // Missing AX rows or text during a redraw are unknown. A named
    // different source or multiple selections are positive mismatches.
    var sourceSelection: Bool? {
        guard let table = sourceTable else { return nil }
        let selected = elements(table, "AXSelectedRows")
        guard !selected.isEmpty else { return nil }
        guard selected.count == 1 else { return false }
        let labels = cellText(selected[0])
        guard !labels.isEmpty else { return nil }
        return labels.contains { $0.caseInsensitiveCompare("Apple Music") == .orderedSame }
    }
    var sourceIsAppleMusic: Bool { sourceSelection == true }
    func playlistNames() -> [String] {
        guard let outline = playlistOutline else { return [] }
        return elements(outline, "AXRows").compactMap { cellText($0).first }.filter { !$0.isEmpty }
    }
    func selectedPlaylist() -> String? {
        guard let outline = playlistOutline else { return nil }
        let rows = elements(outline, "AXSelectedRows")
        guard rows.count == 1 else { return nil }
        return cellText(rows[0]).first
    }
    func playlistMatches(_ name: String) -> Bool? {
        guard let outline = playlistOutline else { return nil }
        let rows = elements(outline, "AXSelectedRows")
        guard !rows.isEmpty else { return nil }
        guard rows.count == 1 else { return false }
        return cellText(rows[0]).first.map { $0 == name }
    }
    func selectPlaylist(_ name: String) throws {
        guard let outline = playlistOutline else { throw BridgeIssue("Show djay's Apple Music playlists.") }
        let rows = elements(outline, "AXRows").filter { cellText($0).first == name }
        guard rows.count == 1 else { throw BridgeIssue("djay shows \(rows.count) playlists named “\(name)”.") }
        if selectedPlaylist() == name { return }
        try link.selectRow(rows[0], in: outline)
    }

    /// Column order comes from the header buttons (Title, Artist, BPM, Key, Time, Genre).
    func columns() -> [String: Int] {
        guard let table = playlistTable, ownerIs(table, link.pid) else { return [:] }
        var map = [String: Int]()
        for (i, col) in elements(table, "AXColumns").enumerated() {
            guard ownerIs(col, link.pid) else { return [:] }
            let id = axText(col, "AXIdentifier").lowercased()
            let field: String? = ["name": "title", "title": "title", "artist": "artist", "bpm": "bpm", "key": "key",
                                  "duration": "time", "time": "time", "genre": "genre"][id]
            if let field { map[field] = i }
        }
        return map
    }
    private struct Playlist {
        let table: AXUIElement
        let columns: [String: Int]
        let rows: [AXUIElement]
    }

    private func playlist() -> Playlist? {
        guard let table = playlistTable, ownerIs(table, link.pid) else { return nil }
        let cols = columns()
        guard cols["title"] != nil else { return nil }
        return Playlist(table: table, columns: cols, rows: elements(table, "AXRows"))
    }

    /// How many songs djay lists, read or not.
    var playlistCount: Int { playlist()?.rows.count ?? 0 }

    func track(at index: Int) -> TrackRow? {
        guard let list = playlist(), list.rows.indices.contains(index) else { return nil }
        return track(list, at: index)
    }

    private func track(_ list: Playlist, at index: Int) -> TrackRow? {
        let row = list.rows[index]
        guard ownerIs(row, link.pid) else { return nil }
        let cells = elements(row, "AXChildren")
        func cell(_ name: String) -> String {
            guard let c = list.columns[name] else { return "" }
            if cells.indices.contains(c) { return firstCellText(cells[c]) }
            var result: CFTypeRef?
            let loc = [NSNumber(value: c), NSNumber(value: index)] as CFArray
            guard AXUIElementCopyParameterizedAttributeValue(list.table, "AXCellForColumnAndRow" as CFString, loc, &result) == .success,
                  let e = asElement(result) else { return "" }
            return firstCellText(e)
        }
        let title = cell("title")
        guard !title.isEmpty else { return nil }
        return TrackRow(row: row, index: index, title: title, artist: cell("artist"),
                        bpm: Parse.bpm(cell("bpm")) ?? 0, key: Parse.key(cell("key")),
                        seconds: Parse.clock(cell("time"))?.seconds ?? 0, genre: cell("genre"))
    }

    // One AX round trip per visited node. Only accept the same text roles
    // and attributes as cellText, and stop at the first nonempty result.
    private static let cellKeys = ["AXRole", "AXValue", "AXTitle", "AXChildren"] as CFArray
    private func firstCellText(_ node: AXUIElement, depth: Int = 0) -> String {
        guard depth < 5, ownerIs(node, link.pid) else { return "" }
        var raw: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(node, Self.cellKeys, [], &raw)
        if result == .notImplemented || result == .attributeUnsupported {
            return cellText(node, depth: depth).first ?? ""
        }
        guard result == .success, let fields = raw as? [Any], fields.count == 4,
              let role = fields[0] as? String else { return "" }
        if role == "AXStaticText" || role == "AXTextField" {
            return fields[1] as? String ?? (fields[1] as? NSAttributedString)?.string ?? (fields[1] as? NSNumber)?.stringValue ?? ""
        }
        if role == "AXPopUpButton" || role == "AXButton" {
            let title = fields[2] as? String ?? (fields[2] as? NSAttributedString)?.string ?? ""
            if !title.isEmpty { return title }
        }
        guard let children = fields[3] as? [AXUIElement] else { return "" }
        for child in children.prefix(16) {
            let text = firstCellText(child, depth: depth + 1)
            if !text.isEmpty { return text }
        }
        return ""
    }

    func tracks(limit: Int) -> [TrackRow] {
        guard limit > 0, let list = playlist() else { return [] }
        let take = min(limit, list.rows.count)
        return (0..<take).compactMap { track(list, at: $0 * list.rows.count / take) }
    }

    // Visit the first sample, then bisect the remaining gaps breadth first.
    // A partial scan spans the table. A complete one uses the same rows as
    // the synchronous reader, with the same original indices and ordering.
    // Rows in `known` are passed over without another read.
    func tracks(limit: Int, skipping known: Set<Int> = [], checkpoint: @MainActor () async throws -> Bool) async throws -> [TrackRow] {
        guard limit > 0, let list = playlist(), !list.rows.isEmpty else { return [] }
        let take = min(limit, list.rows.count)
        var gaps = [1..<take]
        var out = [TrackRow]()
        for i in 0..<take {
            let k: Int
            if i == 0 { k = 0 }
            else {
                let gap = gaps[i - 1]
                k = gap.lowerBound + (gap.count - 1) / 2
                if k + 1 < gap.upperBound { gaps.append((k + 1)..<gap.upperBound) }
                if gap.lowerBound < k { gaps.append(gap.lowerBound..<k) }
            }
            let index = k * list.rows.count / take
            if known.contains(index) { continue }
            try Task.checkCancellation()
            let proceed = try await checkpoint()
            try Task.checkCancellation()
            guard let current = playlistTable, CFEqual(current, list.table), ownerIs(current, link.pid) else { return [] }
            guard proceed else { break }
            if let row = track(list, at: index) { out.append(row) }
        }
        return out.sorted { $0.index < $1.index }
    }

    func rowTitle(_ row: AXUIElement) -> String {
        let cols = columns()
        guard let c = cols["title"] else { return "" }
        let cells = elements(row, "AXChildren")
        return cells.indices.contains(c) ? (cellText(cells[c]).first ?? "") : ""
    }
}

func cellText(_ node: AXUIElement, depth: Int = 0) -> [String] {
    guard depth < 5 else { return [] }
    let role = axText(node, "AXRole")
    if role == "AXStaticText" || role == "AXTextField" {
        let v = axText(node, "AXValue")
        return v.isEmpty ? [] : [v]
    }
    if role == "AXPopUpButton" || role == "AXButton" {
        let t = axText(node, "AXTitle")
        if !t.isEmpty { return [t] }
    }
    return elements(node, "AXChildren").prefix(16).flatMap { cellText($0, depth: depth + 1) }
}

/// Only the named deck commands and the two mixer curve menus. "FX n
/// Assignment" lists what an effect plays on (Deck, Drums, Harmonic, Vocals).
/// Relay reads whether "Deck" is ticked and never changes it.
enum MenuAllowlist {
    static let mixerCurves: [String: [String]] = [
        "Crossfade Curve": ["Default", "Linear", "Constant Power", "Dipped", "Cut"],
        "Linefader Curve": ["Default", "Linear", "Cut"]
    ]

    static let deckCommands: Set<[String]> = [
        ["Go to Beginning"], ["Quantize"], ["Brake"], ["Play"], ["BPM", "Sync"],
        ["Beat Jump", "Increase Length"], ["Beat Jump", "Decrease Length"],
        ["Beat Jump", "Forward"], ["Beat Jump", "Backward"],
        ["Key", "Match Key"], ["Key", "Key Lock"], ["Key", "Pitch −"], ["Key", "Pitch -"], ["Key", "Pitch +"],
        ["Looping", "Auto Loop"], ["Looping", "Loop Half"], ["Looping", "Loop Double"],
        ["FX", "FX 1 Enabled"], ["FX", "FX 2 Enabled"], ["FX", "FX 3 Enabled"]
    ]
    static let assignmentNames: Set<String> = ["Deck"]

    static func canPress(_ path: [String]) -> Bool {
        path.count < 4 && allows(path)
    }

    static func allows(_ path: [String]) -> Bool {
        guard path.count >= 2 else { return false }
        if path[0] == "Deck 1" || path[0] == "Deck 2" {
            if path.count == 4 {
                return path[1] == "FX" && ["FX 1 Assignment", "FX 2 Assignment", "FX 3 Assignment"].contains(path[2])
                    && assignmentNames.contains(path[3])
            }
            return deckCommands.contains(Array(path.dropFirst()))
        }
        guard path.count == 3, path[0] == "Mixer", let leaves = mixerCurves[path[1]] else { return false }
        return leaves.contains(path[2])
    }
}
