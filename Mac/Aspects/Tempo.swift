import AppKit
import JavaScriptCore

// Tempo, BPM and sync: SYNC on/off and restore, and the glide back to a song's own tempo.
extension Engine {
    // MARK: performance controls (each verified)
    func sync(_ deck: Int) async throws {
        guard let djay else { throw CancellationError() }
        if djay.read(deck).sync { return }
        try djay.press(djay.deckName("Sync", deck))
        try await link!.wait(0.3)
        guard djay.read(deck).sync else { evidence?.feature("sync", deck, "failed"); throw BridgeIssue("SYNC didn't turn on for deck \(deck + 1).") }
        ownedSync.insert(deck)
        evidence?.feature("sync", deck, "on")
    }
    func unsync(_ deck: Int) async throws {
        guard let djay, ownedSync.contains(deck) else { return }
        if djay.read(deck).sync {
            try djay.press(djay.deckName("Sync", deck))
            try await link!.wait(0.3)
        }
        if !djay.read(deck).sync { ownedSync.remove(deck); evidence?.feature("sync", deck, "restored") }
    }

    /// Puts SYNC back the way Relay found it, reading djay after every press.
    /// djay links the decks: pressing SYNC on one makes it follow the other,
    /// which switches on as the leader. Switching the leader off changes
    /// nothing; switching a follower off returns it to its own tempo. So a
    /// paused deck is always restored, and a playing deck only when its tempo
    /// carries no SYNC offset. Returns the playing decks that had to stay synced.
    @discardableResult
    func restoreSync() async -> [Int] {
        guard let djay, let link, let initial = initialSync else { return [] }
        var pressed = 0
        for _ in 0..<4 {
            guard (try? link.ensureControl()) != nil else { return [] }
            let r = [djay.read(0), djay.read(1)]
            let wrong = (0...1).filter { r[$0].sync != initial[$0] }
            // Paused decks first: nobody can hear them change.
            let order = wrong.filter { !r[$0].playing } + wrong.filter { r[$0].playing }
            guard let deck = order.first(where: { silentSyncChange(r[$0]) }) else { break }
            do { try djay.press(djay.deckName("Sync", deck)) } catch { break }
            pressed += 1
            try? await link.wait(0.4)
            if djay.read(deck).sync == initial[deck] {
                ownedSync.remove(deck)
                evidence?.feature("sync", deck, "restored")
            }
        }
        let final = [djay.read(0), djay.read(1)]
        let after = final.map(\.sync)
        let kept = (0...1).filter { after[$0] != initial[$0] && final[$0].playing && !silentSyncChange(final[$0]) }
        evidence?.syncAfter = after
        evidence?.syncKept = kept.map { $0 + 1 }
        if pressed > 0, after == initial { note("SYNC put back as Relay found it") }
        for deck in kept {
            note("Deck \(deck + 1) keeps SYNC: switching it off now would change the playing song's speed")
            evidence?.feature("sync", deck, "kept while playing")
        }
        if let deck = (0...1).first(where: { after[$0] != initial[$0] && !kept.contains($0) }) {
            note("djay didn't put SYNC back on deck \(deck + 1)")
        }
        return kept
    }

    /// Whether switching this deck's SYNC can't be heard.
    func silentSyncChange(_ r: DeckReading) -> Bool {
        guard r.playing else { return true }
        // Switching on would make a playing deck follow the other deck's tempo.
        guard r.sync, let pitch = r.pitch else { return false }
        // Switching off returns it to its own tempo: silent only without an offset.
        return abs(pitch) < 0.0005
    }

    /// Kills or restores one EQ band with djay's kill toggle, read back.
    func glideStep() async {
        guard let d = glideDeck, let djay, let link else { return }
        guard playing(d), !playing(1 - d) else { glideDeck = nil; return }
        guard let pitch = djay.read(d).pitch else { glideDeck = nil; return }
        if abs(pitch) < 0.0005 {
            glideDeck = nil
            note("Deck \(d + 1) is back at its own tempo")
            evidence?.feature("glide", d, "own tempo")
            return
        }
        try? link.press(.tempo(d, up: pitch < 0))
    }
}

/// Tempo aspect state (part 8 adds fields here).
struct TempoState {}

extension Engine {
    /// SYNC off on the now silent outgoing deck (it may have been the leader).
    func tidyTempo(_ deck: Int) async {
        if !playing(deck), let djay, djay.read(deck).sync, initialSync != nil {
            try? djay.press(djay.deckName("Sync", deck))
            try? await link?.wait(0.3)
            ownedSync.remove(deck)
        } else {
            try? await unsync(deck)
        }
    }
    func cleanUpTempo() async {
        for deck in 0...1 where initialSync == nil && !playing(deck) { try? await unsync(deck) }
        if initialSync != nil { await restoreSync() }
    }
    /// Namespaced steps `tempo.*`.
    func performTempo(_ step: MoveStep, _ ctx: StepContext) async throws {
        throw BridgeIssue("Unknown tempo step \(step.action).")
    }
    /// Live feature check (--extras) of this aspect's controls. Runs with both
    /// decks loaded and paused; must leave them paused and restored.
    func extrasTempo(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {}
}
