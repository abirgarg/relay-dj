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

// ---------------------------------------------------------------- active probe
// Runs only with both decks paused. Works on deck 2 with the crossfader on deck 1.
func playing(_ d: Int) -> Bool { val("Play / Pause, Deck \(d)") == "Active" }
guard !playing(1) && !playing(2) else { print("ABORT: a deck is playing"); exit(3) }
func sheetUp() -> Bool { ((v(window, "AXSheets") as? [AXUIElement]) ?? []).count > 0 }
var results = [String: Any]()
func rec(_ k: String, _ x: Any) { results[k] = x; print("•", k, "=", x) }
let D = 2
let xf0 = val("Crossfader")
rec("start.crossfader", xf0)
if xf0 != "0%" { key(123, [.maskShift, .maskCommand], arrow: true); sleep(0.4) }   // jump crossfader to deck 1: deck 2 silent
rec("silent.crossfader", val("Crossfader"))
guard val("Crossfader") == "0%" else { print("ABORT: crossfader not on deck 1"); exit(4) }
func pads() -> [String] { (1...8).map { n in let e = el("Cue \(n), Deck \(D)"); return e.map { "t=\(s($0, "AXTitle"))|v=\(s($0, "AXValue"))|h=\(s($0, "AXHelp"))|sel=\(s($0, "AXSelected"))" } ?? "none" } }
let base = pads()
rec("pads.before", base)
let deckTime0 = val("Time, Deck \(D)")
rec("deck2.time0", deckTime0)
// 1. Set Cue Point on an empty pad 1-4 via the menu shortcut (⌥O ⌥I ⌥U ⌥Y)
let setKeys: [CGKeyCode] = [31, 34, 32, 16]   // o i u y
let emptyIdx = (0..<4).first { base[$0].hasPrefix("t=|v=|") }
var placed: Int? = nil
if let i = emptyIdx, !sheetUp() {
    key(setKeys[i], [.maskAlternate]); sleep(0.5)
    let after = pads()
    rec("pads.afterSetCue\(i+1)", after)
    rec("setCue.changed", after[i] != base[i])
    placed = i + 1
}
// 2. Jump away, then press the pad: does it jump back / start playback?
if let p = placed {
    key(28, []); sleep(0.6)            // deck 2 beat jump forward = "8"
    rec("afterJump.time", val("Time, Deck \(D)"))
    _ = press("Cue \(p), Deck \(D)"); sleep(0.5)
    rec("afterPad.time", val("Time, Deck \(D)")); rec("afterPad.playing", playing(D))
    if playing(D) { _ = press("Play / Pause, Deck \(D)"); sleep(0.4) }
}
// 3. Empty pad press on 5-8: does it set a cue?
let empty58 = (4..<8).first { base[$0].hasPrefix("t=|v=|") }
var pressedEmpty: Int? = nil
if let i = empty58, !sheetUp() {
    _ = press("Cue \(i+1), Deck \(D)"); sleep(0.5)
    let after = pads(); rec("pads.afterEmptyPress\(i+1)", after); rec("emptyPress.changed", after[i] != base[i])
    rec("emptyPress.playing", playing(D)); if playing(D) { _ = press("Play / Pause, Deck \(D)"); sleep(0.4) }
    pressedEmpty = i + 1
}
// 4. Edit mode delete of a single pad
var editWorked = false
if placed != nil || pressedEmpty != nil {
    _ = press("Edit, Deck \(D)"); sleep(0.4)
    rec("editMode.pads", pads())
    rec("editMode.editValue", (named["Edit, Deck \(D)"] ?? []).map { s($0, "AXValue") })
    if let p = pressedEmpty ?? placed { _ = press("Cue \(p), Deck \(D)"); sleep(0.5); let after = pads(); rec("editMode.afterPress\(p)", after); editWorked = after[p-1] == base[p-1] }
    _ = press("Edit, Deck \(D)"); sleep(0.3)
    rec("editMode.deletes", editWorked)
    if editWorked, let p = placed, p != pressedEmpty {
        _ = press("Edit, Deck \(D)"); sleep(0.3); _ = press("Cue \(p), Deck \(D)"); sleep(0.4); _ = press("Edit, Deck \(D)"); sleep(0.3)
    }
    let now = pads()
    rec("pads.afterCleanup", now)
    rec("pads.restored", now == base)
    if now != base && base.allSatisfy({ $0.hasPrefix("t=|v=|") }) {
        key(35, [.maskAlternate, .maskShift]); sleep(0.5)   // ⌥⇧P = Clear Cue Points deck 2: song had no owner cues
        rec("clearCues.used", true); rec("pads.afterClear", pads()); rec("pads.restored2", pads() == base)
    }
}
// 5. Sliders: step sizes, restored
for name in ["Line volume", "Gain", "Low EQ", "Mid EQ", "High EQ", "Filter", "Tempo"] {
    let n = "\(name), Deck \(D)"; let a = val(n)
    _ = step(n, up: false); sleep(0.25); let b = val(n)
    _ = step(n, up: true); sleep(0.25); let c = val(n)
    rec("slider.\(name)", "\(a) -> \(b) -> \(c)")
}
// 6. Key raise / lower / match
let k0 = val("Key, Deck \(D)")
_ = press("Raise Key, Deck \(D)"); sleep(0.4); let k1 = val("Key, Deck \(D)")
_ = press("Lower Key, Deck \(D)"); sleep(0.4); let k2 = val("Key, Deck \(D)")
rec("key.raiseLower", "\(k0) -> \(k1) -> \(k2)")
rec("key.otherDeck", val("Key, Deck 1"))
_ = press("Match Key, Deck \(D)"); sleep(0.5); let k3 = val("Key, Deck \(D)")
rec("key.match", "\(k0) -> \(k3)")
if k3 != k0 { // undo with raise/lower until restored (max 6)
    for _ in 0..<6 where val("Key, Deck \(D)") != k0 { _ = press("Lower Key, Deck \(D)"); sleep(0.3) }
    if val("Key, Deck \(D)") != k0 { for _ in 0..<12 where val("Key, Deck \(D)") != k0 { _ = press("Raise Key, Deck \(D)"); sleep(0.3) } }
}
rec("key.restored", val("Key, Deck \(D)") == k0)
// 7. Beat jump length
var sizes = [val("Beat Jump Forward, Deck \(D)")]
for _ in 0..<5 { _ = menu(["Deck \(D)", "Beat Jump", "Decrease Length"]); sleep(0.25); sizes.append(val("Beat Jump Forward, Deck \(D)")) }
for _ in 0..<8 where val("Beat Jump Forward, Deck \(D)") != sizes[0] { _ = menu(["Deck \(D)", "Beat Jump", "Increase Length"]); sleep(0.25) }
rec("beatJump.sizes", sizes); rec("beatJump.restored", val("Beat Jump Forward, Deck \(D)") == sizes[0])
// 8. FX 2 and FX 3 toggles
for slot in [2, 3] {
    let path = ["Deck \(D)", "FX", "FX \(slot) Enabled"]
    let before = checked(path)
    _ = menu(path); sleep(0.3); let on = checked(path)
    _ = menu(path); sleep(0.3); let off = checked(path)
    rec("fx\(slot)", "\(String(describing: before)) -> \(String(describing: on)) -> \(String(describing: off))")
}
// 9. Pitch bend while playing silently: watch the tempo readouts during presses
_ = press("Play / Pause, Deck \(D)"); sleep(1.0)
if playing(D) && val("Crossfader") == "0%" {
    var seen = Set<String>()
    let tempoButtons = named.keys.filter { $0.hasSuffix(", Deck \(D)") && Double($0.split(separator: ",")[0]) != nil }
    let t0 = Date()
    while Date().timeIntervalSince(t0) < 3 {
        _ = press("Pitch Bend +, Deck \(D)")
        seen.insert("tempo=\(val("Tempo, Deck \(D)")) btn=\(tempoButtons.map { $0 }.joined(separator: ";"))")
        sleep(0.03)
    }
    scan()
    rec("pitchBend.readouts", Array(seen).sorted())
    _ = press("Play / Pause, Deck \(D)"); sleep(0.4)
}
rec("end.playing", [playing(1), playing(2)])
if xf0 != "0%" { if xf0 == "100%" { key(124, [.maskShift, .maskCommand], arrow: true) } else if xf0 == "50%" { key(126, [.maskShift, .maskCommand], arrow: true) }; sleep(0.4) }
rec("end.crossfader", val("Crossfader"))
let data = try! JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys])
try! data.write(to: URL(fileURLWithPath: CommandLine.arguments.dropFirst(2).first ?? "probe-result.json"))
print("done")

