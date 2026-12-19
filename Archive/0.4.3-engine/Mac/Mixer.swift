import AppKit
import ApplicationServices

// A mixer knob is accepted only with a unique name, a readable finite range
// and AX write support. Relay never adjusts the master volume or gain.
struct MixerKnob {
    let element:AXUIElement
    let name:String
    let original:Double
    let low:Double
    let high:Double
    var range:Double {high-low}
    init?(_ candidate:AXUIElement?,name:String) {
        guard let e=candidate,axText(e,"AXRole")=="AXSlider",axValue(e,"AXEnabled") as? Bool != false,
              let l=number(e,"AXMinValue"),let h=number(e,"AXMaxValue"),h>l,
              let x=number(e,"AXValue"),x>=l,x<=h else{return nil}
        var writable:DarwinBoolean=false
        guard AXUIElementIsAttributeSettable(e,"AXValue" as CFString,&writable) == .success,writable.boolValue else {return nil}
        if name=="filter" && abs((x-l)/(h-l)-0.5)>0.045 {return nil}
        if name=="channel" && (x-l)/(h-l)<0.3 {return nil}
        element=e;original=x;low=l;high=h;self.name=name
    }
    func value(_ strength:Double) -> Double {
        let s=max(0,min(1,strength))
        return name=="filter" ? original+(high-original)*s : original-(original-low)*s
    }
    func closeTo(_ x:Double,tolerance:Double=0.04)->Bool {
        guard let actual=number(element,"AXValue") else{return false}
        return abs(actual-x)<=range*tolerance
    }
}

struct MixerBoard {
    let nodes:[String:[AXUIElement?]]
    let counts:[String:Int]
    func item(_ name:String,_ side:Int) -> AXUIElement? {
        guard let pair=nodes[name],pair.indices.contains(side) else {return nil}
        return pair[side]
    }
    func pair(_ name:String) -> [MixerKnob]? {
        guard let l=MixerKnob(item(name,0),name:name),let r=MixerKnob(item(name,1),name:name),
              !CFEqual(l.element,r.element) else {return nil}
        return [l,r]
    }
    var summary:[String] {
        var list=[String]()
        for (field,label) in [("low","Bass"),("mid","Mid"),("high","Treble"),("filter","Filter"),("channel","Channel faders")] {
            let ready=pair(field) != nil
            let count=counts[field] ?? 0
            list.append(label+" · "+(ready ? "both writable" : (count>0 ? "detected, skipped" : "unavailable")))
        }
        for (field,label) in [("sync","SYNC"),("phrase","Phrase Sync"),("loop","Loop"),("cue","Cue"),("jump","Beat Jump"),("fx","FX"),("drop","Drop"),("build","Buildup"),("chorus","Chorus"),("progress","Track position"),("loop4","4 beat loop"),("loop2","2 beat loop"),("loop1","1 beat loop"),("roll","Roll"),("slice","Slice"),("slip","Slip"),("quantize","Quantize"),("reverse","Reverse"),("echo","Echo"),("jump4","Jump +4"),("pitch","Pitch Cue"),("lock","Key Lock"),("cueLoop","Cue / saved loop"),("trigger","Pre-trigger"),("grid","Beatgrid"),("matchKey","Match key")] {
            let count=counts[field] ?? 0
            list.append(label+" · "+(count>0 ? "\(count) detected" : "no named control"))
        }
        return list
    }
}
