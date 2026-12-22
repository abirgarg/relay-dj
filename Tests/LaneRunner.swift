// Virtual time, genuine ramp code. A "send" only schedules a change. Readback
// can be delayed, missing, frozen or inconsistent with the predicted increment.
import Foundation

@main
struct LaneRunner {
    struct Sim {
        var ramp: Ramp
        let origin: ContinuousClock.Instant     // a retargeted ramp starts later
        var q: Double
        var learn: Bool
        let hardware: Double
        var position: Double
        var completed = false
        var lastRead = -1
        var sends = 0
        var deliveries = [(Int, Double)]()
        var swallowed = Set<Int>()             // presses djay ignores, by number

        init(_ lane: Lane, _ start: ContinuousClock.Instant, _ from: Double, _ to: Double, _ seconds: Double,
             _ hardware: Double, _ curve: Curve, learn: Bool = false) {
            self.ramp = Ramp(lane: lane, from: from, to: to, start: start, seconds: seconds,
                             curve: curve, sent: from, lastRead: start)
            self.origin = start
            self.hardware = hardware
            q = learn ? 0.05 : hardware
            position = from
            self.learn = learn
        }

        mutating func tick(_ ms: Int, delay: Int = 16, frozen: Bool = false, unavailable: Bool = false) throws {
            if completed { return }
            while let event = deliveries.first, event.0 <= ms {
                position = min(1, max(ramp.lane.kind == "tempo" ? -0.5 : 0, position + event.1))
                deliveries.removeFirst()
            }
            let gap = ramp.lane == .crossfader ? 0.012 : ramp.lane.kind == "tempo" ? 0.04 : 0.015
            let target = origin.advanced(by: .milliseconds(ms))
            var slice = ramp
            let result = try slice.advance(at: target, quantum: q, learn: learn, gap: gap, read: {
                lastRead = ms
                if unavailable { return nil }
                // djay shows tempo rounded to 0.1 %.
                return ramp.lane.kind == "tempo" ? (position * 1000).rounded() / 1000 : position
            }, send: { up in
                sends += 1
                if !frozen && !swallowed.contains(sends) { deliveries.append((ms + delay, up ? hardware : -hardware)) }
            })
            ramp = slice
            if let step = result.quantum { q = step; learn = false }
            if result.finished {
                precondition(lastRead == ms, "finished without fresh readback")
                // Under 100 BPM a press is wider than what the display can tell.
                let coarse = ramp.lane.kind == "tempo" && hardware > 0.001
                let slack = coarse ? hardware * 0.501 + ramp.lane.displayError : max(hardware * 0.501, ramp.lane.displayError + 0.000001)
                precondition(abs(position - ramp.to) <= slack, "wrong final reading")
                precondition(deliveries.isEmpty, "finished while steps were still queued")
                completed = true
            }
        }
    }

    static func main() throws {
        let start = ContinuousClock.now
        for curve in [Curve.linear, .constantPower, .sCurve, .easeIn, .easeOut, .exp, .log] {
            precondition(curve.at(0) == 0 && abs(curve.at(1) - 1) < 0.000001)
            for latency in [8, 16, 48, 96, 160] {
                var live = [
                    Sim(.crossfader, start, 0, 1, 4, 0.02, curve),
                    Sim(.crossfader, start, 1, 0, 4, 0.02, curve),
                    Sim(.eq(0, .low), start, 0.5, 0.13, 2, 0.05, curve, learn: true),
                    Sim(.eq(1, .mid), start, 0.25, 0.5, 3, 0.025, curve, learn: true),
                    Sim(.volume(1), start, 1, 0.87, 1, 0.01, curve, learn: true),
                    Sim(.gain(0), start, 0.42, 0.52, 1, 0.02, curve, learn: true),
                    Sim(.filter(0), start, 0.5, 0.7, 2, 0.05, curve, learn: true),
                    Sim(.tempo(1), start, -0.022, 0, 3, Lane.tempoStep(bpm: 128), curve)
                ]
                for ms in stride(from: 0, through: 5200, by: 8) {
                    for i in live.indices { try live[i].tick(ms, delay: latency) }
                }
                precondition(live.allSatisfy { $0.completed && $0.sends > 0 })
            }
            print("PASS \(curve) · 8 concurrent lanes · 5 readback delays")
        }
        for learning in [true, false] {
            for unreadable in [true, false] {
                var sim = Sim(.volume(1), start, 1, 0.5, 0.6, 0.05, .sCurve, learn: learning)
                var failed = false
                do {
                    for ms in stride(from: 0, through: 5000, by: 8) {
                        try sim.tick(ms, frozen: true, unavailable: unreadable)
                    }
                } catch is BridgeIssue { failed = true }
                precondition(failed && !sim.completed, "unconfirmed ramp must not pass")
            }
        }
        for direction in [false, true] {
            let begin = direction ? 0.0 : 1.0
            var sim = Sim(.crossfader, start, begin, 1 - begin, 4, 0.02, .linear)
            for ms in stride(from: 0, through: 600, by: 8) { try sim.tick(ms) }
            let count = sim.sends
            sim.position = direction ? 0.84 : 0.16
            do {
                try sim.tick(800)
                fatalError("Manual forward takeover accepted")
            } catch is CrossfaderTakeover { precondition(sim.sends == count) }
            sim.position = begin
            do { try sim.tick(808); fatalError("Manual reversal accepted") }
            catch is CrossfaderTakeover { precondition(sim.sends == count) }
        }
        // A delayed key can arrive well after 250 ms. Retrying it would
        // overshoot this interior target even if the first reading passes.
        for target in [0.48, 0.52] {
            var sim = Sim(.crossfader, start, 0.5, target, 0, 0.02, .linear)
            for ms in stride(from: 0, through: 480, by: 8) { try sim.tick(ms, delay: 320) }
            precondition(sim.completed && sim.sends == 1 && sim.deliveries.isEmpty)
        }
        var missing = Sim(.crossfader, start, 0.5, 0.52, 0, 0.02, .linear)
        do {
            for ms in stride(from: 0, through: 1000, by: 8) { try missing.tick(ms, frozen: true) }
            fatalError("Missing dispatch accepted")
        } catch is BridgeIssue { precondition(missing.sends == 1 && !missing.completed) }

        // One tempo press is 0.1 BPM, behind a 0.1 % display. Long meetings must
        // arrive at any song's BPM, from any hidden offset (SYNC leaves arbitrary pitches).
        precondition(abs(60 * Lane.tempoStep(bpm: 134) - 0.0448) < 0.0001)
        precondition(abs(60 * Lane.tempoStep(bpm: 140) - 0.0429) < 0.0001)
        precondition([nil, 0, -5, .nan, 900].allSatisfy { Lane.tempoStep(bpm: $0) == 0.0008 })
        for bpm in [62.0, 70, 80, 87, 90, 95, 98, 99, 100, 110, 120, 128, 134, 140, 150, 174] {
            let step = Lane.tempoStep(bpm: bpm)
            for goal in [-0.043, -0.022, -0.001, 0.001, 0.021, 0.042] {
                for hidden in [-0.00045, -0.0002, 0, 0.0003, 0.00049] {
                    for latency in [8, 48, 160] {
                        var sim = Sim(.tempo(1), start, 0, goal, 8, step, .sCurve)
                        sim.position = hidden
                        for ms in stride(from: 0, through: 11000, by: 8) { try sim.tick(ms, delay: latency) }
                        precondition(sim.completed, "tempo \(goal) from \(hidden) at \(bpm) BPM never arrived")
                        precondition(sim.sends <= Int(abs(goal) / step) + 6, "tempo hunted: \(sim.sends)")
                    }
                }
            }
        }
        // Quick rides at every BPM, with djay's display trailing the presses.
        for bpm in [100.0, 110, 120, 128, 134, 140, 150, 174] {
            for curve in [Curve.linear, .constantPower, .sCurve, .easeIn, .easeOut, .exp, .log] {
                for latency in [8, 48, 96, 160] {
                    var sim = Sim(.tempo(1), start, -0.022, 0, 3, Lane.tempoStep(bpm: bpm), curve)
                    for ms in stride(from: 0, through: 7000, by: 8) { try sim.tick(ms, delay: latency) }
                    precondition(sim.completed, "\(curve) at \(bpm) BPM never arrived")
                }
            }
        }
        // Set 19: counting 1/12 % per press on a 140 BPM song ends in the live
        // failure, "stopped following its automation".
        var miscounted = false
        for goal in [-0.043, -0.022, 0.021, 0.042] {
            var sim = Sim(.tempo(1), start, 0, goal, 8, Lane.tempoStep(bpm: 140), .sCurve)
            sim.q = 0.01 / 12
            do { for ms in stride(from: 0, through: 13000, by: 8) { try sim.tick(ms, delay: 48) } }
            catch is BridgeIssue { miscounted = true }
        }
        precondition(miscounted, "the replay no longer shows what a wrong step does")
        // Set 21: djay swallowed a tempo key during a ride and the mix ended.
        for bpm in [120.0, 128, 140] {
            for lost in [Set([9]), Set([7, 24]), Set([12, 13])] {
                for goal in [0.03, -0.028] {
                    var sim = Sim(.tempo(1), start, 0, goal, 8, Lane.tempoStep(bpm: bpm), .sCurve)
                    sim.swallowed = lost
                    for ms in stride(from: 0, through: 11900, by: 8) { try sim.tick(ms, delay: 48) }
                    precondition(sim.completed, "a swallowed key ended the ride at \(bpm)")
                    // One lost press can hide in djay's rounding: the ride makes
                    // up for it at the end without noticing. Two can't.
                    precondition(lost.count == 1 || sim.ramp.lostSteps > 0, "two lost keys went unseen at \(bpm)")
                }
            }
        }
        print("PASS · tempo arrives through a rounded display")
        // A step learned too small (a rounded display): adopt the reading and
        // never travel more than the presses of one read interval past the goal.
        for up in [true, false] {
            let goal = up ? 0.8 : 0.2
            var sim = Sim(.eq(0, .low), start, 0.5, goal, 3, 0.05, .linear)
            sim.q = 0.03
            var past = 0.0
            for ms in stride(from: 0, through: 6500, by: 8) {
                try sim.tick(ms)
                past = max(past, (sim.position - goal) * (up ? 1 : -1))
            }
            precondition(sim.completed && past <= 0.051, "small learned step overshot by \(past)")
        }
        // Retarget mid-flight, onwards and backwards, with late readings and
        // with the step size still being measured.
        for latency in [16, 96, 160, 320] {
            for learn in [true, false] {
                for turn in stride(from: 24, through: 1000, by: 40) {
                    for goal in [0.2, 0.9] {
                        var sim = Sim(.volume(1), start, 0.4, 0.8, 1.5, 0.025, .linear, learn: learn)
                        for ms in stride(from: 0, to: turn, by: 8) { try sim.tick(ms, delay: latency) }
                        let old = sim.ramp
                        sim.ramp = Ramp(lane: old.lane, from: old.sent, to: goal,
                                        start: start.advanced(by: .milliseconds(turn)), seconds: 1.5, curve: .linear,
                                        sent: old.sent, lastRead: start.advanced(by: .milliseconds(turn)))
                        sim.ramp.inherit(old)
                        for ms in stride(from: turn, through: turn + 5000, by: 8) { try sim.tick(ms, delay: latency) }
                        precondition(sim.completed && abs(sim.position - goal) < 0.013,
                                     "retarget lost: \(latency) \(learn) \(turn) \(goal)")
                    }
                }
            }
        }
        print("PASS · small learned step and mid-flight retargets")

        // djay redraws: the reading is gone for a moment, and a press is
        // refused halfway through a burst. The sweep holds still, carries on
        // from the presses that went out, and arrives. A longer gap ends it.
        for lane in [Lane.crossfader, .eq(0, .low), .tempo(1)] {
            let step = lane == .tempo(1) ? Lane.tempoStep(bpm: 128) : lane == .crossfader ? 0.02 : 0.05
            for learn in [false, true] where !learn || lane == .eq(0, .low) {
                for gap in [200, 480, 1000] {
                    let goal = lane == .tempo(1) ? 0.03 : 1.0
                    var ramp = Ramp(lane: lane, from: 0, to: goal, start: start, seconds: 3, curve: .linear, sent: 0, lastRead: start)
                    var position = 0.0, q = step, unknown = learn, sends = 0, refused = 0, done = false, lost = false
                    for ms in stride(from: 0, through: 6500, by: 8) where !done && !lost {
                        let now = start.advanced(by: .milliseconds(ms)), hidden = (1000..<1000 + gap).contains(ms)
                        do {
                            let result = try ramp.advance(at: now, quantum: q, learn: unknown, gap: 0.015, read: {
                                hidden ? nil : lane == .tempo(1) ? (position * 1000).rounded() / 1000 : position
                            }, send: { up in
                                // Every seventh press is refused before it goes out.
                                sends += 1
                                if sends % 7 == 0 { refused += 1; throw WindowUnavailable() }
                                position = min(1, max(0, position + (up ? step : -step)))
                            })
                            if let learned = result.quantum { q = learned; unknown = false }
                            done = result.finished
                        } catch is WindowUnavailable {
                        } catch is BridgeIssue { lost = true }
                    }
                    precondition(lost == (gap > 600) && done == !lost && (lost || refused > 1), "\(lane) \(learn) \(gap): \(position)")
                    if done { precondition(abs(position - goal) <= max(step * 0.501, lane.displayError + 0.000001), "\(lane) \(gap): \(position)") }
                }
            }
        }
        print("PASS · short redraws hold a sweep, long ones end it")

        func instant(_ ms: Int) -> ContinuousClock.Instant { start.advanced(by: .milliseconds(ms)) }
        var slow = Ramp(lane: .tempo(0), from: 0, to: 0.006, start: start, seconds: 0,
                        curve: .linear, sent: 0, lastRead: start)
        var sent = 0
        for ms in [0, 64, 96] {
            _ = try slow.advance(at: instant(ms), quantum: 0.001, learn: false, gap: 0.04,
                                 sentAt: { instant(ms + 56) }, read: { nil }, send: { _ in sent += 1 })
            precondition(sent == (ms < 96 ? 2 : 4), "gap started before the slow dispatch")
        }

        var pulses = PulseSchedule()
        func wake(_ ms: Int) -> ContinuousClock.Instant {
            pulses.wake(at: instant(ms), active: true, interval: .milliseconds(8))
        }
        precondition(wake(0) == instant(8) && !pulses.take(at: instant(3)))
        precondition(wake(4) == instant(8) && pulses.take(at: instant(9)))
        precondition(wake(12) == instant(16) && pulses.take(at: instant(46)))
        precondition(!pulses.take(at: instant(47)) && wake(48) == instant(54))
        _ = pulses.wake(at: instant(49), active: false, interval: .milliseconds(50))
        precondition(wake(100) == instant(108))
        precondition(pulses.take(at: instant(115)) && wake(116) == instant(123))
        print("PASS · delayed input, missing input, dispatch gap and pulse cadence")
        var hist = TickHistogram()
        for _ in 0..<20000 { hist.insert(milliseconds: 8) }
        for _ in 0..<300 { hist.insert(milliseconds: 22) }
        precondition(hist.percentiles["p99"] == 22)
        print("PASS · frozen and unreadable controls rejected, late jitter retained")
    }
}
