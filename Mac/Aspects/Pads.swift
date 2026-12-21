import Foundation
import ApplicationServices

enum PadRole: String, Codable {
    case drop, build, hook

    func matches(_ label: String) -> Bool {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: #"\s*#?\d+$"#, with: "", options: .regularExpression)
            .filter { !" -_".contains($0) }
        switch self {
        case .build: return ["build", "buildup", "rise", "riser", "prechorus"].contains(name)
        case .hook: return ["hook", "chorus", "refrain"].contains(name)
        case .drop: return ["drop", "climax"].contains(name)
        }
    }
}

// A usable cue backend must distinguish unknown from positively empty and
// bind the transaction UUID to a *single cue revision*. Replacement or any
// user edit must invalidate it, even when the beat and slot stay the same.
private let missingPadID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

enum PadSlot: Equatable {
    case unknown, empty
    case occupied(beat: Int, revision: UUID)

    func isAt(_ beat: Int) -> Bool {
        if case .occupied(beat, _) = self { return true }
        return false
    }
}

struct PadBank: Equatable {
    let track: UUID                 // stable media identity, never a label or row index
    var beat: Int                   // absolute beat from the mapped first downbeat
    var maskedAndPaused: Bool
    var slots: [PadSlot]            // the complete first bank, slots 1...8 in order

    // Positive per-slot evidence, including support on this stream and page.
    // Hidden pages or a missing capability report never grant permission.
    var removable = Set<Int>()

    var verified: Bool {
        guard track != missingPadID, maskedAndPaused, beat >= 0, slots.count == 8, !slots.contains(.unknown) else { return false }
        var revisions = Set<UUID>()
        for case let .occupied(at, revision) in slots {
            guard revision != missingPadID, at >= 0, revisions.insert(revision).inserted else { return false }
        }
        return true
    }
}

// Each operation must be conditional on the unchanged bank, including its
// track, playhead and mask. A separate read followed by an overwriting key
// cannot satisfy this contract. djay 6.0.2's observed buttons do not qualify.
@MainActor
protocol PadAccess {
    func read(_ deck: Int) -> PadBank?
    func create(_ deck: Int, slot: Int, revision: UUID, ifUnchanged: PadBank) throws
    func recall(_ deck: Int, slot: Int, ifUnchanged: PadBank) throws
    func removeOne(_ deck: Int, slot: Int, ifUnchanged: PadBank) throws
}

/// One atomic write-ahead file per media ID. Only the exact, unchanged
/// revision at its original slot and beat can be recalled or removed.
struct PadJournal {
    let directory: URL
    private struct Receipt: Codable, Equatable {
        let track: UUID
        let role: PadRole
        let beat, slot: Int
        let revision: UUID
        var identity: PadSlot { .occupied(beat: beat, revision: revision) }
    }
    private enum Failure: Error { case invalid, unverified }

    private func file(_ track: UUID) -> URL {
        directory.appendingPathComponent(track.uuidString + ".json")
    }

    private func receipts(for track: UUID) throws -> [Receipt] {
        let url = file(track)
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        let rows = try JSONDecoder().decode([Receipt].self, from: data)
        guard rows.count <= 3, Set(rows.map(\.role)).count == rows.count,
              rows.allSatisfy({ $0.track == track && (1...4).contains($0.slot) && $0.beat >= 0 && $0.beat.isMultiple(of: 4) && $0.revision != missingPadID }),
              Set(rows.map(\.slot)).count == rows.count, Set(rows.map(\.revision)).count == rows.count
        else { throw Failure.invalid }
        return rows
    }

    private func save(_ rows: [Receipt], for track: UUID) throws {
        if rows.isEmpty {
            try FileManager.default.removeItem(at: file(track))
        } else {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(rows).write(to: file(track), options: .atomic)
        }
        guard try receipts(for: track) == rows else { throw Failure.invalid }
    }

    @MainActor
    private func stable(_ deck: Int, _ access: PadAccess) -> PadBank? {
        guard (0...1).contains(deck), let bank = access.read(deck), bank.verified,
              access.read(deck) == bank else { return nil }
        return bank
    }

    /// Caller may recall a known cue before doing a phrase jump. Creation
    /// requires independent confirmation of the exact mapped landing.
    @MainActor
    func prepare(_ deck: Int, _ access: PadAccess, role: PadRole, beat: Int, landed: Bool) throws -> Bool {
        guard let bank = stable(deck, access), beat >= 0, beat.isMultiple(of: 4) else { return false }
        let rows = try receipts(for: bank.track)
        var expected = bank
        if let row = rows.first(where: { $0.role == role && $0.beat == beat }) {
            guard bank.removable.contains(row.slot), bank.slots[row.slot - 1] == row.identity, stable(deck, access) == bank else { return false }
            if bank.beat != beat {
                try access.recall(deck, slot: row.slot, ifUnchanged: bank)
                expected.beat = beat
            }
        } else {
            guard landed, bank.beat == beat, rows.count < 3,
                  !rows.contains(where: { $0.role == role }),
                  !bank.slots.contains(where: { $0.isAt(beat) }),
                  let i = (0..<4).first(where: { bank.slots[$0] == .empty && bank.removable.contains($0 + 1) }),
                  !rows.contains(where: { $0.slot == i + 1 }) else { return false }
            let row = Receipt(track: bank.track, role: role, beat: beat, slot: i + 1, revision: UUID())
            try save(rows + [row], for: bank.track)
            guard stable(deck, access) == bank else { return false }
            try access.create(deck, slot: row.slot, revision: row.revision, ifUnchanged: bank)
            expected.slots[i] = row.identity
        }
        guard stable(deck, access) == expected else { throw Failure.unverified }
        return true
    }

    @MainActor
    func recover(_ deck: Int, _ access: PadAccess) throws -> Int {
        guard let bank = stable(deck, access) else { throw Failure.unverified }
        var rows = try receipts(for: bank.track)
        var removed = 0
        while let row = rows.last {
            guard var now = stable(deck, access), now.track == bank.track else { throw Failure.unverified }
            // A missing or replaced revision retires the receipt without any action.
            if now.slots[row.slot - 1] == row.identity {
                guard now.removable.contains(row.slot) else { throw Failure.unverified }
                try access.removeOne(deck, slot: row.slot, ifUnchanged: now)
                now.slots[row.slot - 1] = .empty
                guard stable(deck, access) == now else { throw Failure.unverified }
                removed += 1
            }
            rows.removeLast()
            try save(rows, for: bank.track)
        }
        return removed
    }
}

struct PadsState {
    // No measured djay control currently implements safe, conditional
    // single-cue deletion. Never infer this access from a planner flag.
    var access: PadAccess?
    var journal = PadJournal(directory: URL.applicationSupportDirectory
        .appendingPathComponent("Relay Decks/PadJournal-v1", isDirectory: true))
    var unconfirmedRoll = Set<Int>()
}

extension DjayControls {
    /// Inventory only. A present button, a blank attribute and a successful
    /// key post each say nothing about cue ownership or even occupancy.
    func padInventory(_ deck: Int) -> [String: Int] {
        var buttons = 0, withValues = 0, deleteActions = 0
        for slot in 1...8 {
            guard let button = element(deckName("Cue \(slot)", deck)), axText(button, "AXRole") == "AXButton" else { break }
            var size = CGSize.zero
            guard let raw = axValue(button, "AXSize"), CFGetTypeID(raw) == AXValueGetTypeID(),
                  AXValueGetValue(raw as! AXValue, .cgSize, &size), size.width > 0, size.height > 0,
                  axValue(button, "AXHidden") as? Bool != true else { break }
            buttons += 1
            if !axText(button, "AXValue").isEmpty { withValues += 1 }
            var actions: CFArray?
            if AXUIElementCopyActionNames(button, &actions) == .success,
               let names = actions as? [String], names.contains("AXDelete") { deleteActions += 1 }
        }
        func active(_ base: String) -> Int {
            guard let state = toggleState(base, deck) else { return -1 }
            return state ? 1 : 0
        }
        return ["buttons": buttons, "withValues": withValues, "deleteActions": deleteActions,
                "rangeReadable": value(deckName("Cuepoint Range", deck))?.isEmpty == false ? 1 : 0,
                "magicActive": active("Magic Cue Points"), "quantized": active("Quantize Cues"),
                "phraseJump": value(deckName("Beat Jump Forward", deck)) == "Phrase" ? 1 : 0]
    }
}

extension Engine {
    private func inspectPads(_ deck: Int) {
        guard let djay else { return }
        let inventory = djay.padInventory(deck)
        evidence?.extra["padDeck\(deck + 1)"] = inventory
        caps["tempCues"] = false
        if padsState.access == nil {
            evidence?.feature("hotCue", deck, "unavailable · no verified cue identity and single-cue removal")
        }
    }

    private func padMasked(_ deck: Int, _ reading: DeckReading) -> Bool {
        reading.playKnown && !reading.playing && !reading.loopOn && reading.loopBeats != nil &&
            djay?.toggleState("Loop", deck) == false && !rampActive(.crossfader) && faderToward(deck) == 0
    }

    /// Run after load and before a deck is repurposed. A playing or audible
    /// last song keeps its receipt until its next masked, paused load.
    func recoverPads(_ deck: Int) async {
        guard (0...1).contains(deck), let djay else { return }
        caps["tempCues"] = false
        guard let access = padsState.access, let link else { return }
        do {
            try link.ensureControl()
            guard padMasked(deck, djay.read(deck)) else {
                evidence?.feature("hotCue", deck, "cleanup deferred · deck not idle and masked")
                return
            }
            let count = try padsState.journal.recover(deck, access)
            if count > 0 { evidence?.feature("hotCue", deck, "removed \(count) verified temporary cues") }
        } catch {
            evidence?.feature("hotCue", deck, "cleanup deferred · journal or readback uncertain")
        }
    }

    func tidyPads(_ deck: Int) async { await recoverPads(deck) }
    func cleanUpPads() async { for d in 0...1 { await recoverPads(d) } }

    private func atPadEntry(_ deck: Int, _ index: Int, _ r: DeckReading) -> Bool {
        guard maps[deck].indices.contains(index), r.elapsed != nil, r.sectionBars == maps[deck][index].bars,
              r.section == maps[deck][index].name, maps[deck][index].bars > 0 else { return false }
        return locate(deck, r) == index
    }

    /// A beat-one cut has no spare second for the display clock to change.
    /// Recheck the actual parked drop, even if an earlier cue check passed.
    func verifiedDropEntry(_ deck: Int, entry: Int) -> Bool {
        guard let r = djay?.read(deck), padMasked(deck, r), PadRole.drop.matches(r.section),
              (r.volume ?? 0) > 0, (r.remaining ?? 0) > 0 else { return false }
        return atPadEntry(deck, entry, r)
    }

    // A consistency check for ordinary transport only. These fields never
    // establish cue identity or authorize any cue operation.
    private func samePadSource(_ a: DeckReading, _ b: DeckReading) -> Bool {
        guard let track = StructureState.Track(a) else { return false }
        return track == StructureState.Track(b)
    }

    // The section mapper already seeks to the incoming entry. If it parked
    // one section early, use only a single, preflighted Phrase jump. A
    // second key on a slow label redraw could skip the intended drop.
    private func padJump(_ deck: Int, from before: DeckReading, entry: Int?, budget: Double,
                         onSent: () -> Void = {}) async throws {
        guard let djay, let link else { throw CancellationError() }
        let sent = ContinuousClock.now
        let current = djay.read(deck)
        let trim = before.section.lowercased() == "trim"
        guard let start = before.elapsed, let bpm = before.bpm, let bars = before.sectionBars,
              (bars > 0 || trim), samePadSource(before, current), current.elapsed == start,
              current.section == before.section, current.sectionBars == before.sectionBars,
              djay.value(djay.deckName("Beat Jump Forward", deck)) == "Phrase",
              padMasked(deck, current), budget - seconds(since: sent) > 0.45 else { throw BridgeIssue("Pad jump requires an idle, masked deck in Phrase mode.") }
        try link.press(.beatJump(deck, forward: true))
        onSent()
        let expected = Double(bars) * 240 / bpm
        var previous: DeckReading?
        while seconds(since: sent) < budget - 0.10 {
            try await link.wait(0.045)
            try automationTick()
            let r = djay.read(deck)
            guard padMasked(deck, r), samePadSource(before, r) else { throw BridgeIssue("Lost the silent deck during a pad jump.") }
            guard let clock = r.elapsed, clock > start, (r.remaining ?? 0) > 0,
                  !r.section.isEmpty, r.section.lowercased() != "trim", (r.sectionBars ?? 0) > 0,
                  trim ? clock <= 6 : abs(clock - start - expected) <= max(1.5, expected * 0.025),
                  entry.map({ atPadEntry(deck, $0, r) }) ?? true else { previous = nil; continue }
            if let previous, previous.elapsed == r.elapsed, previous.section == r.section, previous.sectionBars == r.sectionBars {
                evidence?.feature("padJump", deck, "phrase landing verified")
                return
            }
            previous = r
        }
        throw BridgeIssue("Couldn’t verify the pad jump. No second jump was sent.")
    }

    private func preparePad(_ step: MoveStep, _ ctx: StepContext) async throws {
        guard let djay, let link else { throw CancellationError() }
        let d = ctx.deck, began = ContinuousClock.now
        guard d == ctx.to, step.deck == "in", step.beat <= -4, step.beat.truncatingRemainder(dividingBy: 4) == 0,
              let role = PadRole(rawValue: step.strings["role"] ?? "") else { throw BridgeIssue("Invalid pad preparation.") }
        let required = step.options["required"] == 1
        func skip(_ reason: String) throws {
            evidence?.feature("pad", d, "skipped · " + reason)
            if required { throw BridgeIssue("Couldn’t confirm the incoming cue drop. Play withheld.") }
        }
        if required && (role != .drop || caps["quantize"] != true) {
            return try skip("quantized drop unavailable")
        }
        let r = djay.read(d)
        let index: Int?
        if let raw = step.options["entry"] { index = Int(exactly: raw) } else { index = locate(d, r) }
        guard padMasked(d, r), let track = StructureState.Track(r), structureState.loaded[d] == track,
              let i = index, maps[d].indices.contains(i), role.matches(maps[d][i].name),
              let first = startBar(d, i), let beat = Int(exactly: first * 4), beat >= 0,
              beat.isMultiple(of: 32) else {
            return try skip("masked phrase entry not verified")
        }
        func room() -> Double { min(1.5, (ctx.holdLimit ?? 1.5) - seconds(since: began)) }
        // A hidden button causes a full AX rescan. Inventory belongs in extras.
        if padsState.access == nil { caps["tempCues"] = false }
        var landed = atPadEntry(d, i, r)
        if let access = padsState.access, room() > 0.6 {
            try link.ensureControl()
            do {
                if try padsState.journal.prepare(d, access, role: role, beat: beat, landed: landed) {
                    let after = djay.read(d)
                    guard samePadSource(r, after), padMasked(d, after), atPadEntry(d, i, after) else { throw BridgeIssue("Unconfirmed pad entry.") }
                    caps["tempCues"] = true
                    evidence?.feature("hotCue", d, "verified \(role.rawValue)")
                    return
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try link.ensureControl()
                caps["tempCues"] = false
                evidence?.feature("hotCue", d, "unverified transaction · receipt retained if written")
                let after = djay.read(d)
                guard samePadSource(r, after), padMasked(d, after), atPadEntry(d, i, after) else { throw BridgeIssue("Couldn’t verify the incoming pad position.") }
                landed = true
            }
            evidence?.feature("hotCue", d, "skipped · no safe cue transaction")
        }
        if landed {
            evidence?.feature("pad", d, "mapped \(role.rawValue) entry verified")
        } else if i > 0, atPadEntry(d, i - 1, r),
                  djay.value(djay.deckName("Beat Jump Forward", d)) == "Phrase", room() >= 0.6 {
            try await padJump(d, from: r, entry: i, budget: room())
        } else {
            try skip("no verified single phrase jump")
        }
    }

    private func padFill(_ step: MoveStep, _ ctx: StepContext) async throws {
        guard let djay, let link else { throw CancellationError() }
        let d = ctx.deck, began = ContinuousClock.now
        let juggle = step.action == "pad.juggle"
        let size = juggle ? 3 : 4
        let beats = juggle ? 1.0 : 0.75
        guard ["in", "out"].contains(step.deck), step.beat < 0,
              (step.beat + 1).truncatingRemainder(dividingBy: 32) == 0,
              ctx.beat.isFinite, ctx.beat > 0, step.options["size"] == Double(size), step.options["beats"] == beats
        else { throw BridgeIssue("Invalid pad fill.") }
        guard options.loops, caps["rolls"] == true, !padsState.unconfirmedRoll.contains(d) else {
            evidence?.feature("padRoll", d, "skipped · rolls disabled")
            return
        }
        let before = djay.read(d)
        guard before.playKnown, before.playing, !before.loopOn, before.loopBeats != nil,
              !ownedLoop.contains(d), djay.toggleState("Loop", d) == false else {
            evidence?.feature("padRoll", d, "skipped · deck unavailable")
            return
        }
        let room = min(ctx.holdLimit ?? ctx.beat, ctx.beat) - seconds(since: began) - 0.04
        let duration = min(beats * ctx.beat, room)
        guard duration > 0.08 else {
            evidence?.feature("padRoll", d, "skipped · no room")
            return
        }
        // The link releases the key even on cancellation. Keep the mixer
        // ticking during the hold, and never toggle a loop to undo a roll.
        let start = ContinuousClock.now
        async let held: Void = roll(d, size: size, seconds: duration)
        var observed = false
        while seconds(since: start) < duration {
            try await link.wait(0.008)
            try automationTick()
            if !observed { observed = djay.toggleState("Loop", d) == true }
        }
        try await held
        let after = djay.read(d)
        guard after.playKnown, after.playing, !after.loopOn, after.loopBeats == before.loopBeats,
              djay.toggleState("Loop", d) == false else {
            throw BridgeIssue("Couldn’t confirm playback and loop release after a pad fill.")
        }
        if !observed { padsState.unconfirmedRoll.insert(d) }
        evidence?.feature("padRoll", d, observed ? "active and released" : "unverified activation · released, further fills disabled")
    }

    func performPads(_ step: MoveStep, _ ctx: StepContext) async throws {
        guard (0...1).contains(ctx.deck) else { throw BridgeIssue("Invalid pad deck.") }
        switch step.action {
        case "pad.prepare": try await preparePad(step, ctx)
        case "pad.stab", "pad.juggle": try await padFill(step, ctx)
        default: throw BridgeIssue("Unknown pad action.")
        }
    }

    /// The round trip is safe only from the beginning. djay's one-second
    /// clock cannot restore an arbitrary playhead with beat precision.
    func extrasPads(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {
        guard let djay, let link else { throw CancellationError() }
        try await attempt("pad availability") {
            for deck in 0...1 {
                inspectPads(deck)
            }
            if padsState.access == nil { note("Temporary cues unavailable · using mapped jumps and short rolls") }
        }
        guard (0...1).allSatisfy({ let r = djay.read($0); return r.playKnown && !r.playing }),
              let d = (0...1).first(where: { padMasked($0, djay.read($0)) }) else {
            evidence?.feature("padJump", 1, "skipped · need two paused decks and one fully masked")
            return
        }
        let before = djay.read(d)
        guard before.elapsed == 0, StructureState.Track(before) != nil, before.sectionBars != nil, !before.section.isEmpty,
              djay.value(djay.deckName("Beat Jump Forward", d)) == "Phrase" else {
            evidence?.feature("padJump", d, "skipped · need Phrase mode at track start")
            return
        }
        try await attempt("pad phrase jump and return") {
            var sent = false, failed = false
            do { try await padJump(d, from: before, entry: nil, budget: 1.5) { sent = true } }
            catch {
                guard sent, !(error is CancellationError) else { throw error }
                failed = true
            }
            try link.ensureControl()
            let now = djay.read(d)
            guard padMasked(d, now), samePadSource(before, now) else {
                throw BridgeIssue("Deck changed during the pad check.")
            }
            try djay.menu(["Deck \(d + 1)", "Go to Beginning"])
            var seenStart = false
            for _ in 0..<20 {
                try await link.wait(0.05)
                let restored = djay.read(d)
                guard padMasked(d, restored), samePadSource(before, restored) else { throw BridgeIssue("Lost the masked deck during the pad check.") }
                let atStart = restored.elapsed == 0 && restored.section == before.section && restored.sectionBars == before.sectionBars
                if seenStart && atStart {
                    guard !failed else { throw BridgeIssue("Phrase jump unconfirmed. Deck returned to the beginning.") }
                    evidence?.feature("padJump", d, "restored")
                    return
                }
                seenStart = atStart
            }
            throw BridgeIssue("Couldn’t confirm the deck returned to the beginning.")
        }
    }
}
