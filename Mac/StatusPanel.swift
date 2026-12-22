import AppKit
import SwiftUI

// A compact live readout that floats over djay during a set. Click-through,
// nonactivating and hidden whenever djay is not the front app. It never
// observes keystrokes.
struct HUDView: View {
    let mix: LiveMix
    let message: String
    let finished: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("RELAY").font(.system(size: 12, weight: .black)).italic().foregroundStyle(relayLime)
                Text(finished ? "Last reading" : mix.moveTitle.isEmpty ? "djay only" : mix.moveTitle).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer()
                if !finished, let timing = mix.timing { Text(timing).font(.caption.monospacedDigit()) }
                Text("Waveform menu · Release").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Text(!finished && !mix.accent.isEmpty ? mix.detail : message).foregroundStyle(message.hasPrefix("FAILED") ? Color.orange : .primary).font(.system(size: 13, weight: .medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                ForEach(0..<2, id: \.self) { i in
                    let d = mix.decks[i]
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(i + 1) · \(d.transport) · Line \(controlPercent(d.volume))").font(.system(size: 10, weight: .bold)).foregroundStyle(!finished && d.transport == "Playing" ? relayLime : .secondary)
                        Text(d.title.isEmpty ? "—" : d.title).font(.system(size: 11)).lineLimit(1)
                        Text("\(clock(d.elapsed))  −\(clock(d.remaining)) · \(d.bpm.map { String(format: "%.1f", $0) } ?? "—") BPM \(d.key)")
                            .lineLimit(1).minimumScaleFactor(0.9).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            CrossfaderStrip(position: mix.crossfader)
        }
        .padding(12)
        .frame(width: 400, height: 170)
        .background(Color(white: 0.065, opacity: 0.96), in: RoundedRectangle(cornerRadius: 14))
        .environment(\.colorScheme, .dark)
    }
}

@MainActor
final class StatusPanel {
    private var panel: NSPanel?
    private var host: NSHostingView<HUDView>?
    private var monitor: Task<Void, Never>?
    private var expire: Task<Void, Never>?
    private var owner: pid_t?
    private var finished = false
    private var mix = LiveMix()
    private var message = ""
    // The HUD floats over djay. Redraw it at most four times a second and
    // never while it is hidden, so it can't compete with djay's own drawing.
    private static let interval = 0.25
    private var pending: Task<Void, Never>?
    private var lastRender = ContinuousClock.now.advanced(by: .seconds(-1))
    private(set) var renders = 0

    func begin(_ pid: pid_t) {
        hide()
        finished = false
        owner = pid
        renders = 0
        mix = LiveMix()
        let frame = NSRect(x: 0, y: 0, width: 400, height: 170)
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.isFloatingPanel = true
        p.level = .floating
        p.ignoresMouseEvents = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        let view = NSHostingView(rootView: HUDView(mix: mix, message: message, finished: finished))
        view.frame = frame
        p.contentView = view
        host = view
        if let screen = NSScreen.main?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: screen.maxX - frame.width - 16, y: screen.minY + 16))
        }
        panel = p
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { p.orderFrontRegardless() }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                guard let self else { return }
                if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                    if self.panel?.isVisible == true { self.panel?.orderOut(nil) }
                } else if self.panel?.isVisible == false {
                    self.render(force: true)
                    self.panel?.orderFrontRegardless()
                }
            }
        }
    }
    private func render(force: Bool = false) {
        guard let owner, NSWorkspace.shared.frontmostApplication?.processIdentifier == owner,
              force || panel?.isVisible == true else { return }
        pending?.cancel(); pending = nil
        lastRender = .now
        renders += 1
        host?.rootView = HUDView(mix: mix, message: message, finished: finished)
    }
    /// Coalesce bursts of messages and readings into one trailing redraw.
    private func scheduleRender() {
        guard pending == nil, panel?.isVisible == true else { return }
        let c = (ContinuousClock.now - lastRender).components
        let since = Double(c.seconds) + Double(c.attoseconds) / 1e18
        let wait = max(0, Self.interval - since)
        pending = Task { [weak self] in
            if wait > 0 { do { try await Task.sleep(for: .seconds(wait)) } catch { return } }
            guard let self else { return }
            self.pending = nil
            self.render()
        }
    }
    func show(_ text: String) { if message != text { message = text; scheduleRender() } }
    func update(_ reading: LiveMix) { if mix != reading { mix = reading; scheduleRender() } }
    func finish(_ text: String) {
        guard panel != nil else { return }
        finished = true
        message = text
        render()
        expire?.cancel()
        expire = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self?.hide()
        }
    }
    func hide() {
        monitor?.cancel(); expire?.cancel(); pending?.cancel()
        monitor = nil; expire = nil; pending = nil; owner = nil
        panel?.orderOut(nil)
        panel = nil; host = nil
    }
}
