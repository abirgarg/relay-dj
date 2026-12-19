import AppKit
import ApplicationServices
import JavaScriptCore
import Combine

@MainActor
final class TimedSession: ObservableObject {
    @Published private(set) var busy=false
    private let hud=StatusPanel()
    @Published private(set) var status="Ready for a two-song check." {
        didSet {
            hud.show(status)
            if history.last != status {
                history.append(status)
                if history.count>80 {history.removeFirst()}
            }
        }
    }
    @Published private(set) var mixerReport=""
    @Published private(set) var transportReport=""
    @Published private(set) var capabilities=[String]()
    @Published private(set) var history=[String]()
    private var style="drop"
    private var useSections=false
    private var useTone=true
    private var fxBoard:MixerBoard?
    private var activeKnobs=[String:[MixerKnob]]()
    private var touched=[String:Double]()
    private var pendingPause:Int?
    private var trace=[String]()
    private var clocks=[[DeckTime](),[DeckTime]()]
    private var provenClock:[DeckTime?]=[nil,nil]
    @Published private(set) var meter=MixReadout() {
        didSet { hud.update(meter) }
    }
    private var motion:[DeckTime?]=[nil,nil]
    private var lastTick=[ContinuousClock.now,ContinuousClock.now]
    private var ready=[false,false]
    private var fader:AXUIElement?
    private var faderAttribute="AXValue"
    private var leftValue=0.0
    private var rightValue=1.0
    private var direct=false
    private var baseline=0.5
    @Published private(set) var details=""
    @Published private(set) var transitions=0
    @Published private(set) var lists=[String]()
    @Published private(set) var plan=[String]()
    @Published private(set) var feedback=""
    @Published private(set) var checked=false
    @Published private(set) var learned=0
    private var favorites=[[String:Any]]()
    private var shape="flow"
    private var preferredStyle="drop"
    private var accent="standard"
    private var useCues=false
    private var direction=[0,0]
    private var trackLength=[0.0,0.0]
    private var startedAt=[ContinuousClock.now,ContinuousClock.now]
    private var ownedSync=[Int:AXUIElement]()
    private var pendingPad:String?
    private var activeSource:String?
    private var currentDecks:DeckControls?
    private var usePreferences=true
    @Published private(set) var until:Date?
    var favoriteSource:String? {lists.first{["favourite songs","favorite songs"].contains($0.lowercased())}}
    private var columns=""
    private var titleNodes=[Int:AXUIElement]()
    private var task: Task<Void,Never>?
    private var activePID: pid_t?
    private var limit=ContinuousClock.now
    private var watched = false
    private var wasStopped = false
    private var window: AXUIElement?
    private var app: AXUIElement?
    private var js: JSContext?
    private var useSync=false
    private var workspaceToken: NSObjectProtocol?
    private var sleepToken: NSObjectProtocol?

    private var audit:LiveCheck?
    private var extras=false
    enum Mode {
        case scan,check,faderTest,verify,playlist(String)
        var isSoundcheck:Bool {if case .check=self {return true};return false}
    }
    func forget() {favorites.removeAll();learned=0}
    func start(_ mode:Mode,minutes:Int,sync:Bool,shape:String="flow",taste:Bool=true,style:String="drop",tone:Bool=true,sections:Bool=false,extras:Bool=false,cues:Bool=false) {
        guard !busy else{return}
        audit=nil
        if case .verify=mode {audit=LiveCheck()}
        self.extras=extras
        checked=false;history=[];pendingPause=nil;capabilities=[]
        activeKnobs=[:];touched=[:];fxBoard=nil
        preferredStyle=style
        self.style=style=="adaptive" ? "blend" : style
        self.useTone=tone;self.useSections=sections;useCues=cues
        accent="standard";direction=[0,0];trackLength=[0,0];ownedSync=[:];pendingPad=nil
        activeSource=nil;currentDecks=nil
        meter=MixReadout();provenClock=[nil,nil];motion=[nil,nil];clocks=[[],[]]
        trace=[];transportReport="";ready=[false,false]
        hud.hide();mixerReport="";fader=nil;direct=false
        busy=true;wasStopped=false;transitions=0;details="";watched=false;useSync=sync
        self.shape=shape;columns="";usePreferences=taste
        if case .scan=mode {lists=[]}
        if case .playlist=mode {plan=[];feedback=""}
        status="Checking djay…"
        task=Task { [weak self] in
            guard let self else{return}
            defer {
                let center=NSWorkspace.shared.notificationCenter
                if let t=self.workspaceToken {center.removeObserver(t)}
                if let t=self.sleepToken {center.removeObserver(t)}
                self.workspaceToken=nil;self.sleepToken=nil;self.watched=false
                if !self.columns.isEmpty { self.details += "\n"+self.columns }
                if let audit=self.audit {
                    do {
                        try audit.report(engine:self.js,handOffs:self.transitions,dirty:!self.touched.isEmpty || self.pendingPad != nil || !self.ownedSync.isEmpty,
                                         history:self.history,controls:self.capabilities,summary:self.details)
                        self.status=audit.result+" · "+self.status
                    } catch {self.status="Cannot write the local check report. "+error.localizedDescription}
                }
                self.hud.finish(self.status)
                self.clocks=[[],[]];self.motion=[nil,nil];self.ready=[false,false];self.provenClock=[nil,nil]
                self.fader=nil;self.fxBoard=nil;self.activeKnobs=[:];self.currentDecks=nil
                self.titleNodes.removeAll();self.busy=false;self.until=nil;self.task=nil;self.js=nil;self.window=nil;self.app=nil;self.activePID=nil
            }
            do {try await self.run(mode,minutes:minutes)}
            catch {
                if let rig=self.currentDecks, self.audit != nil || mode.isSoundcheck {
                    await self.stopMeasuredDecks(rig)
                }
                let reason=self.wasStopped ? "Control released. Music may still be playing in djay." : error.localizedDescription
                var message=reason
                if !self.touched.isEmpty {message+=" Check mixer positions."}
                if self.pendingPad != nil || !self.ownedSync.isEmpty {message+=" Check loops, effects and SYNC."}
                self.status=message
            }
        }
    }
    func stop() {
        wasStopped=true;watched=false;task?.cancel()
    }
    private var remaining:Double {
        let c=ContinuousClock.now.duration(to:limit).components
        return Double(c.seconds)+Double(c.attoseconds)/1e18
    }
    private func guardTarget(_ element:AXUIElement?=nil) throws {
        try Task.checkCancellation()
        guard watched, remaining>0, !wasStopped else {throw BridgeIssue("Time is up. Control released. The current deck may keep playing.")}
        guard let pid=activePID,let app,let window,let front=NSWorkspace.shared.frontmostApplication,
              front.processIdentifier==pid,front.bundleIdentifier==DjayApp.identifier,
              AXIsProcessTrusted(),let current=currentWindow(app,pid),CFEqual(current,window),
              element.map({ownerIs($0,pid)}) ?? true else {
            throw BridgeIssue("Control released. djay lost focus, showed a dialog or changed its window.")
        }
        if let element {
            guard let host=containingWindow(element,pid:pid),CFEqual(host,window) else {
                throw BridgeIssue("Cannot confirm this control belongs to the active djay window.")
            }
        }
        if let focus=asElement(axValue(app,"AXFocusedUIElement")),
           ["AXSheet","AXDialog","AXPopover","AXTextField","AXTextArea","AXSearchField","AXComboBox","AXMenu","AXMenuItem"].contains(axText(focus,"AXRole")) {
            throw BridgeIssue("Control released. Close the menu or leave the search field.")
        }
        guard remaining>0,NSWorkspace.shared.frontmostApplication?.processIdentifier==pid else {throw BridgeIssue("Control released.")}
    }
    private func wait(_ interval:Double) async throws {
        let goal=ContinuousClock.now.advanced(by:.seconds(max(0,interval)))
        while ContinuousClock.now<goal {
            try Task.checkCancellation()
            if remaining<=0 {throw BridgeIssue("Time is up. Control released. The current deck may keep playing.")}
            try await ContinuousClock().sleep(until:min(goal,.now.advanced(by:.milliseconds(65))))
        }
        try guardTarget()
    }
    private func inspect(_ playlist:String) throws -> DeckControls {
        try guardTarget()
        guard let window,let js else{throw BridgeIssue("djay closed.")}
        let scan=try DeckScanner(window,js)
        defer{details=scan.summary;audit?.buttons=scan.inventory}
        try scan.scan(window)
        lists=scan.playlists()
        if playlist.isEmpty,scan.tables.count==1 {
            let schema=ColumnMap(scan.refs[scan.tables[0]])
            columns="Readable fields · "+schema.labels.joined(separator:", ")
        }
        let rig=try scan.controls(playlist)
        capabilities=rig.board.summary
        fxBoard=rig.board
        try guardTarget()
        return rig
    }
    private func run(_ mode:Mode,minutes:Int) async throws {
        guard AXIsProcessTrusted() else {throw BridgeIssue("Choose Allow deck controls and enable Relay Decks 0.4.3 in Device Control and Data Access.")}
        let instances=NSRunningApplication.runningApplications(withBundleIdentifier:DjayApp.identifier)
        guard instances.count==1,let djay=instances.first,
              let engine=JSContext(),let url=Bundle.main.url(forResource:"DeckPlan",withExtension:"js")
        else {throw BridgeIssue("Open djay in Two Decks first.")}
        engine.evaluateScript(try String(contentsOf:url,encoding:.utf8))
        guard engine.exception==nil else {throw BridgeIssue("Deck planner failed to load.")}
        js=engine
        audit?.djayVersion=djay.bundleURL.flatMap { Bundle(url:$0)?.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String }
        audit?.stage="connect"
        let pid=djay.processIdentifier
        guard let root=DjayApp.root(for:djay) else {throw BridgeIssue("djay closed.")}
        AXUIElementSetMessagingTimeout(root,0.45)
        app=root;activePID=pid
        var duration=audit==nil ? 60 : 120
        var source:String?
        if case let .playlist(list)=mode {
            guard (1...90).contains(minutes) else {throw BridgeIssue("Choose 1–90 minutes.")}
            duration=minutes*60
            source=list
        }
        try Task.checkCancellation()
        if djay.isHidden {_=djay.unhide()}
        NSApplication.shared.yieldActivation(to:djay)
        _=djay.activate(options:[])
        for _ in 0..<35 {
            try await Task.sleep(for:.milliseconds(100))
            if djay.isActive,let current=currentWindow(root,pid) {window=current;break}
        }
        guard window != nil, djay.isActive else {throw BridgeIssue("Couldn’t focus djay. Leave one Two Decks window open.")}
        hud.begin(pid)
        status="Connected to djay · reading controls…"
        let center=NSWorkspace.shared.notificationCenter
        workspaceToken=center.addObserver(forName:NSWorkspace.didActivateApplicationNotification,object:nil,queue:.main) { [weak self] note in
            if let target=note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               target.processIdentifier != pid {Task { @MainActor in self?.stop() }}
        }
        sleepToken=center.addObserver(forName:NSWorkspace.willSleepNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor in self?.stop() }
        }
        limit=ContinuousClock.now.advanced(by:.seconds(duration))
        until=Date().addingTimeInterval(Double(duration))
        watched=true
        try await wait(0.55)
        audit?.stage="inspect playlist"
        if audit != nil {source=try chooseCurrentSource()}
        var rig=try inspect(source ?? "")
        if case .scan=mode {
            status=lists.isEmpty ? "Controls found. Show the Apple Music playlist sidebar in djay." : "Found both transports and \(lists.count) sources. No playback sent."
            return
        }
        currentDecks=rig
        let states=rig.play.map{DeckControls.playing($0)}
        let labels=states.map{v -> String in guard let v else{return "unknown"};return v ? "playing" : "paused"}
        details += "\nDecks · "+labels.joined(separator:" / ")+" · fader candidates \(rig.probes.count)"
        guard states.allSatisfy({$0 != nil}) else {throw BridgeIssue("djay is hiding the deck state. Show both transports in Two Decks and pause them.")}
        guard states.allSatisfy({$0==false}) else {throw BridgeIssue("Pause both decks first. No playback sent.")}
        // Recheck readable counters before replacing a track, even if the
        // shared Play label never changes when the transport starts.
        try refreshTimes(rig)
        try await wait(1.55)
        try confirmStill(requireBoth:false)
        if case .faderTest=mode {
            try await calibrate(rig)
            try keyPosition(0.5)
            try await wait(0.45)
            guard abs(try level()-0.5)<0.05 else{throw BridgeIssue("Crossfader center position unconfirmed.")}
            status="Measured left, right, left and center on paused decks."
            return
        }
        if let source {
            activeSource=source
            if usePreferences, favorites.isEmpty, let fav=favoriteSource, fav != source {
                status="Checking favourite artists inside djay…"
                let prefRig=try await openSource(fav,rig:try inspect(fav))
                let favRows=try await readTracks(prefRig,limit:minutes<=2 ? 24 : 80)
                favorites=favRows.map{$0.metadata}
                learned=favorites.count
                rig=try inspect(source)
            }
            status=audit != nil ? "Checking selected Apple Music playlist" : "Reading \(source) in djay…"
            rig=try await openSource(source,rig:rig)
            let rows=try await readTracks(rig,limit:audit==nil ? max(72,min(240,minutes*3)) : 48)
            if usePreferences,source==favoriteSource {
                favorites=rows.map{$0.metadata}
                learned=rows.count
            }
            let order=try ranked(rows,count:min(170,max(3,minutes*2+3)))
            if audit != nil && order.count<3 {throw BridgeIssue("The live check needs three distinct songs.")}
            guard order.count>=2 else {throw BridgeIssue("Fewer than two distinct playable titles. Try another source.")}
            try guardTarget()
            guard let sidebar=rig.playlistList,let playlistRow=rig.row,marked(playlistRow,in:sidebar),
                  rig.play.allSatisfy({DeckControls.playing($0)==false}) else {throw BridgeIssue("Playlist or decks changed. Nothing played.")}
            guard remaining>36 else {throw BridgeIssue("Scanning took too long to start a safe set. No playback sent.")}
            try await calibrate(rig)
            currentDecks=rig
            try await playlist(source,rows:audit==nil ? order : Array(order.prefix(3)),rig:rig)
            return
        }
        // Soundcheck uses two already loaded, paused tracks.
        ready=[true,true]
        try refreshTimes(rig)
        try await calibrate(rig)
        try confirmStill()
        status="Playing the left deck · 4 seconds"
        try await setPlaying(true,side:0,rig:rig)
        try await verifyCounters(live:0,rig:rig)
        try await wait(2)
        try await blend(from:0,seconds:5,rig:rig,maySync:useSync)
        try await verifyCounters(live:1,rig:rig)
        try await setPlaying(false,side:1,rig:rig)
        try await verifyCounters(live:nil,rig:rig)
        try await releaseSync(1)
        if direct {try position(baseline)}
        else {try keyPosition(0.5)}
        checked=true
        status="Soundcheck finished. Both counters stopped after one handoff."
    }
    private func openSource(_ source:String,rig:DeckControls) async throws -> DeckControls {
        guard let list=rig.playlistList,let row=rig.row else {throw BridgeIssue("Show your Apple Music playlists in djay.")}
        try select(row,in:list)
        try await wait(1.15)
        let refreshed=try inspect(source)
        guard let selected=refreshed.row,let owner=refreshed.playlistList,marked(selected,in:owner) else {throw BridgeIssue("djay didn't confirm the selected playlist.")}
        return refreshed
    }
    // Each shortcut targets the same running djay process. No global event tap.
    private enum Command {
        case left,center,right,loadLeft,loadRight,deckOne,deckTwo,fadeLeft,fadeRight
        var code:CGKeyCode {
            switch self {
            case .left,.loadLeft,.fadeLeft:return 123
            case .right,.loadRight,.fadeRight:return 124
            case .center:return 126
            case .deckOne:return 18   // ANSI 1
            case .deckTwo:return 29   // ANSI 0
            }
        }
        var flags:CGEventFlags {
            switch self {
            case .loadLeft,.loadRight:return .maskCommand
            case .deckOne,.deckTwo,.fadeLeft,.fadeRight:return []
            default:return [.maskShift,.maskCommand]
            }
        }
    }
    private func send(_ command:Command,owner:AXUIElement?=nil) throws {
        guard let pid=activePID,
              let down=CGEvent(keyboardEventSource:nil,virtualKey:command.code,keyDown:true),
              let up=CGEvent(keyboardEventSource:nil,virtualKey:command.code,keyDown:false) else {
            throw BridgeIssue("Couldn't form the djay shortcut.")
        }
        down.flags=command.flags
        up.flags=command.flags
        try guardTarget(owner)
        down.postToPid(pid)
        up.postToPid(pid)
    }
    private func keyPosition(_ value:Double) throws {
        guard value==0 || value==0.5 || value==1 else {throw BridgeIssue("Unsupported fader step.")}
        try send(value==0 ? .left : (value==1 ? .right : .center))
    }
    private func faderReading(_ item:AXUIElement) -> Double? {
        if faderAttribute=="AXValue",let n=number(item,"AXValue") {return n}
        return Measurement.fader(axText(item,faderAttribute))
    }
    private func level() throws -> Double {
        guard let fader else {throw BridgeIssue("The fader position isn't readable.")}
        guard let x=faderReading(fader),rightValue != leftValue else {
            throw BridgeIssue("Lost the crossfader reading. Control released.")
        }
        let measured=(x-leftValue)/(rightValue-leftValue)
        guard measured.isFinite,(-0.05...1.05).contains(measured) else {throw BridgeIssue("Crossfader reading outside the calibrated range.")}
        meter.position=max(0,min(100,Int((measured*100).rounded())))
        return measured
    }
    private func calibrate(_ rig:DeckControls) async throws {
        fader=nil;direct=false
        audit?.stage="calibrate fader"
        guard remaining>5,let js else {throw BridgeIssue("No time for a fader check.")}
        // Some controls keep AXValue constant and expose their current
        // position only as text. Calibrate each channel independently and
        // retain the same channel for all later samples.
        let attributes=["AXValue","AXValueDescription"]
        @MainActor func snapshot() -> [[Double?]] {
            rig.probes.map { item in
                let value=number(item,"AXValue") ?? Measurement.fader(axText(item,"AXValue"))
                return [value,Measurement.fader(axText(item,"AXValueDescription"))]
            }
        }
        @MainActor func sample(_ command:Double,_ direction:String) async throws -> [[Double?]] {
            guard rig.play.allSatisfy({DeckControls.playing($0)==false}) else {
                throw BridgeIssue("Pause both decks. No further fader commands sent.")
            }
            status="Checking the crossfader · "+direction
            try keyPosition(command)
            try await wait(0.55)
            return snapshot()
        }
        guard !rig.probes.isEmpty else {throw BridgeIssue("No crossfader candidate in this layout. Show the Two Decks mixer.")}
        let start=snapshot()
        _=try leaveLibrary(rig,side:0)
        let a=try await sample(0,"left")
        let b=try await sample(1,"right")
        let c=try await sample(0,"back to left")
        var data=[[String:Any]]()
        for (i,item) in rig.probes.enumerated(){
            guard let pid=activePID,ownerIs(item,pid) else{continue}
            let lo=number(item,"AXMinValue"),hi=number(item,"AXMaxValue")
            let numeric=number(item,"AXValue") != nil
            for channel in attributes.indices {
                var response:[String:Any]=["id":i,"role":axText(item,"AXRole"),"attribute":attributes[channel],
                                          "rect":(try? Attributes(item).rect) ?? []]
                response["left"]=a[i][channel];response["right"]=b[i][channel];response["again"]=c[i][channel]
                guard let l=a[i][channel],let r=b[i][channel],c[i][channel] != nil else{data.append(response);continue}
                let typed=channel==0 && numeric && lo != nil && hi != nil
                var writable:DarwinBoolean=false
                let canWrite=typed && axText(item,"AXRole")=="AXSlider" &&
                    AXUIElementIsAttributeSettable(item,"AXValue" as CFString,&writable) == .success && writable.boolValue
                response["min"]=typed ? lo : min(l,r)
                response["max"]=typed ? hi : max(l,r)
                response["writable"]=canWrite;response["declaredRange"]=typed
                data.append(response)
            }
        }
        audit?.probes=data
        guard let result=js.objectForKeyedSubscript("matchProbe")?.call(withArguments:[data])?.toDictionary(),
              let mode=result["mode"] as? String else {throw BridgeIssue("Couldn't check the fader response.")}
        baseline=0.5
        if let id=result["id"] as? Int,rig.probes.indices.contains(id),let attribute=result["attribute"] as? String,
           let channel=attributes.firstIndex(of:attribute),let l=a[id][channel],let r=b[id][channel],l != r {
            audit?.probeID=id
            fader=rig.probes[id];faderAttribute=attribute
            leftValue=l;rightValue=r
            direct=mode=="direct"
            if let initial=start[id][channel] {baseline=max(0,min(1,(initial-l)/(r-l)))}
        }
        mixerReport="Mixer · \(style=="cut" ? "separate starts" : "native arrows") · \(rig.probes.count) candidates · \(fader==nil ? "no position feedback" : "movement verified")"
        status=mixerReport
        guard fader != nil,abs(try level())<0.05 else {
            throw BridgeIssue("No single crossfader followed left, right and left. Playback stopped before the first Play.")
        }
        try guardTarget()
        guard rig.play.allSatisfy({DeckControls.playing($0)==false}) else {throw BridgeIssue("A deck started during the fader check. Stop and check djay's shortcut set.")}
    }
    private func position(_ fraction:Double) throws {
        guard let fader,direct else {throw BridgeIssue("Smooth fader is unavailable.")}
        let value=leftValue+max(0,min(1,fraction))*(rightValue-leftValue)
        try guardTarget(fader)
        guard AXUIElementSetAttributeValue(fader,"AXValue" as CFString,NSNumber(value:value)) == .success else {
            throw BridgeIssue("djay declined a fader adjustment. Control released.")
        }
        if fraction==0 || fraction==1 {
            guard abs(try level()-fraction)<0.05 else {throw BridgeIssue("The crossfader didn't reach its target.")}
        }
    }
    private func pressSync(_ item:AXUIElement) throws {
        guard axValue(item,"AXEnabled") as? Bool != false else {throw BridgeIssue("SYNC is unavailable. Leave Try SYNC off.")}
        try guardTarget(item)
        guard AXUIElementPerformAction(item,"AXPress" as CFString) == .success else {throw BridgeIssue("djay did not accept a deck command. Check for a dialog.")}
    }
    private func secondsSince(_ instant:ContinuousClock.Instant) -> Double {
        let parts=instant.duration(to:ContinuousClock.now).components
        return Double(parts.seconds)+Double(parts.attoseconds)/1e18
    }
    private func counterProof(_ before:Double,_ after:Double,_ elapsed:Double,_ moving:Bool) -> String {
        let args:[Any]=[before,after,elapsed,moving]
        return js?.objectForKeyedSubscript("clockProof")?.call(withArguments:args)?.toString() ?? "unknown"
    }
    private func note(_ line:String) {
        trace.append(line)
        if history.last != line {history.append(line);if history.count>80 {history.removeFirst()}}
        if trace.count>3 {trace.removeFirst()}
        transportReport=trace.joined(separator:"\n")
    }
    private func refreshTimes(_ rig:DeckControls) throws {
        try guardTarget()
        guard let window else {throw BridgeIssue("The djay window closed.")}
        clocks=DeckTime.find(in:window,rig:rig)
        note("Deck time signals · left \(clocks[0].count) / right \(clocks[1].count)")
        try guardTarget()
    }
    private func confirmStill(requireBoth:Bool=true) throws {
        for (side,times) in clocks.enumerated() {
            guard !requireBoth || !times.isEmpty else {throw BridgeIssue("Deck \(side+1) exposes no time or playback position. No Play sent.")}
            for t in times {
                guard let now=t.read() else {throw BridgeIssue("A deck time disappeared. No Play sent.")}
                if abs(now-t.seconds)>0.001 {
                    let name=side==0 ? "Left" : "Right"
                    throw BridgeIssue("\(name) deck time changed. Pause both decks and let the waveforms settle. No Play key sent.")
                }
            }
        }
    }
    // During a live set an unchanged AX button can co-exist with a moving
    // time display. A stalled or missing confirmed counter is not a pause.
    private func rememberMotion(_ side:Int,_ clock:DeckTime,_ now:Double) {
        let sample=clock.sample(now)
        motion[side]=sample;provenClock[side]=sample
        lastTick[side]=ContinuousClock.now
        direction[side]=clock.scale == nil ? (now>clock.seconds ? 1 : -1) : 0
        if meter.decks[side] != "Advancing" {meter.decks[side]="Advancing"}
    }
    private func elapsedTime(_ side:Int) -> Double? {
        guard let clock=provenClock[side],clock.scale==nil,let value=clock.read() else{return nil}
        if direction[side]==1 {return value}
        if direction[side] == -1 && trackLength[side]>=value {return trackLength[side]-value}
        return nil
    }
    private func stopMeasuredDecks(_ rig:DeckControls) async {
        guard (try? guardTarget()) != nil else{return}
        for side in 0...1 {
            guard pendingPause==nil,remaining>4,(try? guardTarget()) != nil else{break}
            if ready[side],provenClock[side] != nil,playing(side,rig)==true {
                try? await setPlaying(false,side:side,rig:rig)
            }
            if playing(side,rig)==false {try? await releaseSync(side)}
        }
    }
    private func playing(_ side:Int,_ rig:DeckControls) -> Bool? {
        if let clock=motion[side] {
            if let now=clock.read() {
                let age=secondsSince(lastTick[side])
                let evidence=counterProof(clock.seconds,now,age,true)
                if evidence=="moving" {
                    lastTick[side]=ContinuousClock.now
                    motion[side]=clock.sample(now)
                    return true
                }
                if evidence=="jump" {return nil}
                if age<2.6 {return true}
            }
            return nil
        }
        return DeckControls.playing(rig.play[side])
    }
    private func setPlaying(_ value:Bool,side:Int,rig:DeckControls) async throws {
        let button=rig.play[side]
        if !value {
            guard pendingPause==nil else {throw BridgeIssue("A pause is still unconfirmed. No second toggle sent.")}
            if try await !counterIsMoving(side) {
                guard DeckControls.playing(button)==false else {throw BridgeIssue("Counter and transport disagree. No toggle sent.")}
                motion[side]=nil
                meter.decks[side]="Still"
                note("Deck \(side+1) already stopped · counter still")
                return
            }
        }
        let name=side==0 ? "Left" : "Right"
        let key=side==0 ? "1" : "0"
        let action=value ? "Play" : "Pause"
        let began=ContinuousClock.now
        guard let js else {throw BridgeIssue("The transport planner closed.")}
        while true {
            try guardTarget(button)
            let state=playing(side,rig)
            let enabled=axValue(button,"AXEnabled") as? Bool
            let busy=axValue(button,"AXElementBusy") as? Bool == true
            var info:[String:Any]=["want":value,"elapsed":secondsSince(began),"busy":busy,
                                   "readyForKeys":ready[side]]
            if let state {info["playing"]=state}
            if let enabled {info["enabled"]=enabled}
            let decision=js.objectForKeyedSubscript("transportPlan")?.call(withArguments:[info])?.toString()
            if decision=="key" {break}
            if decision=="wait" {
                status="Waiting for the \(name.lowercased()) deck · \(action)"
                try await wait(0.16)
                continue
            }
            if decision=="changed" {throw BridgeIssue("\(name) deck changed before \(action). No key sent.")}
            throw BridgeIssue("\(name) deck isn't ready for \(action). Check its waveform and playback state. No key sent.")
        }
        let prior=motion[side]
        let samples=clocks[side].compactMap{ tick -> DeckTime? in
            guard let v=tick.read() else{return nil}
            return tick.sample(v)
        }
        guard playing(side,rig) == !value else {throw BridgeIssue("\(name) deck changed. No shortcut sent.")}
        let wasDisabled=axValue(button,"AXEnabled") as? Bool == false
        let route="\(name) \(action) · key \(key)"+(wasDisabled ? " · keyboard mode" : "")
        status=route
        note(route)
        try send(side==0 ? .deckOne : .deckTwo,owner:button)
        // Toggle exactly once. Read back state or counter progress. Never
        // try an AX press as a second attempt after a key has already gone out.
        if !value {pendingPause=side}
        let sent=ContinuousClock.now
        if value {startedAt[side]=sent}
        meter.decks[side]=value ? "Starting" : "Pausing"
        var last:Double?=prior?.read()
        var stillSince=sent
        while secondsSince(sent)<3.6 {
            try await wait(0.13)
            let current=DeckControls.playing(button)
            if value {
                for sample in samples {
                    guard let now=sample.read() else {continue}
                    if counterProof(sample.seconds,now,secondsSince(sent),false)=="moving" {
                        rememberMotion(side,sample,now)
                        note("\(name) Play confirmed · time moving")
                        return
                    }
                }
            } else if let prior,let now=prior.read() {
                if let lastValue=last,counterProof(lastValue,now,secondsSince(stillSince),true)=="still",
                   current != true {
                    motion[side]=nil
                    pendingPause=nil
                    meter.decks[side]="Still"
                    note("\(name) Pause confirmed · time stopped")
                    return
                }
                if last != now {last=now;stillSince=ContinuousClock.now}
            }
        }
        meter.decks[side]="Unknown"
        throw BridgeIssue("\(name) \(action) unconfirmed. Sent \(key) once. Check both counters in djay.")
    }
    // The library may still own the arrow keys after a track load. Ask
    // for deck focus without pressing Play or clicking a screen position.
    private func leaveLibrary(_ rig:DeckControls,side:Int) throws -> Bool {
        guard let app else {return false}
        func isInLibrary(_ node:AXUIElement) -> Bool {
            var item:AXUIElement?=node
            for _ in 0..<24 {
                guard let current=item else {break}
                let role=axText(current,"AXRole")
                if ["AXTable","AXOutline","AXList","AXRow","AXCell"].contains(role) {return true}
                if role=="AXWindow" {return false}
                item=asElement(axValue(current,"AXParent"))
            }
            return true
        }
        guard let current=asElement(axValue(app,"AXFocusedUIElement")) else {return false}
        let role=axText(current,"AXRole")
        if !isInLibrary(current) && !["AXSlider","AXPopUpButton","AXMenuButton","AXRadioButton","AXTabGroup"].contains(role) {
            audit?.focusEvents.append(["before":role,"deckFocus":true])
            return true
        }
        for button in [rig.play[side],rig.play[1-side]] {
            var settable:DarwinBoolean=false
            if AXUIElementIsAttributeSettable(button,"AXFocused" as CFString,&settable) != .success || !settable.boolValue {continue}
            try guardTarget(button)
            if AXUIElementSetAttributeValue(button,"AXFocused" as CFString,kCFBooleanTrue) == .success,
               let now=asElement(axValue(app,"AXFocusedUIElement")),CFEqual(button,now) {
                audit?.focusEvents.append(["before":role,"deckFocus":true])
                note("Deck focus confirmed before arrow")
                return true
            }
        }
        if let table=rig.table,isInLibrary(current),axValue(table,"AXFocused") as? Bool == true {
            var canFocus:DarwinBoolean=false
            if AXUIElementIsAttributeSettable(table,"AXFocused" as CFString,&canFocus) == .success,canFocus.boolValue {
                try guardTarget(table)
                if AXUIElementSetAttributeValue(table,"AXFocused" as CFString,kCFBooleanFalse) == .success,
                   let now=asElement(axValue(app,"AXFocusedUIElement")),!isInLibrary(now),
                   ["AXWindow","AXGroup","AXButton"].contains(axText(now,"AXRole")) {
                    audit?.focusEvents.append(["before":role,"deckFocus":true])
                    note("Library focus released")
                    return true
                }
            }
        }
        audit?.focusEvents.append(["before":role,"deckFocus":false])
        note("Library retained focus")
        return false
    }
    private func blend(from:Int,seconds:Double,rig:DeckControls,maySync:Bool=false,bpm:Double=0,other:Double=0) async throws {
        let to=1-from
        try guardTarget()
        guard let engine=js,remaining>15,ready[from],ready[to] else {throw BridgeIssue("No time left for a safe handoff. Music may continue.")}
        let input:[String:Any]=["style":style,"confirmedSource":playing(from,rig)==true,"confirmedIdle":playing(to,rig)==false]
        guard let route=engine.objectForKeyedSubscript("chooseRoute")?.call(withArguments:[input])?.toString(),
              route=="native" || route=="cut" else {throw BridgeIssue("Expected one playing and one paused deck. No transition sent.")}
        if abs(try level()-Double(from))>0.05 {throw BridgeIssue("The crossfader moved before the handoff. Check djay.")}
        audit?.stage="handoff from deck \(from+1)"
        if route=="cut" {
            status="Cut · stopping deck \(from+1) first"
            try await setPlaying(false,side:from,rig:rig)
            try await releaseSync(from)
            guard playing(from,rig)==false else{throw BridgeIssue("Old deck did not pause. No second start.")}
            try keyPosition(Double(to))
            try await wait(0.22)
            if abs(try level()-Double(to))>0.06 {throw BridgeIssue("Fader failed to switch. Both tracks are paused.")}
            try await setPlaying(true,side:to,rig:rig)
            transitions+=1
            status="Cut \(transitions) · deck \(to+1) playing"
            return
        }
        var synced=false
        let initialTiming:[Any]=[bpm,other,seconds,false,style]
        let proposal=engine.objectForKeyedSubscript("performanceTiming")?.call(withArguments:initialTiming)?.toDictionary()
        if maySync,proposal?["syncEligible"] as? Bool == true,let sync=fxBoard?.item("sync",to),
           let initial=latched("sync",to) {
            if !initial {
                try pressSync(sync)
                ownedSync[to]=sync
                try await wait(0.25)
            }
            synced=latched("sync",to)==true
            guard synced else {
                audit?.feature("sync",to,"failed")
                throw BridgeIssue("SYNC did not confirm. Check the incoming deck.")
            }
            note(initial ? "SYNC was already on" : "SYNC confirmed · state on")
            if !initial {audit?.feature("sync",to,"on")}
        }
        let args:[Any]=[bpm,other,seconds,synced,style]
        guard let timing=engine.objectForKeyedSubscript("performanceTiming")?.call(withArguments:args)?.toDictionary(),
              let length=timing["seconds"] as? Double,let plannedDeadline=timing["deadline"] as? Double,
              let frames=engine.objectForKeyedSubscript("performanceFrames")?.call(withArguments:[length,style])?.toArray() as? [[Double]],
              frames.count>1,frames.allSatisfy({$0.count==6}),remaining>plannedDeadline+8 else {
            throw BridgeIssue("No safe transition window. The current song can keep playing.")
        }
        // The baseline needs to observe djay’s own fade duration even for
        // tracks whose tempo gap would shorten overlap in a normal set.
        let deadline=audit != nil && !extras ? max(9,plannedDeadline) : plannedDeadline
        if extras {try await fill(from:from,rig:rig,bpm:bpm)}
        guard remaining>deadline+8 else {throw BridgeIssue("Time limit near. No arrow sent.")}
        if abs(try level()-Double(from))>0.05 {throw BridgeIssue("Fader changed during the fill.")}
        let samples=clocks[to].compactMap{point -> DeckTime? in
            guard let v=point.read() else{return nil}
            return point.sample(v)
        }
        guard samples.count==clocks[to].count,zip(samples,clocks[to]).allSatisfy({abs($0.seconds-$1.seconds)<0.001}),
              playing(from,rig)==true,playing(to,rig)==false,
              axValue(rig.play[to],"AXElementBusy") as? Bool != true else {
            throw BridgeIssue("The deck state changed before the fade. No arrow sent.")
        }
        var sent=false,landed=false
        do {
            let deckFocus=try leaveLibrary(rig,side:from)
            guard deckFocus || direct else {throw BridgeIssue("Library has focus and the crossfader is read-only. No fade started.")}
            guard !samples.isEmpty else {throw BridgeIssue("The incoming deck has no readable counter.")}
            beginTone()
            try colorMix(frames[0],from:from)
            let arrow=to==1 ? "→" : "←"
            status=(deckFocus ? "Native fade " : "Calibrated fade ")+arrow+" · deck \(from+1) to \(to+1)"
            let current=try level()
            let initial=[from==0 ? current : 1-current]
            guard abs(initial[0])<0.05 else {throw BridgeIssue("Crossfader moved before the fade.")}
            if deckFocus {
                note("One plain \(arrow) · djay starts the next deck")
                try send(to==1 ? .fadeRight : .fadeLeft,owner:rig.play[to])
                startedAt[to]=ContinuousClock.now
            } else {
                audit?.assisted=true
                sent=true
                note("Using the calibrated slider while the library has focus")
                try await setPlaying(true,side:to,rig:rig)
            }
            sent=true
            audit?.paths.append(initial)
            let began=ContinuousClock.now
            var finish:ContinuousClock.Instant?
            var seen=false,triedDrop=false
            var priorTarget=initial[0]
            var stage=0
            while true {
                try await wait(0.072)
                let age=secondsSince(began)
                let playingNow=seeIncoming(to,rig:rig,samples:samples,age:age)
                if playingNow && !seen {
                    seen=true
                    note("Deck \(to+1) playing · counter")
                }
                let x=try level()
                let progress=from==0 ? x : 1-x
                var data:[String:Any]=["age":age,"position":progress,"readable":true,"incoming":playingNow,"deadline":deadline]
                audit?.observe(from,age,progress,playingNow)
                if let finish {data["finishAge"]=secondsSince(finish)}
                let decision=engine.objectForKeyedSubscript("nextFadeAction")?.call(withArguments:[data])?.toString()
                if decision=="abort" || age>deadline+6 {throw BridgeIssue("Fader feedback lost during \(arrow). Check both decks.")}
                if decision=="noPlayback" {throw BridgeIssue("Sent \(arrow) once. No incoming playback signal. Check both decks.")}
                if decision=="stuck" {throw BridgeIssue("The fader did not reach deck \(to+1). Check both decks.")}
                if !deckFocus && playingNow && decision != "landed" {
                    guard abs(progress-priorTarget)<0.055 else {throw BridgeIssue("Slider position changed unexpectedly.")}
                    let index=Int(min(1,age/length)*Double(frames.count-1))
                    let target=frames[index][0]
                    if target>progress+0.012 || target==1 {
                        try position(from==0 ? target : 1-target)
                        priorTarget=target
                    }
                    if age>length+1.2 {throw BridgeIssue("The calibrated slider stalled. Check both decks.")}
                } else if decision=="finish" {
                    note("Finishing \(arrow) · native fade slow or stalled")
                    if direct,progress<0.025 {
                        // Only a calibrated writable slider can take over a
                        // stationary fade. Stop writing if djay moves it.
                        let start=ContinuousClock.now
                        var prior=progress
                        for i in 1...12 {
                            try await ContinuousClock().sleep(until:start.advanced(by:.seconds(Double(i)*0.085)))
                            try guardTarget()
                            let x=try level()
                            let now=from==0 ? x : 1-x
                            if abs(now-prior)>0.065 {break}
                            guard playing(to,rig)==true else{throw BridgeIssue("Incoming playback stopped.")}
                            let frame=frames[(frames.count-1)*i/12]
                            let next=progress+(1-progress)*frame[0]
                            try position(from==0 ? next : 1-next)
                            try colorMix(frame,from:from)
                            audit?.observe(from,secondsSince(began),now,true)
                            prior=next
                        }
                        note("Used calibrated slider after stalled fade")
                    } else {
                        try keyPosition(Double(to))
                    }
                    audit?.assisted=true
                    finish=ContinuousClock.now
                    continue
                }
                let done=decision=="landed"
                if !done && decision != "wait" && !(decision=="finish" && !deckFocus) {throw BridgeIssue("Lost the fade planner. Check both decks.")}
                if playingNow {
                    let fraction=done ? 1.0 : max(0,min(1,progress))
                    let index=Int(fraction*Double(frames.count-1))
                    let frame=frames[index]
                    if stage==0 && fraction>=0.12 {
                        stage=1
                        status="Fader moving \(arrow) · incoming deck playing"
                    }
                    if stage<=1 && fraction>=0.58 {
                        stage=2
                        if activeKnobs["low"] != nil {note("Bass exchange · deck \(from+1) to \(to+1)")}
                    }
                    if (useSections || useCues) && style=="drop" && !triedDrop && !done && fraction>=0.50 && fraction<=0.80 {
                        triedDrop=true
                        try await seekMarker(to,rig:rig)
                    }
                    try colorMix(frame,from:from)
                }
                if done {
                    landed=true
                    note("Fader endpoint confirmed")
                    break
                }
            }
            // The native arrow may leave both transports running. Stop the
            // outgoing deck once, only if it is still positively playing.
            guard playing(to,rig)==true,try await counterIsMoving(to) else{
                throw BridgeIssue("Incoming deck lost its playback signal. Check both decks.")
            }
            guard abs(try level()-Double(to))<0.035 else{throw BridgeIssue("Crossfader left its endpoint.")}
            try await setPlaying(false,side:from,rig:rig)
            try await releaseSync(from)
            guard playing(from,rig)==false,playing(to,rig)==true else {
                throw BridgeIssue("Couldn't confirm the previous deck stopped. Check both decks.")
            }
            restoreTone()
            guard touched.isEmpty else {throw BridgeIssue("Handoff complete. Check EQ and filter positions.")}
            transitions+=1
            status="Handoff \(transitions) · deck \(from+1) paused, deck \(to+1) playing"
        } catch {
            if sent {await recover(from:from,rig:rig,landed:landed)}
            restoreTone()
            throw error
        }
    }
    private func counterIsMoving(_ side:Int) async throws -> Bool {
        guard let clock=provenClock[side],let before=clock.read() else {
            throw BridgeIssue("Lost the previously moving deck counter. No toggle sent.")
        }
        let start=ContinuousClock.now
        repeat {
            try await wait(0.12)
            guard let now=clock.read() else {throw BridgeIssue("Deck counter disappeared.")}
            switch counterProof(before,now,secondsSince(start),true) {
            case "moving":
                motion[side]=clock.sample(now)
                lastTick[side]=ContinuousClock.now
                return true
            case "still": return false
            case "jump": throw BridgeIssue("Deck position jumped during the transport check.")
            default: break
            }
        } while secondsSince(start)<2.4
        throw BridgeIssue("Deck counter did not settle.")
    }
    private func beginTone() {
        activeKnobs=[:]
        guard useTone,style != "cut",let fxBoard else{return}
        for field in ["low","mid","high","filter"] + (extras ? ["channel"] : []) {
            if let pair=fxBoard.pair(field) {activeKnobs[field]=pair}
        }
        let names=activeKnobs.keys.sorted().joined(separator:", ")
        note(names.isEmpty ? "No writable EQ pair · plain fade" : "Tone controls · "+names)
    }
    // Write only identified paired controls, and never boost the user's EQ.
    // Recheck the previous value before overwriting a manual adjustment.
    private func adjust(_ field:String,_ side:Int,_ strength:Double) throws {
        guard let pair=activeKnobs[field] else{return}
        let knob=pair[side],id=field+String(side)
        let next=knob.value(strength)
        let old=touched[id] ?? knob.original
        if abs(next-old)<knob.range*0.025 {return}
        guard identified(knob.element,as:field,side:side),knob.closeTo(old) else {
            throw BridgeIssue("The \(field) knob changed or stopped reporting. Check the mixer.")
        }
        try guardTarget(knob.element)
        guard AXUIElementSetAttributeValue(knob.element,"AXValue" as CFString,NSNumber(value:next)) == .success else {
            throw BridgeIssue("djay refused the \(field) adjustment. Turn off EQ and filter.")
        }
        touched[id]=next
        guard knob.closeTo(next,tolerance:0.022) else {
            audit?.feature(field,side,"failed")
            throw BridgeIssue("The \(field) control did not follow its requested position.")
        }
        if let audit {audit.changes[id,default:0]+=1}
    }
    private func restoreTone() {
        for (field,pair) in activeKnobs {
            for (side,knob) in pair.enumerated() {
                let key=field+String(side)
                guard let value=touched[key] else{continue}
                guard identified(knob.element,as:field,side:side) else{continue}
                if knob.closeTo(knob.original,tolerance:0.008) {
                    touched.removeValue(forKey:key)
                    if let audit {audit.resets[key,default:0]+=1}
                    continue
                }
                guard knob.closeTo(value) else{continue}
                do {
                    try guardTarget(knob.element)
                    if AXUIElementSetAttributeValue(knob.element,"AXValue" as CFString,NSNumber(value:knob.original)) == .success {
                        if knob.closeTo(knob.original,tolerance:0.025) {
                            touched.removeValue(forKey:key)
                            if let audit {audit.resets[key,default:0]+=1}
                        }
                    }
                } catch {return}
            }
        }
        if touched.isEmpty {activeKnobs=[:]}
    }
    private func colorMix(_ frame:[Double],from:Int) throws {
        let to=1-from
        try adjust("low",from,frame[1])
        try adjust("low",to,frame[2])
        try adjust("filter",from,frame[3])
        try adjust("mid",to,frame[4])
        try adjust("high",to,frame[5])
        try adjust("channel",from,min(0.18,frame[1]*0.2))
    }
    private func seeIncoming(_ side:Int,rig:DeckControls,samples:[DeckTime],age:Double) -> Bool {
        if motion[side] != nil {return playing(side,rig)==true}
        for tick in samples {
            guard let now=tick.read(),counterProof(tick.seconds,now,age,false)=="moving" else{continue}
            rememberMotion(side,tick,now)
            return true
        }
        return false
    }
    private func recover(from:Int,rig:DeckControls,landed:Bool) async {
        guard (try? guardTarget()) != nil,let js else{return}
        let to=1-from
        let a=playing(from,rig),b=playing(to,rig)
        let state:[String:Any]=["authorized":true,"expired":remaining<=0,"cancelled":wasStopped,
           "pendingPause":pendingPause != nil,"outgoing":a==true,"incoming":b==true,"landed":landed]
        let choice=js.objectForKeyedSubscript("rescueDecision")?.call(withArguments:[state])?.toString()
        guard choice != "release" else{return}
        let keep=(landed && b==true) || (b==true && a != true) ? to : from
        do {
            try keyPosition(Double(keep))
            note("Recovery · requested deck \(keep+1) only")
            try await wait(0.20)
            if choice=="pauseIncoming" || choice=="pauseOutgoing" {
                let other=1-keep
                if playing(other,rig)==true,pendingPause==nil {
                    try await setPlaying(false,side:other,rig:rig)
                }
            }
        } catch {note("Recovery incomplete · check both decks in djay")}
    }
    // Revalidate the role, name and deck just before each optional action.
    // djay can recycle a pad when a waveform, bank or tools panel changes.
    private func identified(_ button:AXUIElement,as field:String,side:Int) -> Bool {
        guard let rig=currentDecks,let js,let a=try? Attributes(button),let rect=a.rect,
              a.enabled,!a.hidden,!a.busy,!a.controlNames.isEmpty else{return false}
        let item:[String:Any]=["id":0,"role":a.role,"names":a.controlNames,"labels":a.labels,"rect":rect]
        let observation:[String:Any]=["window":rig.bounds,"bar":rig.bar,"nodes":[item]]
        let result=js.objectForKeyedSubscript("performanceMap")?.call(withArguments:[observation])?.toDictionary()
        guard let controls=result?["controls"] as? [String:[Int]],let pair=controls[field],pair.count==2 else{return false}
        return pair[side]==0
    }
    private func latched(_ field:String,_ side:Int) -> Bool? {
        guard let button=fxBoard?.item(field,side),identified(button,as:field,side:side),
              let n=number(button,"AXValue"),n==0 || n==1 else{return nil}
        return n==1
    }
    private func pad(_ field:String,_ side:Int) throws {
        guard let button=fxBoard?.item(field,side),identified(button,as:field,side:side) else {
            throw BridgeIssue("The \(field) button changed. No press.")
        }
        try guardTarget(button)
        guard AXUIElementPerformAction(button,"AXPress" as CFString) == .success else {
            throw BridgeIssue("djay declined \(field). Check the deck.")
        }
    }
    private func releaseSync(_ side:Int) async throws {
        guard let sync=ownedSync[side] else{return}
        guard let item=fxBoard?.item("sync",side),CFEqual(item,sync),let enabled=latched("sync",side) else {
            throw BridgeIssue("Check SYNC on deck \(side+1). Its state is unavailable.")
        }
        if enabled {
            try pressSync(sync)
            try await wait(0.25)
            guard latched("sync",side)==false else {
                throw BridgeIssue("SYNC release unconfirmed on deck \(side+1).")
            }
        }
        ownedSync.removeValue(forKey:side)
        audit?.feature("sync",side,"restored")
    }
    // A section is an explicit waveform target. A cue must advertise recall,
    // since an unassigned pad can persist a new cue to the user's library.
    private func seekMarker(_ side:Int,rig:DeckControls) async throws {
        guard let board=fxBoard,let tick=provenClock[side],tick.scale==nil,
              let before=tick.read(),playing(side,rig)==true else{return}
        let sections=accent=="repeat" ? ["chorus","groove","drop"] : ["drop","build","chorus"]
        let choices=(useSections ? sections : []) + (useCues ? (1...8).map{"recall"+String($0)} : [])
        guard let target=choices.first(where:{ board.item($0,side) != nil }) else {
            note("No unique section or cue recall action on deck \(side+1)")
            return
        }
        let sent=ContinuousClock.now
        try pad(target,side)
        try await wait(0.28)
        guard let now=tick.read() else {throw BridgeIssue("Lost deck time after the section request.")}
        let moved=counterProof(before,now,secondsSince(sent),false)=="jump"
        motion[side]=tick.sample(now);lastTick[side]=ContinuousClock.now
        audit?.feature(target=="build" ? "buildSection" : target,side,moved ? "seek" : "inconclusive")
        note(moved ? "\(target) · playhead moved on deck \(side+1)" : "\(target) · seek unconfirmed")
    }
    private func beatJump(_ action:String,side:Int,bpm:Double) async throws {
        guard let clock=provenClock[side],clock.scale==nil,let before=clock.read(),
              let count=Int(action.filter{$0.isNumber}),direction[side] != 0 else{return}
        let beats=action.hasPrefix("back") ? -count : count
        let sent=ContinuousClock.now
        try pad(action,side)
        try await wait(0.36)
        guard let after=clock.read() else{throw BridgeIssue("Lost deck time after a jump.")}
        let args:[Any]=[before,after,secondsSince(sent),beats,bpm,direction[side]]
        let confirmed=js?.objectForKeyedSubscript("seekDistance")?.call(withArguments:args)?.toBool()==true
        motion[side]=clock.sample(after);lastTick[side]=ContinuousClock.now
        note("\(beats)-beat jump · "+(confirmed ? "counter consistent" : "distance unconfirmed"))
        audit?.feature(action,side,confirmed ? "seek" : "inconclusive")
        guard confirmed else{throw BridgeIssue("Unexpected beat-jump distance. Check the live deck.")}
    }
    private func confirmLatch(_ key:String,_ side:Int,_ desired:Bool) async throws {
        for _ in 0..<6 {
            try await wait(0.07)
            if latched(key,side)==desired {return}
        }
        throw BridgeIssue("Could not confirm \(key) \(desired ? "on" : "off"). Check loops and effects.")
    }
    private func fill(from:Int,rig:DeckControls,bpm:Double) async throws {
        guard extras,style=="drop",let js,let board=fxBoard,remaining>23,(65...200).contains(bpm),
              playing(from,rig)==true else{return}
        let beat=60/bpm
        let elapsed=elapsedTime(from)
        let headroom=trackLength[from]-(elapsed ?? secondsSince(startedAt[from]))
        let sizes=[1,2,4,8,16,32,64].filter {board.item("loop"+String($0),from) != nil}
        let pads=sizes.map{"loop"+String($0)}
        let effects=["echo","delay","reverb"].filter {latched($0,from)==false}
        let free=pads.allSatisfy{latched($0,from)==false} && latched("loop",from) != true
        guard free,["echo","delay","reverb"].allSatisfy({latched($0,from) != true}) else {
            note("Fill skipped · loop or effect already active, or pad state unclear")
            return
        }
        var jumps=[String]()
        if let elapsed,headroom>14 {
            for count in [4,8,16,32,64] {
                let duration=Double(count)*beat
                if duration<headroom-14,board.item("jump"+String(count),from) != nil {jumps.append("jump"+String(count))}
                if duration<elapsed-2,board.item("back"+String(count),from) != nil {jumps.append("back"+String(count))}
            }
        }
        let info:[String:Any]=["enabled":extras,"style":style,"bpm":bpm,"index":transitions,"accent":accent,
            "sizes":sizes,"loopOff":free,"effects":effects,"jumps":jumps,"budget":max(0,min(remaining-21,headroom-14)/beat)]
        guard let actions=js.objectForKeyedSubscript("fillPlan")?.call(withArguments:[info])?.toArray() as? [String],
              let first=actions.first else{note("Fill skipped · no suitable controls or BPM");return}
        if jumps.contains(first) {
            try await beatJump(first,side:from,bpm:bpm)
            return
        }
        let isLoop=pads.contains(first)
        let label=isLoop ? "Loop "+actions.map{$0.filter{$0.isNumber}}.joined(separator:" → ") : first.capitalized
        status=label+" · deck \(from+1)"
        let tempo=board.item("tempo",from)
        let initialTempo=tempo.flatMap{number($0,"AXValue")}
        var sentExit=false
        do {
            let start=ContinuousClock.now
            var beats=0.0
            for key in actions {
                guard latched(key,from)==false else{throw BridgeIssue("Unexpected \(key) state.")}
                pendingPad=key
                try pad(key,from)
                try await confirmLatch(key,from,true)
                if isLoop {
                    guard pads.allSatisfy({latched($0,from)==($0==key)}) else{throw BridgeIssue("Ambiguous loop state.")}
                    if let tempo,let initialTempo,number(tempo,"AXValue") != initialTempo {
                        throw BridgeIssue("Deck tempo changed during the loop.")
                    }
                }
                audit?.feature(key,from,"on")
                note("\(key) · on confirmed")
                beats += max(2,Double(key.filter{$0.isNumber}) ?? 2)
                try await wait(max(0,beats*beat-secondsSince(start)))
            }
            guard let last=pendingPad,latched(last,from)==true else{throw BridgeIssue("Lost the active pad.")}
            sentExit=true
            try pad(last,from)
            try await confirmLatch(last,from,false)
            if isLoop && (!pads.allSatisfy({latched($0,from)==false}) || latched("loop",from)==true) {
                throw BridgeIssue("Loop release unconfirmed.")
            }
            pendingPad=nil
            guard try await counterIsMoving(from) else {throw BridgeIssue("Playhead did not resume after the fill.")}
            for action in actions {audit?.feature(action,from,"restored")}
            if actions==["loop4","loop2","loop1"] {audit?.feature("build",from,"restored")}
            note(label+" · exit confirmed")
        } catch {
            audit?.feature(pendingPad ?? first,from,"failed")
            // If the next size failed to latch, the preceding pad may still be
            // active. Only release one uniquely confirmed pad owned by this fill.
            let active=actions.filter{latched($0,from)==true}
            if !sentExit,active.count==1,let key=active.first,(try? guardTarget()) != nil {
                do {
                    try pad(key,from)
                    try await confirmLatch(key,from,false)
                    pendingPad=nil
                } catch {note("Check \(key) on deck \(from+1)")}
            }
            throw error
        }
    }
    // Compare independent samples over more than a whole second to tolerate
    // whole-second time labels. A static duration cannot prove a running deck.
    private func verifyCounters(live:Int?,rig:DeckControls) async throws {
        let reads=clocks.map{side in side.map{$0.read()}}
        let start=ContinuousClock.now
        try await wait(1.8)
        let elapsed=secondsSince(start)
        var moving=[false,false],still=[false,false]
        for side in 0...1 {
            var deltas=[Double]()
            var observed=[[String:Any]]()
            let previous=provenClock[side]
            var previousStill=false
            for (i,c) in clocks[side].enumerated() {
                guard let a=reads[side][i],let b=c.read() else{continue}
                let d=abs(a-b)
                if d>0.001 && counterProof(a,b,elapsed,false)=="moving" {
                    if !moving[side] || (provenClock[side]?.scale != nil && c.scale==nil) {
                        rememberMotion(side,c.sample(a),b)
                    }
                    moving[side]=true
                }
                if let previous,CFEqual(previous.element,c.element),d<=0.001 {previousStill=true}
                deltas.append(d)
                observed.append(["before":a,"after":b,"index":i,"previouslyMoving":previous.map{CFEqual($0.element,c.element)} ?? false])
            }
            still[side] = !deltas.isEmpty && deltas.allSatisfy{$0<=0.001}
                && (previousStill || (previous==nil && transitions==0 && live != nil))
            meter.decks[side]=moving[side] ? "Advancing" : (still[side] ? "Still" : "Unknown")
            audit?.clockEvidence.append(["deck":side+1,"elapsed":elapsed,"deltas":deltas,"readings":observed,"expectedMoving":live==side])
        }
        if let live {
            guard moving[live],still[1-live] else {
                throw BridgeIssue(moving[1-live] ? "Both counters moved. No further track load." : "Could not prove one advancing deck and one still deck. No further track load.")
            }
            if transitions==0 {audit?.initialMotion=true} else {audit?.verifiedCounters+=1}
            note("Independent counters · only deck \(live+1) moving")
        } else {
            audit?.finalStill=still.allSatisfy{$0}
            audit?.paused=playing(0,rig)==false && playing(1,rig)==false
            guard still.allSatisfy({$0}) else {throw BridgeIssue("Both previously moving counters must settle after the final pause.")}
        }
    }
    private func chooseCurrentSource() throws -> String {
        guard let js,let window else{throw BridgeIssue("No djay window.")}
        try guardTarget()
        let scan=try DeckScanner(window,js)
        defer{details=scan.summary;audit?.buttons=scan.inventory}
        try scan.scan(window)
        guard let name=scan.selectedName() else{throw BridgeIssue("Select one Apple Music playlist in djay first.")}
        return name
    }
    private func marked(_ row:AXUIElement,in table:AXUIElement)->Bool {
        let rows=elements(table,"AXSelectedRows")
        if !rows.isEmpty {return rows.count==1 && CFEqual(rows[0],row)}
        return axValue(row,"AXSelected") as? Bool == true
    }
    private func select(_ row:AXUIElement,in table:AXUIElement) throws {
        if marked(row,in:table){return}
        try guardTarget(row)
        _=AXUIElementPerformAction(row,"AXScrollToVisible" as CFString)
        try guardTarget(table)
        if AXUIElementSetAttributeValue(table,"AXSelectedRows" as CFString,[row] as CFArray) != .success {
            try guardTarget(row)
            guard AXUIElementSetAttributeValue(row,"AXSelected" as CFString,kCFBooleanTrue) == .success else {throw BridgeIssue("djay won’t select this row. Control released.")}
        }
    }
    // Loading a track also requires a verified selection and a focused song table.
    private func loadShortcut(_ side:Int,table:AXUIElement,row:AXUIElement) throws {
        try guardTarget(table)
        _=AXUIElementSetAttributeValue(table,"AXFocused" as CFString,kCFBooleanTrue)
        guard marked(row,in:table),let app,
              let focus=asElement(axValue(app,"AXFocusedUIElement")),
              (CFEqual(focus,table) || CFEqual(focus,row) || axValue(table,"AXFocused") as? Bool==true)
        else {throw BridgeIssue("djay didn't focus the selected song. No load shortcut sent.")}
        try send(side==0 ? .loadLeft : .loadRight,owner:table)
    }
    private func normalized(_ s:String)->String {
        s.precomposedStringWithCanonicalMapping.lowercased().replacingOccurrences(of:"’",with:"'").trimmingCharacters(in:.whitespacesAndNewlines)
    }
    private func confirms(_ title:String,side:Int,rig:DeckControls) throws -> Bool {
        guard let window else{return false}
        let x=rig.bounds[0]+rig.bounds[2]/2
        let bar=rig.bar
        func valid(_ a:Attributes) -> Bool {
            guard !a.hidden,let r=a.rect,r[1]<bar,(r[0]+r[2]/2<x ? 0 : 1)==side,
                  ["AXStaticText","AXTextField","AXGroup","AXButton"].contains(a.role) else {return false}
            return a.labels.contains(where:{normalized($0)==title})
        }
        if let cached=titleNodes[side],let a=try? Attributes(cached),valid(a){return true}
        var budget=1450
        func find(_ element:AXUIElement,_ depth:Int) -> Bool {
            budget-=1
            guard budget>0,depth<22,let a=try? Attributes(element),!a.hidden else {return false}
            if ["AXTable","AXOutline","AXList","AXMenu","AXMenuBar","AXWebArea","AXSheet"].contains(a.role){return false}
            if valid(a) {titleNodes[side]=element;return true}
            if ["AXStaticText","AXSlider","AXImage"].contains(a.role){return false}
            return elements(element,"AXChildren").contains{find($0,depth+1)}
        }
        return find(window,0)
    }
    private func load(_ side:Int,row:AXUIElement,table:AXUIElement,title:String,rig:DeckControls) async throws {
        guard playing(side,rig)==false else {throw BridgeIssue("The target deck isn't paused. Control released.")}
        audit?.stage="load deck \(side+1)"
        if provenClock[side] != nil,try await counterIsMoving(side) {
            throw BridgeIssue("Idle deck counter is advancing. Nothing loaded.")
        }
        ready[side]=false;motion[side]=nil;provenClock[side]=nil;titleNodes[side]=nil
        meter.decks[side]="Loading";direction[side]=0
        try select(row,in:table)
        try await wait(0.2)
        guard marked(row,in:table),cellStrings(row).map(normalized).contains(title),
              playing(side,rig)==false else {throw BridgeIssue("Song selection changed. Nothing loaded.")}
        guard let source=rig.row,let sidebar=rig.playlistList,marked(source,in:sidebar) else {throw BridgeIssue("The source changed. Nothing loaded.")}
        guard let activeSource,let observed=try? inspect(activeSource),
              let observedTable=observed.table,CFEqual(table,observedTable),let sourceRow=observed.row,
              let sourceList=observed.playlistList,marked(sourceRow,in:sourceList),
              DeckControls.playing(observed.play[side])==false else {
            throw BridgeIssue("Cannot reconfirm Apple Music, the playlist and paused target. Nothing loaded.")
        }
        try loadShortcut(side,table:table,row:row)
        for _ in 0..<20 {
            try await wait(0.44)
            if try confirms(title,side:side,rig:rig) {
                try await wait(0.3)
                guard playing(side,rig)==false else {throw BridgeIssue("Set djay → Settings → Decks → Playback to Pause before loading.")}
                audit?.loadDecks.append(side+1)
                audit?.loaded+=1
                ready[side]=true
                meter.decks[side]="Loaded"
                return
            }
        }
        throw BridgeIssue("djay didn't expose the expected title on the target deck. No play command sent for that song.")
    }
    private func readTracks(_ rig:DeckControls,limit:Int) async throws -> [Track] {
        guard let table=rig.table,let playlistRow=rig.row,let sidebar=rig.playlistList else {throw BridgeIssue("No song table.")}
        try guardTarget(table)
        for _ in 0..<16 {
            if axValue(table,"AXElementBusy") as? Bool != true && !elements(table,"AXRows").isEmpty {break}
            try await wait(0.25)
        }
        let schema=ColumnMap(table)
        columns="Readable fields · "+schema.labels.joined(separator:", ")
        guard schema.map["title"] != nil else {throw BridgeIssue("djay didn't expose a labelled Title column. No songs loaded.")}
        let all=elements(table,"AXRows")
        var result=[Track]()
        // Sample across the whole table even for a short set, avoiding an
        // alphabetical bias toward the first songs in a large library.
        let sample=min(limit,all.count)
        for offset in 0..<sample {
            let index=offset*all.count/sample
            let row=all[index]
            if offset.isMultiple(of:5) {
                await Task.yield()
                try guardTarget(table)
                guard marked(playlistRow,in:sidebar) else {throw BridgeIssue("The selected source changed.")}
                if remaining<35 && result.count>5 {break}
            }
            if let track=schema.read(row,table:table,index:index) {result.append(track)}
        }
        try guardTarget(table)
        columns += " · read \(result.count)/\(all.count)"
        return result
    }
    private func ranked(_ tracks:[Track],count:Int) throws -> [Track] {
        let args:[Any]=[tracks.map{$0.metadata},usePreferences ? favorites : [],count,shape,Int.random(in:1...2000000000)]
        guard let js,let result=js.objectForKeyedSubscript("rankSet")?.call(withArguments:args)?.toDictionary(),
              js.exception==nil,let indices=result["order"] as? [Int],Set(indices).count==indices.count,
              indices.allSatisfy({tracks.indices.contains($0)}) else {throw BridgeIssue("No valid set order. Nothing played.")}
        let order=indices.map{tracks[$0]}
        plan=order.map{$0.artist.isEmpty ? $0.title : $0.title+"  ·  "+$0.artist}
        let fit=result["fit"] as? Int ?? 0
        let mode=result["mode"] as? String ?? "flow"
        let label=mode=="arc" ? "Arc by "+(result["energySource"] as? String ?? "tempo") : mode=="lift" ? "Rise" : "Flow"
        feedback="\(label) · \(tracks.count) read · \(order.filter{$0.bpm>0}.count) planned with BPM · \(result["keys"] as? Int ?? 0) with key · \(fit) artist matches in source"
        return order
    }
    private func playlist(_ source:String,rows:[Track],rig:DeckControls) async throws {
        guard let table=rig.table,let playlistRow=rig.row,let sidebar=rig.playlistList,let js else {throw BridgeIssue("No song table.")}
        var rig=rig
        let schema=ColumnMap(table)
        func updated(_ track:Track) -> Track {
            guard let latest=schema.read(track.row,table:table,index:track.index),
                  normalized(latest.title)==normalized(track.title) else {return track}
            return latest
        }
        for side in 0...1 {
            status="Loading deck \(side+1) of 2…"
            let song=rows[side]
            try await load(side,row:song.row,table:table,title:normalized(song.title),rig:rig)
        }
        rig=try inspect(source)
        currentDecks=rig
        try refreshTimes(rig)
        try await wait(1.55)
        try confirmStill()
        guard try confirms(normalized(rows[0].title),side:0,rig:rig),
              try confirms(normalized(rows[1].title),side:1,rig:rig),
              playing(0,rig)==false,playing(1,rig)==false else {
            throw BridgeIssue("Couldn't verify both loaded tracks. Playback hasn't been started.")
        }
        guard remaining>34,marked(playlistRow,in:sidebar) else {throw BridgeIssue("Time too short or source changed. Nothing started.")}
        guard abs(try level())<0.05 else {throw BridgeIssue("Left fader position changed after loading.")}
        audit?.stage="first play"
        _=try leaveLibrary(rig,side:0)
        try await setPlaying(true,side:0,rig:rig)
        try await verifyCounters(live:0,rig:rig)
        var live=0
        for index in 1..<rows.count {
            try guardTarget()
            guard marked(playlistRow,in:sidebar) else {throw BridgeIssue("Playlist changed. Control released.")}
            let upcoming=rows[index], outgoing=rows[index-1]
            guard remaining>33 else {break}
            status=audit==nil ? "Deck \(live+1) · \(outgoing.title)\nNext · \(upcoming.title)" : "Live check · transition \(index) of 2"
            try await wait(1.0)
            if abs(try level()-Double(live))>0.06 {throw BridgeIssue("The live fader changed. Check djay.")}
            guard playing(live,rig)==true,
                  marked(playlistRow,in:sidebar) else {throw BridgeIssue("The live deck or playlist changed.")}
            if index>1 {
                try await load(1-live,row:upcoming.row,table:table,title:normalized(upcoming.title),rig:rig)
                rig=try inspect(source)
                currentDecks=rig
                try refreshTimes(rig)
                let idle=clocks[1-live]
                try await wait(1.55)
                guard !idle.isEmpty,idle.allSatisfy({$0.read()==$0.seconds}) else {
                    throw BridgeIssue("Reused deck did not stay paused after loading. Check Pause on load.")
                }
            }
            // Streamed tracks may only have tempo after loading. Read the
            // two labelled columns again before locking the blend duration.
            try await wait(0.5)
            let a=updated(outgoing),b=updated(upcoming)
            trackLength[live]=a.seconds;trackLength[1-live]=b.seconds
            let context:[String:Any]=["style":preferredStyle,"bpm":a.bpm,"other":b.bpm,"key":a.key,"nextKey":b.key,
                                      "energy":a.energy,"nextEnergy":b.energy,"index":transitions]
            guard let technique=js.objectForKeyedSubscript("technique")?.call(withArguments:[context])?.toDictionary(),
                  let selected=technique["style"] as? String,let bars=technique["bars"] as? Int,
                  let character=technique["accent"] as? String else {throw BridgeIssue("Cannot plan the next transition.")}
            style=selected;accent=character
            meter.technique=style.capitalized
            meter.tempo=[a.bpm,b.bpm].map{$0>0 ? String(format:"%.1f",$0) : "—"}.joined(separator:" → ")
            if extras || useSections || useCues || useSync || useTone {fxBoard=try inspect(source).board}
            if let audit {
                audit.bpmPairs.append([a.bpm,b.bpm])
                let keys=[a.key,b.key].allSatisfy {key in
                    js.objectForKeyedSubscript("musicKey")?.call(withArguments:[key])?.toArray()?.count==2
                }
                audit.keyPairs.append(keys)
            }
            let syncReadable=latched("sync",1-live) != nil
            let maySync=useSync && syncReadable && a.bpm>0 && b.bpm>0 && abs(b.bpm/a.bpm-1)<=0.075
            let args:[Any]=[a.bpm,a.seconds,false,remaining,b.bpm,maySync]
            guard let mix=js.objectForKeyedSubscript("mixWindow")?.call(withArguments:args)?.toDictionary(),
                  let interval=mix["interval"] as? Double,let fade=mix["fade"] as? Double,interval>0 else {break}
            let elapsed=elapsedTime(live) ?? secondsSince(startedAt[live])
            let budget=min(remaining-19,a.seconds>0 ? a.seconds-elapsed-fade-4 : remaining-19)
            guard budget>0 else {break}
            let question:[String:Any]=["bpm":a.bpm,"elapsed":elapsed,"available":budget,"preferred":interval,"bars":bars]
            guard let timing=js.objectForKeyedSubscript("phrasePlan")?.call(withArguments:[question])?.toDictionary(),
                  let delay=timing["delay"] as? Double,let grouping=timing["bars"] as? Int else {break}
            let waitTime=audit==nil ? delay : min(4,budget)
            if audit==nil && grouping>0 {note("Estimated \(grouping)-bar boundary · \(character)")}
            let end=ContinuousClock.now.advanced(by:.seconds(waitTime))
            while ContinuousClock.now<end {
                let left=end.duration(to:.now).components
                let seconds=abs(Double(left.seconds)+Double(left.attoseconds)/1e18)
                meter.countdown=Int(ceil(seconds))
                try await wait(min(0.24,seconds))
                guard playing(live,rig)==true else {throw BridgeIssue("The live track stopped early. Control released.")}
                guard abs(try level()-Double(live))<0.05 else {throw BridgeIssue("Crossfader moved during playback.")}
            }
            meter.countdown=nil
            guard marked(playlistRow,in:sidebar),try confirms(normalized(upcoming.title),side:1-live,rig:rig),
                  try confirms(normalized(outgoing.title),side:live,rig:rig) else {throw BridgeIssue("A deck or the playlist changed. Control released.")}
            guard remaining>max(16,fade+8) else {break}
            try await blend(from:live,seconds:fade,rig:rig,maySync:maySync,bpm:a.bpm,other:b.bpm)
            live=1-live
            try await verifyCounters(live:live,rig:rig)
        }
        if let audit {
            audit.stage="final pause"
            if playing(live,rig)==true {try await setPlaying(false,side:live,rig:rig)}
            try await releaseSync(live)
            try await verifyCounters(live:nil,rig:rig)
            guard audit.paused,transitions==2 else {throw BridgeIssue("The live check did not finish both handoffs. Check the decks.")}
            try keyPosition(0.5)
            try await wait(0.4)
            guard abs(try level()-0.5)<0.05 else {throw BridgeIssue("Both decks paused. Fader center reset unconfirmed.")}
            audit.completed=true
            audit.stage="completed"
            status="Three songs loaded. Two handoffs. Both decks report paused."
            return
        }
        status="\(source) · \(transitions) handoffs. Control released. The last deck may keep playing."
    }
}
