import SwiftUI

// Real-time mixing feedback. The engine publishes LiveMix about four times
// per second. Only the section maps animate between snapshots.
let relayLime = Color(red: 0.82, green: 1, blue: 0.34)
let relaySurface = Color(red: 0.095, green: 0.099, blue: 0.105)
let relayInk = Color(red: 0.041, green: 0.043, blue: 0.046)
let relayRaised = Color(red: 0.13, green: 0.135, blue: 0.145)

struct DeckReadout: Equatable {
    var title = ""
    var artist = ""
    var bpm: Double?
    var key = ""
    var elapsed: Double?
    var remaining: Double?
    var state = "Idle"          // Idle, Loading, Loaded, Starting, Playing, Pausing, Paused
    var playKnown = false
    var volume: Double?
    var transport: String {
        if !playKnown && (state == "Playing" || state == "Paused" || !title.isEmpty && state == "Idle") {
            return "Unknown"
        }
        return state
    }
    var sync = false
    var loop = ""
    var eq: [Double?] = [nil, nil, nil]   // low, mid, high: 0 … 1 of the knob range
    var live = false
    var sections = [SongSection]()      // the song's structure from djay's labels
    var section: Int?                   // the section playing now
    var sectionName = ""
    var barsLeft: Int?
    var filter: Double?
    var grid: SectionGrid?
    var moveBar: Double?                // key moment, in song bars (bar 0 = first downbeat after Trim)
    var entryBar: Double?               // incoming deck's cue point for the planned move
    var stepMarks = [StepMark]()        // the planned move's steps on this deck, in song bars
    var mapComplete = false              // false while `sections` is a verified prefix

    var progress: Double? {
        guard let e = elapsed, let r = remaining, e + r > 1 else { return nil }
        return max(0, min(1, e / (e + r)))
    }
}

struct PlanStep: Equatable, Identifiable {
    var id: Int
    var title: String
    var artist: String
    var bpm: Double
    var key: String
    var energy: Double
    var link: String            // e.g. "Harmonic +1 · Tempo +1.6%"
}

struct LiveMix: Equatable {
    var decks = [DeckReadout(), DeckReadout()]
    var crossfader: Double?     // 0 = left … 1 = right
    var technique = ""
    var detail = ""
    var steps = [String]()
    var stepIndex = -1
    var countdown: Int?
    var handoffs = 0
    var accent = ""
    var accentCount = 0
    var nowIndex = -1
    var next = ""               // the planned move and where it lands
    var moveFinished: Bool { accent.isEmpty && !technique.isEmpty && stepIndex >= steps.count }
    var moveTitle: String {
        if !accent.isEmpty { return accent }
        if moveFinished { return "Last mix · " + technique }
        if !technique.isEmpty { return technique }
        return next.isEmpty ? "" : "Next · " + next
    }
    var timing: String? {
        guard !moveFinished else { return nil }
        if let k = toKey, k >= 0 { return k == 0 ? "Key moment now" : "Key moment in \(k) bar\(k == 1 ? "" : "s")" }
        return countdown.map { "Next move in \($0)s" }
    }
    var toKey: Int?              // bars to the planned move's key moment
}

func clock(_ seconds: Double?) -> String {
    guard let s = seconds, s.isFinite, abs(s) < Double(Int32.max) else { return "–:––" }
    let t = Int(abs(s).rounded(.down))
    if t >= 3600 { return String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) }
    return String(format: "%d:%02d", t / 60, t % 60)
}

func controlPercent(_ position: Double?) -> String {
    guard let position, (0...1).contains(position) else { return "—" }
    return "\(Int((position * 100).rounded()))%"
}

/// Use the runner's monotonic music deadline. The connection allowance
/// and any time spent parking the decks are outside the requested set.
struct SetClock: View {
    let deadline: ContinuousClock.Instant
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let delta = (deadline - ContinuousClock.now).components
            let remaining = max(0, ceil(Double(delta.seconds) + Double(delta.attoseconds) / 1e18))
            VStack(alignment: .trailing, spacing: 1) {
                Text(clock(remaining)).font(.title2.monospacedDigit().bold())
                Text("SET LEFT").font(.caption2.bold()).foregroundStyle(.secondary)
            }.fixedSize()
        }
    }
}

struct DeckCard: View {
    var active: Bool
    private var playing: Bool { active && deck.transport == "Playing" }
    let deck: DeckReadout
    let index: Int
    var move = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(index == 0 ? "DECK 1" : "DECK 2").font(.caption.monospaced().bold()).foregroundStyle(.secondary)
                Spacer()
                if deck.sync { badge("SYNC") }
                if !deck.loop.isEmpty { badge("LOOP " + deck.loop) }
                badge(deck.transport.uppercased(), strong: playing)
            }
            Text(deck.title.isEmpty ? "No track" : deck.title)
                .font(.system(size: 17, weight: .semibold)).lineLimit(1)
                .foregroundStyle(deck.title.isEmpty ? .secondary : .primary)
            Text(deck.artist.isEmpty ? " " : deck.artist).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                metric(deck.bpm.map { String(format: "%.1f", $0) } ?? "—", "BPM")
                metric(deck.key.isEmpty ? "—" : deck.key, "KEY")
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(clock(deck.elapsed)).font(.system(size: 15, weight: .medium, design: .monospaced))
                    Text(deck.remaining == nil ? "–:––" : "−" + clock(deck.remaining)).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule().fill(playing ? relayLime : Color.white.opacity(0.35))
                        .frame(width: g.size.width * CGFloat(deck.progress ?? 0))
                        .animation(.linear(duration: 0.25), value: deck.progress)
                }
            }.frame(height: 5)
            if active || !deck.sections.isEmpty || !deck.sectionName.isEmpty {
                SectionStrip(sections: deck.sections, current: deck.section, left: deck.barsLeft,
                             label: deck.sectionName, grid: deck.grid,
                             overlay: move.isEmpty ? nil : MoveOverlay(key: deck.moveBar, entry: deck.entryBar, steps: deck.stepMarks),
                             move: move, playing: playing, complete: deck.mapComplete).equatable()
            }
            HStack(spacing: 10) {
                ForEach(0..<3, id: \.self) { band in
                    EQBar(label: ["LOW", "MID", "HIGH"][band], value: deck.eq[band])
                }
                EQBar(label: "FILTER", value: deck.filter)
                EQBar(label: "LINE", value: deck.volume)
            }
            .help("Control positions in djay. LINE shows the channel fader. A dash means the control was unreadable.")
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(relaySurface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(playing ? relayLime.opacity(0.75) : Color.white.opacity(0.06), lineWidth: playing ? 1.5 : 1))
        .animation(.easeOut(duration: 0.2), value: deck.live)
        .accessibilityElement(children: .combine)
    }
    private func badge(_ text: String, strong: Bool = false) -> some View {
        Text(text).font(.system(size: 10, weight: .bold, design: .monospaced))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(strong ? relayLime : Color.white.opacity(0.08), in: Capsule())
            .foregroundStyle(strong ? Color.black : .secondary)
    }
    private func metric(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(label).font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
        }
    }
}

/// One planned step drawn on a deck's strip.
struct StepMark: Hashable {
    enum Kind: String {
        case play, fader, eq, filter, loop, pad, tempo, other

        init(action: String) {
            let ns = action.split(separator: ".").first.map(String.init) ?? action
            switch ns {
            case "play", "cutTo", "transition": self = .play
            case "xf", "slam", "xfade", "fade", "fader", "pause": self = .fader
            case "eq", "eqKill", "eqRestore", "lowKill", "lowRestore": self = .eq
            case "knob", "fx", "fxtab", "filterStep", "fxOn", "fxOff", "brake": self = .filter
            case "loop", "loopSet", "loopHalf", "loopOff", "roll": self = .loop
            case "pad": self = .pad
            case "tempo", "sync", "jog": self = .tempo
            default: self = .other
            }
        }

        var color: Color {
            switch self {
            case .play: return relayLime
            case .fader: return .white
            case .eq: return .orange
            case .filter: return Color(red: 0.76, green: 0.59, blue: 1)
            case .loop: return Color(red: 0.33, green: 0.83, blue: 0.86)
            case .pad: return Color(red: 1, green: 0.42, blue: 0.75)
            case .tempo: return Color(red: 0.45, green: 0.6, blue: 1)
            case .other: return .gray
            }
        }
    }
    var bar: Double
    var kind: Kind
}

/// The planned move as it lands on one deck, in that deck's song bars.
struct MoveOverlay: Equatable {
    var key: Double?
    var entry: Double?
    var steps: [StepMark]
}

/// A grid sample is immutable between engine refreshes. Sampling it from a
/// TimelineView doesn't invalidate the playlist, log, HUD or engine.
/// `carry` is the gap between the previous sample's extrapolation and this
/// reading; it decays over 250 ms so the playhead glides instead of hopping.
struct SectionGrid: Equatable {
    let anchor: ContinuousClock.Instant
    let bar: Double
    let period: Double
    var carry = 0.0

    static let glide = 0.25

    func age(at time: ContinuousClock.Instant) -> Double {
        let elapsed = (time - anchor).components
        return max(0, Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
    }

    func position(at time: ContinuousClock.Instant) -> Double {
        let a = age(at: time)
        return bar + min(5, a) / period + carry * max(0, 1 - a / Self.glide)
    }
}

extension DeckReadout {
    mutating func updateGrid(_ sample: (bar: Double, period: Double)?) {
        guard let sample, sample.bar.isFinite, sample.period.isFinite, sample.period > 0 else {
            grid = nil
            return
        }
        let now = ContinuousClock.now
        // Preserve the same value across redundant refreshes. A new timestamp
        // alone must not publish a new mix on every tick.
        if let grid, grid.age(at: now) < 1, grid.period == sample.period,
           abs(grid.bar + grid.age(at: now) / grid.period - sample.bar) < 0.01 { return }
        // Small corrections glide; a seek or a reload (a bar or more) snaps.
        let drift = grid.map { $0.position(at: now) - sample.bar } ?? 0
        grid = SectionGrid(anchor: now, bar: sample.bar, period: sample.period,
                           carry: abs(drift) < 1 ? drift : 0)
    }
}

/// A waveform-style section map. djay exposes no samples, so height is the
/// role's energy estimate (SectionRole), never measured amplitude. One
/// column per beat, taller on the downbeat. Colour is the role.
struct SectionStrip: View, Equatable {
    let sections: [SongSection]
    let current: Int?
    var left: Int?
    var label = ""
    var grid: SectionGrid?
    var overlay: MoveOverlay?
    var move = ""
    var playing = false
    var complete = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func == (a: Self, b: Self) -> Bool {
        a.sections == b.sections && a.current == b.current && a.left == b.left &&
        a.label == b.label && a.grid == b.grid && a.overlay == b.overlay &&
        a.move == b.move && a.playing == b.playing && a.complete == b.complete
    }

    private struct Span {
        var start: Double
        var end: Double
        var name: String
        var role: SectionRole
        var color: Color
        var energyIn: Double
        var energyOut: Double
        var known: Bool
        var vocal: Bool
    }

    private var spans: [Span] {
        var bar = 0.0
        return sections.compactMap { section in
            let role = SectionRole(section.name)
            guard role != .trim, section.bars > 0 else { return nil }
            let end = bar + Double(section.bars)
            defer { bar = end }
            let energy = role.energy ?? 0.5
            return Span(start: bar, end: end, name: section.name, role: role, color: Self.color(role),
                        energyIn: role == .build ? 0.4 : energy, energyOut: role == .build ? 1 : energy,
                        known: role.energy != nil, vocal: SectionRole.likelyVocal(section.name))
        }
    }

    private var measuredBar: Double? {
        guard let current, sections.indices.contains(current) else { return nil }
        let start = sections.prefix(current).reduce(0) { $0 + ($1.name.lowercased() == "trim" ? 0 : $1.bars) }
        let length = sections[current].bars
        return Double(start + max(0, length - (left ?? length)))
    }

    var body: some View {
        let spans = spans
        let fallback = measuredBar
        let running = playing && grid != nil
        let overlay = overlay
        let mapEnd = complete ? nil : spans.last?.end
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !running || reduceMotion)) { _ in
            let position = spans.isEmpty ? nil : (running ? grid?.position(at: .now) : (fallback ?? grid?.bar))
            let here = position.flatMap { bar in spans.first { $0.start <= bar && bar < $0.end } }
            let name = here?.name ?? label
            let countdown = here.map { Int(ceil($0.end - (position ?? 0))) } ?? left
            VStack(spacing: 3) {
                HStack(spacing: 5) {
                    Text(name.isEmpty ? "SECTIONS" : name.uppercased())
                        .foregroundStyle(here?.color ?? .secondary)
                    if here?.vocal == true { Text("VOX?").foregroundStyle(Self.vocalColor) }
                    if let countdown {
                        Text("\(countdown) BAR\(countdown == 1 ? "" : "S")").foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 2)
                    if !move.isEmpty, let target = overlay?.key, let position {
                        let bars = Int(ceil(target - position))
                        if bars >= 0 {
                            Text(move).lineLimit(1).truncationMode(.tail)
                            Text(bars > 0 ? "+\(bars)" : "NOW").foregroundStyle(relayLime)
                                .accessibilityLabel(bars > 0 ? "\(bars) bars ahead" : "Now")
                        }
                    }
                }
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                Canvas(rendersAsynchronously: false) { context, size in
                    guard let position else {
                        let placeholder = Text(sections.isEmpty ? "No section map" : "Waiting for position").font(.caption).foregroundColor(.secondary)
                        context.draw(placeholder, at: CGPoint(x: size.width / 2, y: size.height / 2))
                        return
                    }
                    Self.draw(&context, size: size, spans: spans, bar: position, overlay: overlay, mapEnd: mapEnd)
                }
                .frame(height: 46)
                .background(relayInk, in: RoundedRectangle(cornerRadius: 5))
                .clipShape(RoundedRectangle(cornerRadius: 5))
            }
        }
        .help("Section estimates from djay labels. Pink marks possible vocals. Hatching marks unmapped bars.\n" + sections.map { "\($0.name) \($0.bars)" }.joined(separator: " · ") + (complete ? "" : " · …"))
    }

    static let vocalColor = Color(red: 1, green: 0.42, blue: 0.75)
    static let viewBars = 16.0
    static let behindBars = 4.0

    private static func draw(_ context: inout GraphicsContext, size: CGSize, spans: [Span],
                             bar: Double, overlay: MoveOverlay?, mapEnd: Double?) {
        let unit = size.width / viewBars
        let head = behindBars * unit
        let center = size.height * 0.55
        let reach = (size.height * 0.5) - 6
        let first = bar - behindBars, last = bar + viewBars - behindBars
        func x(_ b: Double) -> CGFloat { head + (b - bar) * unit }
        func rect(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: Color) {
            context.fill(Path(CGRect(x: x, y: top, width: width, height: height)), with: .color(color))
        }
        // Bar ticks, taller every four bars (one phrase every eight).
        var ticks = Path(), strong = Path()
        for i in 0...Int(viewBars) {
            let b = floor(first) + Double(i)
            if b.truncatingRemainder(dividingBy: 4) == 0 {
                strong.addRect(CGRect(x: x(b), y: 0, width: 1, height: size.height))
            } else {
                ticks.addRect(CGRect(x: x(b), y: 0, width: 1, height: 4))
            }
        }
        context.fill(strong, with: .color(.white.opacity(0.13)))
        context.fill(ticks, with: .color(.white.opacity(0.22)))
        let column = max(1, unit / 4 - 1)
        for span in spans where span.end > first && span.start < last {
            let start = max(0, x(span.start))
            let end = min(size.width, x(span.end))
            rect(start, 0, end - start, size.height, span.color.opacity(0.07))
            if end - start > 42 {
                let label = Text(span.name.uppercased()).font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundColor(span.color)
                let resolved = context.resolve(label)
                if resolved.measure(in: size).width < end - start - 8 {
                    context.draw(resolved, at: CGPoint(x: start + 4, y: 6), anchor: .leading)
                }
            }
            // One mirrored column per beat; the envelope is the role's energy.
            var comb = Path()
            let length = span.end - span.start
            for beat in stride(from: max(span.start, floor(first * 4) / 4), to: min(span.end, last), by: 0.25) {
                let level = span.energyIn + (span.energyOut - span.energyIn) * (beat - span.start) / length
                let h = reach * (0.15 + 0.85 * level) * (beat == floor(beat) ? 1 : 0.7)
                comb.addRect(CGRect(x: x(beat) + 0.5, y: center - h, width: column, height: h * 1.6))
            }
            context.fill(comb, with: .color(span.color.opacity(span.known ? 1 : 0.55)))
            if span.vocal {
                rect(start, size.height - 3, end - start, 2, vocalColor.opacity(0.85))
            }
        }
        // Past a verified prefix nothing is known: hatch it.
        if let mapEnd, x(mapEnd) < size.width {
            let from = max(0, x(mapEnd))
            var hatch = Path()
            var hx = from - size.height
            while hx < size.width {
                hatch.move(to: CGPoint(x: hx, y: size.height))
                hatch.addLine(to: CGPoint(x: hx + size.height, y: 0))
                hx += 7
            }
            var clip = context
            clip.clip(to: Path(CGRect(x: from, y: 0, width: size.width - from, height: size.height)))
            clip.stroke(hatch, with: .color(.white.opacity(0.08)), lineWidth: 1)
            rect(from, 0, 1, size.height, .white.opacity(0.35))
        }
        rect(0, 0, head, size.height, .black.opacity(0.46))
        if let overlay {
            // Steps: small ticks along the floor, dimmed once passed.
            for mark in overlay.steps where mark.bar >= first && mark.bar < last {
                let mx = x(mark.bar)
                var tri = Path()
                tri.move(to: CGPoint(x: mx - 3, y: size.height))
                tri.addLine(to: CGPoint(x: mx + 3, y: size.height))
                tri.addLine(to: CGPoint(x: mx, y: size.height - 6))
                tri.closeSubpath()
                context.fill(tri, with: .color(mark.kind.color.opacity(mark.bar < bar ? 0.35 : 1)))
            }
            if let entry = overlay.entry, entry >= first, entry < last {
                let ex = x(entry)
                rect(ex - 0.75, 0, 1.5, size.height, relayLime.opacity(0.9))
                let tag = context.resolve(Text("IN").font(.system(size: 8, weight: .heavy, design: .monospaced))
                    .foregroundColor(relayLime))
                context.draw(tag, at: CGPoint(x: ex + 3, y: size.height - 10), anchor: .leading)
            }
            if let key = overlay.key, key >= first, key < last {
                let marker = x(key)
                rect(marker - 1, 0, 2, size.height, .white)
                var flag = Path()
                flag.move(to: CGPoint(x: marker - 5, y: 0))
                flag.addLine(to: CGPoint(x: marker + 5, y: 0))
                flag.addLine(to: CGPoint(x: marker, y: 7))
                flag.closeSubpath()
                context.fill(flag, with: .color(.white))
            }
        }
        rect(head - 0.75, 0, 1.5, size.height, .white)
    }

    static func color(_ role: SectionRole) -> Color {
        switch role {
        case .build: return .orange
        case .drop, .hook, .groove: return relayLime
        case .break: return Color(red: 0.76, green: 0.59, blue: 1)
        case .intro, .outro: return Color(red: 0.33, green: 0.83, blue: 0.86)
        case .trim: return .gray
        case .verse, .unknown: return Color(red: 0.45, green: 0.6, blue: 1)
        }
    }
    static func color(_ name: String) -> Color { color(SectionRole(name)) }
}

struct EQBar: View {
    let label: String
    let value: Double?
    var body: some View {
        VStack(spacing: 3) {
            Text(label).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    if let value, (0...1).contains(value) {
                        Capsule().fill(value < 0.2 ? Color.orange : relayLime.opacity(0.85))
                            .frame(width: g.size.width * value)
                    }
                    Rectangle().fill(Color.black.opacity(0.7)).frame(width: 1).offset(x: g.size.width / 2)
                }
            }.frame(height: 5)
            Text(controlPercent(value)).font(.caption.monospacedDigit())
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

struct CrossfaderStrip: View {
    let position: Double?
    var body: some View {
        VStack(spacing: 1) {
            HStack {
                Text("Deck 1").font(.caption.bold())
                Spacer()
                Text("CROSSFADER  " + controlPercent(position))
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                Text("Deck 2").font(.caption.bold())
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1)).frame(height: 4)
                    if let p = position, (0...1).contains(p) {
                        RoundedRectangle(cornerRadius: 4).fill(relayLime)
                            .frame(width: 26, height: 18)
                            .offset(x: (g.size.width - 26) * CGFloat(max(0, min(1, p))))
                            .animation(.linear(duration: 0.1), value: p)
                    }
                }.frame(maxHeight: .infinity)
            }.frame(height: 20)
        }
    }
}

struct TechniquePanel: View {
    let active: Bool
    let mix: LiveMix
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(!active ? (mix == LiveMix() ? "Mixer" : "Last reading") : mix.moveTitle.isEmpty ? "Waiting for a mix plan" : mix.moveTitle)
                    .font(.headline).foregroundStyle(active ? relayLime : .secondary).lineLimit(1)
                    .help(mix.moveTitle)
                Spacer(minLength: 4)
                if active, let timing = mix.timing {
                    Text(timing).font(.callout.monospacedDigit()).fixedSize()
                }
                if mix.accentCount > 0 {
                    Text("\(mix.accentCount) accent\(mix.accentCount == 1 ? "" : "s")")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Text("\(mix.handoffs) handoff\(mix.handoffs == 1 ? "" : "s")").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            if active && !mix.moveFinished && !mix.detail.isEmpty {
                Text(mix.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1).help(mix.detail)
            }
            if active && mix.accent.isEmpty && !mix.moveFinished && !mix.steps.isEmpty {
                ScrollViewReader { scroll in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(mix.steps.enumerated()), id: \.offset) { i, step in
                                Text((i < mix.stepIndex ? "✓ " : i == mix.stepIndex ? "● " : "") + step)
                                    .font(.caption.weight(i == mix.stepIndex ? .bold : .regular))
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(i == mix.stepIndex ? relayLime.opacity(0.22) : Color.white.opacity(0.06), in: Capsule())
                                    .foregroundStyle(i <= mix.stepIndex ? .primary : .secondary)
                                    .id(i)
                            }
                        }
                    }
                    .onChange(of: mix.stepIndex) { _, index in
                        if mix.steps.indices.contains(index) { scroll.scrollTo(index, anchor: .center) }
                    }
                }
            }
            CrossfaderStrip(position: mix.crossfader)
        }
        .padding(12).background(relaySurface, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct LiveBoard: View {
    let mix: LiveMix
    var active = true
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                let planned = mix.technique.isEmpty ? mix.next.components(separatedBy: " · ").first ?? "" : mix.technique
                let move = !active || mix.moveFinished ? "" : planned
                DeckCard(active: active, deck: mix.decks[0], index: 0, move: move)
                DeckCard(active: active, deck: mix.decks[1], index: 1, move: move)
            }
            TechniquePanel(active: active, mix: mix)
        }
    }
}

struct EnergyCurve: View {
    let plan: [PlanStep]
    let now: Int
    var body: some View {
        GeometryReader { g in
            let n = max(1, plan.count - 1)
            let pts = plan.enumerated().map { i, s in
                CGPoint(x: g.size.width * CGFloat(i) / CGFloat(n), y: g.size.height * (1 - CGFloat(max(0, min(1, s.energy)))))
            }
            ZStack {
                Path { p in
                    guard let first = pts.first else { return }
                    p.move(to: first)
                    for pt in pts.dropFirst() { p.addLine(to: pt) }
                }.stroke(relayLime.opacity(0.8), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                ForEach(Array(pts.enumerated()), id: \.offset) { i, pt in
                    Circle().fill(i == now ? relayLime : (i < now ? Color.white.opacity(0.5) : Color.white.opacity(0.2)))
                        .frame(width: i == now ? 9 : 5, height: i == now ? 9 : 5).position(pt)
                }
            }
        }
        .frame(height: 54)
        .accessibilityLabel("Planned energy curve")
    }
}

struct PlanList: View {
    let plan: [PlanStep]
    let now: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if plan.count > 1 { EnergyCurve(plan: plan, now: now).padding(.vertical, 4) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(plan) { step in
                            VStack(alignment: .leading, spacing: 3) {
                                if !step.link.isEmpty {
                                    Text("↳ " + step.link).font(.caption2).foregroundStyle(.secondary).padding(.leading, 34)
                                }
                                HStack(spacing: 10) {
                                    Text(String(format: "%02d", step.id + 1)).font(.callout.monospacedDigit())
                                        .foregroundStyle(step.id == now ? relayLime : .secondary).frame(width: 24, alignment: .trailing)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(step.title).lineLimit(1).fontWeight(step.id == now ? .bold : .regular)
                                        if !step.artist.isEmpty { Text(step.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                    }
                                    Spacer()
                                    Text(step.key).font(.caption.monospaced()).foregroundStyle(.secondary).frame(width: 34)
                                    Text(step.bpm > 0 ? String(format: "%.0f", step.bpm) : "—").font(.caption.monospaced())
                                        .foregroundStyle(.secondary).frame(width: 34)
                                }
                            }
                            .padding(.vertical, 6).padding(.horizontal, 8)
                            .background(step.id == now ? relayLime.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
                            .id(step.id)
                        }
                    }
                }
                .onChange(of: now) { _, value in withAnimation { proxy.scrollTo(value, anchor: .center) } }
            }
        }
    }
}
