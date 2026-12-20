import AppKit
import JavaScriptCore

// EQ lows/mids/highs: kills and restores, read back.
extension Engine {
    func eq(_ deck: Int, _ band: Band, _ kill: Bool) async throws {
        guard let djay, let link else { throw CancellationError() }
        let i = Band.allCases.firstIndex(of: band)!
        guard let now = djay.read(deck).eq[i] else { throw BridgeIssue("\(band.rawValue.capitalized) EQ isn't readable.") }
        if kill {
            if now <= 0.01 { return }
            originalEQ[deck][i] = now
            try link.press(.eqKill(deck, band))
            for _ in 0..<10 where (djay.read(deck).eq[i] ?? 1) > 0.01 { try await link.wait(0.03) }
            guard (djay.read(deck).eq[i] ?? 1) <= 0.01 else { evidence?.feature(band.rawValue, deck, "failed"); throw BridgeIssue("\(band.rawValue.capitalized) kill didn't register.") }
            evidence?.feature(band.rawValue, deck, "cut")
        } else {
            guard now <= 0.01 else { return }
            try link.press(.eqKill(deck, band))
            for _ in 0..<10 where (djay.read(deck).eq[i] ?? 0) <= 0.01 { try await link.wait(0.03) }
            let restored = djay.read(deck).eq[i] ?? 0
            guard restored > 0.01 else { evidence?.feature(band.rawValue, deck, "failed"); throw BridgeIssue("\(band.rawValue.capitalized) didn't come back.") }
            if let o = originalEQ[deck][i], abs(o - restored) > 0.02 { note("\(band.rawValue.capitalized) EQ returned to \(Int(restored * 100))%") }
            originalEQ[deck][i] = nil
            evidence?.feature(band.rawValue, deck, "restored")
        }
    }

    /// Moves a deck's filter in 5 % steps (up = high-pass), read back.
}

/// EQ aspect state (part 3 adds fields here).
struct EQState {}

extension Engine {
    /// Restores this deck's EQ bands that Relay killed or moved.
    func tidyEQ(_ deck: Int) async {
        for band in Band.allCases where originalEQ[deck][Band.allCases.firstIndex(of: band)!] != nil { try? await eq(deck, band, false) }
    }
    func cleanUpEQ() async { for deck in 0...1 { await tidyEQ(deck) } }
    /// Namespaced steps `eq.*` (see docs/aspects/CONTRACT.md).
    func performEQ(_ step: MoveStep, _ ctx: StepContext) async throws {
        throw BridgeIssue("Unknown EQ step \(step.action).")
    }
    /// Live feature check (--extras) of this aspect's controls. Runs with both
    /// decks loaded and paused; must leave them paused and restored.
    func extrasEQ(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {}
}
