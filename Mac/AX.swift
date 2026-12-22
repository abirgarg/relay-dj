import AppKit
import ApplicationServices

struct BridgeIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// djay shows a dialog or is redrawing its main window. Input waits until the
/// same window is back, for a short time only (DjayLink.recoveringWindow).
struct WindowUnavailable: LocalizedError {
    /// The owner has a menu or djay's search open. Keys would land in it.
    var inUse = false
    var errorDescription: String? {
        inUse ? "Control released. Close the menu or leave the djay search field."
              : "Control released. djay showed a dialog or changed its window."
    }
}

// The one external process Relay addresses.
@MainActor
enum DjayApp {
    static let identifier = "com.algoriddim.djay-iphone-free"
    static func root(for target: NSRunningApplication) -> AXUIElement? {
        guard target.bundleIdentifier == identifier, !target.isTerminated else { return nil }
        return AXUIElementCreateApplication(target.processIdentifier)
    }
    static func requestAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
}

func axValue(_ item: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(item, attribute as CFString, &value) == .success else { return nil }
    return value
}

func elements(_ item: AXUIElement, _ key: String) -> [AXUIElement] {
    (axValue(item, key) as? [AXUIElement]) ?? []
}

func number(_ node: AXUIElement, _ key: String) -> Double? {
    guard let n = axValue(node, key) as? NSNumber, n.doubleValue.isFinite else { return nil }
    return n.doubleValue
}

func axText(_ node: AXUIElement, _ attr: String) -> String {
    let v = axValue(node, attr)
    if let s = v as? String { return s }
    if let a = v as? NSAttributedString { return a.string }
    if let n = v as? NSNumber, attr == "AXValue" { return n.stringValue }
    return ""
}

func asElement(_ item: CFTypeRef?) -> AXUIElement? {
    guard let item, CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
    return (item as! AXUIElement)
}

func ownerIs(_ node: AXUIElement, _ pid: pid_t) -> Bool {
    var actual: pid_t = 0
    return AXUIElementGetPid(node, &actual) == .success && actual == pid
}

func containingWindow(_ element: AXUIElement, pid: pid_t) -> AXUIElement? {
    var candidate: AXUIElement? = element
    for _ in 0..<40 {
        guard let item = candidate, ownerIs(item, pid) else { return nil }
        if let host = asElement(axValue(item, "AXWindow")) { return host }
        if axText(item, "AXRole") == "AXWindow" { return item }
        candidate = asElement(axValue(item, "AXParent"))
    }
    return nil
}

/// Only a stable, nonzero native window number can prove a new AX object
/// represents the very same window. A matching title is never sufficient.
func mainWindowRebuilt(_ app: AXUIElement, pid: pid_t, number expected: Double?) -> AXUIElement? {
    guard let expected, expected > 0, let w = currentWindow(app, pid),
          let main = asElement(axValue(app, "AXMainWindow")), CFEqual(w, main),
          number(w, "AXWindowNumber") == expected else { return nil }
    return w
}

/// djay's main window, refusing sheets, dialogs and modal panels.
func currentWindow(_ app: AXUIElement, _ pid: pid_t) -> AXUIElement? {
    var candidate = asElement(axValue(app, "AXFocusedWindow")) ?? asElement(axValue(app, "AXMainWindow"))
    if candidate == nil {
        let windows = elements(app, "AXWindows")
        if windows.count == 1 { candidate = windows.first }
    }
    guard let window = candidate, ownerIs(window, pid),
          axText(window, "AXRole") == "AXWindow",
          !["AXDialog", "AXSystemDialog", "AXFloatingWindow", "AXSystemFloatingWindow"].contains(axText(window, "AXSubrole")),
          axValue(window, "AXModal") as? Bool != true, elements(window, "AXSheets").isEmpty else { return nil }
    return window
}

/// The one djay alert that Relay may close (owner's decision, 22 Dec 2026):
/// "Could not load track", when OK is its only button. Everything else that
/// djay shows still stops Relay.
enum LoadAlert {
    static let title = "Could not load track"
    struct Node { var role: String; var subrole = ""; var text: String }

    /// djay shows it in two forms, both seen live on 22 Dec: a modal dialog, or
    /// a sheet. `attached`: the sheet hangs on the window that Relay controls.
    static func matches(role: String, subrole: String, modal: Bool, attached: Bool, nodes: [Node]) -> Bool {
        guard (role == "AXWindow" && subrole == "AXDialog" && modal) ||
              (role == "AXSheet" && subrole.isEmpty && attached) else { return false }
        let windowControls = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"]
        let parts = nodes.filter { !windowControls.contains($0.subrole) }
        guard parts.allSatisfy({ ["AXImage", "AXStaticText", "AXButton", "AXGroup"].contains($0.role) }) else { return false }
        let texts = parts.filter { $0.role == "AXStaticText" }.map(\.text)
        return texts.first == title && texts.count <= 2 && parts.filter { $0.role == "AXButton" }.map(\.text) == ["OK"]
    }

    /// The alert's OK button, or nil for any other window.
    @MainActor static func okButton(_ app: AXUIElement, _ pid: pid_t, main: AXUIElement) -> AXUIElement? {
        guard let window = asElement(axValue(app, "AXFocusedWindow")), ownerIs(window, pid) else { return nil }
        var found = [(element: AXUIElement, node: Node)]()
        func walk(_ element: AXUIElement, _ depth: Int) -> Bool {
            for child in elements(element, "AXChildren") {
                guard depth < 6, found.count < 24, ownerIs(child, pid) else { return false }
                let text = ["AXTitle", "AXValue", "AXDescription"].map { axText(child, $0) }.first { !$0.isEmpty } ?? ""
                found.append((child, Node(role: axText(child, "AXRole"), subrole: axText(child, "AXSubrole"), text: text)))
                guard walk(child, depth + 1) else { return false }
            }
            return true
        }
        let host = asElement(axValue(window, "AXParent"))
        let attached = host.map { CFEqual($0, main) && ownerIs($0, pid) && axText($0, "AXSubrole") == "AXStandardWindow" } ?? false
        guard walk(window, 0), elements(window, "AXSheets").isEmpty,
              matches(role: axText(window, "AXRole"), subrole: axText(window, "AXSubrole"),
                      modal: axValue(window, "AXModal") as? Bool == true, attached: attached, nodes: found.map(\.node)),
              let ok = found.first(where: { $0.node.role == "AXButton" && $0.node.text == "OK" })?.element,
              axValue(ok, "AXEnabled") as? Bool == true else { return nil }
        return ok
    }
}
