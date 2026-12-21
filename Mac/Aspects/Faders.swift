import AppKit

// The paused djay 6.0.2 probe measured a five percentage point change and
// exact return on Line volume and Gain. Never round the user's own setting.
enum ChannelLevel {
    static let quantum = 0.05
    static func same(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.000001 }

    static func trim(_ level: Double, toward target: Double, gain: Bool, outgoing: Bool) -> Double? {
        guard (0...1).contains(level), (0...1).contains(target) else { return nil }
        if gain {
            // One decrement at most. Do not boost, or try to equalise the
            // small differences between djay's per-song gain settings.
            guard !outgoing, (0.35...0.65).contains(target), (0.4...0.65).contains(level),
                  level - target >= quantum - 1e-6 else { return nil }
            return level - quantum
        }
        let floor = outgoing ? 0.8 : 0.65
        guard target >= floor, target < level else { return nil }
        let steps = ((level - target) / quantum + 1e-6).rounded(.down)
        return steps >= 1 ? level - steps * quantum : nil
    }
}

struct FadersState {
    struct Ride {
        enum Phase { case preparation, overlap, opening, cleanup, probe }
        let track: String
        let original: Double
        var expected: Double       // last command, including partial travel
        var target: Double
        var phase: Phase
        var pending = true

        func owns(_ actual: Double?) -> Bool {
            guard let actual, (0...1).contains(actual) else { return false }
            return ChannelLevel.same(actual, expected)
        }

        func next(up: Bool, actual: Double?) -> Double? {
            let n = expected + (up ? 1 : -1) * ChannelLevel.quantum
            guard pending, owns(actual), abs(n - target) < abs(expected - target),
                  (-1e-6...1.000001).contains(n) else { return nil }
            return n
        }
    }
    struct Tuning {
        let track: String
        let original: KeyReadout
        let shifted: KeyReadout
        let inverse: String
        var inverseAttempted = false
    }
    var rides = [Lane: Ride]()
    var tunings = [Int: Tuning]()
    var checking = false
}

struct FaderKey: Equatable {
    let pc: Int                      // pitch class of the relative major
    let minor: Bool

    init?(_ raw: String?) {
        guard let raw else { return nil }
        var s = raw.lowercased().trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "♭", with: "b")
        if s.range(of: #"^(0?[1-9]|1[0-2])\s*[ab]$"#, options: .regularExpression) != nil,
           let wheel = Int(s.dropLast().trimmingCharacters(in: .whitespaces)) {
            pc = (wheel * 7 + 4) % 12
            minor = s.last == "a"
            return
        }
        guard let first = s.first, let root = ["c": 0, "d": 2, "e": 4, "f": 5, "g": 7, "a": 9, "b": 11][String(first)] else { return nil }
        s = s.dropFirst().trimmingCharacters(in: .whitespaces)
        var accidental = 0
        for word in ["sharp", "flat", "#", "b"] where s.hasPrefix(word) {
            accidental = word == "sharp" || word == "#" ? 1 : -1
            s = s.dropFirst(word.count).trimmingCharacters(in: .whitespaces)
            break
        }
        switch s {
        case "", "maj", "major": minor = false
        case "m", "min", "minor": minor = true
        default: return nil
        }
        pc = (root + accidental + (minor ? 3 : 0) + 12) % 12
    }

    private init(pc: Int, minor: Bool) { self.pc = pc; self.minor = minor }
    func shifted(_ delta: Int) -> Self { Self(pc: (pc + delta + 12) % 12, minor: minor) }
    func step(toward other: Self) -> Int? {
        switch (other.pc - pc + 12) % 12 {
        case 1: return 1
        case 11: return -1
        default: return nil
        }
    }
}

// Only an explicit, signed displacement proves the state of the tuner.
// The probe has not established that this form is available on streams.
struct KeyReadout: Equatable {
    let key: FaderKey
    let shift: Int
    static func parse(_ raw: String?) -> Self? {
        guard let parts = raw?.split(separator: ",", omittingEmptySubsequences: false), parts.count == 2,
              let key = FaderKey(String(parts[0])) else { return nil }
        let text = parts[1].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "−", with: "-")
        guard text.range(of: #"^[+-]?(?:[0-9]|1[0-2])(?: st)?$"#, options: .regularExpression) != nil,
              let n = Int(text.prefix(while: { $0 != " " })) else { return nil }
        return Self(key: key, shift: n)
    }
}

extension Engine {
    private func skipFader(_ control: String, _ deck: Int, _ reason: String) {
        evidence?.feature(control, deck, "skipped · " + reason)
    }

    private var knownMixer: Bool {
        guard let app = link?.app, app.bundleIdentifier == DjayApp.identifier,
              let url = app.bundleURL else { return false }
        return Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == "6.0.2"
    }

    // Do not fall back to an arbitrary layout duplicate or a hidden control.
    private func faderControl(_ base: String, deck: Int, role: String) -> AXUIElement? {
        guard let djay, let link else { return nil }
        let name = djay.deckName(base, deck)
        guard let items = djay.indexedElements()[name], items.count == 1, let item = items.first,
              ownerIs(item, link.pid), axText(item, "AXRole") == role,
              axText(item, "AXDescription") == name, let size = axValue(item, "AXSize"),
              CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var extent = CGSize.zero
        guard AXValueGetValue(size as! AXValue, .cgSize, &extent), extent.width > 0, extent.height > 0 else { return nil }
        let info = [axText(item, "AXTitle"), axText(item, "AXHelp"), axText(item, "AXValue")].joined(separator: " ")
        guard info.lowercased().range(of: #"\b(pro|unlock|locked|subscribe|purchase|upgrade|trial)\b|🔒"#,
                                    options: .regularExpression) == nil else { return nil }
        return item
    }

    private func slider(_ lane: Lane) -> (element: AXUIElement, value: Double)? {
        guard let d = lane.deck, knownMixer, lane == .volume(d) || lane == .gain(d),
              let e = faderControl(lane == .volume(d) ? "Line volume" : "Gain", deck: d, role: "AXSlider"),
              let v = Parse.percent(axText(e, "AXValue")), (0...1).contains(v),
              ChannelLevel.same(laneQuantum(lane), ChannelLevel.quantum) else { return nil }
        return (e, v)
    }

    private func maskedAndPaused(_ d: Int, restoring: Bool = false) -> Bool {
        guard let djay, !rampActive(.crossfader), crossfaderState.pending == nil,
              let position = faderToward(d), (0...1).contains(position),
              djay.toggleState("Play / Pause", d) == false,
              let other = djay.toggleState("Play / Pause", 1 - d) else { return false }
        if fadersState.checking && other { return false }
        return position == 0 || (restoring && !other)
    }

    private func overlap(_ d: Int) -> Bool {
        guard let djay, djay.toggleState("Play / Pause", d) == true,
              djay.toggleState("Play / Pause", 1 - d) == true,
              let share = faderToward(1 - d), (0.2...1).contains(share),
              let other = slider(.volume(1 - d))?.value, other >= 0.65,
              let gain = slider(.gain(1 - d))?.value, gain >= 0.1 else { return false }
        return true
    }

    func faderCapabilities(_ out: Int) -> [String: Bool] {
        let ready = ownsPair() && maskedAndPaused(1 - out)
        let volume = ready && caps["volume"] != false && (0...1).allSatisfy { d in
            guard let v = slider(.volume(d))?.value else { return false }
            return v >= 0.8
        }
        let gain = ready && options.pauseAtEnd && caps["gain"] != false && gainTarget(1 - out) != nil
        let key = ready && options.pauseAtEnd && tuningAvailable(1 - out, match: false)
        return ["volume": volume, "gain": gain, "keyShift": key, "keyRestoreSafe": key,
                "keyMatch": key && tuningAvailable(1 - out, match: true)]
    }

    // Gain is a knob position, not a LUFS measurement. A small difference
    // or evidence of automatic gain calls for no intervention.
    private func gainTarget(_ d: Int) -> Double? {
        guard caps["gainAuto"] != true, let reference = slider(.gain(1 - d))?.value,
              let current = slider(.gain(d))?.value else { return nil }
        return ChannelLevel.trim(current, toward: reference, gain: true, outgoing: false)
    }

    private func checkOwnership(_ track: String, deck: Int) throws {
        guard let link, !link.cancelled, flowState.hasControl, !Task.isCancelled else { throw CancellationError() }
        guard !track.isEmpty, flowState.loadedTitles[deck] == track, ownsPair() else {
            flowState.hasControl = false
            throw BridgeIssue("Song changed during channel automation. Control released.")
        }
        if fadersState.checking {
            guard (0...1).allSatisfy({ djay?.toggleState("Play / Pause", $0) == false }) else {
                flowState.hasControl = false
                throw BridgeIssue("Lost paused transport during channel check.")
            }
        }
    }

    private func safePhase(_ phase: FadersState.Ride.Phase, _ d: Int) -> Bool {
        switch phase {
        case .preparation, .probe: return maskedAndPaused(d)
        case .overlap: return overlap(d)
        case .opening:
            guard let position = faderToward(d), (0...1).contains(position) else { return false }
            return djay?.toggleState("Play / Pause", d) == true && djay?.toggleState("Play / Pause", 1 - d) == true
        case .cleanup: return maskedAndPaused(d, restoring: true)
        }
    }

    // Called for every individual AX step by Engine+Automation, including
    // cleanup. A stale display never authorizes another increment.
    func sendFaderStep(_ lane: Lane, up: Bool) throws {
        guard let link, let d = lane.deck, var ride = fadersState.rides[lane], ride.pending else {
            throw BridgeIssue("Unowned channel step.")
        }
        try checkOwnership(ride.track, deck: d)
        guard safePhase(ride.phase, d), let reading = slider(lane),
              let next = ride.next(up: up, actual: reading.value) else {
            throw BridgeIssue("Channel state changed during automation.")
        }
        // An AX timeout may still apply the command. Do not issue a second
        // press unless the exact predicted position is observed.
        ride.expected = next
        fadersState.rides[lane] = ride
        try link.perform(reading.element, up ? "AXIncrement" : "AXDecrement")
    }

    private func startChannel(_ lane: Lane, from now: Double, to goal: Double, seconds: Double,
                              curve: Curve, phase: FadersState.Ride.Phase) throws {
        guard let d = lane.deck, let track = flowState.loadedTitles[d], !rampActive(lane),
              (0...1).contains(goal), safePhase(phase, d) else { throw BridgeIssue("Unsafe channel move.") }
        try checkOwnership(track, deck: d)
        let previous = fadersState.rides[lane]
        guard (previous?.track ?? track) == track, ChannelLevel.same(previous?.expected ?? now, now),
              let reading = slider(lane), ChannelLevel.same(now, reading.value) else {
            throw BridgeIssue("Channel moved before automation.")
        }
        if ChannelLevel.same(now, goal) { return }
        ramp(lane, to: goal, seconds: seconds, curve: curve)
        guard let start = automation.ramps[lane]?.from, ChannelLevel.same(start, now) else {
            automation.ramps[lane] = nil
            throw BridgeIssue("Lost channel start position.")
        }
        fadersState.rides[lane] = .init(track: track, original: previous?.original ?? now,
                                        expected: now, target: goal, phase: phase)
    }

    private func checkChannel(_ lane: Lane, wait: Bool) async throws {
        guard var ride = fadersState.rides[lane], let d = lane.deck else { return }
        if rampActive(lane) {
            guard wait else { return }
            try await settle(lane, timeout: 2)
        }
        try checkOwnership(ride.track, deck: d)
        guard let level = slider(lane)?.value, ChannelLevel.same(level, ride.target),
              ChannelLevel.same(fadersState.rides[lane]?.expected ?? -1, level) else {
            caps[lane.kind] = false
            evidence?.feature(lane.kind, d, "readback failed")
            throw BridgeIssue("Channel endpoint could not be verified.")
        }
        guard ride.pending else { return }
        let restored = ChannelLevel.same(level, ride.original)
        ride.pending = false
        ride.expected = level
        fadersState.rides[lane] = restored ? nil : ride
        evidence?.feature(lane.kind, d, String(format: "%@ %.2f%%", restored ? "restored" : "verified", level * 100))
    }

    func finishFaderMoves() async throws {
        for lane in Array(fadersState.rides.keys) { try await checkChannel(lane, wait: true) }
    }

    private func restoreChannel(_ lane: Lane) async throws {
        guard let ride = fadersState.rides[lane], let d = lane.deck else { return }
        automation.ramps[lane] = nil
        try checkOwnership(ride.track, deck: d)
        guard let level = slider(lane)?.value, ride.owns(level) else {
            throw BridgeIssue("Unconfirmed or manually changed channel. Restoration withheld.")
        }
        if ChannelLevel.same(level, ride.original) {
            fadersState.rides[lane] = nil
            return
        }
        try startChannel(lane, from: level, to: ride.original, seconds: 0.5, curve: .sCurve, phase: .cleanup)
        try await checkChannel(lane, wait: true)
    }

    // MARK: Key

    private func readKey(_ d: Int) -> KeyReadout? {
        guard let control = faderControl("Key", deck: d, role: "AXButton") else { return nil }
        return KeyReadout.parse(axText(control, "AXValue"))
    }

    private func tuningAvailable(_ d: Int, match: Bool) -> Bool {
        // No key actions were verified free and reversible by the paused
        // probe. A menu item or an unlocked-looking AX button is insufficient.
        guard knownMixer, let djay, caps["keyShiftFree"] == true, caps["keyRestoreSafe"] == true,
              !match || caps["keyMatchFree"] == true,
              djay.toggleState("Toggle Key Lock", d) == true,
              readKey(d) != nil, readKey(1 - d) != nil else { return false }
        let actions = ["Pitch +", "Pitch −"] + (match ? ["Match Key"] : [])
        return actions.allSatisfy { djay.menuAvailable(["Deck \(d + 1)", "Key", $0]) }
    }

    private func pressKey(_ d: Int, action: String, before: KeyReadout, after: KeyReadout,
                          restoring: Bool) async throws {
        guard let djay, let link, let tuning = fadersState.tunings[d] else { throw CancellationError() }
        try checkOwnership(tuning.track, deck: d)
        guard tuningAvailable(d, match: action == "Match Key"), readKey(d) == before,
              maskedAndPaused(d, restoring: restoring) else { throw BridgeIssue("Unsafe key adjustment.") }
        if restoring {
            // A timeout is ambiguous. Never retry an inverse against a stale display.
            guard !tuning.inverseAttempted else { throw BridgeIssue("Key return already attempted.") }
            fadersState.tunings[d]?.inverseAttempted = true
        }
        try djay.menu(["Deck \(d + 1)", "Key", action])
        for _ in 0..<20 {
            try await link.wait(0.012)
            try checkOwnership(tuning.track, deck: d)
            guard maskedAndPaused(d, restoring: restoring), let actual = readKey(d) else {
                throw BridgeIssue("Lost key readback.")
            }
            if actual == after { return }
            guard actual == before else { throw BridgeIssue("Unexpected key displacement.") }
        }
        throw BridgeIssue("Key change was not confirmed.")
    }

    private func shiftKey(_ d: Int, requested: Int, match: Bool) async throws {
        guard fadersState.tunings[d] == nil, options.pauseAtEnd || fadersState.checking,
              tuningAvailable(d, match: match), maskedAndPaused(d),
              let track = flowState.loadedTitles[d], let home = readKey(d), let other = readKey(1 - d),
              home.key.step(toward: other.key) == requested,
              !match || home.key.minor == other.key.minor, abs(home.shift + requested) <= 12 else {
            return skipFader("key", d, "no verified reversible one-semitone match")
        }
        let shifted = KeyReadout(key: home.key.shifted(requested), shift: home.shift + requested)
        let action = match ? "Match Key" : (requested > 0 ? "Pitch +" : "Pitch −")
        fadersState.tunings[d] = .init(track: track, original: home, shifted: shifted,
                                       inverse: requested > 0 ? "Pitch −" : "Pitch +")
        try await pressKey(d, action: action, before: home, after: shifted, restoring: false)
        evidence?.feature("key", d, match ? "matched" : "shift verified")
    }

    private func restoreKey(_ d: Int) async throws {
        guard let tuning = fadersState.tunings[d] else { return }
        try checkOwnership(tuning.track, deck: d)
        // A late result can prove the previous inverse succeeded.
        if tuning.inverseAttempted {
            guard readKey(d) == tuning.original else { throw BridgeIssue("Unconfirmed key return.") }
        } else {
            try await pressKey(d, action: tuning.inverse, before: tuning.shifted, after: tuning.original, restoring: true)
        }
        fadersState.tunings[d] = nil
        evidence?.feature("key", d, "restored")
    }

    // MARK: Non-blocking steps

    func performFaders(_ step: MoveStep, _ ctx: StepContext) async throws {
        let d = ctx.deck
        guard (0...1).contains(d), (0...1).contains(ctx.from), ctx.to == 1 - ctx.from,
              step.deck == (d == ctx.from ? "out" : "in") else { throw BridgeIssue("Invalid fader side.") }
        switch step.action {
        case "key.match", "key.shift", "key.restore":
            guard (ctx.holdLimit ?? 1) >= 0.4 else { return skipFader("key", d, "insufficient time") }
            if step.action == "key.restore" { return try await restoreKey(d) }
            guard d == ctx.to, let requested = step.options["semitones"] ?? step.number,
                  requested == 1 || requested == -1 else { throw BridgeIssue("Invalid key request.") }
            try await shiftKey(d, requested: Int(requested), match: step.action == "key.match")
            return
        case "fader.ramp", "lane.ramp", "fader.restore", "fader.check", "fader.matchGain": break
        default: throw BridgeIssue("Unknown fader step.")
        }
        let name = step.action == "fader.matchGain" ? "gain" : step.strings["lane"] ?? "volume"
        guard ["gain", "volume"].contains(name), let lane = Lane.parse(name, deck: d) else {
            throw BridgeIssue("Unknown channel control.")
        }
        if step.action == "fader.check" { return try await checkChannel(lane, wait: false) }
        let beats = step.options["beats"] ?? 4
        guard (1...256).contains(beats), (0.1...2).contains(ctx.beat),
              (beats * 4).rounded() == beats * 4,
              let curve = Curve(rawValue: step.strings["curve"] ?? "sCurve") else {
            throw BridgeIssue("Invalid channel ride timing.")
        }
        if (step.options["wait"] ?? 0) > 0, (ctx.holdLimit ?? .infinity) < beats * ctx.beat + 4 {
            throw BridgeIssue("Not enough time for a blocking channel move.")
        }
        guard !rampActive(lane) else { throw BridgeIssue("Overlapping rides on one channel.") }
        try await checkChannel(lane, wait: false)
        let restoring = step.action == "fader.restore"
        if restoring && fadersState.rides[lane] == nil { return }
        guard let now = slider(lane)?.value, caps[name] != false || restoring else {
            return skipFader(name, d, "slider unavailable")
        }
        let phase: FadersState.Ride.Phase
        let goal: Double
        if restoring, let ride = fadersState.rides[lane] {
            goal = ride.original
            phase = maskedAndPaused(d, restoring: true) ? .cleanup : .opening
            guard phase == .cleanup || (name == "volume" && d == ctx.to) else {
                return skipFader(name, d, "return waits for silence")
            }
        } else {
            let outgoing = d == ctx.from
            phase = outgoing ? .overlap : .preparation
            guard fadersState.rides[lane] == nil, safePhase(phase, d) else {
                return skipFader(name, d, "no safe window")
            }
            if name == "gain" {
                guard !outgoing, options.pauseAtEnd, let matched = gainTarget(d),
                      step.action == "fader.matchGain" || step.options["to"].map({ ChannelLevel.same($0, matched) }) == true else {
                    return skipFader(name, d, "no reversible gain trim")
                }
                goal = matched
            } else {
                guard let to = step.options["to"] ?? step.number, (0...1).contains(to) else {
                    throw BridgeIssue("Missing channel level.")
                }
                guard let target = ChannelLevel.trim(now, toward: to, gain: false, outgoing: outgoing) else {
                    return skipFader(name, d, "preserve channel level")
                }
                goal = target
            }
        }
        try startChannel(lane, from: now, to: goal, seconds: beats * ctx.beat, curve: curve, phase: phase)
    }

    // MARK: Restoration and paused checks

    func requireFadersRestored(_ deck: Int) throws {
        guard fadersState.tunings[deck] == nil, !fadersState.rides.keys.contains(where: { $0.deck == deck }) else {
            throw BridgeIssue("Channel restoration unconfirmed. Check deck \(deck + 1) before reloading.")
        }
    }

    func tidyFaders(_ deck: Int) async {
        for lane in [Lane.volume(deck), .gain(deck)] {
            do { try await restoreChannel(lane) }
            catch {
                automation.ramps[lane] = nil
                evidence?.feature(lane.kind, deck, "restore failed")
                note("Couldn't confirm restoration of the \(lane).")
            }
        }
        do { try await restoreKey(deck) }
        catch {
            evidence?.feature("key", deck, "restore failed")
            note("Couldn't confirm restoration of deck \(deck + 1)'s key.")
        }
    }

    func cleanUpFaders() async {
        for d in 0...1 { await tidyFaders(d) }
        evidence?.extra["fadersRestored"] = fadersState.rides.isEmpty && fadersState.tunings.isEmpty
    }

    func extrasFaders(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {
        try requirePausedDecks()
        guard let d = (0...1).first(where: { maskedAndPaused($0) }), ownsPair() else {
            throw BridgeIssue("The channel check needs a paused, masked deck.")
        }
        try requireFadersRestored(d)
        fadersState.checking = true
        defer { fadersState.checking = false }
        for lane in [Lane.volume(d), .gain(d)] {
            try await attempt("Check \(lane) and exact return") {
                try requirePausedDecks()
                guard let before = slider(lane)?.value, before >= 0.1 else {
                    throw BridgeIssue("No reversible channel step available.")
                }
                do {
                    try startChannel(lane, from: before, to: before - ChannelLevel.quantum,
                                     seconds: 0.25, curve: .sCurve, phase: .probe)
                    try await checkChannel(lane, wait: true)
                    try await restoreChannel(lane)
                    guard let after = slider(lane)?.value, ChannelLevel.same(before, after) else {
                        throw BridgeIssue("Channel did not return exactly.")
                    }
                    evidence?.extra[lane.kind + "Step"] = ChannelLevel.quantum
                } catch {
                    await tidyFaders(d)
                    throw error
                }
            }
            try requirePausedDecks()
            try requireFadersRestored(d)
        }
        guard tuningAvailable(d, match: false), let home = readKey(d), let other = readKey(1 - d),
              let delta = home.key.step(toward: other.key) else {
            return skipFader("key", d, "free reversible key control or one-semitone clash unverified")
        }
        for match in [false, true] where !match || (home.key.minor == other.key.minor && tuningAvailable(d, match: true)) {
            try await attempt(match ? "Match key and restore" : "Shift one semitone and restore") {
                try requirePausedDecks()
                do {
                    try await shiftKey(d, requested: delta, match: match)
                    guard fadersState.tunings[d] != nil else { throw BridgeIssue("No verified shift.") }
                    try await restoreKey(d)
                } catch {
                    await tidyFaders(d)
                    throw error
                }
            }
            try requirePausedDecks()
            try requireFadersRestored(d)
        }
    }
}
