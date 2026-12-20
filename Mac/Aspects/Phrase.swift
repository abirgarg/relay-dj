import AppKit
import JavaScriptCore

// Beats and phrasing: Quantize and the bar grid of each playing deck.
extension Engine {
    // MARK: quantize
    /// Quantize makes djay start decks, loops and rolls exactly on the beat.
    /// Relay switches it on for a performance and puts it back afterwards.
    func quantizeOn() async {
        guard let djay, let link else { return }
        for deck in 0...1 {
            let path = ["Deck \(deck + 1)", "Quantize"]
            guard let on = djay.menuChecked(path) else { continue }
            if initialQuantize[deck] == nil { initialQuantize[deck] = on }
            if !on {
                try? djay.menu(path)
                try? await link.wait(0.15)
                if djay.menuChecked(path) == true { evidence?.feature("quantize", deck, "on") }
            }
        }
    }
    func restoreQuantize() async {
        guard let djay, let link, (try? link.ensureControl()) != nil else { return }
        for deck in 0...1 {
            let path = ["Deck \(deck + 1)", "Quantize"]
            guard let want = initialQuantize[deck], let now = djay.menuChecked(path), now != want else { continue }
            try? djay.menu(path)
            try? await link.wait(0.15)
            if djay.menuChecked(path) == want { evidence?.feature("quantize", deck, "restored") }
        }
        initialQuantize = [nil, nil]
    }

    func barPeriod(_ deck: Int) -> Double { 240 / max(60, decks[deck].tempo ?? decks[deck].bpm ?? 120) }

    /// Starts the bar grid of a deck Relay has just started from the start of
    /// mapped section `index`: that bar line sounded right after the press.
    func anchorGrid(_ deck: Int, at index: Int) {
        guard let pressed = lastPress[deck], let b = startBar(deck, index), playing(deck) else { return }
        grids[deck] = BarGrid(anchor: pressed.advanced(by: .seconds(0.012)), bar: b, period: barPeriod(deck))
    }

    /// Feeds one fast reading of a playing deck's clock and bar countdown to its grid.
    func sampleGrid(_ deck: Int) {
        guard grids[deck] != nil, let djay else { return }
        let clock = djay.value(djay.deckName("Time", deck)) ?? ""
        let count = djay.value(djay.deckName("Current Section", deck)).flatMap { Int($0.replacingOccurrences(of: "−", with: "-")) }.map(abs)
        grids[deck]!.sample(clock: clock, count: count, at: .now)
    }

    /// The section a playing deck is in and the bars left in it: from the bar
    /// grid when Relay has one, otherwise from djay's (once-a-second) labels.
}

/// Beats and phrasing aspect state (part 5 adds fields here).
struct PhraseState {}

extension Engine {
    func cleanUpPhrase() async { await restoreQuantize() }
    /// Namespaced steps `phrase.*`.
    func performPhrase(_ step: MoveStep, _ ctx: StepContext) async throws {
        throw BridgeIssue("Unknown phrase step \(step.action).")
    }
}
