import AppKit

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

    var deck: Int? {
        switch self {
        case .crossfader: return nil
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
    case linear      // even steps
    case easeIn      // slow start, fast end (a filter rise into a drop)
    case easeOut     // fast start, slow end (an EQ cut that settles)
    case sCurve      // slow, fast, slow (fades and swaps)
    case exp         // very slow start (tension builds)
    case log         // very fast start (a quick duck that eases off)

    func at(_ t: Double) -> Double {
        let x = max(0, min(1, t))
        switch self {
        case .linear: return x
        case .easeIn: return x * x
        case .easeOut: return 1 - (1 - x) * (1 - x)
        case .sCurve: return x * x * (3 - 2 * x)
        case .exp: return x * x * x
        case .log: return 1 - pow(1 - x, 3)
        }
    }
}

struct Ramp {
    let lane: Lane
    let from: Double
    let to: Double
    let start: ContinuousClock.Instant
    let seconds: Double
    let curve: Curve
    var sent: Double                     // the value Relay has commanded so far
    var lastSend: ContinuousClock.Instant?
    var lastRead: ContinuousClock.Instant
    var steps = 0
}

struct Automation {
    var ramps = [Lane: Ramp]()
    var quantum = [String: Double]()     // learned step size per lane kind
    var lastTick: ContinuousClock.Instant?
    var gapsMs = [Double]()              // time between ticks while ramps run, for the jitter report
    var finished = 0
    var corrected = 0
}

extension Engine {
    /// djay's current value of a lane, nil when it isn't readable.
    func laneValue(_ lane: Lane) -> Double? {
        guard let djay else { return nil }
        switch lane {
        case .crossfader: return djay.crossfader()
        case .eq(let d, let b): return Parse.percent(djay.value(djay.deckName(["Low EQ", "Mid EQ", "High EQ"][Band.allCases.firstIndex(of: b)!], d)))
        case .filter(let d): return Parse.percent(djay.value(djay.deckName("Filter", d)))
        case .volume(let d): return Parse.percent(djay.value(djay.deckName("Line volume", d)))
        case .gain(let d): return Parse.percent(djay.value(djay.deckName("Gain", d)))
        case .tempo(let d): return Parse.percent(djay.value(djay.deckName("Tempo", d)))
        }
    }

    /// One step of a lane, in djay's own units.
    func laneQuantum(_ lane: Lane) -> Double {
        switch lane {
        case .crossfader: return 0.02
        case .tempo: return 0.001
        default: return automation.quantum[lane.kind] ?? 0.05
        }
    }

    private func sendLaneStep(_ lane: Lane, up: Bool) throws {
        guard let djay, let link else { throw CancellationError() }
        switch lane {
        case .crossfader: try link.press(.crossfadeStep(up ? .right : .left))
        case .tempo(let d): try link.press(.tempo(d, up: up))
        case .eq(let d, let b): try djay.step(djay.deckName(["Low EQ", "Mid EQ", "High EQ"][Band.allCases.firstIndex(of: b)!], d), up: up)
        case .filter(let d): filterTouched.insert(d); try djay.step(djay.deckName("Filter", d), up: up)
        case .volume(let d): try djay.step(djay.deckName("Line volume", d), up: up)
        case .gain(let d): try djay.step(djay.deckName("Gain", d), up: up)
        }
    }
    private func minGap(_ lane: Lane) -> Double {
        switch lane {
        case .crossfader: return 0.012
        case .tempo: return 0.04
        default: return 0.015
        }
    }

    /// Starts a smooth move of one control, or retargets one already moving.
    /// Non-blocking: `automationTick()` sends the steps. `seconds` 0 jumps.
    func ramp(_ lane: Lane, to target: Double, seconds: Double, curve: Curve = .sCurve) {
        let range: ClosedRange<Double> = lane.kind == "tempo" ? -0.5...0.5 : 0...1
        let goal = min(range.upperBound, max(range.lowerBound, target))
        let now = automation.ramps[lane]?.sent ?? laneValue(lane)
        guard let now else { note("Can't read the \(lane) · move skipped"); return }
        automation.ramps[lane] = Ramp(lane: lane, from: now, to: goal, start: .now, seconds: max(0, seconds),
                                      curve: curve, sent: now, lastSend: nil, lastRead: .now)
    }
    func ramp(_ lane: Lane, to target: Double, beats: Double, beat: Double, curve: Curve = .sCurve) {
        ramp(lane, to: target, seconds: beats * beat, curve: curve)
    }
    var rampsActive: Bool { !automation.ramps.isEmpty }
    func rampActive(_ lane: Lane) -> Bool { automation.ramps[lane] != nil }

    /// Drops ramps without moving anything further (a deck that stops, or the end of a session).
    func cancelRamps(on deck: Int?) {
        for lane in Array(automation.ramps.keys) where deck == nil || lane.deck == deck {
            automation.ramps[lane] = nil
        }
    }

    /// Advances every active ramp by the steps now due. Call it every few
    /// milliseconds from any wait loop; it returns at once when nothing moves.
    func automationTick() throws {
        let now = ContinuousClock.now
        if let last = automation.lastTick, rampsActive {
            let gap = Double((now - last).components.attoseconds) / 1e15 + Double((now - last).components.seconds) * 1000
            if automation.gapsMs.count < 20_000 { automation.gapsMs.append(gap) }
        }
        automation.lastTick = now
        guard rampsActive else { return }
        for lane in Array(automation.ramps.keys) {
            guard var r = automation.ramps[lane] else { continue }
            let elapsed = seconds(since: r.start)
            let t = r.seconds <= 0 ? 1 : min(1, elapsed / r.seconds)
            let target = r.from + (r.to - r.from) * r.curve.at(t)
            if seconds(since: r.lastRead) > 0.25 {
                if let actual = laneValue(lane) { r.sent = actual }
                r.lastRead = now
            }
            var q = laneQuantum(lane)
            let behind = target - r.sent
            let due = Int((abs(behind) / q + 1e-6).rounded(.down))
            if due >= 1, r.lastSend.map({ seconds(since: $0) >= minGap(lane) }) ?? true {
                let burst = min(due, lane == .crossfader ? 3 : 2)
                let learn = automation.quantum[lane.kind] == nil && lane.kind != "crossfader" && lane.kind != "tempo"
                for _ in 0..<(learn ? 1 : burst) { try sendLaneStep(lane, up: behind > 0) }
                if learn, let actual = laneValue(lane), abs(actual - r.sent) > 0.004 {
                    automation.quantum[lane.kind] = abs(actual - r.sent)
                    q = abs(actual - r.sent)
                    r.sent = actual
                } else {
                    r.sent += Double(learn ? 1 : burst) * q * (behind > 0 ? 1 : -1)
                }
                r.steps += learn ? 1 : burst
                r.lastSend = now
            }
            if t >= 1 && abs(r.to - r.sent) < q * 0.5 {
                automation.ramps[lane] = nil
                automation.finished += 1
                continue
            }
            if t >= 1 && elapsed > r.seconds + 4 {
                automation.ramps[lane] = nil
                note("The \(lane) didn't reach \(Int((r.to * 100).rounded()))% · left at \(Int(((laneValue(lane) ?? r.sent) * 100).rounded()))%")
                continue
            }
            automation.ramps[lane] = r
        }
    }

    /// Waits until a lane (or every lane) has arrived, ticking meanwhile.
    func settle(_ lane: Lane? = nil, timeout: Double = 8) async throws {
        guard let link else { throw CancellationError() }
        let began = ContinuousClock.now
        while lane.map({ automation.ramps[$0] != nil }) ?? rampsActive {
            try automationTick()
            if seconds(since: began) > timeout { cancelRamps(on: lane?.deck); break }
            try await link.wait(0.008)
        }
    }

    /// Final readback: moves a lane the last step or two if djay rounded.
    func confirmLane(_ lane: Lane, at value: Double) async throws -> Bool {
        guard let actual = laneValue(lane) else { return false }
        let q = laneQuantum(lane)
        if abs(actual - value) <= q * 0.6 { return true }
        automation.corrected += 1
        ramp(lane, to: value, seconds: 0)
        try await settle(lane, timeout: 2)
        return abs((laneValue(lane) ?? actual) - value) <= q * 0.6
    }

    /// Tick timing for the report: how steady Relay's clock stayed.
    func tickJitter() -> [String: Double] {
        let g = automation.gapsMs.sorted()
        guard !g.isEmpty else { return [:] }
        func pct(_ p: Double) -> Double { g[min(g.count - 1, Int(Double(g.count - 1) * p))] }
        return ["p50": pct(0.5), "p90": pct(0.9), "p99": pct(0.99), "max": g.last!, "samples": Double(g.count)]
    }

    /// Generic `lane.ramp` step: {lane: "eq.low"|"filter"|"volume"|"gain"|"xf"|"tempo",
    /// to: 0…1, beats: n, curve: "sCurve"|…, wait: 1 to block until it arrives}.
    func performLane(_ step: MoveStep, _ ctx: StepContext) async throws {
        guard step.action == "lane.ramp", let name = step.strings["lane"], let lane = Lane.parse(name, deck: ctx.deck),
              let to = step.options["to"] else { throw BridgeIssue("Unknown lane step \(step.action).") }
        let beats = step.options["beats"] ?? 4
        ramp(lane, to: to, beats: beats, beat: ctx.beat, curve: Curve(rawValue: step.strings["curve"] ?? "") ?? .sCurve)
        if (step.options["wait"] ?? 0) > 0 { try await settle(lane, timeout: beats * ctx.beat + 4) }
    }
}
