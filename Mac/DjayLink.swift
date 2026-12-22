import AppKit
import ApplicationServices

// The only bridge to djay. Reads target the verified djay process. Every
// keystroke, AX write and AX action first passes ensureControl(): djay must
// be running, in the same main window, with no dialog, sheet, menu or text
// field focused, inside the session deadline and not cancelled, and in front
// unless the session runs in the background. Keystrokes are posted to djay's
// process only, so they never reach the app you are working in.
// One exception, set by the owner: closeLoadAlert() may press OK on djay's
// "Could not load track" alert while a song that Relay asked for is loading.
@MainActor
final class DjayLink {
    let app: NSRunningApplication
    let pid: pid_t
    let root: AXUIElement
    private(set) var window: AXUIElement
    private let windowNumber: Double?
    private var deadline: ContinuousClock.Instant
    private(set) var windowRecoveries = 0
    var windowRebound: (() -> Void)?
    // Installed after a successful ownership decision. During a parked
    // feature check the same gate verifies transport before every input.
    var sessionGate: (() throws -> Void)?
    var automationPulse: (() throws -> Void)?
    var automationActive: (() -> Bool)?
    /// True only while a song that Relay itself asked for is still loading.
    var loadExpected: (() -> Bool)?
    /// "Could not load track" alerts closed, in total and since the last good load.
    private(set) var loadAlerts = 0
    private(set) var loadAlertsInARow = 0
    func songLoaded() { loadAlertsInARow = 0 }
    private(set) var cancelled = false
    private(set) lazy var djayVersion = app.bundleURL.flatMap {
        Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    } ?? ""
    /// Mixing while djay sits behind other apps: djay isn't brought forward
    /// and needn't be in front. Every other check still applies.
    let background: Bool
    var log: ((String) -> Void)?
    /// Keys sent this session, for the report and the on-screen log.
    private(set) var sent = [String]()
    /// How late every wait wakes up, for the whole session. App Nap or a
    /// busy main thread shows here first, while the owner works elsewhere.
    private(set) var lateness = TickHistogram()
    private(set) var activeLateness = TickHistogram()
    private(set) var idleLateness = TickHistogram()
    private var pulses = PulseSchedule()

    private func sleepSlice(until goal: ContinuousClock.Instant, active: Bool, interval: Duration) async throws {
        let due = pulses.wake(at: .now, active: active, interval: interval)
        let wake = min(goal, due)
        try await ContinuousClock().sleep(until: wake, tolerance: .zero)
        let late = (ContinuousClock.now - wake).components
        let ms = Double(late.seconds) * 1000 + Double(late.attoseconds) / 1e15
        lateness.insert(milliseconds: ms)
        if active { activeLateness.insert(milliseconds: ms) }
        else { idleLateness.insert(milliseconds: ms) }
    }

    private init(app: NSRunningApplication, root: AXUIElement, window: AXUIElement, seconds: Double, background: Bool) {
        self.app = app; pid = app.processIdentifier; self.root = root; self.window = window; self.background = background
        windowNumber = number(window, "AXWindowNumber")
        deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
    }

    /// Finds the single running djay and binds to its main window, bringing it
    /// forward unless the session runs in the background.
    static func connect(seconds: Double, background: Bool = false) async throws -> DjayLink {
        try Task.checkCancellation()
        guard AXIsProcessTrusted() else {
            throw BridgeIssue("Relay needs deck access. Enable Relay Decks in System Settings → Privacy & Security → Accessibility.")
        }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: DjayApp.identifier)
        guard running.count == 1, let djay = running.first, let root = DjayApp.root(for: djay) else {
            throw BridgeIssue(running.isEmpty ? "Open djay first." : "Quit extra copies of djay.")
        }
        AXUIElementSetMessagingTimeout(root, 0.6)
        if background {
            // djay keeps its main window reachable through accessibility even
            // full screen in another space; nothing is brought forward.
            for _ in 0..<20 {
                try Task.checkCancellation()
                guard !djay.isTerminated, AXIsProcessTrusted() else { break }
                if let w = currentWindow(root, djay.processIdentifier) {
                    return DjayLink(app: djay, root: root, window: w, seconds: seconds, background: true)
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw BridgeIssue("Close any djay dialog and leave its main window open.")
        }
        if djay.isHidden { _ = djay.unhide() }
        NSApplication.shared.yieldActivation(to: djay)
        _ = djay.activate(options: [])
        for _ in 0..<40 {
            if djay.isActive, let w = currentWindow(root, djay.processIdentifier) {
                return DjayLink(app: djay, root: root, window: w, seconds: seconds, background: false)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw BridgeIssue("Couldn't bring djay forward. Close any djay dialog and leave one main window open.")
    }

    var remaining: Double {
        let c = ContinuousClock.now.duration(to: deadline).components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
    func extend(by seconds: Double) { deadline = deadline.advanced(by: .seconds(seconds)) }
    func cancel() { cancelled = true; releaseKeys() }

    /// True while two songs overlap or are about to. Unknown counts as mixing.
    var mixing: (() -> Bool)?
    /// Called with the seconds that Relay had to wait for djay.
    var resumed: ((Double) -> Void)?

    /// Wait only for a transient window error. The body must have at most
    /// one dispatch, last, so a delivered shortcut can never be replayed.
    /// All other errors (including user input, timeout and cancellation) exit.
    func recoveringWindow<T>(_ body: () throws -> T) async throws -> T {
        // A song that plays alone needs no input for a while. In a mix every
        // second counts, so give up soon and let the set recover from there.
        var limit = min(deadline, .now.advanced(by: .seconds(mixing?() == false ? 20 : 2.5)))
        let began = ContinuousClock.now
        var waiting = false, closedAlert = false
        while true {
            do {
                try ensureControl()
                let result = try body()
                if waiting {
                    windowRecoveries += 1
                    log?("djay window verified · resumed")
                    let gone = began.duration(to: .now).components
                    resumed?(Double(gone.seconds) + Double(gone.attoseconds) / 1e18)
                }
                return result
            } catch let lost as WindowUnavailable {
                if !closedAlert, try closeLoadAlert() {
                    closedAlert = true          // one press; a second alert here releases
                    limit = min(deadline, .now.advanced(by: .seconds(2.5)))
                }
                guard ContinuousClock.now < limit else { throw lost }
                if !waiting {
                    log?(lost.inUse ? "A djay menu or its search is open · Relay waits" : "Waiting for djay’s main window")
                    waiting = true
                }
                try await Task.sleep(for: .milliseconds(60))
                if let same = mainWindowRebuilt(root, pid: pid, number: windowNumber), !CFEqual(same, window) {
                    window = same
                    windowRebound?()
                }
                // No pulse, input or extension of the session while waiting.
            }
        }
    }

    /// Presses OK on djay's "Could not load track" alert, and on nothing else.
    /// ensureControl() cannot pass while an alert is up, so every one of its
    /// other checks is repeated here.
    private func closeLoadAlert() throws -> Bool {
        try Task.checkCancellation()
        guard loadExpected?() == true, loadAlertsInARow < 3,
              !cancelled, remaining > 0, AXIsProcessTrusted(), !app.isTerminated, app.processIdentifier == pid,
              app.bundleIdentifier == DjayApp.identifier, ownerIs(root, pid),
              background || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let ok = LoadAlert.okButton(root, pid, main: window) else { return false }
        loadAlerts += 1
        loadAlertsInARow += 1
        guard AXUIElementPerformAction(ok, "AXPress" as CFString) == .success else { return false }
        log?("djay could not load a song · closed its alert")
        return true
    }

    private static let blockingRoles: Set<String> = ["AXSheet", "AXDialog", "AXPopover", "AXTextField", "AXTextArea",
                                                     "AXSearchField", "AXComboBox", "AXMenu", "AXMenuItem"]

    func ensureControl(_ element: AXUIElement? = nil) throws {
        try Task.checkCancellation()
        guard !cancelled else { throw BridgeIssue("Control released. Music may still be playing in djay.") }
        guard remaining > 0 else { throw BridgeIssue("Time is up. Control released. The current deck may keep playing.") }
        guard AXIsProcessTrusted() else { throw BridgeIssue("Deck access was turned off. Control released.") }
        guard !app.isTerminated, app.processIdentifier == pid, app.bundleIdentifier == DjayApp.identifier,
              ownerIs(root, pid) else { throw BridgeIssue("djay quit. Control released.") }
        if !background {
            guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == pid,
                  front.bundleIdentifier == DjayApp.identifier else {
                throw BridgeIssue("Control released. djay is no longer the front app.")
            }
        }
        guard let current = currentWindow(root, pid) else { throw WindowUnavailable() }
        var rebound = false
        if !CFEqual(current, window) {
            // djay can rebuild its main window's AX object during a redraw.
            // Accept the replacement at once only if it proves to be the very
            // same native window; otherwise input stays paused.
            guard let same = mainWindowRebuilt(root, pid: pid, number: windowNumber), CFEqual(same, current) else {
                throw WindowUnavailable()
            }
            window = same
            rebound = true
            windowRecoveries += 1
            windowRebound?()
            log?("djay window rebuilt · same window verified")
            // Rescanning may take time. Revalidate before any input.
            try Task.checkCancellation()
            guard !cancelled, remaining > 0, AXIsProcessTrusted(), !app.isTerminated,
                  background || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let verified = currentWindow(root, pid), CFEqual(verified, same) else { throw WindowUnavailable() }
        }
        guard CFEqual(current, window) else { throw WindowUnavailable() }
        if let element {
            guard ownerIs(element, pid), let host = containingWindow(element, pid: pid), CFEqual(host, window) else {
                // A control looked up before the rebuild is stale, not foreign:
                // a recovering caller looks it up again.
                if rebound { throw WindowUnavailable() }
                throw BridgeIssue("Cannot confirm this control belongs to the djay window.")
            }
        }
        var focused: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(root, "AXFocusedUIElement" as CFString, &focused)
        guard status == .success || status == .noValue else { throw WindowUnavailable() }
        if status == .success {
            guard let focus = asElement(focused), ownerIs(focus, pid) else { throw WindowUnavailable() }
            let role = axText(focus, "AXRole")
            guard !role.isEmpty else { throw WindowUnavailable() }
            if role == "AXSheet" || role == "AXDialog" || role == "AXSystemDialog" { throw WindowUnavailable() }
            if Self.blockingRoles.contains(role) { throw WindowUnavailable(inUse: true) }
        }
        try sessionGate?()
    }

    /// One keystroke to djay's process only. Arrow keys keep the numeric-pad
    /// and function flags a physical keyboard sets; replacing them made djay
    /// ignore the transition arrow in earlier builds.
    func press(_ key: DjayKey) throws {
        let (down, up) = try events(for: key)
        try ensureControl()
        down.postToPid(pid)
        up.postToPid(pid)
        sent.append(key.description)
        log?("⌨︎ " + key.description)
    }

    private func events(for key: DjayKey) throws -> (down: CGEvent, up: CGEvent) {
        guard let chord = key.chord,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: chord.code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: chord.code, keyDown: false) else {
            throw BridgeIssue("Couldn't form the djay shortcut for \(key).")
        }
        let modifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskAlphaShift]
        for event in [down, up] {
            event.flags = event.flags.subtracting(modifiers).union(chord.flags)
        }
        return (down, up)
    }

    /// Keys that are down in djay now, each with the event that lets it go.
    private var held = [DjayKey: CGEvent]()

    /// Presses a momentary control such as a loop roll and keeps it down until
    /// `letGo`. Every way a session can end lets it go too.
    func keyDown(_ key: DjayKey) throws {
        guard held[key] == nil else { return }
        let (down, up) = try events(for: key)
        try ensureControl()
        down.postToPid(pid)
        held[key] = up
        sent.append(key.description + " (held)")
        log?("⌨︎ " + key.description + " held")
    }

    /// No check comes first: without control a held key must still come up.
    func letGo(_ key: DjayKey) { held.removeValue(forKey: key)?.postToPid(pid) }
    func releaseKeys() { for key in Array(held.keys) { letGo(key) } }

    /// Holds a momentary control for a short, fixed time.
    func hold(_ key: DjayKey, seconds: Double) async throws {
        try keyDown(key)
        defer { letGo(key) }
        let end = ContinuousClock.now.advanced(by: .seconds(max(0.05, seconds)))
        while ContinuousClock.now < end {
            let active = automationActive?() == true
            try await sleepSlice(until: end, active: active, interval: .milliseconds(active ? 8 : 20))
            guard ContinuousClock.now < end else { break }
            try ensureControl()
            if active, pulses.take(at: .now) { try automationPulse?() }
        }
    }

    func setValue(_ element: AXUIElement, _ value: Double) throws {
        try ensureControl(element)
        guard AXUIElementSetAttributeValue(element, "AXValue" as CFString, NSNumber(value: value)) == .success else {
            throw BridgeIssue("djay declined a control change.")
        }
    }

    func perform(_ element: AXUIElement, _ action: String) throws {
        try ensureControl(element)
        guard AXUIElementPerformAction(element, action as CFString) == .success else {
            throw BridgeIssue("djay declined \(action.replacingOccurrences(of: "AX", with: "")).")
        }
    }

    func setFocus(_ element: AXUIElement, _ on: Bool = true) throws -> Bool {
        try ensureControl(element)
        return AXUIElementSetAttributeValue(element, "AXFocused" as CFString, on ? kCFBooleanTrue : kCFBooleanFalse) == .success
    }

    func selectRow(_ row: AXUIElement, in table: AXUIElement) throws {
        try ensureControl(row)
        _ = AXUIElementPerformAction(row, "AXScrollToVisible" as CFString)
        // djay's Load shortcut acts on the focused list. After a click on a
        // playlist that is the playlist list, and Load silently does nothing
        // (measured live 22 Dec).
        try ensureControl(table)
        guard AXUIElementSetAttributeValue(table, "AXFocused" as CFString, kCFBooleanTrue) == .success else {
            throw BridgeIssue("djay won't focus the song list.")
        }
        try ensureControl(table)
        if AXUIElementSetAttributeValue(table, "AXSelectedRows" as CFString, [row] as CFArray) != .success {
            try ensureControl(row)
            guard AXUIElementSetAttributeValue(row, "AXSelected" as CFString, kCFBooleanTrue) == .success else {
                throw BridgeIssue("djay won't select this row.")
            }
        }
    }

    /// Sleep in short steps, re-checking control between them.
    func wait(_ seconds: Double) async throws {
        let goal = ContinuousClock.now.advanced(by: .seconds(max(0, seconds)))
        while ContinuousClock.now < goal {
            try Task.checkCancellation()
            if cancelled { throw BridgeIssue("Control released. Music may still be playing in djay.") }
            if remaining <= 0 { throw BridgeIssue("Time is up. Control released. The current deck may keep playing.") }
            let active = automationActive?() == true
            try await sleepSlice(until: goal, active: active, interval: .milliseconds(active ? 8 : 50))
            if active {
                try await recoveringWindow {}
                if pulses.take(at: .now) { try automationPulse?() }
                if ContinuousClock.now >= goal { return }
            }
        }
        try await recoveringWindow {}
    }
}
