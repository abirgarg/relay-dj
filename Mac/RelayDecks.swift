import SwiftUI
import ApplicationServices

@main
@MainActor
enum RelayEntry {
    static func main() {
        if Inspector.folder != nil { exit(Inspector.run()) }
        // Lets the terminal runner learn whether this launch context has deck access.
        if let i = CommandLine.arguments.firstIndex(of: "--trust-probe"), CommandLine.arguments.indices.contains(i + 1) {
            try? (AXIsProcessTrusted() ? "1" : "0").write(toFile: CommandLine.arguments[i + 1], atomically: true, encoding: .utf8)
            exit(0)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--record-runner-block") {
            let reason = CommandLine.arguments.indices.contains(i + 1) ? CommandLine.arguments[i + 1] : "Runner blocked."
            let kind = setSource != nil ? (CommandLine.arguments.contains("--start-test") ? "startup" : "set") : CommandLine.arguments.contains("--extras") ? "extras" : "handoff"
            do { try CheckEvidence.recordBlock(reason, kind: kind, style: setSource != nil ? requestedStyle : nil) } catch {
                FileHandle.standardError.write(Data(("Cannot record launch diagnostics. " + error.localizedDescription + "\n").utf8))
                exit(2)
            }
            return
        }
        RelayDecksApp.main()
    }
}

@MainActor
private final class RelayLifecycle: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    /// A runner check starts here, not from a view: macOS may restore the
    /// window as closed (an earlier check hid it), and then no view appears.
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard CheckEvidence.token != nil, CommandLine.arguments.contains("--autostart") else { return }
        Task { @MainActor in await CheckLauncher.autostart(Engine.shared) }
    }
}

@MainActor
struct RelayDecksApp: App {
    @NSApplicationDelegateAdaptor(RelayLifecycle.self) private var lifecycle
    @StateObject private var engine = Engine.shared
    var body: some Scene {
        Window("Relay", id: "relay") {
            Group {
                if CheckEvidence.token != nil { CheckView(engine: engine) } else { Home(engine: engine) }
            }
            .preferredColorScheme(.dark).tint(relayLime)
            .frame(minWidth: 980, minHeight: 680)
            .background(relayInk)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 780)
        // The set keeps running with the window closed. This menu is the
        // way back in, and the one place to take control back from Relay.
        MenuBarExtra("Relay", systemImage: engine.busy ? "waveform.circle.fill" : "waveform") {
            RelayMenu(engine: engine)
        }
    }
}

@MainActor
private struct RelayMenu: View {
    @ObservedObject var engine: Engine
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Text(engine.busy ? engine.status : "Relay Decks")
        Button("Show Relay") {
            openWindow(id: "relay")
            NSApp.activate()
        }
        Button("Release control") { engine.stop() }.disabled(!engine.busy)
        Divider()
        Button("Quit Relay") {
            engine.stop()
            NSApp.terminate(nil)
        }
    }
}

private struct StyleChoice: Identifiable {
    let id: String, name: String, detail: String
    var inspiration: String? = nil
}
private let styles = [
    StyleChoice(id: "mainstage", name: "Mainstage techno", detail: "Drops, layered grooves and hypnotic weaves, chosen for each pair of sections."),
    StyleChoice(id: "techno", name: "Hard techno", detail: "16–32-bar layers, bass swap on the one, fast loops into drops, gate chops and echo exits. A new song every one to two minutes.", inspiration: "Charlotte de Witte"),
    StyleChoice(id: "hypnotic", name: "Hypnotic", detail: "32–64-bar weaves with channel-fader blends, filter breathing and a slow flanger.", inspiration: "Boris Brejcha"),
    StyleChoice(id: "festival", name: "Festival", detail: "Drop swaps, double drops, cue drops and short tension builds.", inspiration: "Martin Garrix"),
    StyleChoice(id: "auto", name: "Auto", detail: "Any move from the library, chosen for each pair of songs."),
    StyleChoice(id: "edit", name: "Live edits", detail: "Short cuts and cue drops.", inspiration: "Fred again.."),
    StyleChoice(id: "latin", name: "Latin groove", detail: "Percussion layers with a clean bass swap.", inspiration: "HUGEL"),
    StyleChoice(id: "native", name: "djay transitions", detail: "djay's own transition."),
    StyleChoice(id: "cut", name: "Cuts", detail: "An eight-bar tease, then a cut on the phrase line.")
]

private func argument(_ name: String) -> String? {
    let a = CommandLine.arguments
    guard let i = a.firstIndex(of: name), a.indices.contains(i + 1) else { return nil }
    return a[i + 1]
}
private var setSource: String? { CommandLine.arguments.contains("--set-current") ? "" : argument("--set") }
private var requestedStyle: String {
    let requested = (argument("--style") ?? "mainstage").lowercased()
    let aliases = ["charlotte": "techno", "hugel": "latin", "boris": "hypnotic", "fred": "edit"]
    return aliases[requested] ?? styles.first(where: { $0.id == requested })?.id ?? "mainstage"
}

@MainActor
struct Home: View {
    @ObservedObject var engine: Engine
    @State private var minutes = 15
    @State private var shape = "arc"
    @State private var style = "mainstage"
    @State private var eq = true
    @State private var loops = true
    @State private var fx = true
    @State private var sync = true
    @State private var drops = true
    @State private var favorites = false
    @State private var background = true
    @State private var tab = 0
    @State private var query = ""
    @State private var confirm: String?
    @State private var trusted = AXIsProcessTrusted()
    @State private var showLog = false

    private var options: Engine.Options {
        Engine.Options(minutes: minutes, shape: shape, style: style, eq: eq, loops: loops, fx: fx, sync: sync, favorites: favorites, drops: drops, userInitiatedSet: true, background: background)
    }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView { sidebar.padding(22) }
                .frame(width: 300)
                .background(relaySurface)
            VStack(alignment: .leading, spacing: 10) {
                header
                if !trusted { permissionBanner }
                LiveBoard(mix: engine.displayMix, active: engine.busy)
                Picker("", selection: $tab) {
                    Text("Playlists").tag(0)
                    Text("Set plan").tag(1)
                    Text("Log").tag(2)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Group {
                    switch tab {
                    case 1: planView
                    case 2: logView
                    default: playlistView
                    }
                }.frame(maxHeight: .infinity, alignment: .top)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(relayInk)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in trusted = AXIsProcessTrusted() }
        .onChange(of: engine.plan.count) { _, n in if n > 0 { tab = 1 } }
        .confirmationDialog("Start a \(minutes)-minute set?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible) {
            Button("Start with “\(confirm ?? "")”") { if let name = confirm { engine.start(.set(name), options) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("If one deck is playing, leave the crossfader fully on that side to keep the song. " +
                 (background ? "Close this window any time. Release control from the waveform menu in the menu bar." :
                  "Relay brings djay forward. Switching apps releases control."))
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 2) {
                Label("RELAY", systemImage: "waveform").font(.system(size: 26, weight: .black)).italic().foregroundStyle(relayLime)
                Text("AUTOMATIC DJ FOR DJAY · 0.5").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("Set length").font(.headline)
                HStack(alignment: .firstTextBaseline) {
                    Text("\(minutes)").font(.system(size: 40, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text("min").foregroundStyle(.secondary)
                    Spacer()
                    Stepper("", value: $minutes, in: 3...120, step: 1).labelsHidden()
                }
                HStack(spacing: 6) {
                    ForEach([5, 15, 30, 60, 90], id: \.self) { m in
                        Button("\(m)") { minutes = m }.buttonStyle(.bordered).tint(minutes == m ? relayLime : .gray)
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("Energy shape").font(.headline)
                Picker("", selection: $shape) {
                    Text("Flow").tag("flow"); Text("Rise").tag("lift"); Text("Arc").tag("arc"); Text("Peak").tag("peak")
                }.pickerStyle(.segmented).labelsHidden()
                Text(["flow": "Smooth key and tempo neighbours, gentle waves.", "lift": "Starts low and climbs to the strongest tracks.",
                      "arc": "Warm-up, breather, peak and release.", "peak": "High energy throughout with short dips."][shape] ?? "")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("Mixing style").font(.headline)
                ForEach(styles) { s in
                    Button { style = s.id } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Image(systemName: style == s.id ? "largecircle.fill.circle" : "circle").foregroundStyle(style == s.id ? relayLime : .secondary)
                                Text(s.name).fontWeight(.semibold)
                                if let artist = s.inspiration {
                                    Spacer(minLength: 2)
                                    Text(artist).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                                }
                            }
                            if style == s.id { Text(s.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.leading, 24) }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("Tools").font(.headline)
                toolRow("EQ and bass swaps", $eq)
                toolRow("Loops and rolls", $loops)
                toolRow("Echo, flanger, gate and brake", $fx)
                toolRow("Beatmatch with Sync", $sync)
                toolRow("Find drops for build-ups", $drops)
                toolRow("Taste from Favourite Songs", $favorites)
                toolRow("Keep mixing while I use other apps", $background)
                Text("Only controls Relay can read back in djay are used. Each one is checked after every press.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.toggleStyle(.switch)
            Divider()
            Text(background ? "Relay keeps mixing while you work in other apps. Move djay's crossfader, stop the playing deck or press Release to take over."
                            : "Switching away from djay releases control instantly.")
                .font(.callout.bold()).foregroundStyle(relayLime).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(engine.busy)
    }

    private func toolRow(_ title: String, _ value: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }

    private var header: some View {
        let isSet = engine.evidence?.kind == "set"
        let id = engine.busy ? engine.options.style : style
        let styleName = styles.first { $0.id == id }?.name ?? id
        let mode = (engine.busy ? engine.options.background : background) ? "Background" : "djay in front"
        let failed = !engine.busy && engine.result == "FAILED"
        let failure = failed ? engine.evidence?.failure : nil
        let status = failure == "released" ? "Control released. Check playback in djay." : failure ?? engine.status
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(engine.busy ? (isSet ? (engine.flowState.musicDeadline == nil ? "Preparing" : "Live") : "Reading djay") : "Your set")
                        .font(.title.bold())
                    Text(styleName + " · " + mode).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                }.lineLimit(1)
                Text(status).foregroundStyle(failed ? Color.orange : .secondary).lineLimit(2)
                    .textSelection(.enabled).help(status)
            }
            Spacer(minLength: 0)
            if engine.busy {
                if isSet, let deadline = engine.flowState.musicDeadline {
                    SetClock(deadline: deadline)
                }
                Button(role: .destructive) { engine.stop() } label: { Label("Release control", systemImage: "hand.raised.fill") }
                    .keyboardShortcut(.cancelAction).controlSize(.large)
            } else {
                Button { engine.start(.scan, options) } label: { Label("Read djay", systemImage: "arrow.clockwise") }.controlSize(.large)
            }
        }
    }

    private var permissionBanner: some View {
        HStack {
            Image(systemName: "lock.shield").foregroundStyle(.orange)
            Text("Relay needs deck access: System Settings → Privacy & Security → Accessibility → Relay Decks.")
            Spacer()
            Button("Allow…") { DjayApp.requestAccess() }
        }.padding(12).background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private var playlistView: some View {
        VStack(alignment: .leading, spacing: 10) {
            if engine.playlists.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Get djay ready").font(.title3.bold())
                    Text("1  Open djay in Two Decks with Apple Music → Playlists showing.")
                    Text("2  Pause both decks, or leave one song playing for Relay to continue.")
                    Text("3  Click Read djay, then choose a playlist to start the set.")
                }.foregroundStyle(.secondary)
            } else {
                TextField("Filter playlists", text: $query).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(engine.playlists.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }, id: \.self) { name in
                            Button { confirm = name } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "music.note.list").foregroundStyle(relayLime)
                                    Text(name).fontWeight(.medium)
                                    if name == engine.selectedPlaylist { Text("selected in djay").font(.caption).foregroundStyle(.secondary) }
                                    Spacer()
                                    Image(systemName: "play.fill").foregroundStyle(relayLime)
                                }.padding(12).background(relaySurface, in: RoundedRectangle(cornerRadius: 10))
                            }.buttonStyle(.plain).disabled(engine.busy)
                        }
                    }
                }
            }
        }
    }

    private var planView: some View {
        VStack(alignment: .leading, spacing: 6) {
            if engine.plan.isEmpty { Text("Start a set to see the planned order, keys, tempos and energy curve.").foregroundStyle(.secondary) }
            else {
                Text(engine.planSummary).font(.callout).foregroundStyle(.secondary)
                PlanList(plan: engine.plan, now: engine.displayMix.nowIndex)
            }
        }
    }

    private var logView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    if !engine.capabilities.isEmpty {
                        ForEach(engine.capabilities, id: \.self) { Text($0).font(.caption.monospaced()).foregroundStyle(relayLime.opacity(0.8)) }
                        Divider().padding(.vertical, 4)
                    }
                    ForEach(Array(engine.log.enumerated()), id: \.offset) { i, line in
                        Text(line).font(.caption.monospaced()).foregroundStyle(.secondary).id(i)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            .onChange(of: engine.log.count) { _, n in proxy.scrollTo(n - 1, anchor: .bottom) }
        }
    }
}

@MainActor
struct CheckView: View {
    @ObservedObject var engine: Engine
    private var ran: Bool { engine.checkStarted }
    private var parkAfterCheck: Bool {
        CommandLine.arguments.contains("--start-test") || CommandLine.arguments.contains("--pause-at-end") ||
            CommandLine.arguments.contains("--autostart")
    }
    @State private var extras = CommandLine.arguments.contains("--extras")
    @State private var trusted = AXIsProcessTrusted()
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if setSource != nil {
                let style = styles.first { $0.id == requestedStyle } ?? styles[0]
                Text("Set check · \(style.name)").font(.system(size: 28, weight: .bold)).foregroundStyle(relayLime)
                Text(style.detail).foregroundStyle(.secondary)
                Text(parkAfterCheck
                     ? "Pause both decks before starting. Relay pauses both decks when the check ends."
                     : "Pause both decks before starting. The last song keeps playing when the set ends.").font(.callout.bold())
            } else {
                Label(extras ? "Relay feature check" : "Relay live check", systemImage: "checkmark.seal").font(.system(size: 28, weight: .bold)).foregroundStyle(relayLime)
                Text(extras ? "Loads two compatible songs and checks available controls with both decks paused. The report separates verified changes from unavailable controls."
                            : "Loads three songs from the playlist selected in djay, plays deck 1, blends to deck 2 with Relay's bass-swap fade, reloads deck 1, returns with an eight-bar blend, then pauses both decks. Every step is measured.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(CommandLine.arguments.contains("--background")
                     ? "Pause both decks before the check. Keep the volume comfortable and release control from the menu bar."
                     : "Keep djay in front and the volume comfortable. Switching apps stops the check.").font(.callout.bold())
            }
            LiveBoard(mix: engine.displayMix, active: engine.busy)
            Text(ran ? engine.status : "Ready.").font(.headline).textSelection(.enabled)
            HStack {
                if !trusted && !AXIsProcessTrusted() {
                    Button("Allow deck control") { DjayApp.requestAccess() }
                } else if !ran {
                    Button(extras ? "Run feature check" : "Run live check") { begin() }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                } else if engine.busy {
                    ProgressView().controlSize(.small)
                    Button("Release control") { engine.stop() }
                } else {
                    Text(engine.result).font(.title2.bold()).foregroundStyle(engine.result == "PASS" ? relayLime : .orange)
                    Button("Close") { NSApp.terminate(nil) }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(engine.log.enumerated()), id: \.offset) { _, line in Text(line).font(.caption.monospaced()).foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(relayInk)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in trusted = AXIsProcessTrusted() }
        .task { await autostart() }
    }
    private func begin() { CheckLauncher.begin(engine) }
    private func autostart() async { await CheckLauncher.autostart(engine) }
}

/// Starts a runner check (`--verify-session`) without depending on any view.
@MainActor
enum CheckLauncher {
    static var parkAfterCheck: Bool {
        CommandLine.arguments.contains("--start-test") || CommandLine.arguments.contains("--pause-at-end") ||
            CommandLine.arguments.contains("--autostart")
    }
    static func begin(_ engine: Engine) {
        guard !engine.checkStarted, !engine.busy, !Task.isCancelled else { return }
        engine.checkStarted = true
        if CommandLine.arguments.contains("--hide-window"), CommandLine.arguments.contains("--background"),
           CommandLine.arguments.contains("--autostart") {
            // Only this app’s window, never djay or the active workspace.
            let windows = NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) }
            for window in windows { window.orderOut(nil) }
            engine.checkWindowHidden = windows.allSatisfy { !$0.isVisible }
        }
        // A timed set can also be started from the terminal runner for testing.
        if let playlist = setSource {
            var o = Engine.Options(minutes: max(1, min(120, Int(argument("--minutes") ?? "") ?? 5)), shape: argument("--shape") ?? "arc", style: requestedStyle)
            o.startupTest = CommandLine.arguments.contains("--start-test")
            o.pauseAtEnd = parkAfterCheck
            o.drops = !CommandLine.arguments.contains("--no-drops")
            o.favorites = CommandLine.arguments.contains("--favorites")
            o.background = CommandLine.arguments.contains("--background")
            engine.start(.set(playlist), o)
            return
        }
        engine.start(CommandLine.arguments.contains("--extras") ? .extras : .check,
                     Engine.Options(minutes: 4, shape: "flow", style: "mainstage", pauseAtEnd: true,
                                    background: CommandLine.arguments.contains("--background")))
    }
    static func autostart(_ engine: Engine) async {
        guard CommandLine.arguments.contains("--autostart"), !engine.checkStarted, !started else { return }
        started = true
        if !AXIsProcessTrusted() {
            // A background check must not raise a system prompt or steal focus.
            try? CheckEvidence.recordBlock("Accessibility access unavailable at automatic launch.",
                kind: setSource != nil ? (CommandLine.arguments.contains("--start-test") ? "startup" : "set") :
                    CommandLine.arguments.contains("--extras") ? "extras" : "handoff",
                style: setSource != nil ? requestedStyle : nil)
            return
        }
        // Wait for Relay's own launch activation to finish before handing djay
        // the focus. A background session never takes the focus at all.
        if !CommandLine.arguments.contains("--background") {
            for _ in 0..<30 where !NSApp.isActive { try? await Task.sleep(for: .milliseconds(100)) }
        }
        try? await Task.sleep(for: .seconds(1.5))
        begin(engine)
    }
    private static var started = false
}
