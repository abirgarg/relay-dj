import SwiftUI

// Real-time mixing feedback. The engine publishes LiveMix about four times
// per second from readings of djay's own controls; nothing here is guessed.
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
    var sync = false
    var loop = ""
    var eq: [Double?] = [nil, nil, nil]   // low, mid, high: 0 … 1 of the knob range
    var live = false
    var sections = [SongSection]()      // the song's structure from djay's labels
    var section: Int?                   // the section playing now
    var sectionName = ""
    var barsLeft: Int?
    var filter: Double?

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
    var nowIndex = -1
    var next = ""               // the planned move and where it lands
    var toKey: Int?              // bars to the planned move's key moment
}

func clock(_ seconds: Double?) -> String {
    guard let s = seconds, s.isFinite else { return "–:––" }
    let t = Int(abs(s).rounded(.down))
    return String(format: "%d:%02d", t / 60, t % 60)
}

struct DeckCard: View {
    let deck: DeckReadout
    let index: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(index == 0 ? "DECK 1" : "DECK 2").font(.caption.monospaced().bold()).foregroundStyle(.secondary)
                Spacer()
                if deck.sync { badge("SYNC") }
                if !deck.loop.isEmpty { badge("LOOP " + deck.loop) }
                badge(deck.state.uppercased(), strong: deck.state == "Playing")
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
                    Text("−" + clock(deck.remaining)).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule().fill(deck.state == "Playing" ? relayLime : Color.white.opacity(0.35))
                        .frame(width: g.size.width * CGFloat(deck.progress ?? 0))
                        .animation(.linear(duration: 0.25), value: deck.progress)
                }
            }.frame(height: 5)
            if !deck.sections.isEmpty {
                SectionStrip(sections: deck.sections, current: deck.section)
                Text(deck.sectionName.isEmpty ? " " : deck.sectionName.uppercased() + (deck.barsLeft.map { " · \($0) BARS LEFT" } ?? ""))
                    .font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                ForEach(0..<3, id: \.self) { band in
                    EQBar(label: ["LOW", "MID", "HIGH"][band], value: deck.eq[band])
                }
            }
        }
        .padding(16)
        .background(relaySurface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(deck.live ? relayLime.opacity(0.75) : Color.white.opacity(0.06), lineWidth: deck.live ? 1.5 : 1))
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

/// The song's sections in proportion, coloured by energy; the one playing is lit.
struct SectionStrip: View {
    let sections: [SongSection]
    let current: Int?
    var body: some View {
        GeometryReader { g in
            let total = CGFloat(max(1, sections.reduce(0) { $0 + max(1, $1.bars) }))
            let room = max(0, g.size.width - CGFloat(sections.count) * 2)
            HStack(spacing: 2) {
                ForEach(Array(sections.enumerated()), id: \.offset) { i, s in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Self.color(s.name).opacity(i == current ? 1 : 0.4))
                        .frame(width: max(2, room * CGFloat(max(1, s.bars)) / total))
                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.white.opacity(i == current ? 0.9 : 0), lineWidth: 1))
                }
            }
        }
        .frame(height: 9)
        .help(sections.map { "\($0.name) \($0.bars)" }.joined(separator: " · "))
    }
    static func color(_ name: String) -> Color {
        let n = name.lowercased()
        if ["drop", "chorus", "groove", "hook", "instrumental"].contains(where: n.contains) { return relayLime }
        if ["build", "pre"].contains(where: n.contains) { return .orange }
        if ["break", "bridge"].contains(where: n.contains) { return .purple }
        if ["intro", "outro"].contains(where: n.contains) { return .teal }
        if n.contains("trim") { return .gray }
        return Color(red: 0.45, green: 0.6, blue: 1)
    }
}

struct EQBar: View {
    let label: String
    let value: Double?
    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { g in
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.07))
                    if let v = value {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(v < 0.2 ? Color.orange : relayLime.opacity(0.85))
                            .frame(height: max(2, g.size.height * CGFloat(max(0, min(1, v)))))
                            .animation(.easeOut(duration: 0.2), value: v)
                    }
                    Rectangle().fill(Color.white.opacity(0.25)).frame(height: 1).offset(y: -g.size.height / 2)
                }
            }.frame(height: 26)
            Text(label).font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
    }
}

struct CrossfaderStrip: View {
    let position: Double?
    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text("1").font(.caption.bold())
                Spacer()
                Text(position.map { "CROSSFADER  \(Int(($0 * 100).rounded()))%" } ?? "CROSSFADER  —")
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                Text("2").font(.caption.bold())
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1)).frame(height: 4)
                    if let p = position {
                        RoundedRectangle(cornerRadius: 4).fill(relayLime)
                            .frame(width: 26, height: 18)
                            .offset(x: (g.size.width - 26) * CGFloat(max(0, min(1, p))))
                            .animation(.linear(duration: 0.2), value: p)
                    }
                }.frame(maxHeight: .infinity)
            }.frame(height: 20)
        }
    }
}

struct TechniquePanel: View {
    let mix: LiveMix
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(mix.technique.isEmpty ? (mix.next.isEmpty ? "Waiting" : "Next: " + mix.next) : mix.technique)
                    .font(.headline).foregroundStyle(relayLime).lineLimit(1)
                Spacer()
                if let k = mix.toKey, k >= 0 {
                    Text(k == 0 ? "key moment now" : "key moment in \(k) bar\(k == 1 ? "" : "s")")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                } else if let c = mix.countdown {
                    Text("next move in \(c)s").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                Text("\(mix.handoffs) handoffs").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            if !mix.detail.isEmpty { Text(mix.detail).font(.callout).foregroundStyle(.secondary) }
            if !mix.steps.isEmpty {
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
        .padding(16).background(relaySurface, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct LiveBoard: View {
    let mix: LiveMix
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                DeckCard(deck: mix.decks[0], index: 0)
                DeckCard(deck: mix.decks[1], index: 1)
            }
            TechniquePanel(mix: mix)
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
