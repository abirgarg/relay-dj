const test=require('node:test'),assert=require("node:assert/strict"),fs=require('node:fs'),path=require('node:path');
const root=path.resolve(__dirname,"..","Mac");
const text=fs.readdirSync(root).filter(f=>f.endsWith(".swift")).map(f=>fs.readFileSync(path.resolve(root,f),'utf8')).join('\n');
test('native code has one external target and no system-wide input or AppleScript',()=>{
 assert.equal((text.match(/AXUIElementCreateApplication\(/g)||[]).length,1);
 assert.match(text,/com\.algoriddim\.djay-iphone-free/);
 assert.doesNotMatch(text,/AXUIElementCreateSystemWide|NSAppleScript|NSAppleEvent|NSEvent\.addGlobal|CGWarpMouse|\.post\(tap:|CGDisplay|SCStream|URLSession|URLRequest|NSPasteboard|MusicBridge|AVAudioEngine|SFSpeech|NWListener|NSTask/);
 assert.equal((text.match(/\.postToPid\(pid\)/g)||[]).length,2);
 assert.match(text,/front\.processIdentifier==pid,front\.bundleIdentifier==DjayApp\.identifier/);
 assert.match(text,/CFEqual\(host,window\)/);
});
test('only the two deck keys and documented arrow shortcuts go to the checked djay PID',()=>{
 assert.match(text,/case left,center,right,loadLeft,loadRight,deckOne,deckTwo/);
 assert.ok(text.includes("case .deckOne:return 18"));
 assert.ok(text.includes("case .deckTwo:return 29"));
 assert.ok(text.includes("case .deckOne,.deckTwo,.fadeLeft,.fadeRight:return []"));
 assert.match(text,/case \.left,\.loadLeft,\.fadeLeft:return 123/);
 assert.match(text,/case \.right,\.loadRight,\.fadeRight:return 124/);
 assert.match(text,/case \.center:return 126/);
 assert.match(text,/case \.loadLeft,\.loadRight:return \.maskCommand/);
 assert.match(text,/default:return \[\.maskShift,\.maskCommand\]/);
 assert.match(text,/try guardTarget\(owner\)\s*down.postToPid\(pid\)\s*up.postToPid\(pid\)/);
});
test('Fader test runs before layout parsing and cannot press Play or load a track',()=>{
 const body=text.split('if case .faderTest=mode {')[1].split('var rig=try inspect')[0];
 assert.match(body,/try keyPosition\(v\)/);
 assert.match(body,/return/);
 assert.doesNotMatch(body,/setPlaying|loadShortcut|\.loadRight|\.loadLeft|try press/);
});
test('panel is click through and never accepts focus',()=>{
 assert.match(text,/\.nonactivatingPanel/);
 assert.match(text,/p\.ignoresMouseEvents=true/);
 assert.match(text,/frontmostApplication\?\.processIdentifier != pid/);
});
test('all AX writes and actions have a fresh guard',()=>{
 const lines=text.split('\n');
 const hits=lines.filter((line,i)=>{
    if(!/AXUIElement(SetAttributeValue|PerformAction)\(/.test(line))return false;
    assert.ok(lines.slice(i-3,i).some(l=>l.includes("try guardTarget(")));return true;
 });
 assert.equal(hits.length,10); // Section and cue requests share the guarded pad action.
});
test("stop on switching apps, changed window, deadline, sleep, or cancellation",()=>{
 for(const s of ["didActivateApplicationNotification","willSleepNotification","try Task.checkCancellation()","CFEqual(current,window)","remaining>0","task?.cancel()","AXIsProcessTrusted()","!wasStopped"])assert.ok(text.includes(s));
});
test("Soundcheck primes both tracks and checks the starting counter",()=>{
 const body=text.split('ready=[true,true]')[1].split('checked=true')[0];
 assert.match(body,/try refreshTimes\(rig\)[\s\S]*try await calibrate\(rig\)[\s\S]*try confirmStill\(\)[\s\S]*setPlaying\(true,side:0/);
});
test("each play or pause gets one key, with no press or blind retry",()=>{
 const body=text.split("private func setPlaying(")[1].split("private func blend")[0];
 assert.equal((body.match(/try send\(/g)||[]).length,1);
 assert.doesNotMatch(body,/AXPress|try press|try await setPlaying/);
 assert.match(body,/try send\(side==0 \? \.deckOne : \.deckTwo,owner:button\)/);
 assert.doesNotMatch(text,/A deck control is disabled/);
});
test("playing reads a button or a time counter without recursion",()=>{
 const body=text.split("private func playing(_ side:")[1].split("private func setPlaying")[0];
 assert.doesNotMatch(body,/return playing\(/);
 assert.match(body,/DeckControls\.playing\(rig\.play\[side\]\)/);
});
test("both songs must load before a playlist starts",()=>{
 const body=text.split('private func playlist(_ source:')[1];
 assert.match(body,/for side in 0\.\.\.1[\s\S]*try await load\(side[\s\S]*try confirmStill\(\)[\s\S]*try await setPlaying\(true,side:0/);
});


test("no fixed demo, misleading Caps Lock advice, or faked position",()=>{
 assert.doesNotMatch(text,/keyDemo|lastCommand|[Cc]aps [Ll]ock|offerDemo/);
 assert.match(text,/guard let fader else \{throw BridgeIssue/);
});
test("a focused library cannot trigger a global click to give deck focus",()=>{
 const body=text.split("private func leaveLibrary")[1].split("private func blend")[0];
 assert.match(body,/AXFocused/);assert.doesNotMatch(body,/AXPress|try send|mouse/i);
});
test("the same native route is used by playlist and the measured rehearsal",()=>{
 const b=text.split('private func blend(')[1].split('private func beginTone')[0];
 const n=b.split('var synced=false')[1];
 assert.equal((n.match(/try send\(/g)||[]).length,1);
 assert.match(n,/try send\(to==1 \? \.fadeRight : \.fadeLeft/);
 const [native,otherwise]=n.split("if deckFocus {")[1].split("} else {",2);
 assert.match(native,/try send\(to==1/);
 assert.doesNotMatch(native,/setPlaying|\.deckTwo|\.deckOne/);
 assert.match(otherwise,/audit\?\.assisted=true[\s\S]*setPlaying\(true,side:to/);
 assert.doesNotMatch(otherwise,/try send/);
 assert.equal((n.match(/setPlaying\(true/g)||[]).length,1);
 assert.match(n,/guard deckFocus \|\| direct/);
 assert.match(n,/nextFadeAction[\s\S]*landed=true[\s\S]*setPlaying\(false,side:from/);
 assert.match(n,/await recover[\s\S]*restoreTone/);
 assert.match(b,/setPlaying\(false,side:from[\s\S]*playing\(from,rig\)==false[\s\S]*setPlaying\(true,side:to/);
 assert.match(text,/try await verifyCounters\(live:live,rig:rig\)/);
});
test("report writes only locally in explicit verification mode",()=>{
 assert.match(text,/--verify-session/);
 assert.match(text,/UUID\(uuidString:/);
 assert.match(text,/if let audit=self.audit/);
 assert.match(text,/audit\?\.observe\(from,age,progress,playingNow\)/);
 assert.doesNotMatch(text,/\.postToPSN|\.postToPID|CGEventPost\(/);
});
test("feature planner calls are wired to the production app",()=>{
 for(const f of ['liveVerdict','fillPlan','performanceMap','chooseRoute','nextFadeAction','performanceFrames','performanceTiming','rescueDecision'])assert.ok(text.includes('objectForKeyedSubscript("'+f+'")'),f);
});
