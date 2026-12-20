import AppKit
import ApplicationServices
// Read-only dump of djay's main window (no writes, no actions).
func v(_ e: AXUIElement, _ a: String) -> CFTypeRef? { var r: CFTypeRef?; return AXUIElementCopyAttributeValue(e, a as CFString, &r) == .success ? r : nil }
func s(_ e: AXUIElement, _ a: String) -> String {
    let x = v(e, a)
    if let t = x as? String { return t }
    if let t = x as? NSAttributedString { return t.string }
    if let n = x as? NSNumber { return n.stringValue }
    return ""
}
func kids(_ e: AXUIElement) -> [AXUIElement] { (v(e, "AXChildren") as? [AXUIElement]) ?? [] }
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.algoriddim.djay-iphone-free")
guard let app = apps.first else { print("no djay"); exit(1) }
let root = AXUIElementCreateApplication(app.processIdentifier)
AXUIElementSetMessagingTimeout(root, 1.5)
var win: AXUIElement? = nil
if let w = v(root, "AXFocusedWindow"), CFGetTypeID(w) == AXUIElementGetTypeID() { win = (w as! AXUIElement) }
if win == nil, let w = v(root, "AXMainWindow"), CFGetTypeID(w) == AXUIElementGetTypeID() { win = (w as! AXUIElement) }
guard let window = win else { print("no window"); exit(2) }
print("window:", s(window, "AXTitle"), "windows attr count:", (v(root, "AXWindows") as? [AXUIElement])?.count ?? -1)
var count = 0
func visit(_ e: AXUIElement, _ d: Int, _ path: String) {
    count += 1; if count > 20000 || d > 60 { return }
    let role = s(e, "AXRole")
    var line = String(repeating: " ", count: min(d, 30)) + role
    let sub = s(e, "AXSubrole"); if !sub.isEmpty { line += "/" + sub }
    for (a, l) in [("AXTitle","t"),("AXDescription","d"),("AXValue","v"),("AXHelp","h"),("AXIdentifier","id")] {
        let x = s(e, a); if !x.isEmpty { line += " \(l)=\"\(x.prefix(60))\"" }
    }
    var acts: CFArray?
    if AXUIElementCopyActionNames(e, &acts) == .success, let list = acts as? [String] {
        let shown = list.filter { !["AXShowMenu","AXScrollToVisible"].contains($0) }.map { $0.replacingOccurrences(of: "AX", with: "") }
        if !shown.isEmpty { line += " act=" + shown.joined(separator: ",") }
    }
    var flag: DarwinBoolean = false
    if AXUIElementIsAttributeSettable(e, "AXValue" as CFString, &flag) == .success, flag.boolValue { line += " set=Value" }
    let k = kids(e)
    if !k.isEmpty { line += " kids=\(k.count)" }
    print(line + "  #" + path)
    var rows = 0
    for (i, c) in k.enumerated() {
        if s(c, "AXRole") == "AXRow" { rows += 1; if rows > 2 { continue } }
        visit(c, d + 1, path + "." + String(i))
    }
}
visit(window, 0, "w")
print("visited", count)
