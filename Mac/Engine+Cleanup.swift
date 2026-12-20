import AppKit
import JavaScriptCore

// Restoring djay after a move or a session. Each aspect puts back only the
// controls it changed, in its own tidy (one deck, after a handoff) and
// cleanUp (whole session) hooks, declared in its own file.
extension Engine {
    /// Returns the now silent outgoing deck to neutral after a move.
    func tidy(_ deck: Int) async {
        cancelRamps(on: deck)
        await tidyLoops(deck)
        await tidyKnobs(deck)
        await tidyEQ(deck)
        await tidyFaders(deck)
        await tidyPads(deck)
        await tidyJog(deck)
        await tidyTempo(deck)
    }
    /// Puts back everything Relay changed when a session ends or fails.
    func cleanUp(after failure: Bool) async {
        cancelRamps(on: nil)
        guard let link, (try? link.ensureControl()) != nil else { return }
        await cleanUpEQ()
        await cleanUpLoops()
        await cleanUpKnobs()
        await cleanUpFaders()
        await cleanUpPads()
        await cleanUpJog()
        await cleanUpCrossfader()
        await cleanUpTempo()
        await cleanUpPhrase()
    }
}
