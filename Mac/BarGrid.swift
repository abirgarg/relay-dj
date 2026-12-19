import Foundation

/// A playing deck's bar grid in wall-clock time.
///
/// djay refreshes its bar countdown only once a second, together with its
/// clock display, so a countdown change on its own is up to a second late.
/// The grid instead starts from a bar line Relay knows exactly (a deck it
/// started on a section start, or a deck djay's quantize started on the beat),
/// runs at the deck's tempo, and is fitted to every second djay shows: a
/// second in which the countdown changed held exactly one bar line, the
/// others none. Because a bar is not a whole number of seconds, those seconds
/// pin the grid down a little more with every bar.
struct BarGrid {
    private(set) var anchor: ContinuousClock.Instant
    private(set) var bar: Double              // bar number at the anchor (0 = the song's first downbeat)
    private(set) var period: Double           // seconds per bar at the current tempo
    private(set) var corrections = 0
    private(set) var moved = 0.0              // total seconds the fit has shifted the grid

    // Display seconds seen so far, in this grid's bar numbers.
    private var seen = [(from: Double, to: Double, changed: Bool)]()
    private var lastClock: String?
    private var lastCount: Int?
    private var ticks = [ContinuousClock.Instant]()
    private var changes = [ContinuousClock.Instant]()
    private var processed = 0

    init(anchor: ContinuousClock.Instant, bar: Double, period: Double) {
        self.anchor = anchor; self.bar = bar; self.period = max(0.5, period)
    }

    private static func span(_ a: ContinuousClock.Instant, _ b: ContinuousClock.Instant) -> Double {
        let c = (b - a).components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
    func time(ofBar k: Double) -> ContinuousClock.Instant { anchor.advanced(by: .seconds((k - bar) * period)) }
    func bar(at t: ContinuousClock.Instant) -> Double { bar + Self.span(anchor, t) / period }

    /// A tempo change keeps the phase: the grid pivots on the present moment.
    mutating func retime(_ newPeriod: Double, at t: ContinuousClock.Instant) {
        guard newPeriod > 0.5, abs(newPeriod - period) / period > 0.0002 else { return }
        bar = bar(at: t); anchor = t; period = newPeriod
    }

    /// One reading of djay's clock and bar countdown, taken every few
    /// milliseconds. Returns how far (seconds, + = later) the grid moved.
    @discardableResult
    mutating func sample(clock: String, count: Int?, at t: ContinuousClock.Instant) -> Double {
        if let last = lastClock, clock != last, !clock.isEmpty { ticks.append(t) }
        if let c = count, let last = lastCount, c != last { changes.append(t) }
        if !clock.isEmpty { lastClock = clock }
        if let c = count { lastCount = c }
        var shift = 0.0
        // A second is settled a quarter second after its closing tick: the
        // countdown is redrawn with the clock, at most a frame or two later.
        while processed + 1 < ticks.count, Self.span(ticks[processed + 1], t) > 0.25 {
            let from = ticks[processed], to = ticks[processed + 1]
            let changed = changes.contains { Self.span(to, $0) > -0.03 && Self.span(to, $0) < 0.25 }
            shift += observe(from: from, to: to, changed: changed)
            processed += 1
        }
        if ticks.count > 90 { let drop = ticks.count - 60; ticks.removeFirst(drop); processed = max(0, processed - drop) }
        if changes.count > 60 { changes.removeFirst(changes.count - 40) }
        return shift
    }

    private mutating func observe(from: ContinuousClock.Instant, to: ContinuousClock.Instant, changed: Bool) -> Double {
        let a = bar(at: from), b = bar(at: to)
        guard b - a > 0.2, b - a < 0.95 else { return 0 }      // only whole display seconds
        seen.append((a, b, changed))
        if seen.count > 48 { seen.removeFirst(seen.count - 48) }
        func violations(_ s: Double) -> Int {
            seen.reduce(0) { v, o in
                let lines = Int((o.to - s).rounded(.down)) - Int((o.from - s).rounded(.down))
                return v + ((o.changed ? lines != 1 : lines != 0) ? 1 : 0)
            }
        }
        if violations(0) == 0 { return 0 }
        // Shifts (in bars) that fit every second seen. The truth is inside the
        // run nearest the current grid: aim for its middle once it is narrow,
        // otherwise step just inside its near edge.
        let candidates = stride(from: -0.55, through: 0.55, by: 0.002).map { ($0, violations($0)) }
        let fewest = candidates.map(\.1).min() ?? 0
        let fits = candidates.filter { $0.1 == fewest }.map(\.0)
        guard let nearest = fits.min(by: { abs($0) < abs($1) }) else { return 0 }
        var lo = nearest, hi = nearest
        while fits.contains(where: { abs($0 - (lo - 0.002)) < 1e-9 }) { lo -= 0.002 }
        while fits.contains(where: { abs($0 - (hi + 0.002)) < 1e-9 }) { hi += 0.002 }
        let width = hi - lo
        let target = width < 0.16 ? (lo + hi) / 2 : (nearest > 0 ? min(hi, nearest + 0.03) : max(lo, nearest - 0.03))
        let best = (s: target, v: fewest)
        guard best.s != 0 else { return 0 }
        bar -= best.s
        seen = seen.map { ($0.from - best.s, $0.to - best.s, $0.changed) }
        corrections += 1
        moved += best.s * period
        return best.s * period
    }
}
