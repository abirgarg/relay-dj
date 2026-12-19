// Static safety checks over the Swift sources: Relay may only ever address
// djay, only through the guarded link, and never with system-wide input.
const test = require("node:test"), a = require("node:assert/strict"), fs = require("node:fs"), path = require("node:path");
const root = path.resolve(__dirname, "..", "Mac");
const files = Object.fromEntries(fs.readdirSync(root).filter(f => f.endsWith(".swift")).map(f => [f, fs.readFileSync(path.join(root, f), "utf8")]));
const all = Object.values(files).join("\n");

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
    const press = link.split("func press(")[1].split("func hold(")[0];
    a.match(press, /try ensureControl\(\)\s*\n\s*down\.postToPid\(pid\)\s*\n\s*up\.postToPid\(pid\)/);
    const hold = link.split("func hold(")[1].split("func setValue(")[0];
    a.match(hold, /try ensureControl\(\)\s*\n\s*down\.postToPid\(pid\)/);
    a.match(hold, /defer \{ up\.postToPid\(pid\) \}/, "a held key is always released");
});

test("every AX write or action is preceded by a guard within three lines", () => {
    let count = 0;
    for (const [name, text] of Object.entries(files)) {
        const lines = text.split("\n");
        lines.forEach((line, i) => {
            if (!/AXUIElement(SetAttributeValue|PerformAction)\(/.test(line)) return;
            if (/AXScrollToVisible/.test(line)) return;               // scrolling the djay list only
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

test("switching apps (unless in the background), djay quitting, sleep or Release stop the session", () => {
    const e = files["Engine.swift"];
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
    const load = files["Engine.swift"].split("private func load(")[1].split("// MARK: song structure")[0];
    a.match(load, /guard !playing\(deck\) else/);
    a.match(load, /Relay won't load it/);
    a.match(load, /"Go to Beginning"/);
    a.match(load, /if playing\(deck\) \{\s*autoPlayed = true\s*try await pause\(deck\)/);
});

test("log lines never carry song titles into reports", () => {
    const e = files["Engine.swift"];
    for (const line of e.split("\n")) {
        if (/(say|note)\(|BridgeIssue\(/.test(line)) a.doesNotMatch(line, /\.title\)/, line.trim());
    }
});
