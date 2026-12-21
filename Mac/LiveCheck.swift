import AppKit
import JavaScriptCore

// Local evidence for a live check. Written next to the app in Checks/<run>/.
// Contains control readings and outcomes only: no audio, no screenshots, and
// song titles are not stored.
struct ClockSample {
    let live: Int                 // 0 = both decks expected still
    let before: [Double]
    let after: [Double]
    let playing: [Bool]
    let moving: [Bool]
    let capturedSeconds: Double
    var json: [String: Any] { ["live": live, "before": before, "after": after, "playing": playing, "moving": moving,
                               "capturedSeconds": capturedSeconds] }
}
struct LoadSample {
    let deck: Int
    let titleMatched: Bool
    let autoPlayed: Bool
    let paused: Bool
    let atStart: Bool
    let capturedSeconds: Double
    var json: [String: Any] { ["deck": deck, "titleMatched": titleMatched, "autoPlayed": autoPlayed, "paused": paused,
                               "atStart": atStart, "capturedSeconds": capturedSeconds] }
}
struct HandoffSample {
    let from: Int
    let to: Int
    let move: String
    let seconds: Double
    let paths: [[Double]]
    let outgoingPaused: Bool
    let incomingPlaying: Bool
    var info = [String: Any]()
    var json: [String: Any] {
        var j: [String: Any] = ["from": from, "to": to, "move": move, "seconds": seconds, "paths": paths,
                                "outgoingPaused": outgoingPaused, "incomingPlaying": incomingPlaying]
        for (k, v) in info { j[k] = v }
        return j
    }
}

struct CheckEvidence {
    let kind: String
    var style: String? = nil
    var loads = [LoadSample]()
    var handoffs = [HandoffSample]()
    var clocks = [ClockSample]()
    var features = [[String: Any]]()
    var assisted = false
    var completed = false
    var finalPaused = false
    var faderStart: Double?
    var titles = 0
    var failure: String?
    var history = [String]()
    var djayVersion = ""
    var sent = [String]()
    var result = "FAILED"
    var syncBefore: [Bool]?      // SYNC per deck when Relay took control
    var syncAfter: [Bool]?       // SYNC per deck after Relay put it back
    var syncKept = [Int]()       // decks left synced because switching off would change a playing song's speed
    var extra = [String: Any]()  // aspect measurements (tick jitter, cues placed and cleared, …)

    mutating func feature(_ control: String, _ deck: Int, _ outcome: String) {
        features.append(["control": control, "deck": deck + 1, "outcome": outcome])
    }

    static var token: String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--verify-session"), args.indices.contains(i + 1),
              let id = UUID(uuidString: args[i + 1]) else { return nil }
        return id.uuidString
    }

    var json: [String: Any] {
        var j: [String: Any] = ["version": "0.5.0", "schemaVersion": 2, "kind": kind, "result": result, "completed": completed,
                                "loads": loads.map { $0.json }, "handoffs": handoffs.map { $0.json },
                                "clocks": clocks.map { $0.json }, "features": features, "assisted": assisted,
                                "finalPaused": finalPaused, "history": history, "djayVersion": djayVersion,
                                "macOS": ProcessInfo.processInfo.operatingSystemVersionString, "keysSent": sent.count]
        if let token = Self.token { j["runID"] = token }
        if let style { j["style"] = style }
        if let faderStart { j["faderStart"] = faderStart }
        if let failure { j["failure"] = failure }
        if let syncBefore { j["syncBefore"] = syncBefore }
        if let syncAfter { j["syncAfter"] = syncAfter; j["syncKept"] = syncKept }
        for (k, v) in extra where j[k] == nil { j[k] = v }
        if let url = Bundle.main.url(forResource: "RelaySourceHash", withExtension: nil),
           let hash = try? String(contentsOf: url, encoding: .utf8) { j["buildHash"] = hash }
        return j
    }

    func verdict(_ js: JSContext?) -> String {
        guard let js, let f = js.objectForKeyedSubscript("checkVerdict"),
              let v = f.call(withArguments: [json])?.toString(), js.exception == nil,
              ["PASS", "ASSISTED", "INCONCLUSIVE", "FAILED"].contains(v) else { return "FAILED" }
        return v
    }

    private static let progressQueue = DispatchQueue(label: "Relay.check.progress", qos: .utility)

    /// During a runner check, every log line is also appended to
    /// Checks/<run>/progress.log, so a run that never finishes can be diagnosed.
    /// Log lines never carry song titles (see Tests/safety.test.js).
    static func appendProgress(_ line: String) {
        guard let token else { return }
        let folder = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Checks").appendingPathComponent(token)
        let url = folder.appendingPathComponent("progress.log")
        let data = Data((line + "\n").utf8)
        progressQueue.async {
            if let handle = try? FileHandle(forWritingTo: url) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            } else {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? data.write(to: url)
            }
        }
    }

    func write() throws {
        Self.progressQueue.sync {}
        let folder = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Checks")
            .appendingPathComponent(Self.token ?? ("run-" + ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: folder.appendingPathComponent("report.json"), options: .atomic)
    }

    /// Diagnostics when the runner could not start the app.
    @MainActor static func recordBlock(_ reason: String, kind: String, style: String?) throws {
        guard let token else { throw BridgeIssue("Missing run identifier.") }
        var e = CheckEvidence(kind: kind, style: style)
        e.result = "BLOCKED"; e.failure = String(reason.prefix(1500)); e.history = [String(reason.prefix(1500))]
        var j = e.json
        j["result"] = "BLOCKED"
        j["accessibilityTrusted"] = AXIsProcessTrusted()
        j["visibleDjayInstances"] = NSRunningApplication.runningApplications(withBundleIdentifier: DjayApp.identifier).count
        let folder = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Checks").appendingPathComponent(token)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let out = folder.appendingPathComponent("report.json")
        if FileManager.default.fileExists(atPath: out.path) { return }
        try JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys]).write(to: out, options: .atomic)
    }
}
