// Static safety checks over the Swift sources: Relay may only ever address
// djay, only through the guarded link, and never with system-wide input.
const test = require("node:test"), a = require("node:assert/strict"), fs = require("node:fs"), path = require("node:path");
const root = path.resolve(__dirname, "..", "Mac");
// Every Swift source, including Mac/Aspects/*.swift, keyed by its path under Mac/.
const walk = dir => fs.readdirSync(dir, { withFileTypes: true }).flatMap(d =>
    d.isDirectory() ? walk(path.join(dir, d.name)) : d.name.endsWith(".swift") ? [path.join(dir, d.name)] : []);
const files = Object.fromEntries(walk(root).map(f => [path.relative(root, f), fs.readFileSync(f, "utf8")]));
const all = Object.values(files).join("\n");
// The engine is split across Engine*.swift and Aspects/*.swift.
const engine = Object.entries(files).filter(([f]) => /^Engine.*\.swift$/.test(f) || f.startsWith("Aspects" + path.sep)).map(([, t]) => t).join("\n");

test("one external target: djay's bundle identifier, created in one place", () => {
    a.equal((all.match(/AXUIElementCreateApplication\(/g) || []).length, 1);
    a.match(files["AX.swift"], /static let identifier = "com\.algoriddim\.djay-iphone-free"/);
    a.match(files["AX.swift"], /guard target\.bundleIdentifier == identifier/);
});

test("no system-wide input, scripting, capture, network or subprocesses", () => {
    a.doesNotMatch(all, /AXUIElementCreateSystemWide|NSAppleScript|NSAppleEvent|addGlobalMonitorForEvents|CGWarpMouse|CGEvent\.tapCreate|CGEventTapCreate|\.post\(tap:|CGEventPost\(|SCStream|CGDisplayCreateImage|URLSession|URLRequest|NSPasteboard|AVAudioEngine|Process\(\)|NSTask|openURL|NSWorkspace\.shared\.open\(/);
});

test("keystrokes are posted only to the verified djay pid, after a fresh guard", () => {
    const posts = all.match(/\.postToPid\(/g) || [];
    a.equal(posts.length, 4, "press: down+up, hold: down+up");
    for (const [name, text] of Object.entries(files)) if (name !== "DjayLink.swift") a.doesNotMatch(text, /postToPid/, name);
    const link = files["DjayLink.swift"];
    const body = (from, to) => link.split(from)[1].split(to)[0];
    a.match(body("func press(", "func events("), /try ensureControl\(\)\s*\n\s*down\.postToPid\(pid\)\s*\n\s*up\.postToPid\(pid\)/);
    a.match(body("func keyDown(", "func letGo("), /guard held\[key\] == nil[\s\S]*try ensureControl\(\)\s*\n\s*down\.postToPid\(pid\)\s*\n\s*held\[key\] = up/);
    a.doesNotMatch(body("func hold(", "func setValue("), /postToPid/);
});

test("a held key always comes up, whatever ends the session", () => {
    const link = files["DjayLink.swift"], moves = files["Engine+Moves.swift"];
    // The event that lets go is made before the key goes down, and needs no check.
    a.match(link, /func letGo\(_ key: DjayKey\) \{ held\.removeValue\(forKey: key\)\?\.postToPid\(pid\) \}/);
    a.match(link, /func releaseKeys\(\) \{ for key in Array\(held\.keys\) \{ letGo\(key\) \} \}/);
    a.match(link, /func cancel\(\) \{ cancelled = true; releaseKeys\(\) \}/, "Release and quitting");
    a.match(link, /func hold\([^{]+\{\s*try keyDown\(key\)\s*defer \{ letGo\(key\) \}/);
    // A mix, an in-song move and clean-up each end their own rolls first.
    a.match(moves, /defer \{ movesState\.dispatchDeadline = nil; releaseUI\(\); rollOff\(out\) \}/);
    a.match(files["Engine+Solo.swift"], /\n\s*rollOff\(live\)/);
    a.match(files["Engine+Cleanup.swift"], /func cleanUp\(after failure: Bool\) async \{\s*for deck in 0\.\.\.1 \{ rollOff\(deck\) \}/);
    // Only the loop code holds a key down.
    for (const [name, text] of Object.entries(files)) if (!["DjayLink.swift", path.join("Aspects", "Loops.swift")].includes(name)) a.doesNotMatch(text, /\.keyDown\(/, name);
});

test("every AX write or action is preceded by a guard within three lines", () => {
    let count = 0;
    for (const [name, text] of Object.entries(files)) {
        const lines = text.split("\n");
        lines.forEach((line, i) => {
            if (!/AXUIElement(SetAttributeValue|PerformAction)\(/.test(line)) return;
            if (/AXScrollToVisible/.test(line)) return;               // scrolling the djay list only
            if (name === "DjayLink.swift" && line.includes('AXUIElementPerformAction(ok, "AXPress"')) return; // tested below
            count++;
            a.ok(lines.slice(Math.max(0, i - 3), i + 1).some(l => /ensureControl\(/.test(l)), name + ":" + (i + 1) + " " + line.trim());
        });
    }
    a.ok(count >= 5, "found " + count + " guarded writes");
});

test("the guard requires djay running in the same window, no dialog or text field, the deadline, and djay in front unless in the background", () => {
    const g = files["DjayLink.swift"].split("func ensureControl(")[1].split("func press(")[0];
    for (const s of ["Task.checkCancellation()", "!cancelled", "remaining > 0", "AXIsProcessTrusted()", "!app.isTerminated",
                     "front.processIdentifier == pid", "front.bundleIdentifier == DjayApp.identifier", "CFEqual(current, window)", "blockingRoles.contains"]) a.ok(g.includes(s), s);
    // The front-app requirement is lifted only for an explicit background session.
    a.match(g, /if !background \{\s*guard let front = NSWorkspace\.shared\.frontmostApplication, front\.processIdentifier == pid/);
    a.match(files["DjayLink.swift"], /let background: Bool/);
    for (const role of ["AXSheet", "AXDialog", "AXTextField", "AXSearchField", "AXMenu"]) a.ok(files["DjayLink.swift"].includes('"' + role + '"'), role);
});

test("only djay's 'Could not load track' alert may be closed, once, during Relay's own load", () => {
    const link = files["DjayLink.swift"], ax = files["AX.swift"];
    a.equal((all.match(/PerformAction\(ok,/g) || []).length, 1);
    a.equal((all.match(/(?:func|try) closeLoadAlert\(\)/g) || []).length, 2, "one definition, one caller");
    a.equal((all.match(/okButton\(/g) || []).length, 2);
    const close = link.split("func closeLoadAlert(")[1].split("private static let blockingRoles")[0];
    const before = close.split("AXUIElementPerformAction")[0];
    for (const s of ["Task.checkCancellation()", "loadExpected?() == true", "loadAlertsInARow < 3", "!cancelled", "remaining > 0",
                     "AXIsProcessTrusted()", "!app.isTerminated", "app.bundleIdentifier == DjayApp.identifier", "ownerIs(root, pid)",
                     "background || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid", "LoadAlert.okButton(root, pid, main: window)"])
        a.ok(before.includes(s), s);
    a.match(link, /if !closedAlert, try closeLoadAlert\(\) \{\s*closedAlert = true/);
    a.match(ax, /static let title = "Could not load track"/);
    a.match(ax, /attached = host\.map \{ CFEqual\(\$0, main\) && ownerIs\(\$0, pid\) && axText\(\$0, "AXSubrole"\) == "AXStandardWindow" \} \?\? false/);
    a.match(ax, /texts\.first == title && texts\.count <= 2 && .*== \["OK"\]/);
    a.match(files["Engine+Flow.swift"], /flow\.hasControl && \(flow\.loadingTitle != nil \|\| flow\.pendingStream != nil\)/);
    // The ordinary guard still refuses every dialog.
    a.match(link, /guard let current = currentWindow\(root, pid\) else \{ throw WindowUnavailable\(\) \}/);
});

test("switching apps (unless in the background), djay quitting, sleep or Release stop the session", () => {
    const e = engine;
    a.match(e, /if !options\.background \{[\s\S]*didActivateApplicationNotification/);
    a.match(e, /didTerminateApplicationNotification/);
    a.match(e, /willSleepNotification/);
    a.match(e, /func stop\(\) \{\s*link\?\.cancel\(\)\s*task\?\.cancel\(\)/);
    // Taking over in djay ends a set: the crossfader moved or the live deck stopped.
    a.match(e, /The crossfader moved\. Relay released control\./);
    a.match(e, /The live deck stopped\. Control released\./);
});

test("the inspector and the HUD are passive", () => {
    a.doesNotMatch(files["Inspector.swift"], /SetAttributeValue|PerformAction|postToPid|\.press\(/);
    const hud = files["StatusPanel.swift"];
    a.match(hud, /\.nonactivatingPanel/);
    a.match(hud, /ignoresMouseEvents = true/);
    a.match(hud, /frontmostApplication\?\.processIdentifier != pid/);
});

test("no purchase, trial or account controls are ever addressed", () => {
    for (const word of ["Start Free Trial", "Subscribe", "Purchase", "Upgrade", "Automix", "Neural Mix", "Sampler", "Looper"]) {
        a.ok(!new RegExp('press\\("[^"]*' + word).test(all), word);
        a.ok(!new RegExp('menu\\(\\[[^\\]]*"' + word).test(all), word);
    }
});

test("loading only targets a paused, silent deck and parks it at the start", () => {
    const load = engine.split(/\n    (?:private )?func load\(/)[1].split(/\n    (?:private )?func |\n    \/\/ MARK/)[0];
    a.match(load, /guard !playing\(deck\) else/);
    a.match(load, /Relay won't load it/);
    a.match(load, /try await parkLoaded\(deck, want: want[^\n]+\n    \}\n/);
    // Only a muted deck that shows the requested song is paused and rewound.
    const park = engine.split(/\n    private func parkLoaded\(/)[1].split(/\n    (?:private )?func |\n    \/\/ MARK/)[0];
    a.match(park, /if playing\(deck\) \{\s*autoPlayed = true\s*try await pause\(deck\)/);
    a.match(park, /normalized\(now\.title\) == want, let p = faderToward\(deck\), p <= 0\.005 else \{\s*throw[^\n]+\s*\}[\s\S]*?if now\.playing \{ return false \}\s*try djay\.menu\(\["Deck \\\(deck \+ 1\)", "Go to Beginning"\]\)/);
});

test("log lines never carry song titles into reports", () => {
    const e = engine;
    for (const line of e.split("\n")) {
        if (/(say|note)\(|BridgeIssue\(/.test(line)) a.doesNotMatch(line, /\.title\)/, line.trim());
    }
});

test("djay's effect choice, its manual pad and other panels are never pressed", () => {
    const fx = files[path.join("Aspects", "SongFX.swift")];
    a.doesNotMatch(all, /"(Previous|Next), FX|Manual FX"|Instant FX/);
    // An effect's own name button is only looked up as proof.
    a.doesNotMatch(fx, /\.press\([^\n]*effect\.label/);
    // Everything the effects may press: djay's FX bar switch, a slot's own
    // switch (or the same one in the menu), its two sliders and its division.
    const pressed = [...fx.matchAll(/(?:djay|link)\.(?:press|perform|step|menu)\(.*/g)].map(m => m[0]);
    a.deepEqual([...new Set(pressed.map(p => p.replace(/ \}$/, "")))].sort(), [
        'djay.menu(path)',
        'djay.press(djay.deckName("Enabled, FX \\(slot)", deck))',
        'djay.press(djay.deckName("FX \\(slot) Parameter \\(now > goal ? "minus" : "plus")", deck))',
        'djay.step(djay.deckName(Self.fxSlider(parameter, slot), deck), up: up)',
        'link.perform(bar.switch, "AXPress")'
    ]);
    a.match(fx, /let path = \["Deck \\\(deck \+ 1\)", "FX", "FX \\\(use\.slot\) Enabled"\]/);
    // It opens only when djay's other view switches are off, and only Relay's own is closed.
    a.match(fx, /guard bar\.othersClosed else/);
    a.match(fx, /guard songFXState\.openedBar,/);
});

test("blanket cue deletion is unreachable even inside the pad and shortcut adapters", () => {
    for (const [name,text] of Object.entries(files)) {
        const code = text.split("\n").map(l => l.split("//")[0]).join("\n");
        a.doesNotMatch(code, /\bclearCues\b|\bclearCuePoints\b|Clear Cue Points|Delete All Cue Points/i, name);
    }
});

test("paused feature check has a per-input transport interlock and separate handoff proof", () => {
    const checks = files["Engine+Checks.swift"];
    const parked = checks.split("func runExtras()")[1];
    a.match(parked, /sessionGate = \{[\s\S]*ownsPair\(\)[\s\S]*toggleState\("Play \/ Pause", \$0\) == false/);
    a.match(files["DjayLink.swift"], /try sessionGate\?\(\)/);
    a.doesNotMatch(parked, /try await (play|brake|handoff|pause)\(/);
    a.match(parked, /confirmMotion\(live: nil\)[\s\S]*?finalPaused = true/);
    a.match(checks, /checkedHandoff\("blend"[\s\S]*?loadNext\(on: 0[\s\S]*?checkedHandoff\("emergency"[\s\S]*?endCheckPlayback\(0\)/);
    const cleanup = files["Engine+Cleanup.swift"].split("func cleanUp(after")[1];
    a.match(cleanup, /guard flowState\.hasControl[\s\S]*recoverOverlap\(\)[\s\S]*guard flowState\.hasControl[\s\S]*cleanUpCrossfader\(\)/);
});

test("song-analysis edits and PRO pad modes are never pressed", () => {
    for (const word of ["Shift Downbeat", "Reset Sections", "Toggle Section Editing", "BPM Half", "BPM Double", "Slice", "Pitch Cue",
                        "Crossfader FX", "Precue", "Acapella", "Instrumental", "Percussive", "Tonal", "Unlock All PRO"]) {
        a.ok(!new RegExp('(press|element|step)\\("[^"]*' + word).test(all), word);
        a.ok(!new RegExp('deckName\\("' + word).test(all), word);
    }
});

test("menus: only Deck 1/2 paths and the exact Mixer curve choices are reachable", t => {
    const controls = files["DjayControls.swift"];
    const node = controls.split("func menuNode(")[1].split("func menuAvailable(")[0];
    a.match(node, /guard MenuAllowlist\.allows\(path\),/);
    a.match(controls, /guard MenuAllowlist\.canPress\(path\), let node = menuNode\(path\)/);
    // menu(), menuChecked() and menuAvailable() all go through menuNode.
    a.equal((controls.match(/menuNode\(path\)/g) || []).length, 3);
    const start = controls.indexOf("enum MenuAllowlist {"), end = controls.indexOf("\n}", start);
    a.ok(start >= 0 && end > start);
    const program = controls.slice(start, end + 2) + `
    let curves = ["Default", "Linear", "Constant Power", "Dipped", "Cut"]
    let lines = ["Default", "Linear", "Cut"]
    for c in curves { precondition(MenuAllowlist.allows(["Mixer", "Crossfade Curve", c])) }
    for c in lines { precondition(MenuAllowlist.allows(["Mixer", "Linefader Curve", c])) }
    precondition(MenuAllowlist.allows(["Deck 1", "Go to Beginning"]))
    precondition(MenuAllowlist.allows(["Deck 2", "Beat Jump", "Increase Length"]))
    for d in ["Deck 1", "Deck 2"] {
        for key in ["Pitch +", "Pitch -", "Pitch −", "Match Key", "Key Lock"] {
            precondition(MenuAllowlist.canPress([d, "Key", key]))
        }
        for slot in ["FX 1", "FX 2", "FX 3"] {
            precondition(MenuAllowlist.canPress([d, "FX", slot + " Enabled"]))
            // What an effect plays on: Relay reads the whole-deck entry only.
            let whole = [d, "FX", slot + " Assignment", "Deck"]
            precondition(MenuAllowlist.allows(whole) && !MenuAllowlist.canPress(whole))
            for other in ["Drums", "Harmonic", "Vocals", "Echo", "Gate", "Flanger", "Reverb"] {
                precondition(!MenuAllowlist.allows([d, "FX", slot + " Assignment", other]))
            }
        }
    }
    let denied: [[String]] = [
        ["Deck 1", "BPM", "Double"], ["Deck 2", "Cue Points", "Clear Cue Points"],
        ["Deck 1", "FX", "FX 4 Enabled"], ["Deck 2", "FX", "FX 1 Assignment", "Unknown"],
        ["Deck 2", "Load Scratch Tools"], ["Deck 1", "Precue"], ["Deck 2", "Eject"],
        [], ["Mixer"], ["Mixer", "Crossfade Curve"], ["Mixer", "Linefader Curve"],
        ["Mixer", "Linefader Curve", "Constant Power"], ["Mixer", "Linefader Curve", "Dipped"],
        ["Mixer", "Crossfade Curve", "Cut", "Extra"], ["Mixer", "Crossfade Curve", "cut"], ["Mixer", "Crossfader FX", "Default"],
        ["Mixer", "Automix", "Default"], ["Mixer", "Crossfade Curve ", "Default"], ["mixer", "Crossfade Curve", "Default"],
        ["File", "Quit"], ["djay", "Preferences…"], ["View", "Two Decks"], ["Deck 3", "Play"], ["Deck 1"], ["Deck", "Play"],
        ["Library", "Clear Cue Points"], ["Window", "Minimize"], ["Help", "Search"]]
    for path in denied { precondition(!MenuAllowlist.allows(path), path.joined(separator: " > ")) }
    print("allowlist passed")
    `;
    const os = require("node:os"), { spawnSync } = require("node:child_process");
    const cache = process.env.SWIFT_MODULECACHE_PATH || path.join(os.tmpdir(), "relay-flow-swift-modules");
    const run = spawnSync("swift", ["-module-cache-path", cache, "-"], { input: program, encoding: "utf8", timeout: 90000 });
    if (run.error?.code === "ENOENT" && process.platform !== "darwin") return t.skip("Swift is unavailable");
    a.equal(run.status, 0, run.stderr || String(run.error));
    a.match(run.stdout, /allowlist passed/);
    // Every literal menu path in the sources is on the allowlist.
    for (const [name, text] of Object.entries(files)) {
        for (const m of text.matchAll(/\.menu(?:Checked|Available)?\(\["([^"]+)"/g)) {
            a.ok(/^(Deck [12]|Mixer)$/.test(m[1]) || m[1].startsWith("Deck \\("), name + ": " + m[1]);
        }
    }
});
