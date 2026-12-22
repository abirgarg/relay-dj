"use strict";
const test = require("node:test"), assert = require("node:assert/strict");
const fs = require("node:fs"), path = require("node:path"), vm = require("node:vm");
const fx = require("../Mac/techniques/songfx");
const proven = Object.freeze({ fx: true, echo: true, flanger: true, gate: true });
const recipes = [
    ["echoOut", "echo", {}, ["set", "on", "off"]],
    ["echoOut", "echo", { beats: 6, wet: 0.6, rate: 0.75 }, ["set", "on", "off"]],
    ["gateBuild", "gate", {}, ["set", "on", "rate", "off"]],
    ["gateOut", "gate", {}, ["set", "on", "off"]],
    ["flangerRise", "flanger", {}, ["set", "on", "ramp", "ramp", "off"]],
    ["swirl", "flanger", {}, ["set", "on", "ramp", "ramp", "ramp", "ramp", "off"]]
];
const rules = (steps, ctx = {}) => fx.fxViolations(steps, { caps: proven, covered: () => true, ...ctx }).map(v => v.rule);

test("registers in JavaScriptCore without Node", () => {
    const ctx = vm.createContext({});
    vm.runInContext(fs.readFileSync(path.resolve(__dirname, "../Mac/techniques/songfx.js"), "utf8"), ctx);
    assert.deepEqual(Object.keys(ctx.RelayTechniques.songfx), Object.keys(fx));
    assert.equal(globalThis.RelayTechniques.songfx, fx);
});

test("each effect needs its own proof, and the effects switch turns all of them off", () => {
    for (const [builder, effect, opts] of recipes) {
        for (const caps of [undefined, {}, { fx: true }, { ...proven, [effect]: false }, { ...proven, [effect]: 1 }, { ...proven, fx: false }])
            assert.deepEqual(fx[builder]({ ...opts, caps }), [], builder);
        assert.ok(fx[builder]({ ...opts, caps: { [effect]: true } }).length);
        for (const at of [NaN, Infinity, 0.1, "2", 8192]) assert.throws(() => fx[builder]({ ...opts, caps: proven, at }), RangeError);
        for (const beats of [0, 0.5, 64]) assert.throws(() => fx[builder]({ ...opts, caps: proven, beats }), RangeError);
    }
});

test("recipes stay on the beat grid, are set up four beats ahead and end switched off", () => {
    for (const [builder, effect, opts, verbs] of recipes) for (const at of [-64, 0, 32]) {
        const steps = fx[builder]({ ...opts, at, caps: proven });
        assert.deepEqual(steps.map(s => s.do), verbs.map(v => "fx." + v), builder);
        assert.equal(steps[1].beat - steps[0].beat, 4);
        for (const [i, s] of steps.entries()) {
            assert.ok(Number.isInteger(s.beat * 4) && (!i || s.beat >= steps[i - 1].beat));
            assert.ok(s.deck === "out" && s.arg.effect === effect && s.label);
        }
        assert.deepEqual(rules(steps, { pauseAt: at + 1 }), [], builder);
        // An echo is let go just after the line, so that its last repeat is caught.
        assert.equal(steps.at(-1).beat, builder === "echoOut" ? at + 0.5 : at);
    }
    // The gate doubles half way. The flanger grows and only then lets go.
    assert.deepEqual(fx.gateBuild({ caps: proven }).filter(s => "rate" in s.arg).map(s => [s.beat, s.arg.rate]), [[-12, 0.5], [-4, 0.25]]);
    const rise = fx.flangerRise({ caps: proven });
    assert.ok(rise.filter(s => s.do === "fx.ramp").every(s => s.beat + s.arg.beats === -1 && s.arg.to > 0.5));
});

test("the rules catch every way an effect could go wrong", () => {
    const echo = (over = {}) => fx.echoOut({ caps: proven, ...over }), gate = over => fx.gateBuild({ caps: proven, ...over });
    const change = (steps, i, patch) => steps.map((s, k) => k === i ? { ...s, ...patch, arg: { ...s.arg, ...patch.arg } } : s);
    const cases = {
        "fx-caps": [echo(), { caps: { ...proven, echo: false } }],
        "fx-left-on": [echo().slice(0, 2)],
        "fx-unused": [echo().slice(0, 1)],
        "fx-order": [echo().slice(1)],
        "fx-late": [echo(), { pauseAt: 0 }],
        "fx-deck": [change(echo(), 1, { deck: "in" })],
        "fx-grid": [change(echo(), 1, { beat: -2.1 })],
        "fx-effect": [change(echo(), 0, { arg: { effect: "reverb" } })],
        "fx-verb": [change(echo(), 1, { do: "fx.throw" })],
        "fx-range": [change(echo(), 0, { arg: { wet: 0.95 } })],
        "fx-length": [change(echo(), 2, { beat: 12 })],
        "fx-once": [[...echo(), ...echo({ at: 32 })]],
        "fx-gap": [gate(), { covered: () => false }],
        "fx-crowded": [[...gate(), ...echo()]],
        "fx-blocked": [[...echo(), { beat: -3, do: "loop.fill", deck: "out", arg: { beats: 2 } }]],
        "fx-lane": [change(fx.flangerRise({ caps: proven }), 4, { beat: -4 })]
    };
    for (const [rule, [steps, ctx]] of Object.entries(cases)) assert.ok(rules(steps, ctx).includes(rule), rule);
    // Alone on the floor, a gate may only lead into a proven drop.
    assert.deepEqual(rules(gate(), { covered: () => false, intoDrop: true }), []);
    // A flanger may lie under an echo or a gate, but not under both.
    const jet = fx.flangerRise({ caps: proven });
    assert.deepEqual(rules([...jet, ...echo()]), []);
    assert.deepEqual(rules([...jet, ...gate()]), []);
    assert.ok(rules([...jet, ...gate(), ...echo()]).includes("fx-crowded"));
    // The brake has its own rules.
    assert.deepEqual(rules([{ beat: 1, do: "fx.brake", deck: "out" }]), []);
});

test("Swift writes only through the guarded link and never touches the slots' choice of effect", () => {
    const src = fs.readFileSync(path.resolve(__dirname, "../Mac/Aspects/SongFX.swift"), "utf8");
    assert.doesNotMatch(src, /AXUIElementPerformAction|AXUIElementSetAttributeValue|postToPid|\.hold\(/);
    assert.deepEqual([...src.matchAll(/djay\.press\(djay\.deckName\("([^"]*)"/g)].map(m => m[1]).sort(),
        ['Enabled, FX \\(slot)', 'FX \\(slot) Parameter \\(now > goal ? ']);
    assert.equal([...src.matchAll(/djay\.menu\(/g)].length, 1);
    assert.match(src, /let path = \["Deck \\\(deck \+ 1\)", "FX", "FX \\\(use\.slot\) Enabled"\]/);
    assert.match(src, /"FX \\\(slot\) Assignment", "Deck"\]\) == true/);
    assert.doesNotMatch(src, /Previous|Next, FX|Manual FX|Instant FX/);
});

// The production Swift code against an in-memory FX bar. No accessibility
// element, application or audio is involved.
test("Swift effects: proof, every recipe on both decks, lost presses, interruptions and takeovers",
    { skip: process.platform !== "darwin" }, () => {
    const os = require("node:os"), { execFileSync } = require("node:child_process");
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "relay-songfx-test-"));
    try {
        const read = file => fs.readFileSync(path.resolve(__dirname, "../Mac", file), "utf8");
        const source = read("Aspects/SongFX.swift").replace(/^import .*$/gm, "");
        const parser = read("DjayControls.swift").match(/enum Parse \{[\s\S]*?^}/m)[0];
        const fixture = path.join(dir, "main.swift"), exe = path.join(dir, "fixture"), input = path.join(dir, "steps.json");
        fs.writeFileSync(input, JSON.stringify(recipes.map(([builder, , opts]) => fx[builder]({ ...opts, caps: proven }))));
        fs.writeFileSync(fixture, [mock, parser, source, checks].join("\n"));
        execFileSync("swiftc", ["-swift-version", "5", fixture, "-o", exe], { cwd: dir });
        execFileSync(exe, [input], { cwd: dir });
    } finally {
        fs.rmSync(dir, { recursive: true, force: true });
    }
});

const mock = String.raw`
import Foundation

struct BridgeIssue: LocalizedError { let message: String; init(_ m: String) { message = m }; var errorDescription: String? { message } }
func seconds(since: ContinuousClock.Instant) -> Double { let t = since.duration(to: .now).components; return Double(t.seconds) + Double(t.attoseconds) / 1e18 }
final class AXUIElement {
    var fields: [String: Any]
    var children: [AXUIElement] = []
    var perform: () -> Void = { fatalError("forbidden press") }
    init(_ role: String = "", sub: String = "", help: String = "", value: String = "") { fields = ["AXRole": role, "AXSubrole": sub, "AXHelp": help, "AXValue": value] }
}
func axText(_ e: AXUIElement, _ k: String) -> String { e.fields[k] as? String ?? "" }
func elements(_ e: AXUIElement, _ k: String) -> [AXUIElement] { e.children }
func CFEqual(_ a: AXUIElement, _ b: AXUIElement) -> Bool { a === b }

enum SongFXParameter: String, Hashable { case wetDry, parameter }
enum Lane: Hashable { case songFX(Int, Int, SongFXParameter); var kind: String { String(describing: self) } }
enum Curve: String { case linear, sCurve, easeIn, easeOut, exp }
struct MoveStep { var action: String, deck = "out", options = [String: Double](), strings = [String: String]() }
struct StepContext { var from: Int, beat = 0.5 }

final class Link {
    let window = AXUIElement("AXWindow")
    var cancelled = false, tick: () -> Void = {}, presses = [String]()
    func wait(_ t: Double) async throws { if cancelled { throw CancellationError() }; tick() }
    func recoveringWindow(_ body: () throws -> Void) async throws { try body() }
    func perform(_ e: AXUIElement, _ action: String) throws { precondition(action == "AXPress"); presses.append("bar"); e.perform() }
}
/// The FX bar as measured: names prove the effect, 5 % sliders, a list of divisions.
final class DjayControls {
    struct Slot { var effect: String, on = false, wet = 100, parameter = 0, rates: [String] = [], rate = 0 }
    let link = Link()
    let bar = AXUIElement("AXCheckBox", sub: "AXToggle", help: "FX Bar", value: "0")
    var others = (0..<3).map { _ in AXUIElement("AXCheckBox", sub: "AXToggle", value: "0") }
    var slots: [[Slot]]
    var target = "Deck", playing = [true, true]
    var lostPresses = 0, deadSwitch = false, deadMenu = false, writes = [String]()
    init() {
        let one = [Slot(effect: "Echo", rates: ["1/16 BEAT", "1/8 BEAT", "1/4 BEAT", "1/2 BEAT", "3/4 BEAT", "1 BEAT"], rate: 5),
                   Slot(effect: "Flanger"), Slot(effect: "Gate", rates: ["1/16 BEAT", "1/8 BEAT", "1/4 BEAT", "1/2 BEAT", "1 BEAT"], rate: 4)]
        slots = [one, one]
        let group = AXUIElement("AXGroup"), toolbar = AXUIElement("AXToolbar")
        group.children = [bar] + others; toolbar.children = [group]; link.window.children = [toolbar]
        bar.perform = { [unowned self] in bar.fields["AXValue"] = axText(bar, "AXValue") == "1" ? "0" : "1" }
    }
    var open: Bool { axText(bar, "AXValue") == "1" }
    func deckName(_ n: String, _ d: Int) -> String { "\(n), Deck \(d + 1)" }
    /// "Wet/dry, FX 2, Deck 1" → (0, 1, "Wet/dry")
    func find(_ name: String) -> (Int, Int, String)? {
        guard open, let deck = name.last.flatMap({ Int(String($0)) }), let r = name.range(of: #"FX [1-3]"#, options: .regularExpression) else { return nil }
        let slot = Int(String(name[r].last!))!
        let rest = name.replacingOccurrences(of: ", Deck \(deck)", with: "").replacingOccurrences(of: ", FX \(slot)", with: "").replacingOccurrences(of: "FX \(slot) ", with: "text ")
        return (deck - 1, slot - 1, rest)
    }
    func value(_ name: String) -> String? {
        guard let (d, s, what) = find(name) else { return nil }
        let x = slots[d][s]
        switch what {
        case "Wet/dry": return "\(x.wet)%"
        case "Parameter": return "\(x.parameter)%"
        case "text Parameter": return x.rates.isEmpty ? "\(x.parameter)%" : x.rates[x.rate]
        default: return nil
        }
    }
    func toggleState(_ name: String, _ d: Int) -> Bool? {
        if name == "Play / Pause" { return playing[d] }
        return find(deckName(name, d)).map { slots[$0.0][$0.1].on }
    }
    func press(_ name: String) throws {
        guard let (d, s, what) = find(name) else { throw BridgeIssue("missing " + name) }
        writes.append(name)
        if lostPresses > 0 { lostPresses -= 1; return }
        switch what {
        case "Enabled": if !deadSwitch { slots[d][s].on.toggle() }
        case "text Parameter minus": slots[d][s].rate = max(0, slots[d][s].rate - 1)
        case "text Parameter plus": slots[d][s].rate = min(slots[d][s].rates.count - 1, slots[d][s].rate + 1)
        default: fatalError("forbidden press " + name)
        }
    }
    func step(_ name: String, up: Bool) throws {
        guard let (d, s, what) = find(name) else { throw BridgeIssue("missing " + name) }
        writes.append(name)
        if what == "Wet/dry" { slots[d][s].wet = min(100, max(0, slots[d][s].wet + (up ? 5 : -5))) }
        else { precondition(what == "Parameter" && slots[d][s].rates.isEmpty); slots[d][s].parameter = min(100, max(0, slots[d][s].parameter + (up ? 5 : -5))) }
    }
    func menuChecked(_ path: [String]) -> Bool? {
        let d = Int(String(path[0].last!))! - 1, s = Int(String(path[2].dropFirst(3).first!))! - 1
        return path.count == 4 ? path[3] == target : slots[d][s].on
    }
    func menu(_ path: [String]) throws {
        precondition(path.count == 3 && path[2].hasSuffix("Enabled"))
        writes.append("menu")
        if !deadMenu { slots[Int(String(path[0].last!))! - 1][Int(String(path[2].dropFirst(3).first!))! - 1].on.toggle() }
    }
    func rescan() {}
    func indexedElements() -> [String: [AXUIElement]] {
        guard open else { return [:] }
        var all = [String: [AXUIElement]]()
        for d in 0...1 { for (i, s) in slots[d].enumerated() where !s.effect.isEmpty { all[deckName("\(s.effect), FX \(i + 1)", d), default: []].append(bar) } }
        return all
    }
    var settings: String { slots.map { $0.map { "\($0.on) \($0.wet) \($0.parameter) \($0.rate)" }.joined(separator: "|") }.joined(separator: "/") }
}
struct Evidence { var extra = [String: Any](), features = [String](); mutating func feature(_ n: String, _ d: Int, _ o: String) { features.append("\(n) \(d) \(o)") } }
struct Automation { var ramps = [Lane: Double](), quantum = [String: Double]() }
@MainActor final class Engine {
    var djay: DjayControls? = DjayControls()
    var link: Link? { djay?.link }
    struct Options { var fx = true }
    struct Flow { var hasControl = true }
    var options = Options(), flowState = Flow(), evidence: Evidence? = Evidence(), songFXState = SongFXState(), automation = Automation()
    init() { djay!.link.tick = { [unowned self] in tick() } }
    func note(_ s: String) {}
    func rampActive(_ lane: Lane) -> Bool { automation.ramps[lane] != nil }
    func requirePausedDecks() throws { if djay!.playing.contains(true) { throw BridgeIssue("playing") } }
    func idle(_ t: Double) async throws { for _ in 0..<40 { try await link!.wait(t / 40) } }
    /// One slider step per wait on every running sweep.
    func tick() {
        for (lane, goal) in automation.ramps {
            guard case let .songFX(d, s, p) = lane, let now = songFXValue(d, slot: s, parameter: p) else { continue }
            if abs(now - goal) < 0.001 { automation.ramps[lane] = nil } else { try? stepSongFX(d, slot: s, parameter: p, up: now < goal) }
        }
    }
    func ramp(_ lane: Lane, to: Double, seconds: Double, curve: Curve) { precondition(automation.quantum[lane.kind] == 0.05); automation.ramps[lane] = to }
    func ramp(_ lane: Lane, to: Double, beats: Double, beat: Double, curve: Curve) { ramp(lane, to: to, seconds: beats * beat, curve: curve) }
    func settle(_ lane: Lane, timeout: Double) async throws { for _ in 0..<60 where rampActive(lane) { try await link!.wait(0.01) }; if rampActive(lane) { throw BridgeIssue("lane") } }
}
`;

const checks = String.raw`
let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))) as! [[[String: Any]]]
let plans = raw.map { $0.map { s -> MoveStep in
    var step = MoveStep(action: s["do"] as! String, deck: s["deck"] as! String)
    for (k, v) in s["arg"] as! [String: Any] { if let n = v as? Double { step.options[k] = n } else { step.strings[k] = v as? String } }
    return step
} }
@MainActor func has(_ e: Engine, _ text: String) -> Bool { e.evidence!.features.contains { $0.contains(text) } }

// Proof: one press opens the bar, one closes it, and nothing else is touched.
do {
    let e = Engine(), d = e.djay!, before = d.settings
    precondition(!e.songFXCapabilities(0).values.contains(true))
    try await e.prepareEffects()
    try await e.prepareEffects()
    precondition(d.open && d.link.presses.count == 1 && d.writes.isEmpty && e.evidence!.extra["effectsReady"] as? Int == 6)
    for deck in 0...1 { precondition(e.songFXCapabilities(deck) == ["echo": true, "flanger": true, "gate": true]) }
    await e.closeEffectsBar()
    await e.closeEffectsBar()
    precondition(!d.open && d.link.presses.count == 2 && d.settings == before)
}
// A bar that the owner had open stays open.
do {
    let e = Engine(), d = e.djay!
    d.bar.fields["AXValue"] = "1"
    try await e.prepareEffects()
    await e.closeEffectsBar()
    precondition(d.open && d.link.presses.isEmpty)
}
// Another open panel, a missing or doubled name, a stem target, the effects switch.
do {
    let e = Engine(), d = e.djay!
    d.others[1].fields["AXValue"] = "1"
    try await e.prepareEffects()
    precondition(!d.open && d.link.presses.isEmpty && !e.songFXCapabilities(0).values.contains(true))
    let f = Engine()
    f.djay!.slots[0][0].effect = ""
    f.djay!.slots[1][1].effect = "Gate"
    try await f.prepareEffects()
    precondition(f.songFXCapabilities(0) == ["echo": false, "flanger": true, "gate": true])
    precondition(f.songFXCapabilities(1) == ["echo": true, "flanger": false, "gate": false])
    let g = Engine()
    g.djay!.target = "Vocals"
    try await g.prepareEffects()
    precondition(!g.songFXCapabilities(0).values.contains(true) && !g.songFXCapabilities(1).values.contains(true))
    let h = Engine()
    h.options.fx = false
    try await h.prepareEffects()
    precondition(h.djay!.link.presses.isEmpty)
}
// Every recipe on both decks, from the owner's own settings, whole and cut
// short after every step: always off and back exactly where it was.
for deck in 0...1 {
    for plan in plans {
        for stop in 1...plan.count {
            let e = Engine(), d = e.djay!
            d.slots[deck][0].wet = 45; d.slots[deck][0].rate = 2
            d.slots[deck][1].wet = 35; d.slots[deck][1].parameter = 80
            let before = d.settings
            try await e.prepareEffects()
            for step in plan.prefix(stop) {
                try await e.performSongFX(step, StepContext(from: deck))
                if step.action == "fx.on" { precondition(e.songFXState.active && d.settings.contains("true")) }
                if step.action == "fx.off" { precondition(!e.songFXState.active && !d.settings.contains("true")) }
                try await e.idle(0.5)
            }
            precondition(!e.songFXCapabilities(deck).values.contains(true) && e.songFXState.occupied)
            await e.tidySongFX(deck)
            precondition(d.settings == before && !e.songFXState.occupied, "\(plan[0]) \(stop)")
            precondition(!has(e, "skipped") && !has(e, "not back") && e.songFXCapabilities(deck).values.allSatisfy { $0 })
        }
    }
}
// A press that djay loses is sent once more. A dead switch is skipped, and
// after two misses the effect is left alone. The music never stops.
do {
    let e = Engine(), d = e.djay!, echo = plans[0], context = StepContext(from: 0), before = d.settings
    try await e.prepareEffects()
    try await e.performSongFX(echo[0], context)
    try await e.idle(0.5)
    d.lostPresses = 1
    try await e.performSongFX(echo[1], context)
    precondition(d.slots[0][0].on && !has(e, "skipped"))
    try await e.performSongFX(echo[2], context)
    await e.tidySongFX(0)
    d.deadSwitch = true
    for round in 1...2 {
        precondition(e.songFXCapabilities(0)["echo"] == true, "\(round)")
        for step in echo { try await e.performSongFX(step, context); try await e.idle(0.5) }
        await e.tidySongFX(0)
        precondition(d.settings == before)
    }
    precondition(has(e, "fx.echo 0 skipped · switch didn't answer") && e.songFXCapabilities(0) == ["echo": false, "flanger": true, "gate": true])
    precondition(e.songFXCapabilities(1)["echo"] == true)
}
// If the button won't switch an effect off, djay's menu does.
do {
    let e = Engine(), d = e.djay!, before = d.settings
    try await e.prepareEffects()
    for step in plans[0].prefix(2) { try await e.performSongFX(step, StepContext(from: 1)); try await e.idle(0.5) }
    d.deadSwitch = true
    try await e.performSongFX(plans[0][2], StepContext(from: 1))
    await e.tidySongFX(1)
    precondition(d.writes.contains("menu") && d.settings == before)
}
// Settings that don't come back are tried again, and only the end of the set
// calls that a failure.
do {
    let e = Engine(), d = e.djay!, before = d.settings
    try await e.prepareEffects()
    for step in plans[1] { try await e.performSongFX(step, StepContext(from: 0)); try await e.idle(0.5) }
    d.lostPresses = 99
    await e.tidySongFX(0)
    precondition(has(e, "not back yet") && !has(e, "fail") && e.songFXState.occupied)
    await e.cleanUpSongFX()
    precondition(has(e, "fx.echo 0 restore failed"))
    d.lostPresses = 0
    await e.cleanUpSongFX()
    precondition(d.settings == before && !e.songFXState.occupied)
}
// Not set in time: skipped before it is ever switched on.
do {
    let e = Engine(), d = e.djay!
    try await e.prepareEffects()
    try await e.performSongFX(plans[4][0], StepContext(from: 0))
    e.automation.ramps[.songFX(0, 2, .wetDry)] = 0.9
    try await e.performSongFX(plans[4][1], StepContext(from: 0))
    precondition(!d.slots[0][1].on && has(e, "skipped · not set in time"))
}
// After a takeover nothing is swallowed and nothing more is pressed.
do {
    let e = Engine(), d = e.djay!
    try await e.prepareEffects()
    try await e.performSongFX(plans[0][0], StepContext(from: 0))
    e.flowState.hasControl = false
    d.lostPresses = 9
    do { try await e.performSongFX(plans[0][1], StepContext(from: 0)); fatalError("takeover ignored") } catch {}
    let writes = d.writes.count
    await e.tidySongFX(0)
    await e.closeEffectsBar()
    precondition(d.writes.count == writes && d.open)
}
// The live feature check on paused decks proves and restores all six.
do {
    let e = Engine(), d = e.djay!, before = d.settings
    d.playing = [false, false]
    var ran = 0
    try await e.extrasSongFX { _, body in try await body(); ran += 1 }
    precondition(ran == 6 && d.settings == before)
}
print("effects verified")
`;
