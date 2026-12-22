import Foundation
import CryptoKit

/// Tempo and key that djay measured for songs Relay has loaded, kept between
/// sets. djay's library often shows no BPM for streamed songs until they are
/// loaded, so without this every set auditions unknown songs blindly to find
/// one inside the tempo lane. Stored locally under Application Support as
/// hashed song identities: no titles or artists are written.
struct AnalysisCache {
    struct Entry: Codable {
        var bpm: Double
        var key: String
        var seen: Date
    }
    private(set) var entries = [String: Entry]()
    private(set) var learned = 0

    private static var url: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Relay Decks", isDirectory: true)
            .appendingPathComponent("analysis-cache.json")
    }

    static func id(title: String, artist: String) -> String {
        func norm(_ s: String) -> String {
            s.precomposedStringWithCanonicalMapping.lowercased().replacingOccurrences(of: "’", with: "'")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let digest = SHA256.hash(data: Data(("relay-analysis\u{1F}" + norm(title) + "\u{1F}" + norm(artist)).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func load() -> AnalysisCache {
        guard let url, let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([String: Entry].self, from: data) else { return AnalysisCache() }
        return AnalysisCache(entries: entries.filter { $0.value.bpm.isFinite && (40...250).contains($0.value.bpm) })
    }

    func lookup(title: String, artist: String) -> Entry? { entries[Self.id(title: title, artist: artist)] }

    mutating func record(title: String, artist: String, bpm: Double, key: String) {
        guard !title.isEmpty, bpm.isFinite, (40...250).contains(bpm) else { return }
        entries[Self.id(title: title, artist: artist)] = Entry(bpm: bpm, key: key, seen: Date())
        learned += 1
        if entries.count > 5000 {
            for stale in entries.sorted(by: { $0.value.seen < $1.value.seen }).prefix(entries.count - 5000) { entries[stale.key] = nil }
        }
    }

    func save() {
        guard let url = Self.url, learned > 0 else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: url, options: .atomic) }
    }
}

/// Songs that djay said twice in a row it could not load. Apple Music takes
/// some songs down or limits them by country. They stay in the playlist and
/// are tried last, and one good load clears them. Hashed identities only.
struct RefusedSongs: Codable {
    private(set) var seen = [String: Date]()
    static let days = 14.0

    private static var url: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Relay Decks", isDirectory: true)
            .appendingPathComponent("refused-songs.json")
    }

    static func load(from file: URL? = url, now: Date = Date()) -> RefusedSongs {
        guard let file, let data = try? Data(contentsOf: file),
              var songs = try? JSONDecoder().decode(RefusedSongs.self, from: data) else { return RefusedSongs() }
        songs.seen = songs.seen.filter { (0...days * 86400).contains(now.timeIntervalSince($0.value)) }
        return songs
    }

    func contains(_ id: String) -> Bool { seen[id] != nil }

    /// Returns true if the list changed.
    mutating func record(_ id: String, refused: Bool, now: Date = Date()) -> Bool {
        guard refused || seen[id] != nil else { return false }
        seen[id] = refused ? now : nil
        if seen.count > 2000, let oldest = seen.min(by: { $0.value < $1.value }) { seen[oldest.key] = nil }
        return true
    }

    func save(to file: URL? = url) {
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(self) { try? data.write(to: file, options: .atomic) }
    }
}

/// Whole section maps that Relay measured on a silent deck, kept between sets
/// so that a known song starts with its structure ready. Keys are hashes of
/// the song (StructureState.Track.key): only section names and times are
/// written. A stored map is used only after the loaded song shows the same
/// opening, and every section Relay cues to is still checked against djay.
struct SectionStore: Codable {
    private struct Map: Codable {
        var names: [String]
        var bars: [Int]
        var starts: [Double]
    }
    /// A new djay may analyse songs differently, so its version is part of the file.
    private var djay: String
    private var maps: [String: Map]
    private static let limit = 3000

    private static var url: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Relay Decks", isDirectory: true)
            .appendingPathComponent("section-maps.json")
    }

    static func load(djay version: String, from file: URL? = url) -> [String: StructureState.Entry] {
        guard !version.isEmpty, let file, let data = try? Data(contentsOf: file),
              let store = try? JSONDecoder().decode(SectionStore.self, from: data), store.djay == version else { return [:] }
        return store.maps.compactMapValues { map in
            guard map.names.count == map.bars.count, map.names.count == map.starts.count, map.names.count > 1,
                  map.bars.allSatisfy({ (0...4000).contains($0) }), map.starts.allSatisfy(\.isFinite),
                  zip(map.starts, map.starts.dropFirst()).allSatisfy({ $0 >= $1 }) else { return nil }
            return StructureState.Entry(sections: zip(map.names, map.bars).map { SongSection(name: $0, bars: $1) },
                                        complete: true, starts: map.starts)
        }
    }

    static func save(_ cache: [String: StructureState.Entry], djay version: String, to file: URL? = url) {
        guard !version.isEmpty, let file else { return }
        let whole = cache.filter { entry in
            entry.value.complete && entry.value.sections.contains { !["phrase", "trim"].contains($0.name.lowercased()) }
        }
        let maps = Dictionary(uniqueKeysWithValues: whole.prefix(limit).map { key, entry in
            (key, Map(names: entry.sections.map(\.name), bars: entry.sections.map(\.bars), starts: entry.starts))
        })
        guard let data = try? JSONEncoder().encode(SectionStore(djay: version, maps: maps)) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
