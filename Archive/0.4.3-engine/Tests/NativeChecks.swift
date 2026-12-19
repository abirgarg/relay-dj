import Foundation
import JavaScriptCore

// No AX calls, keyboard events or app launch. Exercise the same parser and
// JavaScriptCore conversions the compiled controller uses on this Mac.
@main
struct NativeChecks {
    static func main() throws {
        precondition(Measurement.time("Time remaining: −04:03.250")==243.25)
        precondition(Measurement.time("Position 1:02:03")==3723)
        precondition(Measurement.time("00:14,500 / 04:00")==14.5)
        for text in ["Track 3:00","1:60","99 BPM","02:03 x","Cue 1 at 01:02"] {
            precondition(Measurement.time(text)==nil,text)
        }
        precondition(Measurement.fader("Crossfader: 42% left") == -42)
        precondition(Measurement.fader("right 28 %")==28)
        precondition(Measurement.fader("center")==0)
        precondition(Measurement.fader("0,73")==0.73)
        for text in ["Crossfader FX","Curve 4","NaN","left 500%","1:30"] {
            precondition(Measurement.fader(text)==nil,text)
        }
        let engine=JSContext()!
        engine.evaluateScript(try String(contentsOfFile:"Mac/DeckPlan.js",encoding:.utf8))
        precondition(engine.exception==nil)
        func call(_ name:String,_ arguments:[Any]) -> JSValue {
            let result=engine.objectForKeyedSubscript(name)!.call(withArguments:arguments)!
            precondition(engine.exception==nil,name)
            return result
        }
        let buttons:[[String:Any]]=[
            ["id":0,"role":"AXButton","labels":["Play"],"rect":[30,470,60,30]],
            ["id":1,"role":"AXCheckBox","labels":["Play"],"rect":[910,470,60,30]],
            ["id":2,"role":"AXSlider","labels":["Crossfader"],"rect":[445,470,110,32]],
            ["id":3,"role":"AXSlider","labels":["Bass"],"rect":[425,340,38,38]],
            ["id":4,"role":"AXSlider","labels":["Low"],"rect":[537,340,38,38]]]
        let state:[String:Any]=["window":[0,0,1000,860],"nodes":buttons,"probe":true,"bar":485]
        let plan=call("deckPlan",[state]).toDictionary()!
        precondition(plan["play"] as? [Int]==[0,1] && plan["probes"] as? [Int]==[2])
        let map=call("performanceMap",[state]).toDictionary()!["controls"] as? [String:[Int]]
        precondition(map?["low"]==[3,4])
        let frames=call("performanceFrames",[2.6,"drop"]).toArray() as? [[Double]]
        precondition(frames?.count==53 && frames?.last?.first==1)
        let control:[String:Any]=["id":0,"min":-1.0,"max":1.0,"left":-1.0,"right":1.0,"again":-1.0,"writable":true]
        precondition(call("matchProbe",[[control]]).toDictionary()?["mode"] as? String == "direct")
        let tracks:[[String:Any]]=(1...6).map{["title":"Track "+String($0),"bpm":120,"key":"8A","energy":$0]}
        let result=call("rankSet",[tracks,[],6,"arc",123]).toDictionary()!
        precondition((result["order"] as? [Int])?.count==6 && result["energySource"] as? String=="energy")
        precondition(call("liveVerdict",[["completed":false]]).toString()=="FAILED")
        print("Passed native counter, fader and JavaScriptCore bridge checks. No live deck actions.")
    }
}
