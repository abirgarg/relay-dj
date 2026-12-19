import AppKit
import ApplicationServices

// Each row is identified by its column headers. A number outside a labelled
// BPM column is never treated as a tempo. Keep titles as data.
func cellStrings(_ element:AXUIElement,depth:Int=0) -> [String] {
    guard depth<5 else{return []}
    guard let info=try? Attributes(element),!info.hidden else{return []}
    let role=info.role
    if ["AXImage","AXButton","AXCheckBox"].contains(role){return []}
    var strings=[String]()
    if !["AXStaticText","AXTextField"].contains(role) {
        for child in elements(element,"AXChildren").prefix(16){
            strings.append(contentsOf:cellStrings(child,depth:depth+1))
        }
    }
    if strings.isEmpty {
        for value in info.content {
            let v=value.trimmingCharacters(in:.whitespacesAndNewlines)
            if !v.isEmpty && !strings.contains(v){strings.append(v)}
        }
    }
    return strings
}

struct Track {
    let row:AXUIElement
    let index:Int
    let title:String
    let artist:String
    let seconds:Double
    let bpm:Double
    let key:String
    let genre:String
    let energy:Double
    var metadata:[String:Any] {
        ["title":title,"artist":artist,"bpm":bpm,"seconds":seconds,"key":key,"genre":genre,"energy":energy]
    }
}

struct ColumnMap {
    let columns:[AXUIElement]
    let map:[String:Int]
    let labels:[String]
    private static func field(_ s:String)->String? {
        let name=s.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        switch name {
        case "title","track title","song","song name","track name","name":return "title"
        case "artist","artists","artist name":return "artist"
        case "duration","time","length":return "time"
        case "bpm","tempo":return "bpm"
        case "key","musical key":return "key"
        case "genre":return "genre"
        case "energy","energy level":return "energy"
        default:return nil
        }
    }
    init(_ table:AXUIElement) {
        let cols=elements(table,"AXColumns")
        columns=cols
        let tableHead=asElement(axValue(table,"AXHeader"))
        let heads=tableHead.map{elements($0,"AXChildren")} ?? []
        var output=[String:Int]()
        for (i,col) in cols.enumerated(){
            var parts=[AXUIElement]()
            if let h=asElement(axValue(col,"AXHeader")){parts.append(h)}
            if heads.count==cols.count {parts.append(heads[i])}
            parts.append(col)
            var matches=Set<String>()
            for node in parts {
                for key in ["AXTitle","AXDescription","AXValue","AXIdentifier"] {
                    if let title=Self.field(axText(node,key)){matches.insert(title)}
                }
            }
            if matches.count==1,let name=matches.first { output[name]=i }
        }
        map=output
        labels=output.keys.sorted()
    }
    func read(_ row:AXUIElement, table:AXUIElement, index:Int) -> Track? {
        guard let titleIndex=map["title"],axValue(row,"AXEnabled") as? Bool != false else{return nil}
        let cells=elements(row,"AXChildren")
        func value(_ name:String)->String {
            guard let idx=map[name] else{return ""}
            var cell:AXUIElement?
            if cells.count == columns.count {cell=cells[idx]}
            if cell==nil {
                let key="AXCellForColumnAndRow" as CFString
                let location=[NSNumber(value:idx),NSNumber(value:index)] as CFArray
                var result:CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(table,key,location,&result) == .success {cell=asElement(result)}
            }
            guard let c=cell else{return ""}
            return cellStrings(c).first ?? ""
        }
        guard columns.indices.contains(titleIndex) else{return nil}
        let title=value("title")
        guard !title.isEmpty,title.utf8.count<=600 else{return nil}
        var duration:Double=0
        let parts=value("time").split(separator:":")
        if parts.count==2,let m=Int(parts[0]),let s=Int(parts[1]),(0...59).contains(s),(0...99).contains(m){
            duration=Double(m*60+s)
        }
        let text=value("bpm").lowercased().replacingOccurrences(of:"bpm",with:"")
            .replacingOccurrences(of:",",with:".").trimmingCharacters(in:.whitespaces)
        let bpm=Double(text) ?? 0
        let energy=Double(value("energy")) ?? 0
        return Track(row:row,index:index,title:title,artist:value("artist"),seconds:duration,
                     bpm:(65...200).contains(bpm) ? bpm : 0,key:value("key"),genre:value("genre"),energy:(1...10).contains(energy) ? energy : 0)
    }
}
