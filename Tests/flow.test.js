const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const { spawnSync } = require("node:child_process");

const source = name => fs.readFileSync(path.join(__dirname, "..", "Mac", name + ".swift"), "utf8");
const engine = source("Engine"), flow = source("Engine+Flow"), transport = source("Engine+Transport");
const link = source("DjayLink"), ui = source("RelayDecks"), ax = source("AX");

function declaration(text, marker) {
    const start = text.indexOf(marker), end = text.indexOf("\n}", start);
    assert.ok(start >= 0 && end > start, "Missing " + marker);
    return text.slice(start, end + 2);
}

// Exercise the production decision logic itself. Only these two pure Swift
// types are compiled, with no AppKit, accessibility bridge or application.
test("offline Swift simulation of starts, stop signals, tempo edges and phrase runway", t => {
    const program = [
        declaration(source("DjayControls"), "struct SongSection"),
        declaration(flow, "enum FlowPolicy {"),
        declaration(transport, "struct StopEvidence {"),
        declaration(transport, "struct PlaybackProgress {"),
        `
        for allow in [true, false] {
            precondition(FlowPolicy.start(playing: [false, false], fader: 0.5, allowAdoption: allow) == .paused)
            for fader in [0.0, 0.5, 1.0] {
                func start(_ playing: [Bool?]) -> FlowPolicy.Opening {
                    FlowPolicy.start(playing: playing, fader: fader, allowAdoption: allow)
                }
                // An unread Play button, or a check: never touch a playing deck.
                precondition(start([true, nil]) == .refuse && start([nil, false]) == .refuse)
                guard allow else {
                    precondition([[true, true], [true, false], [false, true]].allSatisfy { start($0) == .refuse })
                    continue
                }
                // The heard song is joined, a muted one parked, and two heard songs are the owner's to sort out.
                precondition(start([true, true]) == (fader == 0 ? .quiet(1) : fader == 1 ? .quiet(0) : .refuse))
                precondition(start([true, false]) == (fader == 0 ? .adopt(0) : fader == 1 ? .quiet(0) : .ease(0)))
                precondition(start([false, true]) == (fader == 1 ? .adopt(1) : fader == 0 ? .quiet(1) : .ease(1)))
            }
        }
        for fader in [nil, -0.1, 1.1, Double.nan] {
            precondition(FlowPolicy.start(playing: [true, false], fader: fader, allowAdoption: true) == .refuse)
        }
        for title in ["", "old", "request"] {
            precondition(FlowPolicy.settlingTitle(title, requested: "request", previous: "old"))
        }
        precondition(!FlowPolicy.settlingTitle("replacement", requested: "request", previous: "old"))
        precondition(!FlowPolicy.settlingTitle("", requested: "", previous: "old"))
        var stop = StopEvidence()
        precondition(!stop.observe(playing: false, clock: 49, at: 0))
        precondition(!stop.observe(playing: true, clock: 49, at: 0.5))
        precondition(!stop.observe(playing: false, clock: 49, at: 1))
        precondition(!stop.observe(playing: false, clock: 48, at: 1.5))
        precondition(!stop.observe(playing: false, clock: 47, at: 2))
        precondition(!stop.observe(playing: nil, clock: 47, at: 2.5))
        precondition(!stop.observe(playing: false, clock: nil, at: 3))
        precondition(!stop.observe(playing: false, clock: 47, at: 3.5))
        precondition(!stop.observe(playing: false, clock: 47, at: 4))
        precondition(!stop.observe(playing: false, clock: 47, at: 4.5))
        precondition(stop.observe(playing: false, clock: 47, at: 5))
        var play = PlaybackProgress()
        precondition(play.observe(remaining: 48, at: 0) == .waiting)
        precondition(!play.recentlyMoving(at: 0))
        precondition(play.observe(remaining: 48, at: 0.9) == .waiting)
        precondition(play.observe(remaining: 47, at: 1.1) == .advanced)
        precondition(play.recentlyMoving(at: 1.2))
        precondition(play.observe(remaining: nil, at: 1.3) == .unknown)
        precondition(!play.recentlyMoving(at: 2.9))
        for i in 131..<360 { _ = play.observe(remaining: 47, at: Double(i) / 100) }
        precondition(play.observe(remaining: 47, at: 3.7) == .stalled)
        precondition(play.observe(remaining: 45, at: 4.0, looping: true) == .waiting)
        precondition(!play.recentlyMoving(at: 4.0))
        precondition(play.observe(remaining: 48, at: 4.8) == .waiting)
        precondition(play.observe(remaining: 27, at: 5) == .seek)
        precondition(play.observe(remaining: 35, at: 6) == .seek)
        precondition(play.observe(remaining: 0, at: 7) == .unknown)
        // Right after Relay's own Play the clock may turn back one second, once.
        var aligned = PlaybackProgress(startingAt: 10)
        precondition(aligned.observe(remaining: 48, at: 10) == .waiting)
        precondition(aligned.observe(remaining: 49, at: 10.3) == .waiting)
        precondition(aligned.observe(remaining: 48, at: 11.2) == .advanced)
        precondition(aligned.observe(remaining: 49, at: 11.3) == .seek && aligned.jump == -1)
        for (value, time) in [(50.0, 10.3), (49, 11.6), (40, 10.3)] {     // two seconds, too late, forward
            var p = PlaybackProgress(startingAt: 10)
            _ = p.observe(remaining: 48, at: 10)
            precondition(p.observe(remaining: value, at: time) == .seek)
        }
        var twice = PlaybackProgress(startingAt: 10)
        for (value, want) in [(48.0, PlaybackProgress.Reading.waiting), (49, .waiting), (50, .seek)] {
            precondition(twice.observe(remaining: value, at: 10.1) == want)
        }
        var plain = PlaybackProgress()
        _ = plain.observe(remaining: 48, at: 10)
        precondition(plain.observe(remaining: 49, at: 10.3) == .seek)
        precondition(!FlowPolicy.inLane(140, 70))
        precondition(!FlowPolicy.inLane(90, 180))
        precondition(!FlowPolicy.inLane(0, 0))
        precondition(!FlowPolicy.inLane(120, .nan))
        for bpm in [80.0, 124, 132, 140, 180] {
            precondition(!FlowPolicy.inLane(bpm, bpm * 0.94))
            precondition(FlowPolicy.inLane(bpm, bpm * 0.941))
            precondition(FlowPolicy.inLane(bpm, bpm * 1.04))
            precondition(!FlowPolicy.inLane(bpm, bpm * 1.061))
            let bar = 240 / bpm
            for k in -128...256 {
                let at = Double(k) / 4
                let room = FlowPolicy.reserve(bar: bar)
                let ahead = FlowPolicy.emergencyBars(current: at, bar: bar, room: room)!
                precondition((3..<11).contains(ahead))
                precondition((at + ahead).truncatingRemainder(dividingBy: 8) == 0)
                precondition((ahead + 9) * bar < room)
                precondition(FlowPolicy.emergencyBars(current: at, bar: bar, room: 10 * bar) == nil)
            }
        }
        for n in -80...800 {
            let position = Double(n) / 8
            let ahead = FlowPolicy.phraseAhead(current: position, earliest: 12, target: 29.5, latest: 42)!
            precondition(ahead >= 29.5 && ahead < 37.5 && (position + ahead).truncatingRemainder(dividingBy: 8) == 0)
        }
        precondition(FlowPolicy.phraseAhead(current: 7.75, earliest: 12, target: 40, latest: 22) == 16.25)
        precondition(FlowPolicy.phraseAhead(current: 7.75, earliest: 20, target: 40, latest: 22) == nil)
        precondition(FlowPolicy.phraseAhead(current: .nan, earliest: 0, target: 40, latest: 60) == nil)
        precondition(FlowPolicy.emergencyBars(current: 4, bar: 2, room: 80, firstBeat: -12, tail: 8) == 4)
        precondition(FlowPolicy.emergencyBars(current: 4.5, bar: 2, room: 80, firstBeat: -12, tail: 8) == 11.5)
        precondition(FlowPolicy.emergencyBars(current: 4.5, bar: 2, room: 40, firstBeat: -12, tail: 8) == nil)
        precondition(FlowPolicy.emergencyBars(current: 0, bar: 0, room: 100) == nil)
        precondition(FlowPolicy.runway(track: 120, pitch: nil, session: 100, music: 80) == 80)
        precondition(FlowPolicy.runway(track: 120, pitch: nil, session: 70, music: 80) == 70)
        precondition(FlowPolicy.runway(track: 120, pitch: 0.2, session: 140, music: 150) == 100)
        precondition(FlowPolicy.runway(track: nil, pitch: nil, session: 70, music: 80) == 0)
        precondition(FlowPolicy.runway(track: 60, pitch: nil, session: 70, music: -1) == 0)
        precondition(!FlowPolicy.fits(left: 7, firstBeat: -32, tail: 1, bar: 2, room: 100))
        precondition(!FlowPolicy.fits(left: 16, firstBeat: -32, tail: 9, bar: 2, room: 40))
        precondition(FlowPolicy.fits(left: 16, firstBeat: -32, tail: 9, bar: 2, room: 60))
        print("simulation passed")
        `
    ].join("\n");
    const cache = process.env.SWIFT_MODULECACHE_PATH || path.join(os.tmpdir(), "relay-flow-swift-modules");
    const run = spawnSync("swift", ["-module-cache-path", cache, "-"], { input: program, encoding: "utf8", timeout: 90000 });
    if (run.error?.code === "ENOENT" && process.platform !== "darwin") return t.skip("Swift is unavailable");
    assert.equal(run.status, 0, run.stderr || String(run.error));
    assert.match(run.stdout, /simulation passed/);
});

test("only a manual Start can adopt music and checks verify idle before making changes", () => {
    assert.match(engine, /userInitiatedSet = false/);
    assert.match(flow, /options\.userInitiatedSet && CheckEvidence\.token == nil/);
    assert.match(ui.split("struct CheckView")[0], /userInitiatedSet: true/);
    assert.doesNotMatch(ui.split("struct CheckView")[1], /userInitiatedSet: true/);
    for (const action of ["runCheck()", "runExtras()"]) {
        const block = flow.slice(0, flow.indexOf("try await " + action));
        assert.match(block, /verifyStart\(allowAdoption: false\)\s*try await prepareJumpSize\(\)\s*$/);
    }
    assert.match(flow, /now < prior/);
    assert.match(flow, /if adoption == nil \{[\s\S]+?try await play\(live\)/);
});

test("load checks the real selection, transport, clock and silence after the selection wait", () => {
    const block = flow.split("func load(")[1].split("func tryLoad(")[0];
    const guard = block.split("try await link.wait(0.15)")[1].split("try link.press(.load(deck))")[0];
    for (const evidence of ["djay.sourceIsAppleMusic", "CFEqual(selected[0], track.row)", "djay.rowTitle(track.row)",
                            "target.playKnown, !target.playing", "target.remaining == before[deck].remaining",
                            "muted <= 0.005", "source.playKnown"]) assert.ok(guard.includes(evidence), evidence);
    assert.equal((block.match(/\.press\(\.load\(/g) || []).length, 1);
    assert.match(block, /stable >= 2/);
    assert.match(flow, /catch is StreamUnavailable/);
    assert.match(flow, /try await tryLoad\(track, on: 0\)/);
    assert.match(flow, /try await tryLoad\(track, on: deck\)/);
});

test("redraw recovery is bounded, rechecks control and never accepts a different main window", () => {
    const retry = link.split("func recoveringWindow")[1].split("private static let blockingRoles")[0];
    // Short while two songs overlap or if that isn't known, longer for a song that plays alone.
    assert.match(retry, /min\(deadline, .*seconds\(mixing\?\(\) == false \? 20 : 2\.5\)/);
    assert.match(retry, /closedAlert = true[^}]*min\(deadline, .*seconds\(2\.5\)/);
    assert.match(retry, /try ensureControl\(\)\s+let result = try body\(\)/);
    assert.match(retry, /catch let lost as WindowUnavailable/);
    assert.match(link, /blockingRoles\.contains\(role\) \{ throw WindowUnavailable\(inUse: true\) \}/);
    assert.doesNotMatch(retry, /postToPid|automationPulse|extend\(/);
    assert.match(ax, /CFEqual\(w, main\)/);
    assert.match(ax, /number\(w, "AXWindowNumber"\) == expected/);
    assert.match(link, /CFEqual\(current, window\)/);
});

test("the app keeps active sessions awake and controllable with the window closed", () => {
    assert.match(engine, /beginActivity\(options: \[\.userInitiated, \.latencyCritical, \.idleSystemSleepDisabled, \.idleDisplaySleepDisabled\]/);
    assert.match(engine, /endActivity\(activity\)/);
    assert.doesNotMatch(ui, /onDisappear\s*\{\s*engine.stop\(/);
    assert.match(ui, /MenuBarExtra[\s\S]*?Button\("Release control"\) \{ engine.stop\(\) \}/);
    assert.match(ui, /--hide-window[\s\S]*?window.orderOut\(nil\)/);
    assert.match(engine, /tickJitterMs/);
    assert.match(link, /active \? 8 : 50/);
    assert.match(link, /try automationPulse\?\(\)/);
    assert.match(engine, /displayTask == nil/);
    assert.match(engine, /if displayMix != mix/);
});

test("set preparation reserves time for the live song and rejects unsafe final candidates", () => {
    assert.match(flow, /defer \{ flowState\.preparationDeadline = nil \}/);
    assert.match(flow, /try await mapForSet\(deck, budget: min\(35, preparationTimeAvailable\(\)\)\)/);
    assert.match(flow, /fixedPlan\("emergency"/);
    assert.match(flow, /defer \{ flowState\.emergencyKey = nil \}/);
    assert.match(flow, /previous\.isDisjoint\(with: artistsOf\(t.artist\)\)/);
    assert.match(flow, /guard safePair\(decks\[live\], got\)/);
    assert.match(flow, /sameLane\(now, incoming.bpm\) && sameLane\(now, incoming.tempo/);
    assert.match(flow, /safePair\(a, b\) else [\s\S]*?try await handoff/);
    assert.doesNotMatch(flow, /fixedPlan\("cut"/);
    assert.match(flow, /timeToMusicSeconds/);
    assert.match(flow, /bothDecksReadySeconds/);
});

test("beat jump size: set to Phrase after the idle check, read back every press, restored only with control", () => {
    assert.match(flow, /verifyStart\(allowAdoption: options\.userInitiatedSet && CheckEvidence\.token == nil\)\s*try await prepareJumpSize\(\)/);
    const step = flow.split("func stepJumpSize(")[1].split("func prepareJumpSize(")[0];
    assert.match(step, /\["Deck \\\(deck \+ 1\)", "Beat Jump", up \? "Increase Length" : "Decrease Length"\]/);
    assert.match(step, /for _ in 0\.\.<5 where !available/, "a briefly missing menu is retried");
    assert.match(step, /recoveringWindow \{\s*guard flowState\.hasControl, jumpSize\(deck\) == current[\s\S]*?try djay\.menu\(path\)\s*\}/);
    assert.match(step, /jumpSize\(deck\), now != current/, "each press is read back");
    const prepare = flow.split("func prepareJumpSize(")[1].split("func restoreJumpSize(")[0];
    assert.match(prepare, /jumpOriginal\[deck\] = original/);
    assert.match(prepare, /for _ in 0\.\.<12/, "bounded presses");
    const restore = flow.split("func restoreJumpSize(")[1].split("\n    }\n")[0];
    for (const s of ["flowState.hasControl", "!link.cancelled", "!Task.isCancelled", "link.ensureControl()"]) assert.ok(restore.includes(s), s);
    assert.match(engine, /try await self\.run\(mode\)\s*await self\.restoreJumpSize\(\)/);
    assert.match(engine, /await self\.cleanUp\(after: true\)\s*await self\.restoreJumpSize\(\)/);
    assert.match(restore, /jumpSteps\[deck\]\.reversed\(\)/);
    assert.match(restore, /current == step\.to,[\s\S]*?!step\.up, from: current\) == step\.from/);
    assert.match(engine, /jumpSizeUnrestored/);
});

test("a timed-out stream is settled and skipped; only that deck's late stream is tolerated", () => {
    const load = flow.split("func load(")[1].split("func tryLoad(")[0];
    // How these behave together is replayed in start.test.js.
    const late = flow.split("func isLateSong(")[1].split("func load(")[0];
    for (const s of ["pendingStream == deck", "flowState.live != deck", "== flowState.pendingTitle", "<= 0.005"]) assert.ok(late.includes(s), s);
    assert.match(load, /if target\.playKnown, isLateSong\(deck, target\) \{ throw DeckSettling\(\) \}\s+flowState\.hasControl = false/);
    // The live (source) deck changing always releases.
    assert.match(load, /source\.playKnown, source\.playing == before\[other\]\.playing[\s\S]*?flowState\.hasControl = false/);
    const tryLoad = flow.split("func tryLoad(")[1].split("func settleSilentDeck(")[0];
    assert.match(tryLoad, /flowState\.pendingStream = deck/);
    assert.match(tryLoad, /catch is DeckSettling/);
    // A slow song counts as loaded only if djay didn't refuse it and it is really there.
    assert.match(tryLoad, /try await settleSilentDeck\(deck\)\s+if slow, link\.loadAlerts == alerts, flowState\.loadedTitles\[deck\] == want/);
    assert.match(tryLoad, /flowState\.loadSkips \+= 1\s+setDeckState[^\n]+\s+return false/);
    const settle = flow.split("func settleSilentDeck(")[1].split("// MARK: beat jump size")[0];
    assert.match(settle, /still = 0, limit = 4\.0[\s\S]*while seconds\(since: began\) < limit, still < 3/, "bounded");
    assert.match(settle, /limit = min\(8, /);
    assert.match(settle, /muted <= 0\.005 else \{\s*flowState\.hasControl = false/);
    assert.match(settle, /guard flowState\.pendingStream == deck else \{\s*flowState\.hasControl = false/);
    assert.match(settle, /guard !r\.playing, djay\.sourceIsAppleMusic/);
    assert.match(settle, /guard still >= 3, let last else/);
    // The only Pause is for Relay's own late song. Any other playback releases.
    assert.equal((settle.match(/try await pause\(/g) || []).length, 1);
    assert.match(settle, /if r\.playing, isLateSong\(deck, r\) \{[\s\S]*?try await pause\(deck\)/);
    assert.match(settle, /try await checkLive\(live\)/);
    // A refused song takes the same path. It is checked after every wait.
    assert.match(load, /guard link\.loadAlerts != alerts else \{ return \}[\s\S]*?throw StreamUnavailable\(\)/);
    assert.equal((load.match(/try checkAccepted\(\)/g) || []).length, 3);
    assert.match(load, /private func parkLoaded\([\s\S]*loadedTitles\[deck\] = want\s*structureState\.loadedAt\[deck\] = \.now\s*link\.songLoaded\(\)/);
    assert.match(flow, /if flowState\.pendingStream == deck \{ flowState\.pendingStream = nil \}/);
});

test("background smoothness: whole-session activity, wake lateness, rebuilt windows and a throttled HUD", () => {
    assert.match(engine, /\.idleSystemSleepDisabled/);
    assert.match(link, /lateness\.insert\(milliseconds:/);
    assert.match(engine, /wakeLatenessMs/);
    const guard = link.split("func ensureControl(")[1].split("func press(")[0];
    assert.match(guard, /mainWindowRebuilt\(root, pid: pid, number: windowNumber\), CFEqual\(same, current\)/);
    assert.doesNotMatch(guard, /postToPid|automationPulse|extend\(/);
    assert.match(guard, /if rebound \{ throw WindowUnavailable\(\) \}/);
    const hud = source("StatusPanel");
    assert.match(hud, /static let interval = 0\.25/);
    assert.match(hud, /force \|\| panel\?\.isVisible == true/);
    assert.match(hud, /func update\(_ reading: LiveMix\) \{ if mix != reading \{ mix = reading; scheduleRender\(\) \} \}/);
    assert.match(fs.readFileSync(path.join(__dirname, "..", "Mac", "Info.plist"), "utf8"), /<key>NSAppSleepDisabled<\/key>\s*<true\/>/);
    assert.match(ui, /struct RelayMenu: View[\s\S]*?Button\("Show Relay"\)[\s\S]*?openWindow\(id: "relay"\)/);
    assert.match(ui, /applicationShouldTerminateAfterLastWindowClosed\(_ sender: NSApplication\) -> Bool \{ false \}/);
    assert.match(ui, /contains\("--hide-window"\), CommandLine\.arguments\.contains\("--background"\)/);
    const runner = fs.readFileSync(path.join(__dirname, "..", "Check-Relay-Mac.command"), "utf8");
    assert.match(runner, /--hide-window\) hidden=1/);
    assert.match(runner, /hidden && \(!automatic \|\| !background\)/);
});

test("automatic timed checks run to the music deadline and prove a parked pair", () => {
    const set = flow.split("func runSet(")[1].split("func endCheckPlayback(")[0];
    assert.match(set, /liveFrom = ContinuousClock\.now[\s\S]*musicDeadline = liveFrom\.advanced\(by: \.seconds\(total\)\)/);
    assert.match(set, /if options\.startupTest \{\s*try await endCheckPlayback\(live\)/);
    assert.match(set, /while musicRemaining > 0 \{[\s\S]*try await checkLive\(live\)[\s\S]*if options\.pauseAtEnd \{\s*try await endCheckPlayback\(live\)/);
    assert.match(ui, /private var parkAfterCheck: Bool[\s\S]*contains\("--autostart"\)/);
    assert.match(ui, /o\.pauseAtEnd = parkAfterCheck/);
    assert.doesNotMatch(ui.split("struct CheckView")[0], /pauseAtEnd: true/);
});

test("a set never works from a part of the playlist while there is time to read the rest", () => {
    const set = flow.split("func runSet(")[1].split("func endCheckPlayback(")[0];
    const playing = set.split("try await playOpening(live)")[1];
    // At once when the start left room for one song only, else once the pair is parked.
    assert.match(playing, /if openingPair == nil \{ try await readOn\(\) \}\s*var next = try await loadNext/);
    assert.match(playing, /try await prepareEffects\(\)\s*try await readOn\(\)/);
    assert.match(playing, /rows\.count < min\(24, max\(listed, djay\.playlistCount\)\)/);
    // The order when songs run out: unread ones, repeats, slightly slower ones, close repeats.
    const steps = ["!expanded, preparationTimeAvailable() > 12", "encore(sparing: 3)", "search.lastResort = true",
        "encore(sparing: 2)", "encore(sparing: 1)", "flowState.search.failure"].map(s => playing.indexOf(s));
    assert.ok(steps.every((at, i) => at > 0 && (i === 0 || at > steps[i - 1])), String(steps));
});

test("offline final-pause simulation rejects changes of ownership, transport or song", t => {
    const end = flow.slice(flow.indexOf("    func endCheckPlayback("), flow.indexOf("    var musicRemaining:"));
    assert.ok(end.includes("try await pause(live)"));
    const program = `
    import Foundation
    struct BridgeIssue: Error { init(_ text: String) {} }
    struct Link {
        var safe = true
        func recoveringWindow(_ body: () -> Void) async throws {
            guard safe else { throw BridgeIssue("unsafe") }
            body()
        }
    }
    struct CheckEvidence {
        static var token: String? = "test"
        var extra: [String: Double] = [:]
        var finalPaused = false
    }
    struct Reading { var title: String; var playKnown = true; var playing = false }
    final class Engine {
        var flowState = (hasControl: true, live: 0, loadedTitles: ["a", "b"])
        var options = (pauseAtEnd: true, userInitiatedSet: false)
        var link: Link? = Link()
        var evidence: CheckEvidence? = CheckEvidence()
        let started = 0
        var fader = 1.0
        var paused = [Int]()
        var clockRead = false
        var pair = [Reading(title: "a"), Reading(title: "b")]
        func checkLive(_ i: Int) async throws {}
        func refresh() -> [Reading] { pair }
        func normalized(_ s: String) -> String { s }
        func faderToward(_ i: Int) -> Double? { fader }
        func seconds(since: Int) -> Double { 720 }
        func pause(_ i: Int) async throws { paused.append(i) }
        func confirmMotion(live: Int?) async throws -> [Bool] {
            precondition(live == nil && paused.count == 1)
            clockRead = true
            return [false, false]
        }
        ${end}
    }
    for i in 0...1 {
        for scenario in 0...11 {
            let e = Engine()
            e.flowState.live = i
            e.pair[i].playing = true
            CheckEvidence.token = "test"
            switch scenario {
            case 1: e.flowState.hasControl = false
            case 2: e.options.userInitiatedSet = true
            case 3: e.options.pauseAtEnd = false
            case 4: CheckEvidence.token = nil
            case 5: e.fader = 0.4
            case 6: e.pair[i].title = "replacement"
            case 7: e.pair[1 - i].title = "replacement"
            case 8: e.pair[1 - i].playing = true
            case 9: e.pair[i].playKnown = false
            case 10: e.pair[i].playing = false
            case 11: e.link?.safe = false
            default: break
            }
            do { try await e.endCheckPlayback(i); precondition(scenario == 0) }
            catch { precondition(scenario != 0) }
            precondition(e.paused == (scenario == 0 ? [i] : []))
            precondition(e.clockRead == (scenario == 0))
            precondition(e.evidence?.finalPaused == (scenario == 0))
        }
    }
    print("parked safely")
    `;
    const cache = process.env.SWIFT_MODULECACHE_PATH || path.join(os.tmpdir(), "relay-flow-swift-modules");
    const run = spawnSync("swift", ["-module-cache-path", cache, "-"], { input: program, encoding: "utf8", timeout: 90000 });
    if (run.error?.code === "ENOENT" && process.platform !== "darwin") return t.skip("Swift is unavailable");
    assert.equal(run.status, 0, run.stderr || String(run.error));
    assert.match(run.stdout, /parked safely/);
});

test("passive mapping adopts without a seek and tracks a relative phrase origin", () => {
    const observe = flow.split("func observeLiveSection(")[1].split("var flowPreparationExpired")[0];
    assert.doesNotMatch(observe, /\.press\(|\.menu\(|cueSection|jumpSection/);
    assert.match(observe, /normalized\(r\.title\) == flowState\.loadedTitles\[deck\]/);
    assert.match(observe, /observedBoundary\[deck\] = Double\(left\)/);
    assert.match(observe, /grids\[deck\] == nil[\s\S]*BarGrid\(anchor: \.now/);
    assert.match(flow, /bar\(at: now\) - flowState\.observedBoundary\[live\]/);
});

test("effects are set up once, while the first song plays alone, and never delay the music", () => {
    const set = flow.split("func runSet(")[1].split("func endCheckPlayback(")[0];
    const [pre, playing] = set.split("try await playOpening(live)");
    assert.ok(playing, "one opening Play");
    assert.match(pre, /if adoption == nil, seconds[\s\S]*?try await pausedCandidate\(/);
    assert.doesNotMatch(pre, /prepareEffects/);
    // After the second deck is parked, after a start test has ended, before the first mix.
    assert.match(playing, /if index == 1, [^\n]*"bothDecksReadySeconds"\] == nil \{[\s\S]*?if options\.startupTest \{[\s\S]*?return\s*\}[^}]*?try await prepareEffects\(\)\s*try await readOn\(\)\s*\}[\s\S]*?try await mixNext\(/);
    assert.equal((flow.match(/prepareEffects\(/g) || []).length, 1);
    // djay's FX bar closes last, because that redraws the window.
    const cleanup = fs.readFileSync(path.join(__dirname, "../Mac/Engine+Cleanup.swift"), "utf8");
    assert.match(cleanup, /await cleanUpPhrase\(\)\s*await closeEffectsBar\(\)\s*\}/);
    assert.match(set, /preloaded: openingPair\)\s*openingPair = nil/);
    assert.match(flow, /if queued != nil \{[\s\S]*?ownsPair\(\)[\s\S]*?CueProof.atStart\(decks\[deck\]\)/);
    assert.doesNotMatch(flow, /analysed\[\w+\.title\]/);
});
