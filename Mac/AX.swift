import AppKit
import ApplicationServices

struct BridgeIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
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
