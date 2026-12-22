// Appended to Tempo.swift, the lane integrator and the real move decoder by
// sync.test.js. Only the mixer, UI and passage of time are simulated.
struct Evidence {
    var extra = [String: Any]()
    var syncAfter: [Bool]?
    var syncKept: [Int]?
    var failures = [String]()
    mutating func feature(_ kind: String, _ deck: Int, _ outcome: String) {
        if outcome.contains("failed") { failures.append("\(kind) \(deck): \(outcome)") }
    }
}

final class Mixer {
    var decks = [DeckReading(bpm: 132, pitch: 0, playKnown: true, keyLock: true),
                 DeckReading(bpm: 130, pitch: 0, playKnown: true)]
    var now = ContinuousClock.now
    var delay = 1.0
    var cancelled = false
    var presses = [String]()
    var nudges = 0, linkedNudges = 0, relinks = 0, releases = 0
    var writes: Int { presses.count + nudges }
    private var follower: Int?
    private var pending: (until: ContinuousClock.Instant, key: String, deck: Int)?
    func ensureControl() throws { if cancelled { throw CancellationError() } }
    func rescan() {}
    func deckName(_ name: String, _ d: Int) -> String { "\(name) \(d)" }
    func read(_ d: Int) -> DeckReading {
        var r = decks[d]
        r.tempo = r.bpm! * (1 + r.pitch!)
        r.pitch = (r.pitch! * 1000).rounded() / 1000      // djay's display
        return r
    }
    func toggleState(_ name: String, _ d: Int) -> Bool? {
        switch name {
        case "Sync": return decks[d].sync
        case "Toggle Key Lock": return decks[d].keyLock
        case "Play / Pause": return decks[d].playKnown ? decks[d].playing : nil
        default: fatalError("unexpected control \(name)")
        }
    }
    func press(_ key: String) throws {
        try ensureControl()
        precondition(pending == nil, "second press before readback")
        let d = Int(String(key.last!))!
        presses.append(key)
        pending = (now.advanced(by: .seconds(delay)), String(key.dropLast(2)), d)
    }
    func wait(_ duration: Double) async throws {
        try ensureControl()
        now = now.advanced(by: .seconds(duration))
        guard let (until, name, d) = pending, now >= until else { return }
        pending = nil
        let other = 1 - d
        if name == "Toggle Key Lock" { decks[d].keyLock.toggle(); return }
        precondition(name == "Sync")
        if decks[d].sync {
            // Releasing a paused leader leaves the follower linked at speed.
            // A playing follower snaps to its own tempo when released.
            if decks[d].playing {
                precondition(!decks[other].sync && !decks[other].playing && abs(decks[d].pitch!) <= 0.0011,
                             "audible SYNC release")
                releases += 1
            }
            decks[d].sync = false
            if d == follower { decks[d].pitch = 0; follower = nil }
        } else {
            precondition(!decks[d].playing && decks[d].playKnown, "linked the live deck")
            if decks[other].sync { relinks += 1 }
            follower = d
            decks[d].sync = true
            decks[other].sync = true
            let pitch = read(other).tempo! / decks[d].bpm! - 1
            decks[d].pitch = pitch       // exact; only the display is rounded
        }
    }
    func nudge(_ d: Int, up: Bool) throws {
        try ensureControl()
        precondition(decks[d].keyLock && !(decks[d].sync && decks[1 - d].sync),
                     "nudge without Key Lock or before unlinking the leader")
        precondition(!decks.allSatisfy { $0.playing }, "nudge during the layer")
        if decks[d].sync { linkedNudges += 1 }
        // djay 6.0.2 nudges never extinguish SYNC.
        let step = 0.1 / decks[d].bpm!       // djay's own step
        decks[d].pitch! += up ? step : -step
        nudges += 1
    }
}

struct Options { var sync = true }
struct Flow { var hasControl = true; var live: Int? }
final class Engine {
    let mixer = Mixer()
    var djay: Mixer? { mixer }
    var link: Mixer? { mixer }
    var options = Options()
    var caps = ["sync": true]
    var tempoState = TempoState()
    var flowState = Flow()
    var ownedSync = Set<Int>()
    var initialSync: [Bool]? = [false, false]
    var evidence: Evidence? = Evidence()
    var glideDeck: Int?
    var automation = Automation()
    var rampsActive: Bool { !automation.ramps.isEmpty }
    func rampActive(_ lane: Lane) -> Bool { automation.ramps[lane] != nil }
    func laneValue(_ lane: Lane) -> Double? { mixer.read(lane.deck!).pitch }
    func note(_ line: String) {}
    var replaced = false
    func checkLive(_ d: Int) async throws { precondition(mixer.decks[d].playing) }
    func ownsPair() -> Bool { flowState.hasControl && !replaced }
    func pairUnreadable() throws -> Bool { false }
    func refresh() -> [DeckReading] { (0...1).map(mixer.read) }
    func yieldToLateSong() throws {}
    func seconds(since instant: ContinuousClock.Instant) -> Double {
        let c = instant.duration(to: mixer.now).components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
    func ramp(_ lane: Lane, to: Double, beats: Double, beat: Double, curve: Curve) {
        ramp(lane, to: to, seconds: beats * beat, curve: curve)
    }
    func ramp(_ lane: Lane, to: Double, seconds: Double, curve: Curve) {
        let pitch = laneValue(lane)!
        automation.ramps[lane] = Ramp(lane: lane, from: pitch, to: to, start: mixer.now, seconds: seconds,
                                      curve: curve, sent: pitch, lastSend: nil, lastRead: mixer.now)
    }
    func automationTick() throws {
        for (lane, ramp) in automation.ramps {
            var next = ramp
            let result = try next.advance(at: mixer.now, quantum: Lane.tempoStep(bpm: mixer.decks[lane.deck!].bpm), learn: false, gap: 0.04,
                read: { self.laneValue(lane) }, send: { try self.mixer.nudge(lane.deck!, up: $0) })
            automation.ramps[lane] = result.finished ? nil : next
        }
    }
    func idle(_ interval: Double) async throws {
        let end = mixer.now.advanced(by: .seconds(interval))
        while mixer.now < end { try await mixer.wait(0.01); try automationTick() }
    }
    func settle(_ lane: Lane? = nil, timeout: Double) async throws {
        let began = mixer.now
        while lane.map(rampActive) ?? rampsActive {
            guard seconds(since: began) <= timeout else { throw BridgeIssue("timeout") }
            try await idle(0.01)
        }
    }
}

let raw = try JSONSerialization.jsonObject(with: Data(plansJSON.utf8)) as! [String: [[String: Any]]]
let plans = raw.mapValues { $0.map { MoveStep($0)! } }
extension Engine {
    func start(_ live: Int) async throws {
        try await prepareTempoSession()
        mixer.decks[live].playing = true
        flowState.live = live
    }

    // Execute the actual builder's steps on a virtual beat clock. Transport
    // is modelled only at the points where it matters for tempo ownership.
    func handoff(_ name: String, finish: Bool = true) async throws {
        let out = flowState.live!, into = 1 - out
        let steps = plans[name]!, beat = 60 / mixer.read(out).tempo!
        let entry = steps.first(where: { $0.action == "tempo.check" }).map { $0.beat + 1 } ?? 0
        let ctx = StepContext(from: out, to: into, deck: into, beat: beat, holdLimit: nil)
        let began = mixer.now, first = steps.first!.beat
        retireGlide()
        precondition(!rampsActive && glideDeck == nil && tempoState.gliding == nil)
        for s in steps {
            if s.beat >= entry && !playing(into) {
                try await idle((entry - first) * beat - seconds(since: began))
                precondition(!rampsActive)
                precondition(mixer.decks.allSatisfy { $0.sync == options.sync && $0.keyLock })
                precondition(abs(mixer.read(0).tempo! - mixer.read(1).tempo!) < 0.2)
                mixer.decks[into].playing = true
            }
            try await idle((s.beat - first) * beat - seconds(since: began))
            switch s.action {
            case "sync": try await sync(into)
            case "transition", "pause": break
            default: try await performTempo(s, ctx)
            }
        }
        let linked = mixer.read(into).pitch!      // as displayed, like Relay sees it
        mixer.decks[out].playing = false
        flowState.live = into
        await tidyTempo(out)
        precondition(!mixer.decks[out].sync && !ownedSync.contains(out))
        precondition(abs(mixer.read(out).pitch! - tempoState.originalPitch[out]!) < 0.0005)
        if !finish {
            try await idle(12)
            precondition(glideDeck == into && tempoState.gliding == into && rampActive(.tempo(into)))
            return
        }
        try await settle(timeout: 80)
        await glideStep()
        precondition(glideDeck == nil && tempoState.gliding == nil && !rampsActive)
        precondition(tempoState.requestedBpm == nil && evidence!.failures.isEmpty, "\(evidence!.failures)")
        let pitch = mixer.read(into).pitch!
        if name == "first" { precondition(abs(pitch - 0.005) < 0.0005, "one percent cap") }
        if name == "blend" { precondition(abs(pitch + 0.003) < 0.0005, "lost 121.6 BPM target") }
        if ["second", "third"].contains(name) { precondition(abs(pitch) < 0.0005, "release at own tempo") }
        let held = options.sync && abs(pitch) > 0.0011
        precondition(mixer.decks[into].sync == held && ownedSync == (held ? [into] : []))
        precondition((1 + pitch) / (1 + linked) >= 0.99 - 1e-9)
        let writes = mixer.writes
        await glideStep()
        precondition(mixer.writes == writes && glideDeck == nil && !rampsActive)
    }

    func park(locks: [Bool] = [true, false]) async {
        mixer.decks[flowState.live!].playing = false
        flowState.live = nil
        await cleanUpTempo()
        precondition(!rampsActive && ownedSync.isEmpty && tempoState.enabledLocks.isEmpty,
                     "ownership remains after cleanup: \(ownedSync), \(evidence!.failures)")
        precondition(tempoState.targets.isEmpty && evidence!.failures.isEmpty, "\(evidence!.failures)")
        precondition(evidence!.syncAfter == initialSync && evidence!.syncKept == [])
        precondition(mixer.decks.map(\.keyLock) == locks)
        for d in 0...1 where !mixer.decks[d].sync {
            precondition(abs(mixer.read(d).pitch! - tempoState.originalPitch[d]!) < 0.0005,
                         "lost deck \(d + 1)'s original pitch")
        }
    }
}

for start in 0...1 {
    for names in [["first", "second", "third"], ["native", "native", "native"]] {
        let e = Engine()
        if start == 1 { e.mixer.decks[0].bpm = 130; e.mixer.decks[1].bpm = 132 }
        try await e.start(start)
        for name in names {
            if name == "third" { e.mixer.decks[1 - start].bpm = 131 }
            try await e.handoff(name)
        }
        precondition(e.flowState.live == 1 - start && e.mixer.relinks > 0)
        precondition(e.mixer.linkedNudges > 0 && e.mixer.releases > 0)
        await e.park()
    }
}

// Hold the planned offset through an idle interval. Retiring the interrupted
// next glide must leave the live deck free to start another tempo meeting.
let blend = Engine()
blend.mixer.decks[0].bpm = 121
blend.mixer.decks[1].bpm = 122
blend.mixer.decks[1].pitch = 0.002
try await blend.start(0)
try await blend.handoff("blend")
blend.mixer.decks[0].bpm = 124
try await blend.handoff("blend", finish: false)
try await blend.handoff("blend")
await blend.park()

// Set 16: planning interrupts a tempo ride. Every real position must be
// confirmed through djay's rounded display. Set 25: djay ignored a press, so
// one or two missing ones leave the plan with the tempo that is shown.
for k in -48...48 {
    let step = Lane.tempoStep(bpm: Engine().mixer.decks[0].bpm), sent = Double(k) * step
    for lost in [0, 1, 2, 4] {
        let e = Engine()
        e.mixer.decks[0].playing = true
        e.mixer.decks[0].pitch = sent - Double(lost) * step
        e.automation.ramps[.tempo(0)] = Ramp(lane: .tempo(0), from: 0, to: sent, start: e.mixer.now, seconds: 1,
                                             curve: .linear, sent: sent, lastSend: nil, lastRead: e.mixer.now)
        e.tempoState.gliding = 0
        e.glideDeck = 0
        do {
            try await e.finishTempoForPlanning(0)
            precondition(lost < 4, "accepted four missing presses at step \(k)")
            precondition(abs(e.tempoState.targets[0]! - e.mixer.decks[0].pitch!) <= Lane.tempo(0).displayError + 0.0001 + step * 0.01,
                         "planned from a tempo that djay doesn't play: \(k), \(lost) lost")
            precondition(e.glideDeck == nil && !e.rampsActive && e.mixer.nudges == 0)
        } catch let issue as BridgeIssue { precondition(lost == 4, "refused real step \(k): \(issue)") }
    }
}

let manual = Engine()
manual.options.sync = false
try await manual.start(0)
try await manual.handoff("manual")
await manual.park()
precondition(manual.mixer.presses.allSatisfy { !$0.hasPrefix("Sync") })

let original = Engine()
original.mixer.decks[1].bpm = 131
original.mixer.decks[1].pitch = 0.003
try await original.start(0)
try await original.handoff("third")
precondition(original.mixer.releases == 1)
await original.park()

let keepPlaying = Engine()
try await keepPlaying.start(0)
try await keepPlaying.handoff("first")
let live = keepPlaying.mixer.read(1)
await keepPlaying.cleanUpTempo()
precondition(keepPlaying.mixer.read(1) == live && keepPlaying.evidence!.syncKept == [2])

let existing = Engine()
existing.initialSync = [true, true]
for d in 0...1 { existing.mixer.decks[d].sync = true }
try await existing.start(0)
try await existing.handoff("first")
await existing.park()

// A late toggle can still arrive. Never press twice on a missing readback.
let late = Engine()
late.mixer.delay = 2
do {
    try await late.prepareTempoSession()
    fatalError("accepted a missing Key Lock readback")
} catch is BridgeIssue {
    precondition(late.mixer.presses == ["Toggle Key Lock 1"])
}

// These scenarios start after Relay recorded the user's original settings.
// An operator can take over either side between preparation and the step.
let ctx = StepContext(from: 0, to: 1, deck: 1, beat: 0.45, holdLimit: nil)
for name in ["first", "manual", "native"] {
    for takeover in ["unowned", "playing", "unknown", "released", "replacement"] {
        let e = Engine()
        e.options.sync = name != "manual"
        try await e.start(0)
        switch takeover {
        case "unowned":
            e.mixer.decks[0].sync = true
        case "playing", "unknown":
            // Simulate an owned link from a previous failed release.
            e.ownedSync = [0, 1]
            e.mixer.decks[0].sync = true
            e.mixer.decks[1].sync = true
            e.mixer.decks[1].playing = takeover == "playing"
            e.mixer.decks[1].playKnown = takeover != "unknown"
        case "released": e.flowState.hasControl = false
        default: e.replaced = true
        }
        let before = e.mixer.writes
        do {
            if name == "native" { try await e.sync(1) }
            else { try await e.performTempo(plans[name]!.first!, ctx) }
            fatalError("\(name) accepted \(takeover)")
        } catch {
            precondition(e.mixer.writes == before && !e.rampsActive, "\(name) wrote after \(takeover)")
        }
    }
}

let untouched = Engine()
try await untouched.prepareTempoSession()
untouched.mixer.decks[0].sync = true
await untouched.cleanUpTempo()
precondition(untouched.mixer.decks[0].sync && !untouched.mixer.presses.contains("Sync 0"),
             "cleanup reversed an operator's SYNC change")

// A toggle arriving outside the normal 1.1 s budget must remain owned.
// An immediate retry can't reverse the first press. Once the late state is
// visible cleanup can reconcile it and put both paused decks back.
for linking in [true, false] {
    let e = Engine()
    try await e.start(0)
    if !linking { try await e.sync(1) }
    let presses = e.mixer.presses.count
    e.mixer.delay = 1.5
    do {
        if linking { try await e.sync(1) } else { try await e.unsync(1) }
        fatalError("accepted a missing SYNC readback")
    } catch is BridgeIssue {
        precondition(e.ownedSync.contains(1) && e.mixer.presses.count == presses + 1)
    }
    if linking {
        do { try await e.sync(1); fatalError("retried an unconfirmed link") }
        catch is BridgeIssue {}
        try await e.idle(0.5)
    } else {
        try await e.unsync(1)
    }
    precondition(e.mixer.decks[1].sync == linking && e.mixer.presses.count == presses + 1)
    e.mixer.delay = 1
    await e.park()
    precondition(e.tempoState.pendingSync.isEmpty)
}

// During recovery one deck is still playing. A very late link should be
// reconciled once, and an unresolved request must prevent a retry.
for liveDeck in 0...1 {
    for delay in [1.5, 3.0] {
        let e = Engine()
        try await e.start(liveDeck)
        let presses = e.mixer.presses.count
        e.mixer.delay = delay
        do { try await e.sync(1 - liveDeck); fatalError("late SYNC accepted") }
        catch is BridgeIssue {}
        do {
            try await e.awaitPendingSync()
            precondition(delay == 1.5 && e.tempoState.pendingSync.isEmpty)
            precondition(e.mixer.decks.allSatisfy { $0.sync })
        } catch is BridgeIssue {
            precondition(delay == 3.0 && !e.tempoState.pendingSync.isEmpty)
        }
        precondition(e.mixer.presses.count == presses + 1 && e.mixer.decks[liveDeck].playing)
    }
}

// In a failed check, cleanup can start *before* the delayed link lands.
// Both lights still look off. A premature "restored" reading would abandon
// the leader when the follower press eventually enables both sides.
for liveDeck in 0...1 {
    let e = Engine()
    e.mixer.decks[1].keyLock = true
    try await e.start(liveDeck)
    e.mixer.delay = 1.5
    do { try await e.sync(1 - liveDeck); fatalError("accepted an unconfirmed link") }
    catch is BridgeIssue {}
    precondition(e.ownedSync == [0, 1])
    e.mixer.delay = 0.2
    await e.park(locks: [true, true])
    try await e.idle(1)
    precondition(!e.mixer.decks.contains(where: { $0.sync }))
    precondition(e.tempoState.pendingSync.isEmpty)
}
print("SYNC replay passed")
