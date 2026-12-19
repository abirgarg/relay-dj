import AppKit
import ApplicationServices
import JavaScriptCore

struct BridgeIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
enum DjayApp {
    static let identifier = "com.algoriddim.djay-iphone-free"
    static func root(for target:NSRunningApplication) -> AXUIElement? {
        guard target.bundleIdentifier==identifier,!target.isTerminated else{return nil}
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

// Read bounds to distinguish left and right. Never click a screen position.
func elementRect(position: Any, size: Any) -> [Double]? {
    let pointValue = position as CFTypeRef
    let sizeValue = size as CFTypeRef
    guard CFGetTypeID(pointValue) == AXValueGetTypeID(),
          CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
    let p = pointValue as! AXValue
    let s = sizeValue as! AXValue
    var origin = CGPoint.zero
    var dimensions = CGSize.zero
    guard AXValueGetType(p) == .cgPoint, AXValueGetType(s) == .cgSize,
          AXValueGetValue(p,.cgPoint,&origin), AXValueGetValue(s,.cgSize,&dimensions),
          dimensions.width > 0, dimensions.height > 0 else { return nil }
    let result = [Double(origin.x),Double(origin.y),Double(dimensions.width),Double(dimensions.height)]
    return result.allSatisfy { $0.isFinite } ? result : nil
}

struct Attributes {
    let rect: [Double]?
    let role: String
    let labels: [String]
    let controlNames: [String]
    let content: [String]
    let enabled: Bool
    let selected: Bool
    let hidden: Bool
    let busy: Bool
    init(_ element: AXUIElement) throws {
        let keys = ["AXRole","AXTitle","AXDescription","AXValue","AXHelp","AXEnabled","AXSelected","AXHidden","AXElementBusy","AXPosition","AXSize","AXValueDescription"]
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &raw) == .success,
              let values = raw as? [Any], values.count == keys.count else {
            throw BridgeIssue("djay is updating its window. Refresh once it is ready.")
        }
        role = values[0] as? String ?? ""
        rect = elementRect(position:values[9],size:values[10])
        let textValues = [1,2,3,4,11].compactMap { index -> String? in
            if let text = values[index] as? String { return text }
            return (values[index] as? NSAttributedString)?.string
        }
        content = [3,1,2].compactMap { index -> String? in
            if let n=values[index] as? NSNumber {return n.stringValue}
            if let v=values[index] as? String {return v}
            return (values[index] as? NSAttributedString)?.string
        }
        controlNames = [1,2].compactMap { k -> String? in
            let v=(values[k] as? String) ?? (values[k] as? NSAttributedString)?.string ?? ""
            return v.isEmpty ? nil : v
        }
        labels = Array(Set(textValues.filter { !$0.isEmpty && $0.utf8.count <= 1024 }))
        enabled = values[5] as? Bool ?? true
        selected = (values[6] as? Bool == true) || (values[3] as? NSNumber)?.boolValue == true
        hidden = values[7] as? Bool ?? false
        busy = values[8] as? Bool ?? false
    }
}


func number(_ node: AXUIElement,_ key: String) -> Double? {
    guard let n = axValue(node,key) as? NSNumber, n.doubleValue.isFinite else { return nil }
    return n.doubleValue
}
func axText(_ node: AXUIElement,_ attr: String) -> String {
    let v = axValue(node,attr)
    return v as? String ?? (v as? NSAttributedString)?.string ?? ""
}
func asElement(_ item: CFTypeRef?) -> AXUIElement? {
    guard let item,CFGetTypeID(item) == AXUIElementGetTypeID() else {return nil}
    return (item as! AXUIElement)
}
func ownerIs(_ node: AXUIElement,_ pid: pid_t) -> Bool {
    var actual: pid_t = 0
    return AXUIElementGetPid(node,&actual) == .success && actual == pid
}
func containingWindow(_ element:AXUIElement,pid:pid_t) -> AXUIElement? {
    var candidate:AXUIElement?=element
    for _ in 0..<30 {
        guard let item=candidate,ownerIs(item,pid) else{return nil}
        if let host=asElement(axValue(item,"AXWindow")) {return host}
        if axText(item,"AXRole")=="AXWindow" {return item}
        candidate=asElement(axValue(item,"AXParent"))
    }
    return nil
}
func currentWindow(_ app: AXUIElement,_ pid: pid_t) -> AXUIElement? {
    var candidate = asElement(axValue(app,"AXFocusedWindow")) ?? asElement(axValue(app,"AXMainWindow"))
    if candidate == nil {
        let windows=elements(app,"AXWindows")
        if windows.count==1 {candidate=windows.first}
    }
    if candidate == nil,let focus=asElement(axValue(app,"AXFocusedUIElement")) {
        candidate=asElement(axValue(focus,"AXWindow"))
    }
    guard let window=candidate, ownerIs(window,pid),
          axText(window,"AXRole") == "AXWindow",
          !["AXDialog","AXSystemDialog","AXFloatingWindow","AXSystemFloatingWindow"].contains(axText(window,"AXSubrole")),
          axValue(window,"AXModal") as? Bool != true, elements(window,"AXSheets").isEmpty else {return nil}
    return window
}
func cellText(_ node: AXUIElement,depth: Int=0) -> [String] {
    guard depth<5 else {return []}
    let labels = ["AXTitle","AXValue","AXDescription"].map {axText(node,$0)}.filter{!$0.isEmpty}
    if axText(node,"AXRole") == "AXStaticText" {return labels}
    return labels + elements(node,"AXChildren").prefix(18).flatMap{cellText($0,depth:depth+1)}
}

struct DeckControls {
    let board:MixerBoard
    let probes: [AXUIElement]
    let bar: Double
    let play: [AXUIElement]
    let sync: [AXUIElement?]
    let row: AXUIElement?
    let playlistList: AXUIElement?
    let table: AXUIElement?
    let bounds: [Double]
    static func playing(_ button:AXUIElement) -> Bool? {
        guard let a = try? Attributes(button) else { return nil }
        let labels=a.labels.map{$0.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)}
        if labels.contains("playing") || labels.contains("on") {return true}
        if labels.contains("paused") || labels.contains("off") {return false}
        if axValue(button,"AXSelected") as? Bool == true {return true}
        if labels.contains(where:{$0.range(of:"^(?:(?:left|right|deck ?[12])[, :–-]+)?pause(?: button)?(?:[ ,:–(-]+(?:deck ?)?(?:1|2|0|left|right)\\)?)?$",options:.regularExpression) != nil}) {return true}
        if let flag=number(button,"AXValue"),flag==0 || flag==1 {return flag==1}
        if let flag=Int(axText(button,"AXValue")),flag==0 || flag==1 {return flag==1}
        if labels.contains(where:{$0.range(of:"^(?:(?:left|right|deck ?[12])[, :–-]+)?play(?: button)?(?:[ ,:–(-]+(?:deck ?)?(?:1|2|0|left|right)\\)?)?$",options:.regularExpression) != nil}) {return false}
        if let selected=axValue(button,"AXSelected") as? Bool {return selected}
        return nil
    }
}

final class DeckScanner {
    let window: AXUIElement
    let bounds: [Double]
    let js: JSContext
    var nodes=[[String:Any]]()
    var refs=[AXUIElement]()
    var rowOwners=[Int:AXUIElement]()
    var tables=[Int]()
    var blocked=false
    var budget=4500
    var summaries=[String:Int]()
    var summary: String {
        let counts=["AXButton","AXSlider","AXCheckBox","AXRow","AXTable"].map{"\($0.dropFirst(2)) \(summaries[$0,default:0])"}.joined(separator:" · ")
        let keys=nodes.filter { e in
            guard let role=e["role"] as? String,["AXButton","AXCheckBox","AXSlider"].contains(role),
                  let labels=e["labels"] as? [String] else{return false}
            return labels.contains{v in ["crossfader","play","pause","sync"].contains(where:{v.lowercased().contains($0)})}
        }
        let recognized=["play","pause","sync","crossfader"].map { term in
            let n=keys.filter {item in
                guard let labels=item["labels"] as? [String] else{return false}
                return labels.contains{$0.lowercased().replacingOccurrences(of:" ",with:"").hasPrefix(term)}
            }.count
            return "\(term) \(n)"
        }.joined(separator:" · ")
        return counts + " · song tables \(tables.count)\n" + recognized
    }
    init(_ window:AXUIElement,_ js: JSContext) throws {
        self.window=window;self.js=js
        guard let rect=try Attributes(window).rect else {throw BridgeIssue("Can't read the djay window size.")}
        bounds=rect
    }
    func scan(_ node:AXUIElement,depth:Int=0) throws {
        budget-=1
        guard budget>0 && depth<30 else {throw BridgeIssue("Too many controls. Close extra side panels in djay.")}
        let a=try Attributes(node)
        if a.hidden {return}
        summaries[a.role,default:0]+=1
        if ["AXSheet","AXDialog","AXMenu","AXPopover"].contains(a.role){blocked=true;return}
        if ["AXMenu","AXMenuBar","AXMenuItem","AXWebArea","AXScrollBar"].contains(a.role){return}
        if a.role=="AXButton" && a.labels.contains(where:{$0.lowercased()=="stop automix"}) {blocked=true;return}
        if ["AXScrollArea","AXGroup","AXSplitGroup"].contains(a.role) && a.labels.contains("Automix") {return}
        if ["AXTable","AXOutline","AXList"].contains(a.role){
            if elements(node,"AXColumns").count>2 {
                tables.append(refs.count);refs.append(node)
                return
            }
            var rows=elements(node,"AXRows")
            if rows.isEmpty {rows=elements(node,"AXChildren")}
            let selected=elements(node,"AXSelectedRows")
            let group=refs.count
            for r in rows.prefix(300){
                let info=try Attributes(r)
                guard !info.hidden && ["AXRow","AXGroup","AXCell"].contains(info.role) else {continue}
                let id=refs.count
                let marked=info.selected || selected.contains{CFEqual($0,r)}
                let labels=cellStrings(r)+info.labels+cellText(r)
                let excluded=["playlist","playlists","music","folder","row","apple music playlist"]
                let visible=labels.first{!excluded.contains($0.lowercased()) && Int($0)==nil} ?? labels.first ?? ""
                let folder=axValue(r,"AXDisclosing") as? Bool == true || !elements(r,"AXDisclosedRows").isEmpty
                nodes.append(["id":id,"role":"AXRow","labels":labels,"name":visible,"enabled":info.enabled,
                              "folder":folder,"group":group,"selected":marked])
                summaries["AXRow",default:0]+=1;refs.append(r);rowOwners[id]=node
            }
            return
        }
        if ["AXSlider","AXValueIndicator","AXButton","AXCheckBox","AXRadioButton","AXToggle","AXSwitch"].contains(a.role) {
            var info:[String:Any]=["id":refs.count,"role":a.role,"labels":a.labels,"names":a.controlNames,"enabled":a.enabled]
            if let rect=a.rect {info["rect"]=rect}
            else if let point=axValue(node,"AXPosition"),let size=axValue(node,"AXSize"),
                    let frame=elementRect(position:point,size:size) {info["rect"]=frame}
            if let id=axValue(node,"AXIdentifier") as? String,
               id.range(of:#"(?i)^(?:main[ ._-]?)?cross[ ._-]?fader(?:[ ._-]?slider)?$"#,options:.regularExpression) != nil {
                info["crossfaderIdentifier"]=true
            }
            nodes.append(info);refs.append(node)
        }
        if ["AXStaticText","AXImage","AXTextField","AXSlider","AXPopUpButton","AXMenuButton"].contains(a.role){return}
        for child in elements(node,"AXChildren"){try scan(child,depth:depth+1)}
    }
    // Project diagnostics whitelist only generic control names. Never export
    // a track title, playlist row, arbitrary help text or accessibility ID.
    var inventory:[[String:Any]] {
        nodes.compactMap { item in
            guard let role=item["role"] as? String,role != "AXRow" else{return nil}
            let labels=(item["names"] as? [String]) ?? []
            let pattern = #"(?i)^(?:(?:deck ?[12]|left|right)[:, ]+)?(?:play|pause|sync|play ?/ ?pause|eq|mid|high|low|loop|auto loop|loop roll|shift|cue|slip|reverse|echo|delay|reverb|filter|fx|tempo|drop|cross[ -]?fader|beat jump(?: forward| backward)?|gain|volume|pitch|channel fader|loop in|loop out|key lock|skip forward|skip backward|phrase|quantize|slice|hot cue|bass|buildup|chorus|[0-9]{1,2})(?: [0-9]{1,2})?(?: beats?)?$"#
            let safe=labels.first{$0.range(of:pattern,options:.regularExpression) != nil} ?? "unclassified"
            return ["role":role,"label":safe,"rect":item["rect"] as? [Double] ?? [],
                    "enabled":item["enabled"] as? Bool ?? false]
        }
    }
    func playlists() -> [String] {
        guard !blocked else {return []}
        return (js.objectForKeyedSubscript("libraryNames")?.call(withArguments:[nodes])?.toArray() as? [String]) ?? []
    }
    func selectedName() -> String? {
        let names=playlists()
        let selected=nodes.compactMap{ row -> String? in
            guard row["role"] as? String=="AXRow",row["selected"] as? Bool==true,
                  let name=row["name"] as? String,names.contains(name) else{return nil}
            return name
        }
        return selected.count==1 ? selected.first : nil
    }
    func controls(_ playlist:String) throws -> DeckControls {
        let state:[String:Any]=["window":bounds,"nodes":nodes,"playlist":playlist,"tracks":tables,"blocked":blocked,"probe":true]
        guard let data=js.objectForKeyedSubscript("deckPlan")?.call(withArguments:[state])?.toDictionary(),
              js.exception == nil else {throw BridgeIssue("Couldn't read the deck layout.")}
        guard data["ok"] as? Bool == true else {throw BridgeIssue(data["message"] as? String ?? "Can't identify the controls.")}
        func ref(_ key:Int?) -> AXUIElement? {guard let key,refs.indices.contains(key) else{return nil};return refs[key]}
        guard let ids=data["probes"] as? [Int],let bar=data["bar"] as? Double,
              let buttons=data["play"] as? [Int],let sync=data["sync"] as? [Int],
              buttons.count==2,sync.count==2,let one=ref(buttons[0]),let two=ref(buttons[1]) else {
            throw BridgeIssue("Can't read both Play controls from djay.")
        }
        let key=data["row"] as? Int
        let observation:[String:Any]=["window":bounds,"nodes":nodes,"bar":bar]
        let found=js.objectForKeyedSubscript("performanceMap")?.call(withArguments:[observation])?.toDictionary()
        let dictionary=found?["controls"] as? [String:[Int]] ?? [:]
        let handles=dictionary.mapValues{pair in pair.map{ref($0)}}
        let board=MixerBoard(nodes:handles,counts:found?["counts"] as? [String:Int] ?? [:])
        return DeckControls(board:board,probes:ids.compactMap{ref($0)},bar:bar,play:[one,two],sync:sync.map{ref($0)},row:ref(key),
                            playlistList:rowOwners[key ?? -1],table:ref(data["table"] as? Int),bounds:bounds)
    }
}
