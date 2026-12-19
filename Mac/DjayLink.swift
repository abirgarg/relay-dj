import AppKit
import ApplicationServices

// The only bridge to djay. Reads target the verified djay process. Every
// keystroke, AX write and AX action first passes ensureControl(): djay must
// be running, in the same main window, with no dialog, sheet, menu or text
// field focused, inside the session deadline and not cancelled, and in front
// unless the session runs in the background. Keystrokes are posted to djay's
// process only, so they never reach the app you are working in.
@MainActor
final class DjayLink {
    let app: NSRunningApplication
    let pid: pid_t
    let root: AXUIElement
    private(set) var window: AXUIElement
    private var deadline: ContinuousClock.Instant
    private(set) var cancelled = false
    /// Mixing while djay sits behind other apps: djay isn't brought forward
    /// and needn't be in front. Every other check still applies.
    let background: Bool
    var log: ((String) -> Void)?
    /// Keys sent this session, for the report and the on-screen log.
    private(set) var sent = [String]()

    private init(app: NSRunningApplication, root: AXUIElement, window: AXUIElement, seconds: Double, background: Bool) {
        self.app = app; pid = app.processIdentifier; self.root = root; self.window = window; self.background = background
        deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
    }

    /// Finds the single running djay and binds to its main window, bringing it
    /// forward unless the session runs in the background.
    static func connect(seconds: Double, background: Bool = false) async throws -> DjayLink {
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
            guard let w = currentWindow(root, djay.processIdentifier) else {
                throw BridgeIssue("Close any djay dialog and leave its main window open.")
            }
            return DjayLink(app: djay, root: root, window: w, seconds: seconds, background: true)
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
    func cancel() { cancelled = true }

    /// Re-binds after djay rebuilt its window, only if it is the same process (and still frontmost unless in the background).
    func refreshWindow() throws {
        if !background {
            guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == pid else {
                throw BridgeIssue("djay is no longer in front. Control released.")
            }
        }
        guard let w = currentWindow(root, pid) else { throw BridgeIssue("djay showed a dialog or closed its window. Control released.") }
        window = w
    }

    private static let blockingRoles: Set<String> = ["AXSheet", "AXDialog", "AXPopover", "AXTextField", "AXTextArea",
                                                     "AXSearchField", "AXComboBox", "AXMenu", "AXMenuItem"]

    func ensureControl(_ element: AXUIElement? = nil) throws {
        try Task.checkCancellation()
        guard !cancelled else { throw BridgeIssue("Control released. Music may still be playing in djay.") }
        guard remaining > 0 else { throw BridgeIssue("Time is up. Control released. The current deck may keep playing.") }
        guard AXIsProcessTrusted() else { throw BridgeIssue("Deck access was turned off. Control released.") }
        guard !app.isTerminated else { throw BridgeIssue("djay quit. Control released.") }
        if !background {
            guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == pid,
                  front.bundleIdentifier == DjayApp.identifier else {
                throw BridgeIssue("Control released. djay is no longer the front app.")
            }
        }
        guard let current = currentWindow(root, pid), CFEqual(current, window) else {
            throw BridgeIssue("Control released. djay showed a dialog or changed its window.")
        }
        if let element {
            guard ownerIs(element, pid), let host = containingWindow(element, pid: pid), CFEqual(host, window) else {
                throw BridgeIssue("Cannot confirm this control belongs to the djay window.")
            }
        }
        if let focus = asElement(axValue(root, "AXFocusedUIElement")),
           Self.blockingRoles.contains(axText(focus, "AXRole")) {
            throw BridgeIssue("Control released. Close the menu or leave the djay search field.")
        }
    }

    /// One keystroke to djay's process only. Arrow keys keep the numeric-pad
    /// and function flags a physical keyboard sets; replacing them made djay
    /// ignore the transition arrow in earlier builds.
    func press(_ key: DjayKey) throws {
        guard let chord = key.chord,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: chord.code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: chord.code, keyDown: false) else {
            throw BridgeIssue("Couldn't form the djay shortcut for \(key).")
        }
        let modifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskAlphaShift]
        for event in [down, up] {
            event.flags = event.flags.subtracting(modifiers).union(chord.flags)
        }
        try ensureControl()
        down.postToPid(pid)
        up.postToPid(pid)
        sent.append(key.description)
        log?("⌨︎ " + key.description)
    }

    /// Holds a momentary control such as a loop roll, then releases it even if
    /// control is lost, so djay never keeps a held key.
    func hold(_ key: DjayKey, seconds: Double) async throws {
        guard let chord = key.chord,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: chord.code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: chord.code, keyDown: false) else {
            throw BridgeIssue("Couldn't form the djay shortcut for \(key).")
        }
        let modifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskAlphaShift]
        for event in [down, up] { event.flags = event.flags.subtracting(modifiers).union(chord.flags) }
        try ensureControl()
        down.postToPid(pid)
        sent.append(key.description + " (held)")
        log?("⌨︎ " + key.description + " held")
        defer { up.postToPid(pid) }
        let end = ContinuousClock.now.advanced(by: .seconds(max(0.05, seconds)))
        while ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(20))
            if cancelled || (!background && NSWorkspace.shared.frontmostApplication?.processIdentifier != pid) { break }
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
            try await ContinuousClock().sleep(until: min(goal, .now.advanced(by: .milliseconds(50))))
        }
        try ensureControl()
    }
}
