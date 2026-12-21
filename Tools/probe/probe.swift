import AppKit
import ApplicationServices

// Developer probe. Share the application gate and its named controls. No
// private event path, global input, transport, hot-cue deletion or PRO tools.
// The app's --extras exercises performance actions using the production code.
@main @MainActor
struct Probe {
    struct Snapshot: Equatable {
        let deck: [DeckReading]
        let fader: Double
        let pid: pid_t

        var fingerprint: String {
            let clocks = deck.map { String($0.remaining ?? $0.elapsed ?? -1) }.joined(separator: ",")
            return "IDLE \(pid) \(clocks) \(fader)"
        }
    }

    static func read(_ controls: DjayControls) throws -> Snapshot {
        try controls.link.ensureControl()
        let deck = [controls.read(0), controls.read(1)]
        guard deck.allSatisfy({ $0.playKnown }), let f = controls.crossfader(), (0...1).contains(f) else {
            throw BridgeIssue("Both transport states and the crossfader must be readable.")
        }
        return Snapshot(deck: deck, fader: f, pid: controls.link.pid)
    }

    static func idle(_ controls: DjayControls) throws -> Snapshot {
        let state = try read(controls)
        for d in state.deck {
            guard !d.playing else { throw BridgeIssue("A deck is playing.") }
            // Empty decks have no clock. A loaded but unreadable clock is unsafe.
            if !d.title.isEmpty || d.bpm != nil || d.duration != nil {
                guard d.remaining != nil || d.elapsed != nil else { throw BridgeIssue("The playback clock is missing.") }
            }
        }
        return state
    }

    static func active(_ c: DjayControls, output: URL) async throws {
        let baseline = try idle(c)
        try await c.link.wait(1.25)
        guard try idle(c) == baseline else { throw BridgeIssue("A deck or the mixer changed.") }
        // Both decks are paused. Use the quieter side and leave the fader
        // exactly where the owner left it. No sound is started by this probe.
        let d = baseline.fader <= 0.5 ? 1 : 0
        var measurements: [String: Any] = ["deck": d + 1, "crossfader": baseline.fader]
        func check() throws {
            let state = try idle(c)
            guard state.fader == baseline.fader, state.pid == baseline.pid,
                  zip(state.deck, baseline.deck).allSatisfy({ now, start in
                      now.title == start.title && now.artist == start.artist && now.remaining == start.remaining &&
                      now.elapsed == start.elapsed && now.duration == start.duration
                  }) else { throw BridgeIssue("The decks changed. Probe released control.") }
        }
        for name in ["Line volume", "Gain", "Low EQ", "Mid EQ", "High EQ", "Filter"] {
            let label = c.deckName(name, d)
            try check()
            guard let original = Parse.percent(c.value(label)), (0...1).contains(original) else {
                measurements[name] = ["status": "unreadable"]
                continue
            }
            let up = original <= 0.5
            try c.step(label, up: up)
            try await c.link.wait(0.25)
            try check()
            guard let moved = Parse.percent(c.value(label)) else { throw BridgeIssue("Lost the \(name) reading.") }
            if abs(moved - original) < 0.001 {
                measurements[name] = ["status": "no response"]
                continue
            }
            guard (moved > original) == up else { throw BridgeIssue("Unexpected \(name) movement.") }
            try c.step(label, up: !up)
            try await c.link.wait(0.25)
            try check()
            guard let restored = Parse.percent(c.value(label)), abs(restored - original) < 0.001 else {
                throw BridgeIssue("Could not confirm \(name) restoration.")
            }
            measurements[name] = ["before": original, "moved": moved, "restored": restored, "increment": abs(moved - original)]
        }
        let jump = c.deckName("Beat Jump Forward", d)
        let jumpPath = ["Deck \(d + 1)", "Beat Jump"]
        if !c.menuAvailable(jumpPath + ["Decrease Length"]) {
            measurements["beatJump"] = ["status": "menu unavailable", "length": c.value(jump) ?? ""]
        } else if let before = c.value(jump), !before.isEmpty {
            let path = jumpPath
            try check()
            try c.menu(path + ["Decrease Length"])
            try await c.link.wait(0.25)
            try check()
            guard let smaller = c.value(jump), !smaller.isEmpty else { throw BridgeIssue("Lost the jump length.") }
            if smaller != before {
                try c.menu(path + ["Increase Length"])
                try await c.link.wait(0.25)
                try check()
                guard c.value(jump) == before else { throw BridgeIssue("Could not restore the jump length.") }
            }
            measurements["beatJump"] = [before, smaller, before]
        }
        let available = ["Pitch Bend +", "Pitch Bend -", "Raise Key", "Lower Key", "Match Key", "Toggle Key Lock", "Quantize Cues"] +
            (1...8).map { "Cue \($0)" }
        measurements["visibleOnly"] = available.filter { c.has(c.deckName($0, d)) }
        measurements["fxMenuVisible"] = (1...3).map { c.menuChecked(["Deck \(d + 1)", "FX", "FX \($0) Enabled"]) != nil }
        try check()
        measurements["paused"] = true
        let data = try JSONSerialization.data(withJSONObject: measurements, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: output, options: .withoutOverwriting)
        print("Measured reversible controls on deck \(d + 1). Both decks remained paused.")
    }

    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        let mode = args.first ?? "read"
        guard (["read", "idle"].contains(mode) && args.count <= 1) || (mode == "active" && args.count == 2) else {
            fputs("Usage: probe read | idle | active <new-output.json>\n", stderr)
            exit(64)
        }
        do {
            if mode == "active", FileManager.default.fileExists(atPath: args[1]) {
                throw BridgeIssue("Choose a new output file for this measurement.")
            }
            let link = try await DjayLink.connect(seconds: 40, background: true)
            let controls = DjayControls(link: link)
            controls.rescan()
            switch mode {
            case "idle":
                print(try idle(controls).fingerprint)
            case "active":
                try await active(controls, output: URL(fileURLWithPath: args[1]))
            default:
                let state = try read(controls)
                print("djay pid", state.pid, "crossfader", state.fader)
                for (i, d) in state.deck.enumerated() {
                    print("Deck", i + 1, d.playing ? "playing" : "paused", "remaining", d.remaining ?? -1,
                          "elapsed", d.elapsed ?? -1, "BPM", d.bpm ?? -1, "tempo", d.tempo ?? -1,
                          "sync", d.sync, "key lock", d.keyLock, "volume", d.volume ?? -1, "gain", d.gain ?? -1)
                }
            }
        } catch {
            fputs("Probe stopped. \(error.localizedDescription)\n", stderr)
            exit(2)
        }
    }
}
