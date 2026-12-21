import AppKit

struct TempoState {
    var enabledLocks = Set<Int>()
    var originalPitch = [Int: Double]()
    var targets = [Int: Double]()
    var gliding: Int?
    var requestedBeats = 64.0

    // Keep this boundary identical to techniques/tempo.js, including the
    // asymmetric 6% edge and the rounding of fractional BPM.
    static func inLane(_ current: Double, _ next: Double) -> Bool {
        let change = next / current - 1
        return (40...250).contains(current) && (40...250).contains(next)
            && change > -0.06 + 1e-10 && change <= 0.06 + 1e-10
    }

    static func live(_ r: DeckReading) -> Double? {
        if let bpm = r.tempo { return bpm }
        guard let bpm = r.bpm, let pitch = r.pitch else { return nil }
        return bpm * (1 + pitch)
    }

    // Prefer a small lift on the outgoing deck. Keep both pitch targets
    // inside the limits even when matching a 5.9% slower track would need
    // more than +6% on the follower. Quantize to djay's actual nudge size.
    static func meeting(_ out: DeckReading, _ incoming: DeckReading) throws -> (Double, Double) {
        guard let now = live(out), let a = out.bpm, let b = incoming.bpm,
              inLane(now, b), inLane(a, b) else {
            throw BridgeIssue("The analysed tempos are missing or outside this tempo lane.")
        }
        let preferred = now + min(now * 0.004, max(0, b - now) / 2)
        let bpm = min(min(a, b) * 1.06, max(max(a, b) * 0.941, preferred))
        func offset(_ native: Double) -> Double { ((bpm / native - 1) * 1000).rounded() / 1000 }
        return (offset(a), offset(b))
    }
}

extension Engine {
    /// Check native BPM even if a paused deck already follows SYNC.
    func validateTempoLane(from out: Int) throws {
        guard let djay else { throw CancellationError() }
        _ = try TempoState.meeting(djay.read(out), djay.read(1 - out))
    }

    private func tempoButton(_ name: String, _ deck: Int) throws -> Bool {
        guard let djay, let value = djay.toggleState(name, deck) else {
            throw BridgeIssue("Can't read \(name) on deck \(deck + 1).")
        }
        return value
    }

    // Only for setup, legacy actions and restoration. Scheduled steps use a
    // separate tempo.check so a slow AX redraw can't hold up an entry.
    private func setTempoButton(_ name: String, _ deck: Int, _ on: Bool) async throws {
        guard let djay, let link else { throw CancellationError() }
        if try tempoButton(name, deck) == on { return }
        try djay.press(djay.deckName(name, deck))
        for _ in 0..<16 {
            try await link.wait(0.02)
            try automationTick()
            if try tempoButton(name, deck) == on { return }
        }
        throw BridgeIssue("\(name) didn't change on deck \(deck + 1).")
    }

    private func checkLock(_ deck: Int) throws {
        guard try tempoButton("Toggle Key Lock", deck) else {
            throw BridgeIssue("Key Lock is off on deck \(deck + 1).")
        }
    }

    /// Run before playback. Don't flip Key Lock on an adopted deck if
    /// doing so would shift the key of the audible music.
    func prepareTempoSession() async throws {
        guard let djay else { throw CancellationError() }
        for d in 0...1 {
            let r = djay.read(d)
            guard r.playKnown else { throw BridgeIssue("Can't verify playback before setting tempo.") }
            if try !tempoButton("Toggle Key Lock", d) {
                guard !r.playing || abs(r.pitch ?? 1) < 0.0005 else {
                    throw BridgeIssue("Enable Key Lock before adopting a pitched deck.")
                }
                tempoState.enabledLocks.insert(d)
                try await setTempoButton("Toggle Key Lock", d, true)
            }
            evidence?.feature("keyLock", d, "on")
            // A SYNC offset belongs to the link. Only remember manual pitch.
            if let pitch = r.pitch, pitch.isFinite, tempoState.originalPitch[d] == nil {
                tempoState.originalPitch[d] = r.sync ? 0 : pitch
            }
            if options.sync, initialSync != nil, r.sync, silentSyncChange(r) {
                try await setTempoButton("Sync", d, false)
            }
        }
        // An adopted live follower with a pitch offset can't be unlinked
        // by pressing SYNC. Release it with the same first nudge as a handoff.
        if options.sync, initialSync != nil {
            for d in 0...1 where djay.read(d).sync && playing(d) {
                try await beginGlide(d, beats: 64)
            }
        }
    }

    // MARK: SYNC

    private func engageSync(_ deck: Int) throws {
        guard options.sync, caps["sync"] == true, initialSync != nil, let djay else {
            throw BridgeIssue("SYNC isn't available for this transition.")
        }
        try validateTempoLane(from: 1 - deck)
        for d in 0...1 {
            try checkLock(d)
            guard !rampActive(.tempo(d)) else { throw BridgeIssue("The tempo ramp is still moving.") }
            let r = djay.read(d)
            guard let pitch = r.pitch, pitch.isFinite else { throw BridgeIssue("Can't read pitch before SYNC.") }
            if tempoState.originalPitch[d] == nil { tempoState.originalPitch[d] = r.sync ? 0 : pitch }
            if tempoState.targets[d] == nil { tempoState.targets[d] = pitch }
        }
        if try !tempoButton("Sync", deck) {
            // SYNC also enables the leader. Track both before awaiting AX.
            ownedSync.insert(deck)
            if try !tempoButton("Sync", 1 - deck) { ownedSync.insert(1 - deck) }
            try djay.press(djay.deckName("Sync", deck))
        }
    }

    private func checkLayer(sync: Bool) throws {
        guard let djay else { throw CancellationError() }
        for d in 0...1 {
            try checkLock(d)
            if sync, try !tempoButton("Sync", d) { throw BridgeIssue("SYNC didn't link both decks.") }
            if !sync { try verifyPitch(d) }
        }
        guard let a = TempoState.live(djay.read(0)), let b = TempoState.live(djay.read(1)),
              abs(a - b) <= max(0.2, a * 0.0015) else {
            throw BridgeIssue("The decks didn't meet at the same BPM.")
        }
        evidence?.feature("tempo", 0, "matched")
        if sync { for d in 0...1 { evidence?.feature("sync", d, "on") } }
    }

    func sync(_ deck: Int) async throws {
        try await prepareTempoSession()
        retireGlide()
        try engageSync(deck)
        try await idle(0.3)
        try checkLayer(sync: true)
    }

    func unsync(_ deck: Int) async throws {
        guard let djay, ownedSync.contains(deck) else { return }
        guard silentSyncChange(djay.read(deck)) else { throw BridgeIssue("A playing deck needs to glide out of SYNC.") }
        try await setTempoButton("Sync", deck, false)
        ownedSync.remove(deck)
        evidence?.feature("sync", deck, "off")
    }

    /// Switching off a follower snaps it back to its native tempo. Re-read
    /// BOTH sides after each write because the leader's light can change too.
    func silentSyncChange(_ r: DeckReading) -> Bool {
        r.playKnown && (!r.playing || (r.sync && abs(r.pitch ?? 1) < 0.0005))
    }

    @discardableResult
    func restoreSync() async -> [Int] {
        guard let djay, let link, let initial = initialSync else { return [] }
        for _ in 0..<4 {
            guard (try? link.ensureControl()) != nil else { return [] }
            let r = [djay.read(0), djay.read(1)]
            let order = r[0].playing ? [1, 0] : [0, 1]
            guard let d = order.first(where: { r[$0].sync != initial[$0] && silentSyncChange(r[$0]) }) else { break }
            do {
                try await setTempoButton("Sync", d, initial[d])
                ownedSync.remove(d)
                evidence?.feature("sync", d, "restored")
            } catch { break }
        }
        let final = [djay.read(0), djay.read(1)]
        let kept = (0...1).filter { final[$0].sync != initial[$0] && !silentSyncChange(final[$0]) }
        evidence?.syncAfter = final.map(\.sync)
        evidence?.syncKept = kept.map { $0 + 1 }
        for d in 0...1 where final[d].sync != initial[d] {
            let why = kept.contains(d) ? "kept to avoid a speed change" : "restore failed"
            note("Deck \(d + 1) SYNC · \(why)")
            evidence?.feature("sync", d, why)
        }
        return kept
    }

    // MARK: Pitch lanes

    private func startPitch(_ d: Int, to target: Double, beats: Double, beat: Double, curve: Curve = .sCurve) throws {
        try checkLock(d)
        guard let pitch = laneValue(.tempo(d)), pitch.isFinite, target > -0.06, target <= 0.06,
              (4...256).contains(beats), (0.2...1.5).contains(beat) else {
            throw BridgeIssue("Can't verify a safe tempo ramp on deck \(d + 1).")
        }
        guard try !tempoButton("Sync", d) else { throw BridgeIssue("Release SYNC before adjusting pitch.") }
        let goal = (target * 1000).rounded() / 1000
        guard goal > -0.06, !playing(d) || TempoState.inLane(100 * (1 + pitch), 100 * (1 + goal)) else {
            throw BridgeIssue("That ramp would leave the live tempo lane.")
        }
        if tempoState.originalPitch[d] == nil { tempoState.originalPitch[d] = pitch }
        tempoState.targets[d] = goal
        if abs(pitch - goal) < 0.0005 { return }
        ramp(.tempo(d), to: goal, beats: beats, beat: beat, curve: curve)
        guard rampActive(.tempo(d)) else { throw BridgeIssue("Can't start the tempo ramp.") }
        evidence?.feature("tempo", d, "ramp")
    }

    private func verifyPitch(_ d: Int) throws {
        try checkLock(d)
        guard !rampActive(.tempo(d)), let goal = tempoState.targets[d], let actual = laneValue(.tempo(d)),
              abs(actual - goal) < 0.0005 else {
            evidence?.feature("tempo", d, "failed")
            throw BridgeIssue("Deck \(d + 1) didn't reach its target tempo.")
        }
        evidence?.feature("tempo", d, "verified")
    }

    private func prepareMeeting(_ ctx: StepContext, beats: Double) throws {
        guard let djay else { throw CancellationError() }
        let a = djay.read(ctx.from), b = djay.read(ctx.to)
        guard b.playKnown, !b.playing else { throw BridgeIssue("Prepare tempo while the incoming deck is paused.") }
        let (outPitch, inPitch) = try TempoState.meeting(a, b)
        retireGlide()
        try startPitch(ctx.to, to: inPitch, beats: beats, beat: ctx.beat)
        try startPitch(ctx.from, to: outPitch, beats: beats, beat: ctx.beat)
    }

    /// Retire only the previous glide. EQ and fader lanes keep moving.
    private func retireGlide() {
        if let d = tempoState.gliding { automation.ramps[.tempo(d)] = nil }
        tempoState.gliding = nil
        glideDeck = nil
    }

    /// The first 0.1% nudge releases a pitched follower without the jump
    /// caused by pressing its SYNC button. Never nudge during the layer.
    private func beginGlide(_ d: Int, beats: Double) async throws {
        guard let djay, let link else { throw CancellationError() }
        let r = djay.read(d), other = djay.read(1 - d)
        guard other.playKnown, !other.playing, r.playKnown, r.playing else { return }
        guard tempoState.gliding != d else { return }
        try checkLock(d)
        guard let pitch = r.pitch, let bpm = TempoState.live(r), (8...256).contains(beats) else {
            throw BridgeIssue("Can't read the tempo for a glide.")
        }
        if r.sync {
            if abs(pitch) < 0.0005 {
                try await setTempoButton("Sync", d, false)
            } else {
                try link.press(.tempo(d, up: pitch < 0))
                let expected = pitch + (pitch < 0 ? 0.001 : -0.001)
                var released = false
                for _ in 0..<16 {
                    try await link.wait(0.02)
                    try automationTick()
                    if try !tempoButton("Sync", d), let actual = laneValue(.tempo(d)), abs(actual - expected) < 0.0006 {
                        released = true
                        break
                    }
                }
                guard released else { throw BridgeIssue("Can't confirm a smooth release from SYNC.") }
            }
            ownedSync.remove(d)
            evidence?.feature("sync", d, "released")
        }
        guard let actual = laneValue(.tempo(d)) else { throw BridgeIssue("Can't read tempo after SYNC.") }
        // Respect a user's manual offset if it is safe to do so on air.
        // Otherwise return to native and restore the slider once paused.
        let manual = tempoState.originalPitch[d] ?? 0
        let home = manual > -0.06 && manual <= 0.06 &&
            TempoState.inLane(100 * (1 + actual), 100 * (1 + manual)) ? manual : 0
        if abs(actual - home) < 0.0005 {
            glideDeck = nil
            evidence?.feature("glide", d, "restored")
            return
        }
        let duration = max(beats, abs(actual - home) * 1000)
        try startPitch(d, to: home, beats: duration, beat: 60 / bpm, curve: .linear)
        tempoState.gliding = d
        glideDeck = d
    }

    /// Compatibility hook for the ride loop. The shared tick does the work.
    func glideStep() async {
        guard let d = glideDeck else { return }
        do {
            if tempoState.gliding == nil { try await beginGlide(d, beats: tempoState.requestedBeats) }
            guard tempoState.gliding == d else { glideDeck = nil; return }
            guard playing(d), let other = djay?.read(1 - d), other.playKnown, !other.playing else {
                retireGlide()
                return
            }
            try checkLock(d)
            guard !rampActive(.tempo(d)) else { return }
            try verifyPitch(d)
            evidence?.feature("glide", d, "restored")
        } catch {
            automation.ramps[.tempo(d)] = nil
            evidence?.feature("glide", d, "failed")
            note("Deck \(d + 1) glide couldn't be verified")
        }
        glideDeck = nil
        tempoState.gliding = nil
    }

    // MARK: Steps and cleanup

    func performTempo(_ step: MoveStep, _ ctx: StepContext) async throws {
        let d = ctx.deck
        switch step.action {
        case "tempo.prepare":
            try prepareMeeting(ctx, beats: step.options["beats"] ?? 5)
        case "tempo.sync":
            guard d == ctx.to else { throw BridgeIssue("Only the incoming deck may follow SYNC.") }
            try verifyPitch(ctx.from)
            try verifyPitch(ctx.to)
            try engageSync(d)
        case "tempo.ramp", "lane.ramp":
            guard let target = step.options["to"], !rampActive(.tempo(d)) else {
                throw BridgeIssue("A tempo ramp needs a target and a free lane.")
            }
            try startPitch(d, to: target, beats: step.options["beats"] ?? 16, beat: ctx.beat,
                           curve: Curve(rawValue: step.strings["curve"] ?? "") ?? .sCurve)
        case "tempo.check":
            if step.deck == "mix" {
                try validateTempoLane(from: ctx.from)
                try checkLayer(sync: step.options["sync"] == 1)
            } else { try verifyPitch(d) }
        case "tempo.glide":
            let beats = step.options["beats"] ?? 64
            guard d == ctx.to, (8...256).contains(beats) else { throw BridgeIssue("Invalid glide.") }
            // The pause can be scheduled on this same beat. Arm the return
            // now and let tidyTempo start it once the pause is confirmed.
            tempoState.requestedBeats = beats
            glideDeck = d
        default: throw BridgeIssue("Unknown tempo step \(step.action).")
        }
    }

    private func restoreIdlePitch(_ d: Int) async {
        guard let djay else { return }
        let r = djay.read(d)
        guard r.playKnown, !r.playing else { return }
        do {
            try await unsync(d)
            guard tempoState.targets[d] != nil, let original = tempoState.originalPitch[d] else { return }
            guard try !tempoButton("Sync", d), let pitch = laneValue(.tempo(d)) else {
                throw BridgeIssue("Can't read the idle deck's pitch.")
            }
            if abs(pitch - original) >= 0.0005 {
                ramp(.tempo(d), to: original, seconds: 0, curve: .linear)
                try await settle(.tempo(d), timeout: 4)
                guard abs((laneValue(.tempo(d)) ?? 1) - original) < 0.0005 else {
                    throw BridgeIssue("Pitch restore failed.")
                }
            }
            tempoState.targets[d] = nil
            evidence?.feature("tempo", d, "restored")
        } catch {
            evidence?.feature("tempo", d, "restore failed")
            note("Check tempo on deck \(d + 1) · restore failed")
        }
    }

    func tidyTempo(_ deck: Int) async {
        let live = 1 - deck
        if glideDeck == live || tempoState.targets[live] != nil || ownedSync.contains(live) {
            glideDeck = live
            await glideStep()
        }
        await restoreIdlePitch(deck)
        tempoState.requestedBeats = 64
    }

    func cleanUpTempo() async {
        retireGlide()
        for d in 0...1 {
            automation.ramps[.tempo(d)] = nil
            await restoreIdlePitch(d)
        }
        await restoreSync()
        for d in tempoState.enabledLocks {
            do {
                guard let r = djay?.read(d), r.playKnown, !r.playing || abs(r.pitch ?? 1) < 0.0005 else {
                    note("Deck \(d + 1) keeps Key Lock to avoid an audible key change")
                    evidence?.feature("keyLock", d, "kept while playing")
                    continue
                }
                try await setTempoButton("Toggle Key Lock", d, false)
                tempoState.enabledLocks.remove(d)
                evidence?.feature("keyLock", d, "restored")
            } catch {
                note("Check Key Lock on deck \(d + 1) · restore failed")
                evidence?.feature("keyLock", d, "restore failed")
            }
        }
    }

    func extrasTempo(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {
        try requirePausedDecks()
        try await attempt("Key Lock and paired tempo ramps") {
            try await prepareTempoSession()
            let ctx = StepContext(from: 0, to: 1, deck: 1, beat: 0.5, holdLimit: nil)
            try prepareMeeting(ctx, beats: 8)
            try await settle(timeout: 7)
            try checkLayer(sync: false)
        }
        await cleanUpTempo()
        try await attempt("SYNC link and release") {
            try await sync(1)
            try await unsync(1)
            try await unsync(0)
        }
        await cleanUpTempo()
        try await attempt("Tempo nudge and return") {
            try await prepareTempoSession()
            guard let before = laneValue(.tempo(0)) else { throw BridgeIssue("Can't read tempo.") }
            try startPitch(0, to: before + (before > 0 ? -0.003 : 0.003), beats: 4, beat: 0.5)
            try await settle(.tempo(0), timeout: 4)
            try verifyPitch(0)
            try startPitch(0, to: before, beats: 8, beat: 0.5, curve: .linear)
            try await settle(.tempo(0), timeout: 6)
            try verifyPitch(0)
            evidence?.feature("glide", 0, "restored")
        }
        await cleanUpTempo()
        try requirePausedDecks()
    }
}
