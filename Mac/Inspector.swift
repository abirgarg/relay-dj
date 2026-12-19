import AppKit
import ApplicationServices

// Read-only diagnostics for the developer. Never sets an attribute, performs
// an action or posts an event. Writes a local dump of djay's accessibility
// tree, menu shortcuts and values that change between samples.
@MainActor
enum Inspector {
    static var folder: URL? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--inspect"), args.indices.contains(i + 1),
              let token = UUID(uuidString: args[i + 1]) else { return nil }
        return Bundle.main.bundleURL.deletingLastPathComponent()
            .appendingPathComponent("Checks").appendingPathComponent(token.uuidString)
    }

    static func argument(_ name: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: name), args.indices.contains(i + 1) else { return nil }
        return args[i + 1]
    }

    static func run() -> Int32 {
        guard let folder else { return 2 }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func save(_ name: String, _ text: String) {
            try? text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        save("status.txt", "starting")
        if !AXIsProcessTrusted() {
            save("status.txt", "waiting-for-accessibility")
            DjayApp.requestAccess()
            let deadline = Date().addingTimeInterval(Double(argument("--wait") ?? "") ?? 420)
            while !AXIsProcessTrusted() && Date() < deadline { Thread.sleep(forTimeInterval: 1) }
            guard AXIsProcessTrusted() else { save("status.txt", "not-trusted"); return 3 }
        }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: DjayApp.identifier)
        guard apps.count == 1, let djay = apps.first, let root = DjayApp.root(for: djay) else {
            save("status.txt", "no-djay \(apps.count)"); return 4
        }
        AXUIElementSetMessagingTimeout(root, 1.5)
        let samples = max(1, min(30, Int(argument("--samples") ?? "") ?? 3))
        let interval = max(0.2, min(5, Double(argument("--interval") ?? "") ?? 1))
        var dump = TreeDump(root: root)
        dump.run()
        save("ax-tree.txt", dump.header() + dump.lines.joined(separator: "\n"))
        save("menus.txt", MenuDump(root: root).text())
        var changes = [String]()
        var previous = dump.snapshot
        for n in 1..<max(2, samples + 1) where samples > 1 {
            Thread.sleep(forTimeInterval: interval)
            var next = TreeDump(root: root, quiet: true)
            next.run()
            let current = next.snapshot
            for (path, value) in current.sorted(by: { $0.key < $1.key }) where previous[path] != nil && previous[path] != value {
                changes.append(String(format: "t=%.1fs %@  %@  →  %@", Double(n) * interval, path, previous[path]!, value))
            }
            previous = current
        }
        save("changes.txt", changes.isEmpty ? "No values changed between samples." : changes.joined(separator: "\n"))
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"
        let version = djay.bundleURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String } ?? "?"
        save("status.txt", "done nodes=\(dump.visited) djay=\(version) frontmost=\(front) trusted=\(AXIsProcessTrusted())")
        return 0
    }
}

private func describe(_ raw: Any?) -> String? {
    guard let raw else { return nil }
    let ref = raw as CFTypeRef
    if CFGetTypeID(ref) == AXValueGetTypeID() {
        let v = ref as! AXValue
        switch AXValueGetType(v) {
        case .cgPoint: var p = CGPoint.zero; AXValueGetValue(v, .cgPoint, &p); return "pt(\(Int(p.x)),\(Int(p.y)))"
        case .cgSize: var s = CGSize.zero; AXValueGetValue(v, .cgSize, &s); return "size(\(Int(s.width)),\(Int(s.height)))"
        case .cgRect: var r = CGRect.zero; AXValueGetValue(v, .cgRect, &r); return "rect(\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height)))"
        case .cfRange: var r = CFRange(); AXValueGetValue(v, .cfRange, &r); return "range(\(r.location),\(r.length))"
        case .axError: return nil
        default: return "axvalue"
        }
    }
    if CFGetTypeID(ref) == AXUIElementGetTypeID() { return "<element>" }
    if let s = raw as? String { return s }
    if let a = raw as? NSAttributedString { return a.string }
    if let n = raw as? NSNumber { return n.stringValue }
    if let a = raw as? [Any] { return "[\(a.count)]" }
    return String(describing: type(of: raw))
}

private func clip(_ s: String, _ n: Int = 90) -> String {
    let flat = s.replacingOccurrences(of: "\n", with: "⏎").replacingOccurrences(of: "\"", with: "'")
    return flat.count > n ? String(flat.prefix(n)) + "…" : flat
}

struct TreeDump {
    let root: AXUIElement
    var quiet = false
    var lines = [String]()
    var snapshot = [String: String]()
    var visited = 0
    var roles = [String: Int]()
    var budget = 40000
    var windows = [String]()
    var focus = ""

    init(root: AXUIElement, quiet: Bool = false) { self.root = root; self.quiet = quiet }

    mutating func run() {
        let list = elements(root, "AXWindows")
        for (i, w) in list.enumerated() {
            let info = attributes(w)
            windows.append("window \(i): \(info["title"] ?? "") subrole=\(info["subrole"] ?? "") frame=\(info["frame"] ?? "") main=\(info["main"] ?? "") focused=\(info["focused"] ?? "")")
            visit(w, depth: 0, path: "w\(i)", rowLimit: 80)
        }
        if !quiet, let f = asElement(axValue(root, "AXFocusedUIElement")) {
            var chain = [String]()
            var node: AXUIElement? = f
            for _ in 0..<20 {
                guard let n = node else { break }
                let a = attributes(n)
                chain.append("\(a["role"] ?? "?") t=\(a["title"] ?? "") d=\(a["desc"] ?? "")")
                node = asElement(axValue(n, "AXParent"))
            }
            focus = chain.joined(separator: "  ⟵  ")
        }
    }

    func header() -> String {
        var h = "Windows\n" + windows.joined(separator: "\n") + "\n\nFocused: " + focus + "\n\nRoles: "
        h += roles.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        return h + "\nVisited \(visited)\n\n"
    }

    func attributes(_ e: AXUIElement) -> [String: String] {
        let keys = ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXValue", "AXValueDescription", "AXHelp",
                    "AXIdentifier", "AXEnabled", "AXFocused", "AXSelected", "AXPosition", "AXSize", "AXMinValue",
                    "AXMaxValue", "AXRoleDescription", "AXMain", "AXOrientation"]
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(e, keys as CFArray, [], &raw) == .success,
              let values = raw as? [Any], values.count == keys.count else { return [:] }
        var out = [String: String]()
        let names = ["role", "subrole", "title", "desc", "value", "vdesc", "help", "id", "enabled", "focused",
                     "selected", "pos", "size", "min", "max", "rdesc", "main", "orient"]
        for (i, name) in names.enumerated() { if let d = describe(values[i]), !d.isEmpty { out[name] = d } }
        if let p = out["pos"], let s = out["size"] {
            let nums = (p + s).components(separatedBy: CharacterSet(charactersIn: "-0123456789").inverted).filter { !$0.isEmpty }
            if nums.count == 4 { out["frame"] = "[\(nums.joined(separator: ","))]" }
        }
        return out
    }

    mutating func visit(_ e: AXUIElement, depth: Int, path: String, rowLimit: Int) {
        budget -= 1
        guard budget > 0, depth < 70 else { return }
        visited += 1
        let a = attributes(e)
        let role = a["role"] ?? "?"
        roles[role, default: 0] += 1
        snapshot[path] = [a["title"], a["desc"], a["value"], a["vdesc"]].map { $0 ?? "" }.joined(separator: "|")
        let kids = elements(e, "AXChildren")
        if !quiet {
            var line = String(repeating: "  ", count: min(depth, 40)) + role
            if let s = a["subrole"] { line += "/" + s }
            for (key, label) in [("title", "t"), ("desc", "d"), ("value", "v"), ("vdesc", "vd"), ("help", "h"), ("id", "id")] {
                if let x = a[key] { line += " \(label)=\"\(clip(x))\"" }
            }
            if let f = a["frame"] { line += " \(f)" }
            if let lo = a["min"], let hi = a["max"] { line += " range=\(lo)..\(hi)" }
            if a["enabled"] == "0" { line += " DISABLED" }
            if a["focused"] == "1" { line += " FOCUSED" }
            if a["selected"] == "1" { line += " SELECTED" }
            var settable = [String]()
            for attr in ["AXValue", "AXFocused", "AXSelected", "AXSelectedRows"] {
                var flag: DarwinBoolean = false
                if AXUIElementIsAttributeSettable(e, attr as CFString, &flag) == .success, flag.boolValue {
                    settable.append(attr.replacingOccurrences(of: "AX", with: ""))
                }
            }
            if !settable.isEmpty { line += " set=" + settable.joined(separator: ",") }
            var actions: CFArray?
            if AXUIElementCopyActionNames(e, &actions) == .success, let list = actions as? [String], !list.isEmpty {
                let shown = list.filter { $0 != "AXShowMenu" && $0 != "AXScrollToVisible" }
                    .map { $0.replacingOccurrences(of: "AX", with: "") }
                if !shown.isEmpty { line += " act=" + shown.joined(separator: ",") }
            }
            if !kids.isEmpty { line += " kids=\(kids.count)" }
            line += "  #" + path
            lines.append(line)
        }
        var limit = rowLimit
        if ["AXTable", "AXOutline"].contains(role) {
            let columns = elements(e, "AXColumns").count
            limit = columns > 2 ? 3 : 120
            if !quiet && columns > 2 {
                let heads = elements(e, "AXColumns").map { col -> String in
                    let h = asElement(axValue(col, "AXHeader"))
                    return [axText(col, "AXTitle"), h.map { axText($0, "AXTitle") } ?? "", axText(col, "AXIdentifier")]
                        .filter { !$0.isEmpty }.joined(separator: "/")
                }
                lines.append(String(repeating: "  ", count: min(depth + 1, 40)) + "· columns: " + heads.joined(separator: " | "))
            }
        }
        var rows = 0
        for (i, child) in kids.enumerated() {
            if axText(child, "AXRole") == "AXRow" {
                rows += 1
                if rows > limit { continue }
            }
            visit(child, depth: depth + 1, path: path + "." + String(i), rowLimit: limit)
        }
        if rows > limit && !quiet {
            lines.append(String(repeating: "  ", count: min(depth + 1, 40)) + "· \(rows - limit) more rows omitted")
        }
    }
}

struct MenuDump {
    let root: AXUIElement
    func text() -> String {
        guard let bar = asElement(axValue(root, "AXMenuBar")) else { return "No menu bar exposed." }
        var lines = [String]()
        func walk(_ e: AXUIElement, _ depth: Int) {
            guard depth < 6 else { return }
            for child in elements(e, "AXChildren") {
                let role = axText(child, "AXRole")
                let title = axText(child, "AXTitle")
                var line = String(repeating: "  ", count: depth) + role + " \"" + title + "\""
                let char = axText(child, "AXMenuItemCmdChar")
                if !char.isEmpty || number(child, "AXMenuItemCmdVirtualKey") != nil {
                    let mods = Int(number(child, "AXMenuItemCmdModifiers") ?? 0)
                    var m = ""
                    if mods & 4 != 0 { m += "⌃" }
                    if mods & 2 != 0 { m += "⌥" }
                    if mods & 1 != 0 { m += "⇧" }
                    if mods & 8 == 0 { m += "⌘" }
                    let key = number(child, "AXMenuItemCmdVirtualKey").map { " vk=\(Int($0))" } ?? ""
                    let glyph = number(child, "AXMenuItemCmdGlyph").map { " glyph=\(Int($0))" } ?? ""
                    line += "  [" + m + char + key + glyph + "]"
                }
                if axValue(child, "AXEnabled") as? Bool == false { line += " disabled" }
                if role != "AXMenu" || depth == 0 || true { lines.append(line) }
                walk(child, depth + 1)
            }
        }
        walk(bar, 0)
        return lines.joined(separator: "\n")
    }
}
