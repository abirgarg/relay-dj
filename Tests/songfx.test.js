"use strict";
const test = require("node:test"), assert = require("node:assert/strict");
const fs = require("node:fs"), path = require("node:path"), vm = require("node:vm");
const fx = require("../Mac/techniques/songfx");
const cases = [
    ["gateChop", "gate", "songFXGate", 0.5, 0.35, -4, -0.5],
    ["echoTail", "echo", "songFXEcho", 1, 0.25, -2, 1],
    ["reverbWash", "reverb", "songFXReverb", undefined, 0.3, -8, -0.5]
];

test("registers in JavaScriptCore without Node or the transition knobs module", () => {
    const ctx = vm.createContext({});
    vm.runInContext(fs.readFileSync(path.resolve(__dirname, "../Mac/techniques/songfx.js"), "utf8"), ctx);
    assert.deepEqual(Object.keys(ctx.RelayTechniques.songfx), cases.map(x => x[0]));
    assert.equal(globalThis.RelayTechniques.songfx, fx);
});

for (const [builder, effect, key, rate, limit, start, end] of cases) {
    test(effect + " requires its own capability on the outgoing deck", () => {
        for (const caps of [undefined, {}, { fx: true, [effect]: true }, { [key]: 1 },
                            { [key]: "true" }, { [key]: true, fx: false }]) {
            assert.deepEqual(fx[builder]({ caps }), []);
        }
        const caps = Object.freeze({ [key]: true });
        for (const at of [NaN, Infinity, 0.125, "2", 4096]) assert.throws(() => fx[builder]({ caps, at }), RangeError);
        for (const wet of [NaN, -1, 0, 0.17, "0.2", limit + 0.05]) assert.throws(() => fx[builder]({ caps, wet }), RangeError);
    });

    test(effect + " has a beat-locked envelope, bounded mix and a dry release", () => {
        for (const at of [-32, -0.25, 0, 16]) {
            const opts = { at, caps: { [key]: true } };
            const steps = fx[builder](opts);
            assert.deepEqual(steps.map(s => s.do), ["fxtab.prepare", "fxtab.on", "fxtab.ramp", "fxtab.ramp",
                                                     "fxtab.ramp", "fxtab.off", "fxtab.restore"]);
            assert.equal(steps[0].beat, at + start - 4);
            assert.equal(steps[1].beat, at + start);
            assert.equal(steps[0].arg.rate, rate);
            assert.equal(steps[5].beat, at + end);
            assert.equal(steps[6].beat, at + end);
            assert.equal(steps[2].arg.to, limit);
            assert.equal(steps[4].arg.to, 0);
            steps.forEach((s, i) => {
                assert.ok(Number.isInteger(s.beat * 4) && (!i || s.beat >= steps[i-1].beat));
                assert.equal(s.deck, "out");
                assert.equal(s.arg.effect, effect);
                assert.ok(!("slot" in s.arg) && s.label);
                assert.ok(!/^(?:fx\.|fxOn|brake|loop|pad|xf\.)/.test(s.do));
            });
            assert.deepEqual(fx[builder](opts), steps);
            assert.equal(fx[builder]({ ...opts, wet: 0.15 })[2].arg.to, 0.15);
        }
    });
}

// Offline lane timing model. The fixture is synthetic and supplies its own
// reversible division, free marker and measured quanta. No djay IO.
function simulate(steps, out, initial, interruptAt) {
    const decks = [structuredClone(initial), structuredClone(initial)], other = structuredClone(initial);
    const target = decks[out], lanes = new Map();
    let owned = false, triggered = false, writes = 0;
    function sweep(key, to, beat, beats) {
        assert.ok(!lanes.has(key));
        assert.ok(Number.isInteger(to * 20) && to >= 0 && to <= 1);
        assert.ok(Math.abs(to - target[key]) * 20 * 0.015 <= beats * (60 / 165));
        lanes.set(key, { to, end: beat + beats });
    }
    for (const s of steps.slice(0, interruptAt)) {
        const { beat, arg } = s;
        for (const [key, lane] of lanes) {
            if (lane.end <= beat) {
                target[key] = lane.to;
                lanes.delete(key);
            }
        }
        if (s.do === "fxtab.prepare") {
            if (target.free !== true || target.locked || target.enabled !== false || !target.restorable ||
                target.effect !== arg.effect || target.step !== 0.05) continue;
            owned = true;
            target.view = "FX";
            if (arg.rate) target.rate = arg.rate;
            sweep("wetDry", 0.1, beat, 3);
            sweep("parameter", 0.25, beat, 3);
            writes++;
        } else if (owned) {
            switch (s.do) {
            case "fxtab.on":
                assert.equal(lanes.size, 0);
                assert.equal(target.wetDry, 0.1);
                triggered = target.enabled = true;
                break;
            case "fxtab.ramp":
                assert.equal(target.enabled, true);
                sweep(arg.parameter, arg.to, beat, arg.beats);
                break;
            case "fxtab.off":
                assert.equal(lanes.size, 0);
                assert.equal(target.wetDry, 0);
                target.enabled = false;
                break;
            case "fxtab.restore":
                assert.equal(target.enabled, false);
                sweep("wetDry", initial.wetDry, beat, 1);
                sweep("parameter", initial.parameter, beat, 1);
                break;
            default: assert.fail(s.do);
            }
            writes++;
        }
    }
    if (owned) {
        lanes.clear();
        target.enabled = false;
        for (const key of ["wetDry", "parameter", "rate", "view"]) target[key] = initial[key];
    }
    assert.deepEqual(decks[1 - out], other);
    assert.deepEqual(target, initial);
    return { writes, triggered };
}

test("both directions preserve off, assignment, prior view and settings after every interruption", () => {
    for (const [builder, effect, key] of cases) for (const out of [0,1]) {
        const steps = fx[builder]({ caps: { [key]: true } });
        for (const wetDry of [0, 0.35, 1]) {
            const initial = { effect, enabled: false, free: true, step: 0.05, restorable: true,
                              wetDry, parameter: 1 - wetDry, rate: 1, view: "Looping" };
            for (let i = 0; i <= steps.length; i++) {
                const result = simulate(steps, out, initial, i);
                assert.equal(result.triggered, i >= 2);
                assert.equal(result.writes, i);
            }
            for (const patch of [{ free: false }, { free: undefined }, { enabled: true }, { enabled: null },
                                  { locked: true }, { restorable: false }, { step: 0.1 }, { effect: "other" }]) {
                assert.equal(simulate(steps, out, { ...initial, ...patch }).writes, 0);
            }
        }
    }
});

test("Swift routes writes only through the guarded link and requires fresh assignment proof", () => {
    const src = fs.readFileSync(path.resolve(__dirname, "../Mac/Aspects/SongFX.swift"), "utf8");
    assert.doesNotMatch(src, /AXUIElementPerformAction|AXUIElementSetAttributeValue|\.menu\(|\.press\(|\.hold\(|AXEnabled/);
    assert.match(src, /djay\.menuChecked\(path\) == true/);
    assert.match(src, /axText\(leaf, "AXHelp"\) == "Free"/);
    assert.match(src, /slot\.status\(in: djay\) == false, slot\.position\(\) == use\.original/);
    assert.match(src, /sameFX\(delta, 0\.05\)/);
    assert.match(src, /panel\.shows\(panel\.wasOpen\)/);
});

// Exercise the Swift handler without opening an application or creating a
// real accessibility element. Replace only the OS size/action queries. The
// entitlement, readback, ownership and cleanup logic comes from SongFX.swift.
test("Swift fixture checks rollback and drives the builder plans in both directions",
    { skip: process.platform !== "darwin" }, () => {
    const os = require("node:os"), { execFileSync } = require("node:child_process");
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "relay-songfx-test-"));
    try {
        const read = file => fs.readFileSync(path.resolve(__dirname, "../Mac", file), "utf8");
        const source = read("Aspects/SongFX.swift").replace(/^import .*$/gm, "")
            .replace(/(private func fxVisible\(.*\{)[\s\S]*?^}/m, '$1 e.fields["AXHidden"] as? Bool != true }')
            .replace(/(private func fxActions\(.*\{)[\s\S]*?^}/m, "$1 true }");
        const parser = read("DjayControls.swift").match(/enum Parse \{[\s\S]*?^}/m)[0];
        const fixture = path.join(dir, "fixture.swift"), exe = path.join(dir, "fixture");
        const input = path.join(dir, "steps.json");
        fs.writeFileSync(input, JSON.stringify(cases.map(([builder, , key]) => fx[builder]({ caps: { [key]: true } }))));
        fs.writeFileSync(fixture, [mockControls, parser, source, swiftChecks].join("\n"));
        execFileSync("swiftc", ["-parse-as-library", "-swift-version", "5", fixture, "-o", exe], { cwd: dir });
        execFileSync(exe, [input], { cwd: dir });
    } finally {
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

const mockControls = String.raw`
import Foundation

struct BridgeIssue: LocalizedError {
    let message:String
    init(_ m:String){ message = m }
    var errorDescription:String? { message }
}
func seconds(since:ContinuousClock.Instant)->Double {
    let t = since.duration(to: .now).components
    return Double(t.seconds)+Double(t.attoseconds)/1e18
}
final class AXUIElement {
    var fields:[String:Any]
    var perform: (String) -> Void = { _ in fatalError("forbidden") }
    init(_ role:String = "", _ name:String="", _ value:String="", _ help:String="") {
        fields=["AXRole":role,"AXDescription":name,"AXValue":value,"AXHelp":help]
    }
    var value:String {
        get { fields["AXValue"] as! String }
        set { fields["AXValue"] = newValue }
    }
}
func axText(_ e:AXUIElement,_ k:String)->String { e.fields[k] as? String ?? "" }
func axValue(_ e:AXUIElement,_ k:String)->Any? { e.fields[k] }
func elements(_ e:AXUIElement,_ k:String)->[AXUIElement] { e.fields[k] as? [AXUIElement] ?? [] }
func CFEqual(_ lhs:AXUIElement,_ rhs:AXUIElement)->Bool { lhs === rhs }
final class Link {
    let window = AXUIElement()
    var writes=0, drop=0
    func ensureControl() throws {}
    func wait(_ delay:Double) async throws {}
    func perform(_ item: AXUIElement,_ cmd:String) throws { writes += 1; item.perform(cmd); if writes==drop { throw BridgeIssue("synthetic timeout") } }
}
final class DjayControls {
    var link = Link()
    var sourceIsAppleMusic=true, checked=true, playing=false, owned=true
    var named=[String:[AXUIElement]]()
    func indexedElements()->[String:[AXUIElement]] {named}
    func deckName(_ name:String,_ deck:Int)->String { "\(name), Deck \(deck+1)" }
    func menuChecked(_ path:[String])->Bool? {
        let i = Int(path.first!.suffix(1))!
        if path.last!.contains("Enabled") { return named[path.last! + ", Deck \(i)"]?.first.map { $0.value == "1" } }
        return checked
    }
    func menuNode(_ path:[String])->AXUIElement? { AXUIElement("AXMenuItem") }
    func rescan() {}
    func toggleState(_ base:String,_ deck:Int)->Bool? { playing }
    func read(_ deck:Int)->(playKnown:Bool,playing:Bool,remaining:Double?,volume:Double?,gain:Double?,eq:[Double?]) {
        return (true,true,20,1,0.5,[0.5])
    }
    func toolbar(_ controls:[AXUIElement] = [], open:Bool=false)->AXUIElement {
        let bar=AXUIElement("AXCheckBox","",open ? "1":"0","FX Bar")
        let items=[bar] + (1...3).map { _ in AXUIElement("AXCheckBox","","0") }
        for item in items { item.fields["AXSubrole"]="AXToggle" }
        let group=AXUIElement("AXGroup"), toolbar=AXUIElement("AXToolbar")
        group.fields["AXChildren"]=items
        toolbar.fields["AXChildren"]=[group]
        let frame=link.window
        frame.fields["AXChildren"]=[toolbar] + (open ? controls : [])
        bar.perform = { cmd in
            precondition(cmd=="AXPress")
            bar.value=bar.value=="1" ? "0":"1"
            frame.fields["AXChildren"]=[toolbar] + (bar.value=="1" ? controls : [])
        }
        return bar
    }
    func create(_ deck:Int, effect:String="Gate", proof:String="Free", quantum:Int=5, active:Bool=false) {
        func add(_ role:String, _ name:String,_ value:String,_ help:String="")->AXUIElement {
            let d=deckName(name,deck)
            let e=AXUIElement(role,d,value,help)
            named[d]=[e]
            return e
        }
        let tab=add("AXButton","FX","0")
        let prior=add("AXButton","Looping","1")
        prior.fields["AXSelected"]=true
        tab.perform = { _ in tab.value="1";prior.value="0";prior.fields["AXSelected"]=false }
        prior.perform = { _ in prior.value="1";tab.value="0";prior.fields["AXSelected"]=true }
        _=add("AXButton","FX 2 Assignment",effect,proof)
        let enabled=add("AXButton","FX 2 Enabled",active ? "1":"0")
        enabled.perform = { _ in enabled.value = enabled.value == "1" ? "0":"1" }
        let beats=add("AXSlider","FX 2 Beats","1.0")
        beats.perform = { action in beats.value = String(Double(beats.value)! * (action=="AXIncrement" ? 2 : 0.5)) }
        for p in ["Wet/Dry","Parameter"] {
            let s=add("AXSlider","FX 2 "+p,"40%")
            s.perform = { cmd in s.value = String(Int(s.value.dropLast())! + (cmd=="AXIncrement" ? quantum : -quantum))+"%" }
        }
    }
    func snapshot()->[String:String] { named.mapValues { $0.first!.value } }
}
struct Evidence {
    var kind="set"
    var extra=[String:Any]()
    mutating func feature(_ name:String,_ deck:Int,_ outcome:String) {}
}
struct StepContext { var deck:Int=0, from:Int=0, beat:Double=0.5 }
struct MoveStep {
    var deck="out"
    var action:String
    var strings:[String:String]
    var options=[String:Double]()
}
enum Lane:Hashable {
    case songFX(Int,Int,SongFXParameter)
    var kind:String { String(describing:self) }
}
enum Curve:String { case linear,sCurve,easeIn,easeOut }
enum SongFXParameter:String,Hashable { case wetDry,parameter }
struct Automation { var ramps=[Lane:Double](),quantum=[String:Double]() }
@MainActor final class Engine {
    var djay:DjayControls?=DjayControls()
    var link:Link? { djay?.link }
    struct Options { var fx=true }
    var options=Options()
    var evidence:Evidence?=Evidence()
    var songFXState=SongFXState()
    var ownedFX=Set<Int>()
    var automation=Automation()
    struct Flow { var hasControl = true }
    var flowState=Flow()
    func ownsPair()->Bool {flowState.hasControl && djay?.owned == true}
    func requirePausedDecks() throws { if djay?.playing != false { throw BridgeIssue("playing") } }
    func faderToward(_ d:Int)->Double? {0.5}
    var notes = [String]()
    func note(_ s:String) {notes.append(s)}
    func rampActive(_ lane:Lane)->Bool {automation.ramps[lane] != nil}
    func laneValue(_ lane:Lane)->Double? {
        switch lane {case let .songFX(d,s,p):return songFXValue(d,slot:s,parameter:p)}
    }
    func ramp(_ lane:Lane,to value:Double,seconds:Double,curve:Curve){ automation.ramps[lane]=value }
    func settle(_ lane:Lane,timeout:Double) async throws {
        guard let goal=automation.ramps[lane] else {return}
        for _ in 0...21 {
            let now=laneValue(lane)!
            if now==goal { automation.ramps[lane]=nil; return }
            switch lane {case let .songFX(d,s,p):try stepSongFX(d,slot:s,parameter:p,up:now<goal)}
        }
        fatalError("cannot arrive")
    }
}
`;

const swiftChecks = String.raw`
@main struct SongFXFixture {
    @MainActor static func main() async throws {
        // Reproduce 837E06A7's two identified parameters on each deck.
        // A shared bar gets one guarded open/close. The other labels here
        // are synthetic privacy and ambiguity cases, never slot aliases.
        for alreadyOpen in [false, true] {
            let e = Engine(), d = e.djay!
            e.evidence!.kind = "extras"
            var controls = [AXUIElement]()
            for deck in 0...1 {
                for slot in [1,3] {
                    let name = d.deckName("FX \(slot) Parameter", deck)
                    let param = AXUIElement("AXSlider", name, "40%")
                    controls.append(param)
                    d.named[name] = [param]
                }
                let tab = AXUIElement("AXButton",d.deckName("FX",deck),"","Shows options")
                d.named[d.deckName("FX",deck)] = [tab]
                controls.append(tab)
            }
            let hidden = AXUIElement("AXSlider", "FX 2 Wet/Dry, Deck 1", "30%")
            hidden.fields["AXHidden"] = true
            d.named["FX 2 Wet/Dry, Deck 1"] = [hidden]
            let duplicate = AXUIElement("AXSlider", "FX 1 Wet/Dry, Deck 1")
            d.named["FX 1 Wet/Dry, Deck 1"] = [duplicate, duplicate]
            let secret = "PRIVATE TRACK DATA"
            let trial = AXUIElement("AXButton", "FX 1 Enabled, Deck 2", "0", "Free trial")
            d.named["FX 1 Enabled, Deck 2"] = [trial]
            let anon = AXUIElement("AXSlider", "FX 1 " + secret, secret, secret)
            anon.fields["AXTitle"] = secret
            anon.fields["AXIdentifier"] = secret
            let table = AXUIElement("AXTable")
            table.fields["AXChildren"] = [AXUIElement("AXButton", "Echo")]
            let titled = AXUIElement("AXSlider", "", secret)
            titled.fields["AXTitle"] = "Dry/Wet"
            controls += [hidden, duplicate, duplicate, trial, anon, table, titled, AXUIElement("AXStaticText","Title, Deck 1",secret)]
            let bar = d.toolbar(controls, open:alreadyOpen)
            try await e.extrasSongFX { _, _ in fatalError("unsupported effect") }
            precondition(d.link.writes == (alreadyOpen ? 0 : 2) && bar.value == (alreadyOpen ? "1":"0"))
            for deck in 0...1 { precondition(!e.songFXCapabilities(deck).values.contains(true)) }
            let extra = e.evidence!.extra
            let json = try JSONSerialization.data(withJSONObject:extra)
            precondition(!String(decoding:json,as:UTF8.self).contains(secret))
            let inventory = extra["songFXInventory.bar"] as! [String:Any]
            let rows = inventory["controls"] as! [[String:Any]]
            precondition(rows.filter { ($0["label"] as? String)?.contains(" Parameter, Deck ") == true }.count == 4)
            precondition(rows.contains { $0["label"] as? String == "Dry/Wet" && $0["role"] as? String == "AXSlider" })
            precondition(rows.contains { $0["label"] as? String == "unrecognized" })
            precondition(!rows.contains { ["Echo","FX 2 Wet/Dry, Deck 1"].contains($0["label"] as! String) })
            precondition(rows.contains { $0["locked"] as? Bool == true && $0["switch"] as? String == "off" })
            precondition(rows.contains { $0["label"] as? String == "FX, Deck 1" && $0["switch"] as? String == "unknown" })
            precondition((extra["songFX.1.bar.1"] as! [String:String])["wetDry"] == "ambiguous (2)")
            precondition((extra["songFX.1.bar.2"] as! [String:String])["wetDry"] == "hidden")
            precondition((extra["songFX.2.bar.3"] as! [String:String])["assignment"] == "missing")
        }
        // A regular set uses the short path. When both slots are proven
        // independently the same toolbar must return exactly once.
        do {
            let e = Engine(), d = e.djay!
            d.create(0)
            d.create(1, effect:"Echo")
            for deck in 0...1 { d.named[d.deckName("FX",deck)] = nil }
            let bar = d.toolbar(), snapshot = d.snapshot()
            try await e.discoverSongFX(budget: 0.8)
            precondition(bar.value == "0" && d.link.writes == 12 && snapshot == d.snapshot())
            precondition(e.songFXCapabilities(0)["songFXGate"] == true)
            precondition(e.songFXCapabilities(1)["songFXEcho"] == true)
            precondition(!e.evidence!.extra.keys.contains { $0.hasPrefix("songFXInventory") })
            try await e.discoverSongFX(budget: 0.1)
            precondition(d.link.writes == 12 && !e.songFXCapabilities(0).values.contains(true))
        }
        for changed in ["playing", "source", "owned"] {
            let e = Engine(), d = e.djay!
            d.create(0)
            let tab = d.named["FX, Deck 1"]!.first!, open = tab.perform
            tab.perform = { cmd in
                open(cmd)
                if changed == "playing" { d.playing=true }
                if changed == "source" { d.sourceIsAppleMusic=false }
                if changed == "owned" { d.owned=false }
            }
            do { try await e.discoverSongFX(budget: 0.8); fatalError("takeover ignored") } catch {}
            precondition(d.link.writes == 1 && !e.flowState.hasControl)
            precondition(!e.songFXCapabilities(0).values.contains(true))
        }
        for blocked in ["PRO", "Sampler", "Neural Mix", "Free trial", "Subscription", "Locked"] {
            let e = Engine(), d = e.djay!
            d.create(0)
            d.named["FX, Deck 1"]!.first!.fields["AXHelp"] = blocked
            try await e.discoverSongFX()
            precondition(d.link.writes == 0)
        }
        // Only select and restore the view on an uncertain or unavailable slot.
        for proof in ["PRO", "Free trial", "Locked", "", "Free"] {
            for quantum in [5, 10] {
                let e = Engine(), d = e.djay!
                d.create(0, proof: proof, quantum: quantum)
                d.create(1, effect: "Echo", proof: proof, quantum: quantum, active: true)
                let snapshot = d.snapshot()
                try await e.discoverSongFX(budget: 0)
                precondition(e.link!.writes == 0)
                try await e.discoverSongFX()
                precondition(d.snapshot() == snapshot)
                precondition(e.songFXCapabilities(0)["songFXGate"] == (proof == "Free" && quantum == 5))
                precondition(e.songFXCapabilities(1)["songFXEcho"] == false)
                if proof != "Free" { precondition(e.link!.writes == 4) }
            }
        }
        // Delivered inputs with lost acknowledgement must not be replayed.
        for failure in 2...7 {
            let e = Engine(), d = e.djay!
            d.create(0)
            let snapshot = d.snapshot()
            e.link!.drop = failure
            try await e.discoverSongFX()
            precondition(d.snapshot() == snapshot)
            precondition(e.songFXCapabilities(0)["songFXGate"] == false)
        }
        for fault in ["duplicate", "locked", "menu", "missing", "source", "active"] {
            let e = Engine(), d = e.djay!
            d.create(0)
            try await e.discoverSongFX()
            let key = "FX 2 Wet/Dry, Deck 1"
            switch fault {
            case "duplicate": d.named[key]!.append(d.named[key]!.first!)
            case "locked": d.named[key]!.first!.fields["AXHelp"] = "PRO"
            case "menu": d.checked = false
            case "missing": d.named[key] = nil
            case "source": d.sourceIsAppleMusic = false
            default: d.named["FX 2 Enabled, Deck 1"]!.first!.value = "1"
            }
            let snapshot = d.snapshot(), writes = d.link.writes
            let step = MoveStep(action: "fxtab.prepare", strings: ["effect": "gate"], options: ["rate": 0.5])
            try await e.performSongFX(step, StepContext())
            await e.cleanUpSongFX()
            precondition(d.snapshot() == snapshot && d.link.writes - writes <= 2)
        }
        // A queued ramp never licenses overwriting a changed setting.
        for fault in ["manual level", "manual rate", "assignment", "paid", "owner"] {
            let e = Engine(), d = e.djay!
            d.create(0, effect:"Echo")
            try await e.discoverSongFX(budget:0.8)
            d.playing = true
            let prepare = MoveStep(action:"fxtab.prepare", strings:["effect":"echo"], options:["rate":1])
            try await e.performSongFX(prepare, StepContext())
            let wet = d.named["FX 2 Wet/Dry, Deck 1"]!.first!
            switch fault {
            case "manual level": wet.value = "35%"
            case "manual rate": d.named["FX 2 Beats, Deck 1"]!.first!.value = "4.0"
            case "assignment": d.named["FX 2 Assignment, Deck 1"]!.first!.value = "Gate"
            case "paid": wet.fields["AXHelp"] = "Free trial"
            default: d.owned=false
            }
            let after = d.snapshot(), writes = e.link!.writes
            do { try e.stepSongFX(0, slot:2, parameter:.wetDry, up:false); fatalError("unexpected step") } catch {}
            await e.cleanUpSongFX()
            precondition(d.snapshot() == after && writes == e.link!.writes && e.notes.count == 1)
        }
        // Run the JS builders' actual output. Interrupt at each step boundary,
        // including with ramps queued and after a successful slot activation.
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let plans = try JSONSerialization.jsonObject(with: data) as! [[[String: Any]]]
        for steps in plans {
            let name = (steps[0]["arg"] as! [String: Any])["effect"] as! String
            for out in 0...1 {
                for n in 1...steps.count {
                    let e = Engine(), d = e.djay!
                    d.create(out, effect: name.capitalized)
                    let snapshot = d.snapshot()
                    try await e.discoverSongFX()
                    d.playing = true
                    let ctx = StepContext(deck: out, from: out)
                    for (i, raw) in steps.prefix(n).enumerated() {
                        let arg = raw["arg"] as! [String: Any]
                        let step = MoveStep(action: raw["do"] as! String, strings: arg.compactMapValues { $0 as? String },
                                            options: arg.compactMapValues { $0 as? Double })
                        try await e.performSongFX(step, ctx)
                        let enabled = d.named[d.deckName("FX 2 Enabled", out)]!.first!.value
                        precondition(enabled == ((1...4).contains(i) ? "1" : "0"))
                        if i < n-1 {
                            for lane in e.automation.ramps.keys { try await e.settle(lane, timeout: 2) }
                        }
                    }
                    await e.cleanUpSongFX()
                    precondition(d.snapshot() == snapshot)
                }
            }
        }
        let e = Engine(), d = e.djay!
        d.create(0)
        let snapshot = d.snapshot()
        var attempts = 0
        try await e.extrasSongFX { _, body in attempts += 1; try await body() }
        precondition(attempts == 1 && snapshot == d.snapshot())
    }
}
`;
