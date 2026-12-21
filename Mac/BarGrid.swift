import Foundation

/// Relative bar phase from two clocks at one instant. Positive means the
/// incoming deck is late. These are display-grid estimates, never audio data.
struct PhraseDrift {
    let offsetMs: Double
    let rateMsPerSecond: Double
    let uncertaintyMs: Double
    let confidence: Double
    let canCorrect: Bool
}

struct BarGrid {
    private(set) var anchor: ContinuousClock.Instant
    private(set) var bar: Double
    private(set) var period: Double
    private(set) var corrections = 0
    private(set) var moved = 0.0
    // A track joined mid-bar has no known Play instant. A circular fit alone
    // cannot distinguish the correct bar from a neighbouring one.
    private(set) var provisional: Bool
    private var bounds = [(low: Double, high: Double)]()

    // The clock and bar count may repaint in different frames. Snapshot the
    // phase at the clock edge, then settle its count before comparing edges.
    private struct Edge {
        let time: ContinuousClock.Instant
        var phase: Double
        var count: Int?
    }
    private var lastPoll: ContinuousClock.Instant?
    private var lastClock: String?
    private var clockValue: Int?
    private var pending: Edge?
    private var previous: Edge?
    private var lastFit: ContinuousClock.Instant?
    private var seen = [(from: Double, to: Double, changed: Bool)]()
    private var centering = false
    private var quality = 0.0
    private var uncertainty = 0.0 // bars
    var observations: Int { seen.count }

    init(anchor: ContinuousClock.Instant, bar: Double, period: Double, provisional: Bool = false) {
        self.provisional = provisional
        self.anchor = anchor
        self.bar = bar.isFinite ? bar : 0
        self.period = period.isFinite && period >= 0.5 ? period : 2
    }

    private static func span(_ a: ContinuousClock.Instant, _ b: ContinuousClock.Instant) -> Double {
        let c = (b - a).components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
    func time(ofBar k: Double) -> ContinuousClock.Instant { anchor.advanced(by: .seconds((k - bar) * period)) }
    func bar(at t: ContinuousClock.Instant) -> Double { bar + Self.span(anchor, t) / period }

    /// Tempo changes pivot on the current phase. Stored observations are in
    /// bars so pre-rolls and tempo glides don't retime the history.
    mutating func retime(_ newPeriod: Double, at t: ContinuousClock.Instant) {
        guard newPeriod.isFinite, newPeriod > 0.5, abs(newPeriod - period) / period > 0.0002 else { return }
        bar = bar(at: t)
        anchor = t
        period = newPeriod
    }

    /// Remaining and elapsed clocks both advance by one signed second.
    private static func seconds(_ raw: String) -> Int? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let remaining = s.first == "-" || s.first == "−"
        if remaining || s.first == "+" { s.removeFirst() }
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var value = 0
        for (i, p) in parts.enumerated() {
            guard p.allSatisfy(\.isNumber), let n = Int(p), n < (i == 0 ? 100000 : 60) else { return nil }
            value = 60 * value + n
        }
        return remaining ? -value : value
    }

    private mutating func clearFit() {
        seen.removeAll(keepingCapacity: true)
        bounds.removeAll(keepingCapacity: true)
        centering = false
        quality = 0
        lastFit = nil
        pending = nil
        previous = nil
    }

    // At an edge whose settled count is C, the playhead was somewhere in
    // [end - C, end - C + 1). Intersect these absolute constraints before
    // using periodic refinements. A single stale label must not pick a bar.
    private mutating func acquire(_ edge: Edge, end: Double?) -> Double {
        guard let end, end.isFinite, end.rounded() == end,
              let count = edge.count, count > 0 else { return 0 }
        let high = edge.phase - (end - Double(count))
        bounds.append((high - 1, high))
        if bounds.count > 48 { bounds.removeFirst() }
        guard bounds.count >= 8, let low = bounds.map(\.low).max(),
              let high = bounds.map(\.high).min() else { return 0 }
        // Confirm that the interval remains narrow without either extreme
        // reading. A seek or a mismatched section needs new observations.
        let lower = bounds.map(\.low).sorted(by: >)[1]
        let upper = bounds.map(\.high).sorted()[1]
        guard low < high, upper - lower < 0.16,
              max(abs(lower), abs(upper)) < 1.25 else { return 0 }
        let shift = (low + high) / 2
        bar -= shift
        moved += shift * period
        corrections += 1
        provisional = false
        clearFit()
        return shift * period
    }

    /// Returns the wall-clock correction in seconds, positive for later.
    /// Initial acquisition can replace a midpoint guess. Once acquired,
    /// corrections are limited to 25 ms per new observation.
    /// Missing labels never count as evidence that a second held no bar.
    @discardableResult
    mutating func sample(clock: String, count: Int?, at t: ContinuousClock.Instant, sectionEnd: Double? = nil) -> Double {
        if let lastPoll, t <= lastPoll { return 0 }
        let gap = lastPoll.map { Self.span($0, t) } ?? 0
        lastPoll = t
        if gap > 2 || lastFit.map({ Self.span($0, t) > 6 }) == true { clearFit() }
        let parsed = lastClock == clock ? clockValue : Self.seconds(clock)
        lastClock = clock
        guard let second = parsed, let count, (0...10000).contains(count) else {
            clockValue = nil
            clearFit()
            return 0
        }
        defer { clockValue = second }
        guard let old = clockValue else { return 0 }
        if old != second {
            if second != old + 1 {
                clearFit()
                return 0
            }
            // The redraw is only known to lie between the last two polls.
            guard gap <= 0.08 else {
                pending = nil
                previous = nil
                quality = 0
                return 0
            }
            let edge = t.advanced(by: .seconds(-gap / 2))
            pending = Edge(time: edge, phase: bar(at: edge))
            return 0
        }
        // A mid-second count repaint means it was unsafe to pair that
        // label with this edge. Allow a frame or two before the next tick.
        if pending == nil, let previous, count != previous.count,
           Self.span(previous.time, t) < 0.65 {
            clearFit()
            return 0
        }
        guard var edge = pending, Self.span(edge.time, t) >= 0.25 else { return 0 }
        pending = nil
        edge.count = count
        if provisional {
            previous = edge
            return acquire(edge, end: sectionEnd)
        }
        defer { previous = edge }
        guard let start = previous, let before = start.count,
              (0.7...1.35).contains(Self.span(start.time, edge.time)),
              (0.2...0.95).contains(edge.phase - start.phase),
              before == count || before == count + 1 else {
            // Section resets, jumps and missing ticks are not constraints.
            quality = 0
            return 0
        }
        seen.append((start.phase, edge.phase, before != count))
        if seen.count > 48 { seen.removeFirst() }
        lastFit = t
        let shift = fit()
        edge.phase -= shift
        return shift * period
    }

    /// Each display second contributes an arc of possible phases on the bar
    /// circle. Score all arcs at once using range additions. This keeps work
    /// bounded even when polling two decks during automation.
    private mutating func fit() -> Double {
        quality = 0
        let changes = seen.filter(\.changed).count
        guard changes >= 3, seen.count - changes >= 2 else { return 0 }
        let bins = 1024
        func bin(_ b: Double) -> Int { Int((b - floor(b)) * Double(bins)) % bins }
        var votes = [Int](repeating: 0, count: bins)
        var running = 0
        for o in seen {
            // Shift s crosses a line when s falls in (from, to] modulo 1.
            let left = bin(o.changed ? o.from : o.to), right = bin(o.changed ? o.to : o.from)
            if left > right { running += 1 }
            votes[left] += 1
            votes[right] -= 1
        }
        var best = 0
        for i in votes.indices {
            running += votes[i]
            votes[i] = running
            best = max(best, running)
        }
        guard best >= seen.count - seen.count / 12 else { return 0 }
        // Express the winning interval around zero. Disconnected solutions
        // and a half-bar ambiguity must never steer the grid.
        let winners = votes.indices.filter { votes[$0] == best }.map { $0 < bins / 2 ? $0 : $0 - bins }
        guard let lo = winners.min(), let hi = winners.max(), hi - lo + 1 == winners.count else { return 0 }
        let width = Double(winners.count) / Double(bins)
        let center = Double(lo + hi + 1) / (2 * Double(bins))
        guard width < 0.16, abs(center) < 0.35 else { return 0 }

        // Keep a good anchor anywhere inside the feasible interval. Don't
        // chase a few milliseconds of frame jitter or jump to a distant fit.
        let outside = abs(center) - width / 2
        if outside * period > 0.008 { centering = true }
        let aim = width < 0.085 ? center : (center < 0 ? -1 : 1) * max(0, outside + 0.006)
        let limit = 0.025 / period
        let shift = centering ? min(limit, max(-limit, aim)) : 0
        if abs(aim) <= limit { centering = false }
        uncertainty = width / 2 + abs(center - shift) + 0.020 / period
        quality = min(1, Double(seen.count) / 14) * Double(best) / Double(seen.count)
            * max(0, 1 - uncertainty * 5)
        guard shift != 0 else { return 0 }
        bar -= shift
        for i in seen.indices {
            seen[i].from -= shift
            seen[i].to -= shift
        }
        corrections += 1
        moved += shift * period
        return shift
    }

    func confidence(at t: ContinuousClock.Instant) -> Double {
        guard let lastFit, (0...1.6).contains(Self.span(lastFit, t)),
              let lastPoll, (0...0.25).contains(Self.span(lastPoll, t)) else { return 0 }
        return quality
    }

    /// Signed nearest-bar offset. Keeping whole beats visible prevents
    /// treating a one-beat slip as a tiny nudge. Call only on fresh fits.
    func phaseOffset(to incoming: BarGrid, at t: ContinuousClock.Instant) -> Double? {
        guard confidence(at: t) > 0, incoming.confidence(at: t) > 0 else { return nil }
        let delta = bar(at: t) - incoming.bar(at: t)
        return (delta - delta.rounded()) * period * 1000
    }

    func drift(to incoming: BarGrid, at t: ContinuousClock.Instant) -> PhraseDrift? {
        let score = min(confidence(at: t), incoming.confidence(at: t))
        guard let ms = phaseOffset(to: incoming, at: t) else { return nil }
        let rate = (1 - period / incoming.period) * 1000
        let error = (uncertainty + incoming.uncertainty) * period * 1000
        // Never wrap an entire beat slip into a seemingly small correction.
        let safe = score >= 0.75 && abs(rate) <= 3 && abs(ms) > error + 15 &&
            abs(ms) + error < 0.45 * period * 250
        return PhraseDrift(offsetMs: ms, rateMsPerSecond: rate, uncertaintyMs: error,
                           confidence: score, canCorrect: safe)
    }
}
