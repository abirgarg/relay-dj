import AppKit
import SwiftUI

// A compact live readout that floats over djay during a set. Click-through,
// nonactivating and hidden whenever djay is not the front app. It never
// observes keystrokes.
struct HUDView: View {
    let mix: LiveMix
    let message: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("RELAY").font(.system(size: 12, weight: .black)).italic().foregroundStyle(relayLime)
                Text(mix.technique.isEmpty ? "djay only" : mix.technique).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer()
                if let c = mix.countdown { Text("\(c)s").font(.system(size: 12, weight: .semibold).monospacedDigit()) }
                Text("Waveform menu · Release").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Text(message).font(.system(size: 13, weight: .medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                ForEach(0..<2, id: \.self) { i in
                    let d = mix.decks[i]
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(i + 1) · \(d.state)").font(.system(size: 10, weight: .bold)).foregroundStyle(d.live ? relayLime : .secondary)
                        Text(d.title.isEmpty ? "—" : d.title).font(.system(size: 11)).lineLimit(1)
                        Text("\(clock(d.elapsed)) · \(d.bpm.map { String(format: "%.1f", $0) } ?? "—") BPM \(d.key)")
                            .font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            CrossfaderStrip(position: mix.crossfader)
        }
        .padding(14)
        .frame(width: 400)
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
    private var mix = LiveMix()
    private var message = ""

    func begin(_ pid: pid_t) {
        hide()
        owner = pid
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
        let view = NSHostingView(rootView: HUDView(mix: mix, message: message))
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
                    self.render()
                    self.panel?.orderFrontRegardless()
                }
            }
        }
    }
    private func render() {
        guard let owner, NSWorkspace.shared.frontmostApplication?.processIdentifier == owner else { return }
        host?.rootView = HUDView(mix: mix, message: message)
    }
    func show(_ text: String) { message = text; render() }
    func update(_ reading: LiveMix) { if mix != reading { mix = reading; render() } }
    func finish(_ text: String) {
        guard panel != nil else { return }
        show(text)
        expire?.cancel()
        expire = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self?.hide()
        }
    }
    func hide() {
        monitor?.cancel(); expire?.cancel()
        monitor = nil; expire = nil; owner = nil
        panel?.orderOut(nil)
        panel = nil; host = nil
    }
}
