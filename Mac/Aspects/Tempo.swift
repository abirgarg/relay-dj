import AppKit

/// Tempo, BPM, SYNC and Key Lock for one tempo lane (owner's rule: each next
/// song within ±6 % of the live tempo, the set ramps up slowly, never a
/// half- or double-time switch). Pure rules live in `TempoState` and mirror
/// `techniques/tempo.js`; see docs/aspects/tempo.md.
struct TempoState {
    var checkingPaused = false
    var enabledLocks = Set<Int>()
    var originalPitch = [Int: Double]()
    var targets = [Int: Double]()
    var gliding: Int?
    var requestedBeats = 64.0
    /// Planned BPM for the next glide (tempo.glide {bpm}); nil = native or manual.
    var requestedBpm: Double?

    /// Pitch slider limits Relay will use. djay's own range is wider.
    static let maxPitch = 0.06
    /// Fastest tempo ride on an audible deck: 0.25 % per beat (a 4 % ride takes 16 beats).
    static let ridePerBeat = 0.0025

    // Keep this boundary identical to techniques/tempo.js, including the
    // asymmetric 6% edge and the rounding of fractional BPM.
    static func inLane(_ current: Double, _ next: Double) -> Bool {
        let change = next / current - 1
        return (40...250).contains(current) && (40...250).contains(next)
            && change > -0.06 + 1e-10 && change <= 0.06 + 1e-10
    }

    /// Round to djay's 0.1 % nudge and keep strictly inside (−6 %, +6 %].
    static func quantize(_ pitch: Double) -> Double {
        min(maxPitch, max(-0.059, (pitch * 1000).rounded() / 1000))
    }

    static func live(_ r: DeckReading) -> Double? {
        if let bpm = r.tempo { return bpm }
        guard let bpm = r.bpm, let pitch = r.pitch else { return nil }
        return bpm * (1 + pitch)
    }

    /// Robust BPM from several back-to-back readings of one deck. The
    /// analysed BPM must agree across at least two samples (a redraw can
    /// blank or stale one), and the playing tempo must sit within ±10 % of
    /// it, which rules out a half- or double-time display.
    static func steady(_ samples: [DeckReading]) -> (native: Double, live: Double)? {
        func agreed(_ values: [Double], _ tolerance: Double) -> Double? {
            let v = values.filter { $0.isFinite }.sorted()
            guard !v.isEmpty else { return nil }
            let mid = v[v.count / 2]
            let near = v.filter { abs($0 - mid) <= tolerance }
            guard near.count >= min(2, v.count), samples.count < 2 || near.count >= 2 else { return nil }
            return near.reduce(0, +) / Double(near.count)
        }
        guard let native = agreed(samples.compactMap(\.bpm), 0.15),
              let live = agreed(samples.compactMap(live), 0.25),
              (40...250).contains(native), live / native > 0.9, live / native < 1.1 else { return nil }
        return (native, live)
    }

    /// SYNC path: both decks meet before the incoming deck is linked. Prefer
    /// a small lift on the outgoing deck. Keep both pitch targets inside the
    /// limits even when matching a 5.9 % slower track would need more than
    /// +6 % on the follower. Quantize to djay's actual nudge size.
    static func meeting(outNative a: Double, outLive now: Double, inNative b: Double) throws -> (Double, Double) {
        guard inLane(now, b), inLane(a, b) else {
            throw BridgeIssue("The analysed tempos are missing or outside this tempo lane.")
        }
        let preferred = now + min(now * 0.004, max(0, b - now) / 2)
        let bpm = min(min(a, b) * 1.06, max(max(a, b) * 0.941, preferred))
        return (quantize(bpm / a - 1), quantize(bpm / b - 1))
    }

    static func meeting(_ out: DeckReading, _ incoming: DeckReading) throws -> (Double, Double) {
        guard let now = live(out), let a = out.bpm, let b = incoming.bpm else {
            throw BridgeIssue("The analysed tempos are missing or outside this tempo lane.")
        }
        return try meeting(outNative: a, outLive: now, inNative: b)
    }

    /// No-SYNC path (tempo.match). A faster or equal incoming song plays at
    /// its own tempo and the live deck rides up to it, so the set rises and
    /// nothing glides afterwards. A slower incoming song is lifted to the
    /// live tempo instead, so the room never hears a slowdown.
    static func match(outNative a: Double, outLive now: Double, inNative b: Double) throws -> (out: Double, in: Double) {
        guard inLane(now, b), inLane(a, b) else {
            throw BridgeIssue("The analysed tempos are missing or outside this tempo lane.")
        }
        if b >= now * 0.9995 { return (quantize(b / a - 1), 0) }
        let lift = now / b - 1
        if lift <= maxPitch { return (quantize(now / a - 1), quantize(lift)) }
        return (quantize(b * (1 + maxPitch) / a - 1), maxPitch)
    }

    /// Beats a ride of this size needs on an audible deck, in whole bars.
    static func rideBeats(_ change: Double, atLeast beats: Double) -> Double {
        let need = (abs(change) / ridePerBeat - 1e-9).rounded(.up)
        return max(beats, (max(need, 4) / 4).rounded(.up) * 4)
    }

    /// Where the live deck settles after a handoff. Aim for the planned set
    /// tempo (or the song's own/manual tempo), but never more than 1 % below
    /// the live tempo, never more than 4 % above it, and never more than
    /// ±4 % from the song's own tempo (Key Lock stays clean).
    static func glideHome(native: Double, live: Double, manual: Double, planned: Double?) -> Double {
        var bpm = planned ?? native * (1 + manual)
        bpm = min(max(bpm, live * 0.99), live * 1.04)
        bpm = min(max(bpm, native * 0.96), native * 1.04)
        // At extreme starting offsets prefer another gradual ride over a jump.
        let lo = ((live * 0.99 / native - 1) * 1000 - 1e-9).rounded(.up) / 1000
        let hi = ((live * 1.04 / native - 1) * 1000 + 1e-9).rounded(.down) / 1000
        return quantize(min(hi, max(lo, bpm / native - 1)))
    }
}

/// Tempo-related settings of one deck, for the feature check's "as found".
struct TempoSnapshot: Equatable {
    var pitch: Double?
    var sync: Bool
    var keyLock: Bool
    init(_ r: DeckReading) { pitch = r.pitch; sync = r.sync; keyLock = r.keyLock }
    func same(as o: TempoSnapshot) -> Bool {
        sync == o.sync && keyLock == o.keyLock && abs((pitch ?? 9) - (o.pitch ?? 9)) < 0.0005
    }
}

extension Engine {
    // MARK: Readings

    /// Native and live BPM from back-to-back reads that agree. Throws when
    /// djay's display is blank, stale or shows a half/double-time tempo.
    func tempoReading(_ d: Int) throws -> (native: Double, live: Double) {
        guard let djay else { throw CancellationError() }
        var samples = [djay.read(d), djay.read(d)]
        if let r = TempoState.steady(samples) { return r }
        samples.append(djay.read(d))
        guard let r = TempoState.steady(samples) else {
            throw BridgeIssue("Can't get a steady BPM reading on deck \(d + 1).")
        }
        return r
    }

    /// Check native BPM even if a paused deck already follows SYNC. Both the
    /// outgoing song's own BPM and its live BPM must be in lane with the
    /// incoming song's own BPM, so a linked display can't hide a slow switch.
    func validateTempoLane(from out: Int) throws {
        let a = try tempoReading(out), b = try tempoReading(1 - out)
        guard TempoState.inLane(a.live, b.live) else { throw BridgeIssue("Playing tempos are outside the lane.") }
        _ = try TempoState.meeting(outNative: a.native, outLive: a.live, inNative: b.native)
    }

    /// Pitch fallback only. Jog must never unlink a deck to gain this lane.
    func tempoAllowsJog(_ d: Int) -> Bool {
        guard (0...1).contains(d), let djay, !rampActive(.tempo(d)), glideDeck != d,
              djay.toggleState("Sync", d) == false, djay.toggleState("Toggle Key Lock", d) == true,
              let pitch = laneValue(.tempo(d)), (-0.058...0.059).contains(pitch) else { return false }
        return true
    }

    private func checkTempoPlayback() throws {
        if tempoState.checkingPaused { try requirePausedDecks() }
    }

    private func tempoButton(_ name: String, _ deck: Int) throws -> Bool {
        guard let djay else { throw CancellationError() }
        if let value = djay.toggleState(name, deck) { return value }
        // A redraw can drop the element. Look once more after a rescan.
        djay.rescan()
        guard let value = djay.toggleState(name, deck) else {
            throw BridgeIssue("Can't read \(name) on deck \(deck + 1).")
        }
        return value
    }

    // Only for setup, legacy actions and restoration. Scheduled steps use a
    // separate tempo.check so a slow AX redraw can't hold up an entry.
    private func setTempoButton(_ name: String, _ deck: Int, _ on: Bool) async throws {
        guard let djay, let link else { throw CancellationError() }
        if try tempoButton(name, deck) == on { return }
        try checkTempoPlayback()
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

    // MARK: Key Lock

    /// Key Lock on for both decks, read back. Relay switches it on only
    /// where that is inaudible (a paused deck, or one at its own tempo) and
    /// remembers which ones, so `cleanUpTempo` restores them as found.
    func ensureKeyLocks() async throws {
        guard let djay else { throw CancellationError() }
        for d in 0...1 {
            if try tempoButton("Toggle Key Lock", d) { continue }
            let r = djay.read(d)
            guard r.playKnown else { throw BridgeIssue("Can't verify playback before setting Key Lock.") }
            guard !r.playing || abs(r.pitch ?? 1) < 0.0005 else {
                throw BridgeIssue("Enable Key Lock before adopting a pitched deck.")
            }
            tempoState.enabledLocks.insert(d)
            try await setTempoButton("Toggle Key Lock", d, true)
            evidence?.feature("keyLock", d, "on")
        }
        for d in 0...1 { try checkLock(d) }
    }

    /// Run before playback. Don't flip Key Lock on an adopted deck if
    /// doing so would shift the key of the audible music.
    func prepareTempoSession() async throws {
        guard let djay else { throw CancellationError() }
        try checkTempoPlayback()
        let linked = try (0...1).filter { try tempoButton("Sync", $0) }
        if !linked.isEmpty {
            guard options.sync, caps["sync"] == true, initialSync?.count == 2 else {
                throw BridgeIssue("Start with both decks out of SYNC for manual matching.")
            }
            try requirePausedDecks()
        }
        try await ensureKeyLocks()
        for d in linked {
            try requirePausedDecks()
            try await setTempoButton("Sync", d, false)
        }
        for d in 0...1 {
            guard try !tempoButton("Sync", d), let pitch = djay.read(d).pitch, pitch.isFinite else {
                throw BridgeIssue("Cannot remember the original manual pitch.")
            }
            if tempoState.originalPitch[d] == nil { tempoState.originalPitch[d] = pitch }
        }
    }

    // MARK: SYNC

    private func engageSync(_ deck: Int) throws {
        guard options.sync, caps["sync"] == true, initialSync != nil, let djay else {
            throw BridgeIssue("SYNC isn't available for this transition.")
        }
        try checkTempoPlayback()
        try validateTempoLane(from: 1 - deck)
        guard try !tempoButton("Sync", deck), try !tempoButton("Sync", 1 - deck) else {
            throw BridgeIssue("SYNC was already active before the handoff.")
        }
        for d in 0...1 {
            try checkLock(d)
            guard !rampActive(.tempo(d)) else { throw BridgeIssue("The tempo ramp is still moving.") }
            let r = djay.read(d)
            guard let pitch = r.pitch, pitch.isFinite else { throw BridgeIssue("Can't read pitch before SYNC.") }
            if tempoState.originalPitch[d] == nil { tempoState.originalPitch[d] = pitch }
            if tempoState.targets[d] == nil { tempoState.targets[d] = pitch }
        }
        // SYNC also enables the leader. Track both before awaiting AX.
        try checkTempoPlayback()
        ownedSync.formUnion([deck, 1 - deck])
        try djay.press(djay.deckName("Sync", deck))
    }

    private func checkLayer(sync: Bool) throws {
        for d in 0...1 {
            try checkLock(d)
            if try tempoButton("Sync", d) != sync { throw BridgeIssue("Unexpected SYNC state during the layer.") }
            if !sync { try verifyPitch(d) }
        }
        let a = try tempoReading(0).live, b = try tempoReading(1).live
        guard abs(a - b) <= max(0.2, a * 0.0015) else {
            throw BridgeIssue("The decks didn't meet at the same BPM.")
        }
        evidence?.feature("tempo", 0, "matched")
        evidence?.extra["tempoLayerGapPct"] = abs(a / b - 1) * 100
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
        try checkTempoPlayback()
        if try !tempoButton("Sync", deck) { ownedSync.remove(deck); return }
        let other = djay.read(1 - deck)
        guard other.playKnown, !other.playing || (try? tempoButton("Sync", 1 - deck)) == false else {
            throw BridgeIssue("Wait for the playing deck to glide out of SYNC.")
        }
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

    /// Release SYNC on one deck without an audible jump. A silent change
    /// presses the button. A playing follower with an offset (or any deck
    /// when `byNudge`) is released with one 0.1 % nudge towards its own
    /// tempo, which djay treats as "leave SYNC, keep this speed". Refused
    /// while both decks play: unlinking mid-layer breaks the beat lock.
    private func releaseSync(_ d: Int, byNudge: Bool = false) async throws {
        guard let djay, let link else { throw CancellationError() }
        try checkTempoPlayback()
        guard try tempoButton("Sync", d) else { return }
        guard ownedSync.contains(d), !rampActive(.tempo(d)) else {
            throw BridgeIssue("Only a settled Relay link can be released.")
        }
        try checkLock(d)
        let r = djay.read(d), other = djay.read(1 - d)
        guard r.playKnown, other.playKnown else { throw BridgeIssue("Can't verify playback before releasing SYNC.") }
        guard !other.playing else {
            throw BridgeIssue("Releasing SYNC while both decks play would break the beat lock.")
        }
        guard let pitch = laneValue(.tempo(d)), pitch.isFinite else { throw BridgeIssue("Can't read tempo before releasing SYNC.") }
        if !byNudge && (silentSyncChange(r) || abs(pitch) < 0.0005) {
            try await setTempoButton("Sync", d, false)
        } else {
            guard pitch > -0.06, pitch <= 0.06 else { throw BridgeIssue("SYNC offset outside the lane.") }
            let up = pitch < 0
            try link.press(.tempo(d, up: up))
            // djay 6: the first nudge on a synced deck releases SYNC and keeps
            // the current tempo (seen live 21 Dec); an older build also moved
            // it one 0.1 % step. Either is a smooth release, never a jump.
            let expected = pitch + (up ? 0.001 : -0.001)
            var released = false
            // djay redraws the SYNC button and tempo readout about once a second.
            for _ in 0..<75 {
                try await link.wait(0.02)
                try automationTick()
                if try !tempoButton("Sync", d), let actual = laneValue(.tempo(d)),
                   abs(actual - pitch) < 0.0006 || abs(actual - expected) < 0.0006 {
                    released = true
                    break
                }
            }
            guard released else { throw BridgeIssue("Can't confirm a smooth release from SYNC.") }
        }
        ownedSync.remove(d)
        evidence?.feature("sync", d, "released")
    }

    @discardableResult
    func restoreSync() async -> [Int] {
        guard let djay, let link, let initial = initialSync, initial.count == 2 else { return [] }
        for _ in 0..<4 {
            guard (try? link.ensureControl()) != nil else { return [] }
            let r = [djay.read(0), djay.read(1)]
            guard r.allSatisfy({ $0.playKnown && !$0.playing }),
                  let left = djay.toggleState("Sync", 0), let right = djay.toggleState("Sync", 1),
                  let d = (0...1).first(where: { [left, right][$0] != initial[$0] }) else { break }
            do {
                try await setTempoButton("Sync", d, initial[d])
                ownedSync.remove(d)
                evidence?.feature("sync", d, "restored")
            } catch { break }
        }
        let final = [djay.read(0), djay.read(1)]
        guard let left = djay.toggleState("Sync", 0), let right = djay.toggleState("Sync", 1) else {
            note("Unable to verify SYNC restoration")
            return []
        }
        let actual = [left, right]
        let kept = (0...1).filter { actual[$0] != initial[$0] && final.contains(where: { !$0.playKnown || $0.playing }) }
        evidence?.syncAfter = actual
        evidence?.syncKept = kept.map { $0 + 1 }
        for d in 0...1 where actual[d] != initial[d] {
            let why = kept.contains(d) ? "kept to avoid a speed change" : "restore failed"
            note("Deck \(d + 1) SYNC · \(why)")
            evidence?.feature("sync", d, why)
        }
        return kept
    }

    // MARK: Pitch lanes

    private func startPitch(_ d: Int, to target: Double, beats: Double, beat: Double, curve: Curve = .sCurve) throws {
        try checkLock(d)
        try checkTempoPlayback()
        guard let reading = djay?.read(d), reading.playKnown, !rampActive(.tempo(d)),
              let pitch = laneValue(.tempo(d)), pitch.isFinite, target > -0.06, target <= 0.06,
              (4...256).contains(beats), (0.2...1.5).contains(beat) else {
            throw BridgeIssue("Can't verify a safe tempo ramp on deck \(d + 1).")
        }
        guard try !tempoButton("Sync", d) else { throw BridgeIssue("Release SYNC before adjusting pitch.") }
        let goal = (target * 1000).rounded() / 1000
        guard goal > -0.06, !reading.playing || TempoState.inLane(100 * (1 + pitch), 100 * (1 + goal)) else {
            throw BridgeIssue("That ramp would leave the live tempo lane.")
        }
        // An audible deck never rides faster than 0.25 % per beat.
        let length = reading.playing ? TempoState.rideBeats(goal - pitch, atLeast: beats) : beats
        if tempoState.originalPitch[d] == nil { tempoState.originalPitch[d] = pitch }
        tempoState.targets[d] = goal
        if abs(pitch - goal) < 0.0005 { return }
        ramp(.tempo(d), to: goal, beats: length, beat: beat, curve: curve)
        guard rampActive(.tempo(d)) else { throw BridgeIssue("Can't start the tempo ramp.") }
        evidence?.feature("tempo", d, "ramp")
    }

    private func verifyPitch(_ d: Int) throws {
        try checkLock(d)
        guard try !tempoButton("Sync", d), !rampActive(.tempo(d)), let goal = tempoState.targets[d], let actual = laneValue(.tempo(d)),
              abs(actual - goal) < 0.0005 else {
            evidence?.feature("tempo", d, "failed")
            throw BridgeIssue("Deck \(d + 1) didn't reach its target tempo.")
        }
        evidence?.feature("tempo", d, "verified")
    }

    private func requireFreeTempo(_ ctx: StepContext) throws {
        for d in [ctx.from, ctx.to] {
            guard try !tempoButton("Sync", d), !rampActive(.tempo(d)) || tempoState.gliding == d else {
                throw BridgeIssue("Wait for a free, unlinked tempo lane.")
            }
        }
    }

    private func prepareMeeting(_ ctx: StepContext, beats: Double) async throws {
        guard let djay else { throw CancellationError() }
        let b = djay.read(ctx.to)
        guard b.playKnown, !b.playing else { throw BridgeIssue("Prepare tempo while the incoming deck is paused.") }
        try validateTempoLane(from: ctx.from)
        try requireFreeTempo(ctx)
        try await ensureKeyLocks()
        let out = try tempoReading(ctx.from), inc = try tempoReading(ctx.to)
        let (outPitch, inPitch) = try TempoState.meeting(outNative: out.native, outLive: out.live, inNative: inc.native)
        retireGlide()
        try startPitch(ctx.to, to: inPitch, beats: beats, beat: ctx.beat)
        try startPitch(ctx.from, to: outPitch, beats: beats, beat: ctx.beat)
    }

    /// tempo.match: no SYNC. The live deck rides to a faster incoming song's
    /// own tempo, or a slower incoming song is lifted to the live tempo.
    private func prepareMatch(_ ctx: StepContext, beats: Double) async throws {
        guard let djay else { throw CancellationError() }
        let b = djay.read(ctx.to)
        guard b.playKnown, !b.playing else { throw BridgeIssue("Match tempo while the incoming deck is paused.") }
        try validateTempoLane(from: ctx.from)
        try requireFreeTempo(ctx)
        try await ensureKeyLocks()
        let out = try tempoReading(ctx.from), inc = try tempoReading(ctx.to)
        let plan = try TempoState.match(outNative: out.native, outLive: out.live, inNative: inc.native)
        retireGlide()
        try startPitch(ctx.to, to: plan.in, beats: 4, beat: ctx.beat, curve: .linear)
        try startPitch(ctx.from, to: plan.out, beats: beats, beat: ctx.beat)
        evidence?.extra["tempoMatchPct"] = (inc.native * (1 + plan.in) / out.live - 1) * 100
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
        guard let djay else { throw CancellationError() }
        let r = djay.read(d), other = djay.read(1 - d)
        guard other.playKnown, !other.playing, r.playKnown, r.playing else { return }
        guard tempoState.gliding != d else { return }
        try checkLock(d)
        guard (8...256).contains(beats) else { throw BridgeIssue("Invalid glide length.") }
        if try tempoButton("Sync", d) { try await releaseSync(d) }
        guard let actual = laneValue(.tempo(d)), let native = djay.read(d).bpm ?? r.bpm else {
            throw BridgeIssue("Can't read tempo after SYNC.")
        }
        let live = native * (1 + actual)
        let home = TempoState.glideHome(native: native, live: live, manual: tempoState.originalPitch[d] ?? 0,
                                        planned: tempoState.requestedBpm)
        tempoState.requestedBpm = nil
        if abs(actual - home) < 0.0005 {
            glideDeck = nil
            evidence?.feature("glide", d, "restored")
            return
        }
        let duration = min(256, max(beats, abs(actual - home) * 1000))
        try startPitch(d, to: home, beats: duration, beat: 60 / live, curve: .linear)
        tempoState.gliding = d
        glideDeck = d
        evidence?.extra["glidePct"] = (home - actual) * 100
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
            note("Deck \(d + 1) glide couldn't be verified · \(error.localizedDescription)")
        }
        glideDeck = nil
        tempoState.gliding = nil
    }

    // MARK: Steps and cleanup

    func performTempo(_ step: MoveStep, _ ctx: StepContext) async throws {
        let d = ctx.deck
        switch step.action {
        case "tempo.prepare":
            try await prepareMeeting(ctx, beats: step.options["beats"] ?? 5)
        case "tempo.match":
            let beats = step.options["beats"] ?? 16
            guard (4...128).contains(beats) else { throw BridgeIssue("Invalid tempo match length.") }
            try await prepareMatch(ctx, beats: beats)
        case "tempo.sync":
            guard d == ctx.to else { throw BridgeIssue("Only the incoming deck may follow SYNC.") }
            try verifyPitch(ctx.from)
            try verifyPitch(ctx.to)
            try engageSync(d)
        case "tempo.unsync":
            try requirePausedDecks()
            try await releaseSync(d)
        case "tempo.lock":
            try await ensureKeyLocks()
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
            tempoState.requestedBpm = nil
            if let bpm = step.options["bpm"] {
                guard (40...250).contains(bpm) else { throw BridgeIssue("Invalid glide tempo.") }
                tempoState.requestedBpm = bpm
            }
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
                try checkTempoPlayback()
                ramp(.tempo(d), to: original, seconds: 0, curve: .linear)
                try await settleTempo(.tempo(d), timeout: 4)
                guard abs((laneValue(.tempo(d)) ?? 1) - original) < 0.0005 else {
                    throw BridgeIssue("Pitch restore failed.")
                }
            }
            tempoState.targets[d] = nil
            evidence?.feature("tempo", d, "restored")
        } catch {
            evidence?.feature("tempo", d, "restore failed")
            note("Check tempo on deck \(d + 1) · restore failed · \(error.localizedDescription)")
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
        tempoState.requestedBpm = nil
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

    // Extras recheck both transports before every tick, including recovery.
    private func settleTempo(_ lane: Lane? = nil, timeout: Double) async throws {
        guard tempoState.checkingPaused else { return try await settle(lane, timeout: timeout) }
        guard let link else { throw CancellationError() }
        let began = ContinuousClock.now
        defer {
            for d in 0...1 { automation.ramps[.tempo(d)] = nil }
        }
        while rampActive(.tempo(0)) || rampActive(.tempo(1)) {
            try requirePausedDecks()
            guard seconds(since: began) <= timeout else { throw BridgeIssue("Tempo readback timed out.") }
            try automationTick()
            try await link.wait(0.01)
        }
    }

    // MARK: Feature check

    /// Live check on two loaded, paused decks: Key Lock read back, ±0.5 %
    /// ramps and back on both decks, a no-SYNC match, SYNC on and off, a
    /// SYNC release by nudge, a glide, and finally that pitch, SYNC and Key
    /// Lock on both decks are exactly as found.
    func extrasTempo(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {
        try requirePausedDecks()
        guard let djay else { throw CancellationError() }
        guard !rampsActive, ownedSync.isEmpty, tempoState.enabledLocks.isEmpty, tempoState.targets.isEmpty else {
            throw BridgeIssue("Finish restoring the previous move before the tempo check.")
        }
        func snapshot(_ d: Int) throws -> TempoSnapshot {
            var state = TempoSnapshot(djay.read(d))
            state.sync = try tempoButton("Sync", d)
            state.keyLock = try tempoButton("Toggle Key Lock", d)
            guard let pitch = state.pitch, pitch > -0.06, pitch <= 0.06 else {
                throw BridgeIssue("Missing or out-of-range pitch before tempo check.")
            }
            return state
        }
        let found = try (0...1).map(snapshot)
        guard !found.contains(where: { $0.sync }), initialSync == nil || initialSync == [false, false] else {
            note("Tempo checks skipped to preserve existing SYNC")
            evidence?.feature("tempo", 0, "skipped")
            return
        }
        tempoState.checkingPaused = true
        defer { tempoState.checkingPaused = false }
        for d in 0...1 { tempoState.originalPitch[d] = found[d].pitch }
        let ctx = StepContext(from: 0, to: 1, deck: 1, beat: 0.5, holdLimit: nil)
        func restored() async throws {
            try requirePausedDecks()
            await cleanUpTempo()
            try requirePausedDecks()
            for d in 0...1 where try !snapshot(d).same(as: found[d]) {
                throw BridgeIssue("Tempo restoration failed. Stopping feature checks.")
            }
        }

        try await attempt("Tempo · Key Lock on both decks, read back") {
            try await ensureKeyLocks()
            for d in 0...1 where !djay.read(d).keyLock { throw BridgeIssue("Key Lock reads off on deck \(d + 1).") }
        }
        for d in 0...1 {
            try await attempt("Tempo · deck \(d + 1) ±0.5 % and back") {
                try await ensureKeyLocks()
                guard let p0 = laneValue(.tempo(d)) else { throw BridgeIssue("Can't read tempo.") }
                for target in [p0 + 0.005, p0 - 0.005, p0] where target > -0.06 && target <= 0.06 {
                    try startPitch(d, to: target, beats: 8, beat: 0.5, curve: target == p0 ? .linear : .sCurve)
                    try await settleTempo(.tempo(d), timeout: 6)
                    try verifyPitch(d)
                }
            }
            try await restored()
        }
        let a = try? tempoReading(0), b = try? tempoReading(1)
        if let a, let b, TempoState.inLane(a.live, b.native), TempoState.inLane(a.native, b.native), TempoState.inLane(a.live, b.live) {
            try await attempt("Tempo · match without SYNC") {
                try await prepareMatch(ctx, beats: 8)
                try await settleTempo(timeout: 12)
                try checkLayer(sync: false)
            }
            try await restored()
            if caps["sync"] == true, initialSync != nil, options.sync {
                try await attempt("Tempo · SYNC on, read back, off") {
                    try await sync(1)
                    try await unsync(1)
                    try await unsync(0)
                    for d in 0...1 where try tempoButton("Sync", d) {
                        throw BridgeIssue("SYNC still on for deck \(d + 1).")
                    }
                }
                try await restored()
                if abs(b.native / a.native - 1) >= 0.002 {
                    try await attempt("Tempo · SYNC release by one nudge") {
                        try await sync(1)
                        guard let linked = laneValue(.tempo(1)), abs(linked) >= 0.0015 else {
                            throw BridgeIssue("The follower shows no SYNC offset.")
                        }
                        try await releaseSync(1, byNudge: true)
                        guard try !tempoButton("Sync", 1) else { throw BridgeIssue("SYNC stayed on.") }
                    }
                    try await restored()
                } else {
                    note("Tempo · SYNC release by nudge skipped: both songs share one BPM")
                    evidence?.feature("sync", 1, "nudge release skipped")
                }
            } else {
                note("Tempo · SYNC check skipped: SYNC is off for this session")
                evidence?.feature("sync", 1, "skipped")
            }
        } else {
            note("Tempo · match and SYNC checks skipped: the two songs aren't in one tempo lane")
            evidence?.feature("tempo", 1, "lane checks skipped")
        }
        try await attempt("Tempo · glide back without a slowdown over 1 %") {
            try await ensureKeyLocks()
            guard let p0 = laneValue(.tempo(0)), let native = djay.read(0).bpm else { throw BridgeIssue("Can't read tempo.") }
            let lifted = p0 + (p0 <= 0.057 ? 0.003 : -0.003)
            try startPitch(0, to: lifted, beats: 4, beat: 0.5)
            try await settleTempo(.tempo(0), timeout: 4)
            try verifyPitch(0)
            let home = TempoState.glideHome(native: native, live: native * (1 + lifted), manual: p0, planned: nil)
            guard abs(home - p0) < 0.0005 else { throw BridgeIssue("The glide target isn't the found tempo.") }
            try startPitch(0, to: home, beats: 8, beat: 0.5, curve: .linear)
            try await settleTempo(.tempo(0), timeout: 6)
            try verifyPitch(0)
            evidence?.feature("glide", 0, "restored")
        }
        try await restored()
        try await attempt("Tempo · pitch, SYNC and Key Lock as found") {
            for d in 0...1 where try !snapshot(d).same(as: found[d]) {
                throw BridgeIssue("Deck \(d + 1) tempo settings differ from before the check.")
            }
        }
        try requirePausedDecks()
    }
}
