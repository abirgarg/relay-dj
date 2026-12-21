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
