import AppKit
import ApplicationServices

// Read only time-like values lying in each deck, excluding the track browser,
// top toolbar, clock and popovers. No screen scraping or audio capture.
struct DeckTime {
    let element:AXUIElement
    let seconds:Double
    let scale:Double?
    init(element:AXUIElement,seconds:Double,scale:Double?=nil){
        self.element=element;self.seconds=seconds;self.scale=scale
    }
    func sample(_ current:Double) -> DeckTime {
        DeckTime(element:element,seconds:current,scale:scale)
    }

    static func parse(_ info:Attributes) -> Double? {
        for raw in info.content+info.labels {
            if let seconds=Measurement.time(raw) {return seconds}
        }
        return nil
    }
    func read() -> Double? {
        if let scale {
            guard let x=number(element,"AXValue"),x>=0,let hi=number(element,"AXMaxValue"),x<=hi else{return nil}
            return x*scale
        }
        guard let a=try? Attributes(element),!a.hidden else{return nil}
        return Self.parse(a)
    }
    static func find(in window:AXUIElement,rig:DeckControls) -> [[DeckTime]] {
        let mid=rig.bounds[0]+rig.bounds[2]/2
        let top=rig.bounds[1]+rig.bounds[3]*0.055
        var output=[[DeckTime](),[DeckTime]()]
        var budget=1550
        func visit(_ element:AXUIElement,depth:Int) {
            budget-=1
            guard budget>0,depth<23,let a=try? Attributes(element),!a.hidden else{return}
            if ["AXTable","AXList","AXOutline","AXMenu","AXMenuBar","AXWebArea","AXSheet","AXScrollBar","AXImage"].contains(a.role){return}
            if let r=a.rect {
                if r[1]>=rig.bar || r[1]+r[3]<top {return}
                if r[1]>=top,r[3]<rig.bounds[3]*0.18,abs(r[0]+r[2]/2-mid)>rig.bounds[2]*0.035,
                   let seconds=parse(a) {
                    let side=r[0]+r[2]/2<mid ? 0 : 1
                    if output[side].count<6 {output[side].append(DeckTime(element:element,seconds:seconds))}
                }
            }
            if ["AXStaticText","AXTextField","AXButton","AXSlider","AXCheckBox","AXMenuButton","AXPopUpButton"].contains(a.role){return}
            for child in elements(element,"AXChildren"){visit(child,depth:depth+1)}
        }
        visit(window,depth:0)
        // Numeric track position is only used as a movement signal. A
        // fraction of an unknown duration never determines a cue timestamp.
        for side in 0...1 {
            if let progress=rig.board.item("progress",side),
               let x=number(progress,"AXValue"),let hi=number(progress,"AXMaxValue"),
               let lo=number(progress,"AXMinValue"),lo==0,hi>lo,x>=0,x<=hi {
                let scale:Double=hi<=1 ? 100 : (hi>4000 ? 0.001 : 1)
                output[side].append(DeckTime(element:progress,seconds:x*scale,scale:scale))
            }
        }
        return output
    }
}
