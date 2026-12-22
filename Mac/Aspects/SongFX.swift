import AppKit
import ApplicationServices

// Song FX is separate from Instant FX, Filter Effects and the transition
// shortcuts. A slot number never identifies an effect or its entitlement.
private enum SongEffect: String, CaseIterable {
    case gate, echo, reverb
    var cap: String { "songFX" + rawValue.capitalized }
    var rate: Double? { self == .gate ? 0.5 : self == .echo ? 1 : nil }
    var limit: Double { self == .gate ? 0.35 : self == .echo ? 0.25 : 0.30 }
}

private let fxParameters: [SongFXParameter] = [.wetDry, .parameter]
private func sameFX(_ x: Double, _ y: Double) -> Bool { abs(x - y) < 0.000001 }

private func fxVisible(_ e: AXUIElement) -> Bool {
    guard let raw = axValue(e, "AXSize"), CFGetTypeID(raw) == AXValueGetTypeID() else { return false }
    var size = CGSize.zero
    return AXValueGetValue(raw as! AXValue, .cgSize, &size) && size.width > 0 && size.height > 0 &&
        axValue(e, "AXHidden") as? Bool != true
}

private func fxLocked(_ e: AXUIElement) -> Bool {
    let words = ["AXTitle", "AXDescription", "AXHelp", "AXValue", "AXValueDescription", "AXIdentifier"]
        .map { axText(e, $0) }.joined(separator: " ").lowercased()
    return words.range(of: #"\bpro\b|premium|lock|paid|not free|subscription|subscribe|purchase|upgrade|trial|unavailable|disabled|restricted|sampler|neural\s*mix|looper|presets|hardware pads|crossfader fx|🔒"#,
                       options: .regularExpression) != nil
}

private func fxSwitch(_ e: AXUIElement) -> Bool? {
    let selected = axValue(e, "AXSelected") as? Bool
    let value: Bool
    switch axText(e, "AXValue").lowercased() {
    case "1", "active", "on": value = true
    case "0", "inactive", "off": value = false
    case "": return selected
    default: return nil
    }
    return selected == nil || selected == value ? value : nil
}

private func fxActions(_ e: AXUIElement, _ required: String...) -> Bool {
    var list: CFArray?
    guard AXUIElementCopyActionNames(e, &list) == .success, let names = list as? [String] else { return false }
    return required.allSatisfy { names.contains($0) }
}

private enum FXView: String { case tab, bar }
private struct FXPanel {
    let deck: Int
    let view: FXView
    let selector: AXUIElement
    // For the toolbar, pressing the same toggle again hides the bar.
    let prior: AXUIElement?
    let wasOpen: Bool
    var otherToggles: [AXUIElement] = []

    func shows(_ open: Bool) -> Bool {
        guard fxSwitch(selector) == open, fxVisible(selector), !fxLocked(selector) else { return false }
        if view == .tab {
            guard axText(selector, "AXDescription") == "FX, Deck \(deck + 1)" else { return false }
            if let prior { return fxVisible(prior) && !fxLocked(prior) && fxSwitch(prior) == !open }
        } else if axText(selector, "AXHelp") != "FX Bar" ||
                    !otherToggles.allSatisfy({ fxSwitch($0) == false }) { return false }
        return true
    }
}

// Diagnostic vocabulary only. Never use a partial label, title or help
// string for targeting. Unknown names may contain library or track data.
private let fxDiagnosticLabels: Set<String> = {
    let fields = ["Assignment", "Enabled", "On", "On/Off", "Effect", "Parameter", "Parameter 1", "Parameter 2",
                  "Wet/Dry", "Dry/Wet", "Wet / Dry", "Dry / Wet", "Mix", "Amount", "Depth", "Intensity",
                  "Beats", "Beat", "Rate", "Time", "Feedback", "Frequency", "Resonance", "Decay", "Size",
                  "Gate", "Echo", "Reverb", "Flanger", "Delay"]
    var names = fields + ["FX", "FX Bar", "Looping", "Loop Roll", "Cue Points", "Instant FX Hold",
                          "Main Instant FX 1", "Main Instant FX 2", "FX 1", "FX 2", "FX 3"]
    for prefix in ["FX", "FX 1", "FX 2", "FX 3"] {
        names += fields.map { prefix + " " + $0 }
    }
    names += ["Crossfader", "Filter", "Gain", "Line volume", "Low EQ", "Mid EQ", "High EQ", "Tempo"]
    return Set(names.flatMap { [$0, $0 + ", Deck 1", $0 + ", Deck 2"] })
}()

private func fxStateName(_ state: Bool?) -> String {
    state.map { $0 ? "on" : "off" } ?? "unknown"
}

private extension DjayControls {
    // Only the paused feature check walks beyond the existing index. Some
    // sliders have a title or help label and no AXDescription to index.
    func fxInventory(timeLeft: () -> Bool) -> [String: Any] {
        var rows = [[String: Any]](), visited = 0, truncated = false
        func visit(_ node: AXUIElement, depth: Int) {
            guard depth < 40, visited < 2200, rows.count < 96, timeLeft() else { truncated = true; return }
            visited += 1
            let role = axText(node, "AXRole")
            guard !["AXTable", "AXOutline", "AXRow", "AXCell", "AXMenu"].contains(role) else { return }
            if ["AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXSlider", "AXStaticText"].contains(role) {
                let label = ["AXDescription", "AXTitle", "AXHelp"].lazy.map { axText(node, $0) }
                    .first { fxDiagnosticLabels.contains($0) }
                if (label != nil || role == "AXSlider"), fxVisible(node) {
                    var row: [String: Any] = ["role": role, "label": label ?? "unrecognized", "locked": fxLocked(node)]
                    if ["AXButton", "AXCheckBox", "AXRadioButton"].contains(role) {
                        row["switch"] = fxStateName(fxSwitch(node))
                    }
                    rows.append(row)
                }
            }
            for child in elements(node, "AXChildren") {
                if truncated { break }
                visit(child, depth: depth + 1)
            }
        }
        visit(link.window, depth: 0)
        return ["controls": rows, "truncated": truncated]
    }

    func fxUnique(_ base: String, _ deck: Int) -> AXUIElement? {
        let name = deckName(base, deck)
        let matches = (indexedElements()[name] ?? []).filter(fxVisible)
        guard matches.count == 1, let e = matches.first, axText(e, "AXDescription") == name else { return nil }
        return e
    }

    func fxPanel(_ view: FXView, _ deck: Int) -> FXPanel? {
        switch view {
        case .tab:
            guard let tab = fxUnique("FX", deck), axText(tab, "AXRole") == "AXButton",
                  !fxLocked(tab), fxActions(tab, "AXPress"), let open = fxSwitch(tab) else { return nil }
            // Never infer selection from adjacent pads. Pop-ups can open a
            // menu instead of restoring a view, so only accept direct buttons.
            let previous = ["Looping", "Loop Roll", "Cue Points"].compactMap { fxUnique($0, deck) }
                .filter { fxSwitch($0) == true }
            guard previous.count == (open ? 0 : 1) else { return nil }
            if let prior = previous.first {
                guard axValue(prior, "AXSelected") as? Bool == true,
                      axText(prior, "AXRole") == "AXButton", fxActions(prior, "AXPress"), !fxLocked(prior) else { return nil }
            }
            return FXPanel(deck: deck, view: view, selector: tab, prior: previous.first, wasOpen: open)
        case .bar:
            // The observed toolbar group has four toggles. Do not displace
            // any other open view (some of them cannot safely be restored).
            let roots = elements(link.window, "AXChildren")
            let toolbars = (roots + roots.filter { axText($0, "AXRole") == "AXGroup" }
                .flatMap { elements($0, "AXChildren") }).filter { axText($0, "AXRole") == "AXToolbar" }
            let groups = toolbars.flatMap { elements($0, "AXChildren") }.map { elements($0, "AXChildren") }
                .filter { $0.contains { axText($0, "AXHelp") == "FX Bar" } }
            guard groups.count == 1, let items = groups.first, items.count == 4,
                  items.allSatisfy({ axText($0, "AXRole") == "AXCheckBox" && axText($0, "AXSubrole") == "AXToggle" }),
                  let bar = items.first(where: { axText($0, "AXHelp") == "FX Bar" }),
                  items.filter({ !CFEqual($0, bar) }).allSatisfy({ axText($0, "AXHelp") != "FX Bar" && fxSwitch($0) == false }),
                  fxVisible(bar), !fxLocked(bar), fxActions(bar, "AXPress"), let open = fxSwitch(bar) else { return nil }
            return FXPanel(deck: deck, view: view, selector: bar, prior: nil, wasOpen: open,
                           otherToggles: items.filter { !CFEqual($0, bar) })
        }
    }
}

private struct FXPosition: Equatable {
    var wetDry: Double
    var parameter: Double
    var rate: Double?
    subscript(_ p: SongFXParameter) -> Double { p == .wetDry ? wetDry : parameter }
}

// Bind by exact slot + deck descriptions, not coordinates, enumeration
// order, a shared "Wet/Dry", the track title, or an unqualified FX name.
private struct FXSlot {
    let deck: Int
    let number: Int
    let effect: SongEffect
    let assignment: AXUIElement
    let enabled: AXUIElement
    let wetDry: AXUIElement
    let parameter: AXUIElement
    let beats: AXUIElement?
    let freeOnMenu: Bool

    func lane(_ p: SongFXParameter) -> Lane { .songFX(deck, number, p) }
    func slider(_ p: SongFXParameter) -> AXUIElement { p == .wetDry ? wetDry : parameter }
    func label(_ field: String) -> String { "FX \(number) \(field), Deck \(deck + 1)" }
    func matches(_ e: AXUIElement, _ field: String) -> Bool {
        axText(e, "AXDescription") == label(field) && fxVisible(e) && !fxLocked(e)
    }
    func reading(_ p: SongFXParameter) -> Double? {
        let node = slider(p)
        guard matches(node, p == .wetDry ? "Wet/Dry" : "Parameter"),
              let v = Parse.percent(axText(node, "AXValue")), (0...1).contains(v) else { return nil }
        return v
    }
    func position() -> FXPosition? {
        guard let wet = reading(.wetDry), let param = reading(.parameter) else { return nil }
        var rate: Double?
        if let beats {
            guard matches(beats, "Beats"), let r = Parse.beats(axText(beats, "AXValue")),
                  [0.125, 0.25, 0.5, 1, 2, 4, 8].contains(r) else { return nil }
            rate = r
        }
        return FXPosition(wetDry: wet, parameter: param, rate: rate)
    }

    @MainActor
    func assigned(in djay: DjayControls, confirmMenu: Bool) -> Bool {
        let title = effect.rawValue.capitalized
        guard matches(assignment, "Assignment"), matches(enabled, "Enabled") else { return false }
        let value = axText(assignment, "AXValue")
        guard value == title || value == title + " (Free)" else { return false }
        let path = ["Deck \(deck + 1)", "FX", "FX \(number) Assignment", title]
        if freeOnMenu || confirmMenu {
            guard let leaf = djay.menuNode(path), !fxLocked(leaf), djay.menuChecked(path) == true else { return false }
            if freeOnMenu { return axText(leaf, "AXHelp") == "Free" }
        }
        return value == title + " (Free)" || axText(assignment, "AXHelp") == "Free"
    }

    @MainActor
    func status(in djay: DjayControls) -> Bool? {
        guard assigned(in: djay, confirmMenu: true), let on = fxSwitch(enabled),
              djay.menuChecked(["Deck \(deck + 1)", "FX", "FX \(number) Enabled"]) == on else { return nil }
        return on
    }
}

private struct FXCandidate {
    let view: FXView
    let slot: Int
}

// Only one outgoing accent at a time. Keep the snapshot through uncertain
// readback so tidy and failure cleanup can reconcile a delivered action.
private final class FXUse {
    let slot: FXSlot
    let original: FXPosition
    var switchedOn = false
    var skipped = false
    var target = [SongFXParameter: Double]()
    // A queued ramp does not own a slider the operator moved. Match the
    // last verified command before each step, including cleanup.
    var commanded = [SongFXParameter: Double]()
    func owns(_ p: SongFXParameter, reading: Double) -> Bool {
        sameFX(reading, commanded[p] ?? original[p])
    }
    var rateChanged = false
    var probe: (parameter: SongFXParameter, up: Bool, returning: Bool)?
    var measured = Set<SongFXParameter>()
    init(_ slot: FXSlot, _ position: FXPosition) { self.slot = slot; original = position }
}

struct SongFXState {
    var occupied: Bool { use != nil || panel != nil }
    var active: Bool { use?.switchedOn == true }
    fileprivate var discovering = false
    fileprivate var panel: FXPanel?
    fileprivate var use: FXUse?
    fileprivate var candidates = [Int: [SongEffect: FXCandidate]]()
}

extension Engine {
    // MARK: Discovery and calibration

    // Regular sets also discover while parked. Revalidate before every
    // dispatch, including an inverse step or a return to the previous view.
    private func checkSongFXOwnership() throws {
        guard ownsPair(), djay?.sourceIsAppleMusic == true,
              !songFXState.discovering || (0...1).allSatisfy({ djay?.toggleState("Play / Pause", $0) == false }) else {
            flowState.hasControl = false
            throw BridgeIssue("Song FX lost the original decks, source or paused transport. Control released.")
        }
    }

    private func inspectSongFX(_ deck: Int, slot: Int, report: Bool) -> FXSlot? {
        guard let djay, let view = songFXState.panel?.view else { return nil }
        let prefix = "FX \(slot) "
        var info = [String: String]()
        func field(_ name: String, _ key: String) -> AXUIElement? {
            let base = prefix + name
            let node = djay.fxUnique(base, deck)
            if report {
                if let node { info[key] = fxLocked(node) ? "locked" : "identified" }
                else {
                    let nodes = djay.indexedElements()[djay.deckName(base, deck)] ?? []
                    let visible = nodes.filter(fxVisible).count
                    info[key] = nodes.isEmpty ? "missing" : visible == 0 ? "hidden" : "ambiguous (\(visible))"
                }
            }
            return node
        }
        let assignment = field("Assignment", "assignment"), enabled = field("Enabled", "enabled")
        let wet = field("Wet/Dry", "wetDry"), parameter = field("Parameter", "parameter"), beats = field("Beats", "beats")
        if report {
            info["switch"] = fxStateName(enabled.flatMap(fxSwitch))
            if songFXState.discovering, evidence?.kind == "extras" {
                info["menuSwitch"] = fxStateName(djay.menuChecked(["Deck \(deck + 1)", "FX", prefix + "Enabled"]))
            }
        }
        var reason = "skipped · no verified free assignment"
        defer {
            if report {
                info["result"] = reason
                evidence?.extra["songFX.\(deck + 1).\(view.rawValue).\(slot)"] = info
            }
        }
        guard let assignment, ["AXButton", "AXPopUpButton", "AXStaticText"].contains(axText(assignment, "AXRole")),
              !fxLocked(assignment) else { return nil }
        let name = axText(assignment, "AXValue")
        guard let effect = SongEffect.allCases.first(where: {
            name == $0.rawValue.capitalized || name == $0.rawValue.capitalized + " (Free)"
        }) else { return nil }
        info["effect"] = effect.rawValue
        let menuProof = !name.hasSuffix(" (Free)") && axText(assignment, "AXHelp") != "Free"
        reason = "skipped · no checked free menu match"
        let path = ["Deck \(deck + 1)", "FX", "FX \(slot) Assignment", effect.rawValue.capitalized]
        guard let leaf = djay.menuNode(path), !fxLocked(leaf), djay.menuChecked(path) == true,
              !menuProof || axText(leaf, "AXHelp") == "Free" else { return nil }
        info["assignment"] = "free · checked"
        reason = "skipped · incomplete controls"
        guard let enabled, ["AXButton", "AXCheckBox"].contains(axText(enabled, "AXRole")), fxActions(enabled, "AXPress"),
              let wet, let parameter, beats != nil || effect.rate == nil,
              [wet, parameter, beats].compactMap({ $0 }).allSatisfy({ axText($0, "AXRole") == "AXSlider" &&
                fxActions($0, "AXIncrement", "AXDecrement") && !fxLocked($0) }) else { return nil }
        let identified = FXSlot(deck: deck, number: slot, effect: effect, assignment: assignment, enabled: enabled,
                                wetDry: wet, parameter: parameter, beats: beats, freeOnMenu: menuProof)
        reason = "skipped · active or unknown state"
        guard identified.status(in: djay) == false else { return nil }
        reason = "skipped · unreadable or off-grid settings"
        guard let pos = identified.position(),
              fxParameters.allSatisfy({ sameFX(pos[$0] * 20, (pos[$0] * 20).rounded()) }) else { return nil }
        info["wetDry"] = "\(pos.wetDry)"
        info["parameter"] = "\(pos.parameter)"
        if let rate = pos.rate { info["beats"] = "\(rate)" }
        reason = "free · off · readable"
        return identified
    }

    private func awaitSongFX(_ verify: () -> Bool) async throws {
        guard let link else { throw CancellationError() }
        let started = ContinuousClock.now
        repeat {
            try await link.wait(0.008)
            if verify() { return }
        } while seconds(since: started) < 0.2
        throw BridgeIssue("Song FX did not confirm the control change.")
    }

    private func openSongFX(_ panel: FXPanel) async throws {
        guard let link, let djay, songFXState.panel == nil, panel.shows(panel.wasOpen) else {
            throw BridgeIssue("The FX view changed before selection.")
        }
        try checkSongFXOwnership()
        songFXState.panel = panel
        if !panel.wasOpen {
            try link.perform(panel.selector, "AXPress")
            try await awaitSongFX { panel.shows(true) }
            djay.rescan()
        }
        evidence?.feature("fxtab.\(panel.view.rawValue)", panel.deck, panel.wasOpen ? "already open" : "opened")
    }

    private func closeSongFX() async throws {
        guard let panel = songFXState.panel else { return }
        guard let djay, let link, songFXState.use == nil else { throw BridgeIssue("Song FX still owns a slot.") }
        try checkSongFXOwnership()
        if !panel.wasOpen && !panel.shows(false) {
            let back = panel.prior ?? panel.selector
            let allowed = ["Looping", "Loop Roll", "Cue Points"].map { djay.deckName($0, panel.deck) }
            guard panel.shows(true), fxVisible(back), !fxLocked(back),
                  panel.view == .bar || allowed.contains(axText(back, "AXDescription")) else {
                throw BridgeIssue("Cannot verify the previous FX view.")
            }
            try link.perform(back, "AXPress")
            try await awaitSongFX { panel.shows(false) }
            djay.rescan()
        }
        guard panel.shows(panel.wasOpen) else { throw BridgeIssue("FX view restoration failed.") }
        evidence?.feature("fxtab.\(panel.view.rawValue)", panel.deck, "prior view confirmed")
        songFXState.panel = nil
    }

    // Each slider is measured independently while disabled on the actual
    // source. One inward step avoids clipping. Reverse exactly that step
    // before accepting the measurement, even for unexpected increments.
    private func calibrateSongFX(_ use: FXUse, timeLeft: () -> Bool) async throws -> Bool {
        guard let djay, let link else { throw CancellationError() }
        let slot = use.slot
        for p in fxParameters {
            try requirePausedDecks()
            guard djay.sourceIsAppleMusic, songFXState.panel?.shows(true) == true,
                  slot.status(in: djay) == false, slot.position() == use.original else {
                throw BridgeIssue("Song FX changed before calibration.")
            }
            let start = use.original[p], up = start <= 0.5
            let slider = slot.slider(p)
            try checkSongFXOwnership()
            guard timeLeft() else { return false }
            use.probe = (p, up, false)
            try link.perform(slider, up ? "AXIncrement" : "AXDecrement")
            try await awaitSongFX { slot.reading(p).map { $0 != start } == true }
            guard let after = slot.reading(p), slot.status(in: djay) == false else {
                throw BridgeIssue("Lost the Song FX slider after the first step.")
            }
            let delta = (after - start) * (up ? 1 : -1)
            try await reverseSongFXProbe(use)
            let key = "songFX.\(slot.deck + 1).\(slot.number).\(slot.effect.rawValue).\(p.rawValue)"
            evidence?.extra[key] = ["before": start, "after": after, "step": delta, "restored": start]
            guard sameFX(delta, 0.05) else {
                evidence?.feature("fxtab.\(p.rawValue)", slot.deck, "skipped · unexpected increment")
                return false
            }
            use.measured.insert(p)
            automation.quantum[slot.lane(p).kind] = delta
        }
        return true
    }

    // An uncertain dispatch is never replayed. A changed reading permits
    // just one inverse step while the original free slot remains disabled.
    private func reverseSongFXProbe(_ use: FXUse) async throws {
        guard let probe = use.probe else { return }
        let slot = use.slot
        try requirePausedDecks()
        guard let link, let djay, djay.sourceIsAppleMusic, songFXState.panel?.shows(true) == true,
              slot.status(in: djay) == false,
              let current = slot.reading(probe.parameter) else {
            throw BridgeIssue("Song FX calibration could not verify the original control.")
        }
        let delta = current - use.original[probe.parameter]
        if delta != 0 && !probe.returning {
            guard (delta > 0) == probe.up else { throw BridgeIssue("Unexpected Song FX slider direction.") }
            try checkSongFXOwnership()
            use.probe = (probe.parameter, probe.up, true)
            try link.perform(slot.slider(probe.parameter), probe.up ? "AXDecrement" : "AXIncrement")
        }
        try await awaitSongFX { slot.position() == use.original }
        use.probe = nil
    }

    // Only a single adjacent division may be changed. Never cycle unknown
    // menus or step repeatedly through an unidentified beat scale.
    private func setSongFXRate(_ use: FXUse, restoring: Bool) async throws {
        let slot = use.slot
        guard let goal = restoring ? use.original.rate : slot.effect.rate else { return }
        guard let djay, let link, let beats = slot.beats, slot.status(in: djay) == false,
              songFXState.panel?.shows(true) == true, let now = slot.position()?.rate,
              restoring || now == use.original.rate else { throw BridgeIssue("Cannot verify the FX beat setting.") }
        if now != goal {
            guard restoring ? now == slot.effect.rate : (now == goal * 2 || goal == now * 2) else {
                throw BridgeIssue("The requested FX division is outside the measured range.")
            }
            try checkSongFXOwnership()
            use.rateChanged = true
            try link.perform(beats, goal > now ? "AXIncrement" : "AXDecrement")
            try await awaitSongFX { slot.position()?.rate == goal }
        }
        evidence?.feature("fxtab.\(slot.effect.rawValue).beats", slot.deck, "\(goal)")
        if restoring { use.rateChanged = false }
    }

    func discoverSongFX(budget: Double = 20) async throws {
        guard options.fx, let djay, let link, songFXState.panel == nil, !songFXState.discovering else { return }
        let began = ContinuousClock.now
        let diagnostics = evidence?.kind == "extras"
        let limit = budget.isFinite ? max(0, budget) : 0
        // Reserve time for reversing a probe and rescanning the original
        // panel. Restoration still takes priority over this soft deadline.
        func timeLeft() -> Bool { seconds(since: began) < limit - 0.25 }
        songFXState.candidates.removeAll()
        var finished = false
        songFXState.discovering = true
        defer {
            if songFXState.panel == nil { songFXState.discovering = false }
            if !finished { songFXState.candidates.removeAll() }
            evidence?.extra["songFXDiscoverySeconds"] = seconds(since: began)
            evidence?.extra["songFXDiscoveryBudget"] = limit
            evidence?.extra["songFXCapabilities"] = [songFXCapabilities(0), songFXCapabilities(1)]
        }
        guard timeLeft() else { evidence?.feature("fxtab", 0, "skipped · discovery budget"); return }
        try requirePausedDecks()
        try link.ensureControl()
        guard djay.sourceIsAppleMusic, ownsPair() else {
            for d in 0...1 { evidence?.feature("fxtab", d, "skipped · source or loaded decks unknown") }
            return
        }
        if diagnostics { evidence?.extra["songFXInventory.before"] = djay.fxInventory(timeLeft: timeLeft) }

        // One toolbar opens both decks. Only the two deck-local selectors
        // need separate switches. Never assign a shared slider to a deck.
        for (view, decks) in [(FXView.tab, [0]), (.tab, [1]), (.bar, [0, 1])] {
            let control = "fxtab." + view.rawValue
            let owner = decks[0]
            guard timeLeft() else { evidence?.feature(control, owner, "skipped · discovery budget"); continue }
            guard let panel = djay.fxPanel(view, owner) else {
                let locked = view == .tab && djay.fxUnique("FX", owner).map(fxLocked) == true
                evidence?.feature(control, owner, locked ? "skipped · locked" : "skipped · no reversible selector")
                continue
            }
            try checkSongFXOwnership()
            guard timeLeft() else { evidence?.feature(control, owner, "skipped · discovery budget"); continue }
            do {
                try await openSongFX(panel)
                if diagnostics {
                    try checkSongFXOwnership()
                    let key = view == .bar ? "bar" : "tab.\(owner + 1)"
                    evidence?.extra["songFXInventory." + key] = djay.fxInventory(timeLeft: timeLeft)
                }
                for d in decks where !ownedFX.contains(d) {
                    for index in 1...3 {
                        guard timeLeft() else { evidence?.feature(control, d, "skipped · discovery budget"); break }
                        guard let slot = inspectSongFX(d, slot: index, report: true),
                              songFXState.candidates[d]?[slot.effect] == nil,
                              let pos = slot.position() else { continue }
                        if let goal = slot.effect.rate, let rate = pos.rate,
                           rate != goal && rate != goal * 2 && rate * 2 != goal { continue }
                        guard timeLeft() else { evidence?.feature(control, d, "skipped · discovery budget"); break }
                        let use = FXUse(slot, pos)
                        songFXState.use = use
                        let valid = try await calibrateSongFX(use, timeLeft: timeLeft) && timeLeft()
                        if valid {
                            try checkSongFXOwnership()
                            try await setSongFXRate(use, restoring: false)
                        }
                        try await restoreSongFXSlot()
                        if valid {
                            songFXState.candidates[d, default: [:]][slot.effect] = FXCandidate(view: view, slot: index)
                        }
                    }
                }
            } catch {
                evidence?.feature(control, owner, "failed · control readback")
                try link.ensureControl()
                try checkSongFXOwnership()
                try await restoreSongFXSlot()
            }
            do { try await closeSongFX() }
            catch {
                evidence?.feature(control, owner, "failed · prior view unconfirmed")
                throw error
            }
        }
        try checkSongFXOwnership()
        finished = true
        for d in 0...1 {
            for effect in SongEffect.allCases {
                let candidate = songFXState.candidates[d]?[effect]
                evidence?.feature("fxtab.\(effect.rawValue)", d, candidate.map {
                    "free · \($0.view.rawValue) slot \($0.slot) · 5% steps restored"
                } ?? "skipped · no verified free slot")
            }
        }
    }

    func songFXCapabilities(_ deck: Int) -> [String: Bool] {
        var result = [String: Bool]()
        for effect in SongEffect.allCases {
            result[effect.cap] = options.fx && !ownedFX.contains(deck) && songFXState.panel == nil &&
                songFXState.candidates[deck]?[effect] != nil
        }
        let slots = (songFXState.candidates[deck] ?? [:]).filter { result[$0.key.cap] == true }
        result["songFXTab"] = slots.values.contains { $0.view == .tab }
        result["songFXBar"] = slots.values.contains { $0.view == .bar }
        for i in 1...3 { result["songFXSlot\(i)"] = slots.values.contains { $0.slot == i } }
        result["songFXWetDry"] = !slots.isEmpty
        result["songFXParameter"] = !slots.isEmpty
        result["songFXBeats"] = slots.keys.contains { $0.rate != nil }
        return result
    }

    // MARK: Owned lanes

    func songFXValue(_ deck: Int, slot: Int, parameter: SongFXParameter) -> Double? {
        guard let use = songFXState.use, use.slot.deck == deck, use.slot.number == slot,
              use.measured.contains(parameter) else { return nil }
        return use.slot.reading(parameter)
    }

    func stepSongFX(_ deck: Int, slot: Int, parameter: SongFXParameter, up: Bool) throws {
        guard let djay, let link, let use = songFXState.use, use.slot.deck == deck, use.slot.number == slot,
              use.measured.contains(parameter), let target = use.target[parameter],
              let position = use.slot.position(), position.rate == (use.rateChanged ? use.slot.effect.rate : use.original.rate),
              use.owns(parameter, reading: position[parameter]),
              up ? target > position[parameter] : target < position[parameter],
              use.slot.assigned(in: djay, confirmMenu: false), fxSwitch(use.slot.enabled) == use.switchedOn,
              songFXState.panel?.shows(true) == true else {
            throw BridgeIssue("Song FX lost its verified slot or slider.")
        }
        try checkSongFXOwnership()
        use.commanded[parameter] = position[parameter] + (up ? 0.05 : -0.05)
        try link.perform(use.slot.slider(parameter), up ? "AXIncrement" : "AXDecrement")
    }

    private func startSongFXRamp(_ use: FXUse, _ p: SongFXParameter, to: Double, seconds: Double, curve: Curve) throws {
        let lane = use.slot.lane(p)
        guard use.measured.contains(p), let now = laneValue(lane), use.owns(p, reading: now),
              sameFX((to - now) * 20, ((to - now) * 20).rounded()),
              (0...1).contains(to), seconds.isFinite, seconds >= 0 else {
            throw BridgeIssue("Song FX cannot reach that position exactly.")
        }
        use.target[p] = to
        if sameFX(now, to) { automation.ramps[lane] = nil; return }
        ramp(lane, to: to, seconds: seconds, curve: curve)
        guard rampActive(lane) else { throw BridgeIssue("Song FX lane could not start.") }
    }

    private func songFXArrived(_ use: FXUse) -> Bool {
        guard let pos = use.slot.position(), pos.rate == (use.slot.effect.rate ?? use.original.rate) else { return false }
        return fxParameters.allSatisfy { p in
            !rampActive(use.slot.lane(p)) && use.owns(p, reading: pos[p]) && pos[p] == (use.target[p] ?? use.original[p])
        }
    }

    private func prepareSongFX(_ deck: Int, _ effect: SongEffect) async throws -> FXUse? {
        guard let djay, songFXCapabilities(deck)[effect.cap] == true, ownsPair(), djay.sourceIsAppleMusic,
              let candidate = songFXState.candidates[deck]?[effect],
              let panel = djay.fxPanel(candidate.view, deck) else { return nil }
        try await openSongFX(panel)
        guard let slot = inspectSongFX(deck, slot: candidate.slot, report: false),
              slot.effect == effect, let pos = slot.position(), djay.sourceIsAppleMusic else {
            try await closeSongFX()
            return nil
        }
        if let goal = effect.rate, let current = pos.rate, ![goal, goal * 2, goal / 2].contains(current) {
            try await closeSongFX()
            return nil
        }
        let use = FXUse(slot, pos)
        use.measured = Set(fxParameters)
        songFXState.use = use
        try await setSongFXRate(use, restoring: false)
        return use
    }

    private func toggleSongFX(_ use: FXUse, on: Bool) async throws {
        let slot = use.slot
        guard let link, let djay, songFXState.panel?.shows(true) == true,
              let actual = slot.status(in: djay), !on || (!actual && !use.switchedOn && songFXArrived(use)),
              on || !actual || use.switchedOn else {
            throw BridgeIssue("Cannot verify the FX assignment or switch.")
        }
        if actual != on {
            try checkSongFXOwnership()
            if on { use.switchedOn = true }
            try link.perform(slot.enabled, "AXPress")
            try await awaitSongFX { fxSwitch(slot.enabled) == on }
        }
        guard slot.status(in: djay) == on else { throw BridgeIssue("Song FX switch readback failed.") }
        use.switchedOn = on
        evidence?.feature("fxtab.\(slot.effect.rawValue)", slot.deck, on ? "on" : "off")
    }

    private func restoreSongFXSlot() async throws {
        guard let use = songFXState.use else { return }
        let slot = use.slot
        guard let djay else { throw CancellationError() }
        for p in fxParameters { automation.ramps[slot.lane(p)] = nil }
        if use.switchedOn { try await toggleSongFX(use, on: false) }
        guard slot.status(in: djay) == false else { throw BridgeIssue("The original FX slot is no longer off.") }
        try await reverseSongFXProbe(use)
        if use.rateChanged { try await setSongFXRate(use, restoring: true) }
        for p in fxParameters where slot.reading(p) != use.original[p] {
            try startSongFXRamp(use, p, to: use.original[p], seconds: 0, curve: .linear)
            try await settle(slot.lane(p), timeout: 2)
        }
        guard slot.status(in: djay) == false, slot.position() == use.original else {
            throw BridgeIssue("Song FX settings did not return to their original positions.")
        }
        evidence?.feature("fxtab.\(slot.effect.rawValue)", slot.deck, "assignment, switch, beat and levels restored")
        songFXState.use = nil
    }

    private func gateCovered(_ deck: Int) -> Bool {
        let incoming = 1 - deck
        guard let djay, (faderToward(incoming) ?? 0) >= 0.4 else { return false }
        let other = djay.read(incoming)
        return other.playKnown && other.playing && (other.remaining ?? 0) > 3 && (other.volume ?? 0) >= 0.5 &&
            (other.gain ?? 0) > 0 && other.eq.contains { ($0 ?? 0) > 0.1 }
    }

    func performSongFX(_ step: MoveStep, _ ctx: StepContext) async throws {
        guard step.deck == "out", ctx.deck == ctx.from, (0...1).contains(ctx.deck),
              let effect = SongEffect(rawValue: step.strings["effect"] ?? ""),
              ["fxtab.prepare", "fxtab.on", "fxtab.ramp", "fxtab.off", "fxtab.restore"].contains(step.action),
              ctx.beat.isFinite, ctx.beat > 0 else { throw BridgeIssue("Invalid Song FX step.") }
        let deck = ctx.deck
        if step.action == "fxtab.prepare" {
            guard step.options["rate"] == effect.rate, songFXState.use == nil else {
                throw BridgeIssue("Invalid FX division or overlapping Song FX.")
            }
            guard let use = try await prepareSongFX(deck, effect) else {
                evidence?.feature("fxtab.\(effect.rawValue)", deck, "skipped · current free slot unavailable")
                return
            }
            try startSongFXRamp(use, .wetDry, to: 0.1, seconds: ctx.beat * 3, curve: .sCurve)
            try startSongFXRamp(use, .parameter, to: 0.25, seconds: ctx.beat * 3, curve: .sCurve)
            return
        }
        // An unavailable prepare suppresses its entire envelope.
        guard let use = songFXState.use else { return }
        guard use.slot.effect == effect, use.slot.deck == deck else { throw BridgeIssue("Song FX ownership conflict.") }
        switch step.action {
        case "fxtab.on":
            guard songFXArrived(use), ownsPair(), djay?.sourceIsAppleMusic == true,
                  djay?.toggleState("Play / Pause", deck) == true,
                  !ownedFX.contains(deck), effect != .gate || gateCovered(deck) else {
                use.skipped = true
                evidence?.feature("fxtab.\(effect.rawValue)", deck, "skipped · levels or cover not confirmed")
                return
            }
            try await toggleSongFX(use, on: true)
        case "fxtab.ramp":
            if use.skipped { return }
            guard use.switchedOn, let p = SongFXParameter(rawValue: step.strings["parameter"] ?? ""),
                  let to = step.options["to"], to <= (p == .wetDry ? effect.limit : 0.5),
                  let beats = step.options["beats"], (0.5...16).contains(beats),
                  let curve = Curve(rawValue: step.strings["curve"] ?? "sCurve"),
                  !rampActive(use.slot.lane(p)), let actual = use.slot.reading(p), actual == use.target[p] else {
                throw BridgeIssue("Invalid or unfinished Song FX sweep.")
            }
            try startSongFXRamp(use, p, to: to, seconds: beats * ctx.beat, curve: curve)
        case "fxtab.off":
            if use.switchedOn {
                let dry = songFXArrived(use) && use.slot.reading(.wetDry) == 0
                for p in fxParameters { automation.ramps[use.slot.lane(p)] = nil }
                try await toggleSongFX(use, on: false)
                guard dry else { throw BridgeIssue("Song FX did not reach dry before release.") }
            }
        case "fxtab.restore":
            guard !use.switchedOn else { throw BridgeIssue("Release Song FX before restoring.") }
            // Return disabled controls in parallel. Tidy verifies the exact
            // originals and previous view before the deck can be reused.
            for p in fxParameters {
                try startSongFXRamp(use, p, to: use.original[p], seconds: ctx.beat, curve: .sCurve)
            }
        default: throw BridgeIssue("Unexpected Song FX step.")
        }
    }

    func tidySongFX(_ deck: Int) async {
        guard songFXState.panel?.deck == deck else { return }
        do {
            try await restoreSongFXSlot()
            try await closeSongFX()
        } catch {
            evidence?.feature("fxtab", deck, "failed · restore")
            note("Could not verify FX restoration on deck \(deck + 1).")
        }
    }

    func cleanUpSongFX() async {
        if let deck = songFXState.panel?.deck { await tidySongFX(deck) }
    }

    func extrasSongFX(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {
        let began = ContinuousClock.now
        defer { evidence?.extra["songFXExtrasSeconds"] = seconds(since: began) }
        try await discoverSongFX()
        for deck in 0...1 {
            for effect in SongEffect.allCases {
                let label = "Song FX \(effect.rawValue) on deck \(deck + 1)"
                guard songFXCapabilities(deck)[effect.cap] == true else {
                    evidence?.feature(label, deck, "skipped · absent, locked or no free proof")
                    continue
                }
                try await attempt(label) {
                    try self.requirePausedDecks()
                    guard let use = try await self.prepareSongFX(deck, effect) else {
                        throw BridgeIssue("Song FX changed after discovery.")
                    }
                    try self.requirePausedDecks()
                    try await self.toggleSongFX(use, on: true)
                    for p in fxParameters {
                        try self.requirePausedDecks()
                        let target = use.original[p] <= 0.5 ? use.original[p] + 0.1 : use.original[p] - 0.1
                        try self.startSongFXRamp(use, p, to: (target * 20).rounded() / 20, seconds: 0.3, curve: .sCurve)
                        try await self.settle(use.slot.lane(p), timeout: 2)
                        guard self.songFXArrived(use) else { throw BridgeIssue("Song FX sweep did not arrive.") }
                        self.evidence?.feature("fxtab.\(effect.rawValue).\(p.rawValue)", deck, "two steps confirmed")
                    }
                    try self.requirePausedDecks()
                    try await self.toggleSongFX(use, on: false)
                    try await self.restoreSongFXSlot()
                    try await self.closeSongFX()
                    try self.requirePausedDecks()
                }
                await tidySongFX(deck)
                guard songFXState.panel == nil else { throw BridgeIssue("Cannot confirm the previous FX view.") }
            }
        }
    }
}
