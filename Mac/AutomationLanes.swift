import Foundation

// Smooth, non-blocking control moves ("automation lanes").
//
// A ramp moves one continuous djay control from its current value to a target
// over a number of seconds along a curve. Ramps never block: one tick, run
// every few milliseconds from every wait loop, sends the steps that are due on
// every active lane. A crossfader fade, two EQ sweeps and a filter rise can
// run together while the move runner keeps hitting its timed steps.
//
// djay's sliders only move in steps: the crossfader by 2 % per key press,
// tempo by 0.1 % per nudge key, the AX sliders (EQ, filter, gain, line volume)
// by a fixed increment Relay learns on the first press (5 % on djay 6.0.2 for
// the filter). The tick sends a step whenever the curve has moved a whole
// step past what was sent, re-reads the real value four times a second (djay
// may round, and you may have grabbed the control), and finishes when the
// value is within half a step of the target.

enum SongFXParameter: String, Hashable { case wetDry, parameter }

/// A continuous control. Values are djay's readings on 0…1: EQ, filter and
/// gain 0.5 = neutral (EQ 0 = killed), line volume 1 = full, crossfader
/// 0 = deck 1 … 1 = deck 2. Tempo is the pitch offset as a fraction (-0.007).
enum Lane: Hashable, CustomStringConvertible {
    case crossfader
    case eq(Int, Band)
    case filter(Int)
    case volume(Int)
    case gain(Int)
    case tempo(Int)
    case songFX(Int, Int, SongFXParameter)

    var deck: Int? {
        switch self {
        case .crossfader: return nil
        case .songFX(let d, _, _): return d
        case .eq(let d, _), .filter(let d), .volume(let d), .gain(let d), .tempo(let d): return d
        }
    }
    /// Shared step-size key: both decks' EQ knobs step alike.
    var kind: String {
        switch self {
        case .crossfader: return "crossfader"
        case .eq: return "eq"
        case .filter: return "filter"
        case .volume: return "volume"
        case .gain: return "gain"
        case .tempo: return "tempo"
        case .songFX(let deck, let slot, let parameter): return "fx.\(deck).\(slot).\(parameter.rawValue)"
        }
    }
    var description: String {
        switch self {
        case .crossfader: return "crossfader"
        case .eq(let d, let b): return "deck \(d + 1) \(b.rawValue) EQ"
        case .filter(let d): return "deck \(d + 1) filter"
        case .volume(let d): return "deck \(d + 1) line volume"
        case .gain(let d): return "deck \(d + 1) gain"
        case .tempo(let d): return "deck \(d + 1) tempo"
        case .songFX(let d, let slot, let parameter): return "deck \(d + 1) FX \(slot) \(parameter.rawValue)"
        }
    }
    /// "xf", "eq.low", "filter", "volume", "gain", "tempo" relative to a deck.
    static func parse(_ name: String, deck: Int) -> Lane? {
        switch name {
        case "xf", "crossfader": return .crossfader
        case "eq.low", "low": return .eq(deck, .low)
        case "eq.mid", "mid": return .eq(deck, .mid)
        case "eq.high", "high": return .eq(deck, .high)
        case "filter": return .filter(deck)
        case "volume": return .volume(deck)
        case "gain": return .gain(deck)
        case "tempo": return .tempo(deck)
        default: return nil
        }
    }
}

/// The shape of a ramp: progress 0…1 in, share of the distance 0…1 out.
enum Curve: String {
    case constantPower
    case linear      // even steps
    case easeIn      // slow start, fast end (a filter rise into a drop)
    case easeOut     // fast start, slow end (an EQ cut that settles)
    case sCurve      // slow, fast, slow (fades and swaps)
    case exp         // very slow start (tension builds)
    case log         // very fast start (a quick duck that eases off)

    func at(_ t: Double) -> Double {
        let x = max(0, min(1, t))
        switch self {
        case .constantPower: return sin(x * .pi / 2)
        case .linear: return x
        case .easeIn: return x * x
        case .easeOut: return 1 - (1 - x) * (1 - x)
        case .sCurve: return x * x * (3 - 2 * x)
        case .exp: return x * x * x
        case .log: return 1 - pow(1 - x, 3)
        }
    }
}

struct CrossfaderTakeover: LocalizedError {
    var errorDescription: String? { "The crossfader moved outside Relay's commands. Control released." }

    static func permitted(_ actual: Double, previous: Double, sent: Double) -> Bool {
        actual.isFinite && (0...1).contains(actual) &&
        actual >= min(previous, sent) - 0.011 && actual <= max(previous, sent) + 0.011
    }
}

extension Lane {
    /// One tempo press in djay 6.0.2 moves the song by 0.1 BPM, so its size as
    /// a pitch depends on the song's own BPM. Measured live 22 Dec: 20, 40 and
    /// 60 presses read 1.5, 3.0 and 4.5 % at 134 BPM, and 1.4, 2.8 and 4.2 %
    /// at 140 BPM. (An earlier fixed 1/12 % was only right at 120 BPM.)
    static func tempoStep(bpm: Double?) -> Double {
        guard let bpm, (40...250).contains(bpm) else { return 0.1 / 125 }
        return 0.1 / bpm
    }
    /// How far a rounded display can be from the real value.
    var displayError: Double {
        if case .tempo = self { return 0.0005 }
        return 0
    }
}

struct Ramp {
    let lane: Lane
    let from: Double
    let to: Double
    private(set) var start: ContinuousClock.Instant
    let seconds: Double
    let curve: Curve
    var sent: Double                     // the value Relay has commanded so far
    var lastSend: ContinuousClock.Instant?
    var lastRead: ContinuousClock.Instant
    var steps = 0
    private(set) var learningFrom: Double? = nil
    private(set) var learningUp = false
    private(set) var lastUp: Bool?                       // direction of the last press
    private(set) var reversedAt: ContinuousClock.Instant? // when the presses last changed direction
    private(set) var stalledSince: ContinuousClock.Instant? = nil
    private(set) var unreadableSince: ContinuousClock.Instant? = nil
    private(set) var lastMeasured: Double? = nil
    private(set) var lostSteps = 0                       // times a swallowed key was made up for

    /// A retarget continues from the commanded position: AX can trail the
    /// last press, and a step still being measured must not be measured twice.
    mutating func inherit(_ old: Ramp) {
        learningFrom = old.learningFrom
        learningUp = old.learningUp
        lastMeasured = old.lastMeasured
        lastSend = old.lastSend
        lastUp = old.lastUp
        reversedAt = old.reversedAt
        lostSteps = old.lostSteps
    }

    /// Nothing could be sent for a while: go on from the same point instead
    /// of catching up at once.
    mutating func hold(for pause: Double) {
        guard pause.isFinite, pause > 0 else { return }
        start = start.advanced(by: .seconds(pause))
    }

    /// Advance one slice. The simulated clock uses this exact algorithm.
    /// A scheduled press only predicts the value. Finish requires a fresh
    /// measurement, including for the final fraction of a physical step.
    mutating func advance(at now: ContinuousClock.Instant, quantum: Double, learn: Bool, gap: Double,
                          sentAt: (() -> ContinuousClock.Instant)? = nil,
                          read: () -> Double?, send: (Bool) throws -> Void) throws -> (finished: Bool, quantum: Double?) {
        func elapsed(_ instant: ContinuousClock.Instant) -> Double {
            let c = instant.duration(to: now).components
            return Double(c.seconds) + Double(c.attoseconds) / 1e18
        }
        guard quantum.isFinite, quantum > 0, seconds.isFinite, seconds >= 0, from.isFinite, to.isFinite else {
            throw BridgeIssue("Invalid mixer step or target.")
        }
        let age = elapsed(start)
        let t = seconds == 0 ? 1 : min(1, age / seconds)
        guard age < seconds + 4 else { throw BridgeIssue("The \(lane) didn't settle.") }
        let target = from + (to - from) * curve.at(t)
        var q = quantum
        var learned: Double?
        let sinceSend = lastSend.map(elapsed) ?? .infinity
        let nearlyThere = t >= 1 && abs(sent - to) <= q * 0.501
        let readingDue = elapsed(lastRead) >= (nearlyThere || learningFrom != nil ? 0.012 : 0.25)
        if readingDue {
            // Let djay process the previous key before interpreting a stale
            // display value as a missing step.
            if sinceSend < gap { return (false, nil) }
            guard let actual = read(), actual.isFinite else {
                // djay hides a control for a moment while it redraws. Hold
                // still, and give up only if it stays hidden.
                let since = unreadableSince ?? now
                unreadableSince = since
                guard elapsed(since) < 0.6 else { throw BridgeIssue("Lost the \(lane) reading.") }
                return (false, nil)
            }
            unreadableSince = nil
            if lane == .crossfader, !CrossfaderTakeover.permitted(actual, previous: lastMeasured ?? from, sent: sent) {
                throw CrossfaderTakeover()
            }
            lastRead = now
            if let baseline = learningFrom {
                let delta = (actual - baseline) * (learningUp ? 1 : -1)
                if abs(delta) < 0.0001 {
                    guard sinceSend < 0.5 else { throw BridgeIssue("The \(lane) didn't respond.") }
                    return (false, nil)
                }
                guard delta > 0 && delta <= 0.25 else { throw BridgeIssue("Unexpected step on the \(lane).") }
                learningFrom = nil
                q = delta
                learned = delta
            }
            // The AX display can trail a burst by several ticks. Rewinding
            // the command count to a stale reading sends duplicate steps.
            // A timeout cannot distinguish a missed input from delayed AX.
            // Retain the projected position until confirmed or fail closed.
            let moved = abs(actual - (lastMeasured ?? from)) > q * 0.25
            // A rounded display only narrows down where the control is. Keep
            // the exact press count while it agrees; else take the nearest
            // value that the display allows.
            let rounding = lane.displayError
            let nearest = min(actual + rounding, max(actual - rounding, sent))
            lastMeasured = actual
            // A lagging display can only trail the commands. A reading past
            // them means the learned step is too small: adopt it, send no more.
            // Just after a reversal, a late reading looks the same: wait it out.
            let settledDirection = reversedAt.map { elapsed($0) >= 0.5 } ?? true
            let ahead = lane != .crossfader && settledDirection &&
                (lastUp.map { (nearest - sent) * ($0 ? 1 : -1) > q * 0.6 } ?? false)
            if ahead && learned == nil {
                stalledSince = nil
                sent = nearest
            } else if abs(nearest - sent) > max(q * 0.6, rounding + 0.00001) && learned == nil {
                if moved || stalledSince == nil { stalledSince = now }
                if let since = stalledSince, elapsed(since) >= 0.6 {
                    // djay swallows a key press once in a while (measured: 1–2 %
                    // of keys, more while a song plays). A control that has
                    // moved and now trails by a few steps lost one: carry on
                    // from its real position. One that never moves, or keeps
                    // falling behind, still ends the ride.
                    let short = (sent - nearest) * ((lastUp ?? true) ? 1 : -1)
                    guard lane != .crossfader, steps > 0, lostSteps < 3, short > 0, short <= q * 4.2,
                          abs(actual - from) > max(q * 0.6, rounding + 0.00001) else {
                        throw BridgeIssue("The \(lane) stopped following its automation.")
                    }
                    lostSteps += 1
                    stalledSince = nil
                    sent = nearest
                    return (false, nil)
                }
                if nearlyThere || sinceSend >= 0.25 { return (false, nil) }
            } else {
                stalledSince = nil
                // Behind a rounded display, a late reading and a hidden offset
                // look the same: correct only once the last press has landed.
                if rounding == 0 || sinceSend >= 0.25 { sent = nearest }
            }
            // Below 100 BPM one tempo press is wider than the display's step, so
            // the rounded reading can look off although no press would bring it
            // closer. `nearest` is the reading itself on an exact display.
            if t >= 1 && abs(nearest - to) <= q * 0.501 && abs(nearest - sent) <= q * 0.501,
               // A rounded display can already show the goal while the last
               // press is still on its way.
               rounding == 0 || sinceSend >= 0.2 { return (true, learned) }
        }
        if learningFrom != nil { return (false, nil) }
        let behind = target - sent
        let due = Int(min(3, (abs(behind) / q + (t >= 1 ? 0.5 : 0.000001)).rounded(.down)))
        if due > 0 && sinceSend >= gap {
            let up = behind > 0
            let needsMeasurement = learn && learned == nil
            let burst = needsMeasurement ? 1 : min(due, lane == .crossfader ? 3 : 2)
            // Count each press as it goes out: the next one may be refused.
            for _ in 0..<burst {
                try send(up)
                if needsMeasurement { learningFrom = sent; learningUp = up }
                if let lastUp, lastUp != up { reversedAt = now }
                lastUp = up
                sent += q * (up ? 1 : -1)
                steps += 1
                // Guards and AX actions may have consumed the entire gap.
                lastSend = sentAt?() ?? now
            }
        }
        return (false, learned)
    }
}

/// One tenth of a millisecond per bin, with an overflow bucket. Includes
/// every active tick even in a two-hour set. Never sort a long trace on the UI thread.
struct TickHistogram {
    private var bins = [Int](repeating: 0, count: 5001)
    private var count = 0
    private var maximum = 0.0

    mutating func insert(milliseconds: Double) {
        guard milliseconds.isFinite, milliseconds >= 0 else { return }
        maximum = max(maximum, milliseconds)
        bins[min(5000, Int((min(500, milliseconds) * 10).rounded()))] += 1
        count += 1
    }

    var percentiles: [String: Double] {
        guard count > 0 else { return [:] }
        func percentile(_ fraction: Double) -> Double {
            var remaining = Int((Double(count) * fraction).rounded(.up))
            for (i, n) in bins.enumerated() {
                remaining -= n
                if remaining <= 0 { return i == 5000 ? maximum : Double(i) / 10 }
            }
            return maximum
        }
        return ["p50": percentile(0.5), "p90": percentile(0.9), "p99": percentile(0.99),
                "max": maximum, "samples": Double(count)]
    }
}

struct Automation {
    var ramps = [Lane: Ramp]()
    var quantum = [String: Double]()
    var lastTick: ContinuousClock.Instant?
    var jitter = TickHistogram()
    var work = TickHistogram()
    var finished = 0
    var corrected = 0
    var failed = 0

    mutating func recordTick(_ now: ContinuousClock.Instant) {
        guard !ramps.isEmpty else { lastTick = nil; return }
        if let last = lastTick {
            let c = last.duration(to: now).components
            let milliseconds = Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
            // A bridge pulse can coincide with the runner's own tick.
            if milliseconds < 1 { return }
            jitter.insert(milliseconds: milliseconds)
        }
        lastTick = now
    }
}

/// Carries the active cadence across short waits. A missed deadline produces
/// one pulse, never a queue of overdue callbacks.
struct PulseSchedule {
    private var next: ContinuousClock.Instant?

    mutating func wake(at now: ContinuousClock.Instant, active: Bool, interval: Duration) -> ContinuousClock.Instant {
        guard active else {
            next = nil
            return now.advanced(by: interval)
        }
        let due = next ?? now.advanced(by: interval)
        next = due
        return due
    }

    mutating func take(at now: ContinuousClock.Instant) -> Bool {
        guard let due = next, now >= due else { return false }
        let following = due.advanced(by: .milliseconds(8))
        // If less than half a period remains, re-anchor instead of
        // following a late callback with an almost immediate second one.
        next = following - now >= .milliseconds(4) ? following : now.advanced(by: .milliseconds(8))
        return true
    }
}
