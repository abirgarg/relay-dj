import AppKit
import ApplicationServices
// Capability probe for djay 6 (developer, Phase 0). Targets djay's pid only.
// Never touches PRO pad modes, Neural Mix, Sampler, Slice or Crossfader FX.
setvbuf(stdout, nil, _IONBF, 0)
func v(_ e: AXUIElement, _ a: String) -> CFTypeRef? { var r: CFTypeRef?; return AXUIElementCopyAttributeValue(e, a as CFString, &r) == .success ? r : nil }
func s(_ e: AXUIElement, _ a: String) -> String {
    let x = v(e, a)
    if let t = x as? String { return t }
    if let t = x as? NSAttributedString { return t.string }
    if let n = x as? NSNumber { return n.stringValue }
    return ""
}
func kids(_ e: AXUIElement) -> [AXUIElement] { (v(e, "AXChildren") as? [AXUIElement]) ?? [] }
let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.algoriddim.djay-iphone-free").first!
let pid = app.processIdentifier
let root = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(root, 1.5)
var window: AXUIElement = {
    if let w = v(root, "AXFocusedWindow"), CFGetTypeID(w) == AXUIElementGetTypeID() { return (w as! AXUIElement) }
    return (v(root, "AXMainWindow") as! AXUIElement)
}()
var named = [String: [AXUIElement]]()
var table: AXUIElement?
func scan() {
    named = [:]
    func visit(_ e: AXUIElement, _ d: Int) {
        if d > 60 { return }
        let role = s(e, "AXRole")
        if role == "AXTable" && s(e, "AXTitle") == "Playlist" { table = e; return }
        if role == "AXTable" || role == "AXOutline" { return }
        let desc = s(e, "AXDescription")
        if !desc.isEmpty { named[desc, default: []].append(e) }
        for c in kids(e) { visit(c, d + 1) }
    }
    visit(window, 0)
}
scan()
func visible(_ e: AXUIElement) -> Bool {
    guard let p = v(e, "AXSize"), CFGetTypeID(p) == AXValueGetTypeID() else { return false }
    var size = CGSize.zero; AXValueGetValue(p as! AXValue, .cgSize, &size); return size.width > 0 && size.height > 0
}
func el(_ name: String) -> AXUIElement? { let l = named[name] ?? []; return l.first(where: visible) ?? l.first }
func val(_ name: String) -> String { el(name).map { s($0, "AXValue") } ?? "<none>" }
func title(_ name: String) -> String { el(name).map { s($0, "AXTitle") } ?? "<none>" }
func press(_ name: String) -> Bool { guard let e = el(name) else { print("  ! missing", name); return false }; return AXUIElementPerformAction(e, "AXPress" as CFString) == .success }
func step(_ name: String, up: Bool) -> Bool { guard let e = el(name) else { return false }; return AXUIElementPerformAction(e, (up ? "AXIncrement" : "AXDecrement") as CFString) == .success }
func key(_ code: CGKeyCode, _ flags: CGEventFlags, arrow: Bool = false) {
    let d = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!, u = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)!
    for e in [d, u] {
        let base: CGEventFlags = arrow ? CGEventFlags(rawValue: 0x20A00000) : []
        e.flags = base.union(flags)
    }
    d.postToPid(pid); u.postToPid(pid)
}
func menuItem(_ path: [String]) -> AXUIElement? {
    guard let barRef = v(root, "AXMenuBar") else { return nil }
    var node = barRef as! AXUIElement
    for name in path {
        var hit: AXUIElement?
        func find(_ e: AXUIElement, _ depth: Int) {
            if hit != nil || depth > 3 { return }
            for c in kids(e) where s(c, "AXTitle") == name { hit = c; return }
            for c in kids(e) where s(c, "AXRole") == "AXMenu" { find(c, depth + 1) }
        }
        find(node, 0)
        guard let h = hit else { return nil }
        node = h
    }
    return node
}
func menu(_ path: [String]) -> Bool { guard let m = menuItem(path) else { print("  ! no menu", path); return false }; return AXUIElementPerformAction(m, "AXPress" as CFString) == .success }
func checked(_ path: [String]) -> Bool? { menuItem(path).map { !s($0, "AXMenuItemMarkChar").isEmpty } }
func enabled(_ path: [String]) -> Bool? { menuItem(path).map { (v($0, "AXEnabled") as? Bool) ?? false } }
func sleep(_ s: Double) { Thread.sleep(forTimeInterval: s) }
func allAttrs(_ name: String) -> String {
    guard let e = el(name) else { return "<none>" }
    var names: CFArray?
    AXUIElementCopyAttributeNames(e, &names)
    let list = (names as? [String]) ?? []
    return list.filter { !["AXParent","AXWindow","AXTopLevelUIElement","AXChildren","AXChildrenInNavigationOrder","AXFrame","AXPosition","AXSize","AXActivationPoint"].contains($0) }
        .map { "\($0)=\(s(e, $0))" }.joined(separator: " ")
}
func deckState(_ d: Int) -> String {
    "play=\(val("Play / Pause, Deck \(d)")) time=\(val("Time, Deck \(d)")) sec=\(val("Section, Deck \(d)"))/\(val("Current Section, Deck \(d)")) bpm=\(val("BPM, Deck \(d)")) key=\(val("Key, Deck \(d)")) tempo=\(val("Tempo, Deck \(d)"))"
}
let arg = CommandLine.arguments.dropFirst().first ?? "read"
print("djay pid", pid, "mode", arg)
print("deck1:", deckState(1)); print("deck2:", deckState(2))
print("xfader", val("Crossfader"), "vol", val("Line volume, Deck 1"), val("Line volume, Deck 2"), "gain", val("Gain, Deck 1"), val("Gain, Deck 2"))
print("curve:", ["Default","Linear","Constant Power","Dipped","Cut"].filter { checked(["Mixer","Crossfade Curve",$0]) == true })
print("linefader curve:", ["Default","Linear","Cut"].filter { checked(["Mixer","Linefader Curve",$0]) == true })
print("quantize menu d1:", checked(["Deck 1","Quantize"]) as Any, "slip:", checked(["Deck 1","Slip Mode"]) as Any)
for n in 1...8 { print("pad \(n):", allAttrs("Cue \(n), Deck 1")) }
print("cue points popup:", allAttrs("Cue Points, Deck 1"))
print("magic:", (named["Magic Cue Points, Deck 1"] ?? []).map { s($0, "AXValue") })
print("beatjump:", val("Beat Jump Forward, Deck 1"), "loop:", title("Loop, Deck 1"), val("Loop, Deck 1"))
print("instant fx:", allAttrs("Main Instant FX 1, Deck 1"), "|", allAttrs("Main Instant FX 2, Deck 1"))
print("jog:", allAttrs("Jogwheel, Deck 1"))
print("pitch bend+:", allAttrs("Pitch Bend +, Deck 1"))
print("phrase:", (named["Phrase, Deck 1"] ?? []).map { s($0, "AXValue") + "/" + s($0, "AXTitle") })
if arg == "read" { exit(0) }
