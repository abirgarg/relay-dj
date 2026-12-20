import AppKit
import JavaScriptCore

// Loops: loop lengths, loops on/off, halving, rolls.
extension Engine {
    func loopSize(_ deck: Int, _ beats: Double) async throws {
        guard let djay else { throw CancellationError() }
        if loopLength[deck] == nil { loopLength[deck] = djay.read(deck).loopBeats }
        for _ in 0..<8 {
            guard let now = djay.read(deck).loopBeats else { throw BridgeIssue("Loop length isn't readable.") }
            if abs(now - beats) < 0.001 { return }
            try djay.press(djay.deckName(now > beats ? "Loop Half" : "Loop Double", deck))
            try await link!.wait(0.08)
        }
        throw BridgeIssue("Couldn't set a \(beats)-beat loop.")
    }
    func loopSet(_ deck: Int, beats: Double) async throws {
        guard let djay else { throw CancellationError() }
        try await loopSize(deck, beats)
        if !djay.read(deck).loopOn { try djay.press(djay.deckName("Loop", deck)) }
        try await link!.wait(0.06)
        let tag = "loop" + (beats >= 1 ? String(Int(beats)) : "Half")
        guard djay.read(deck).loopOn else { evidence?.feature(tag, deck, "failed"); throw BridgeIssue("The loop didn't engage.") }
        ownedLoop.insert(deck)
        evidence?.feature(tag, deck, "on")
    }
    func loopHalf(_ deck: Int) async throws {
        guard let djay else { throw CancellationError() }
        let before = djay.read(deck).loopBeats ?? 0
        try djay.press(djay.deckName("Loop Half", deck))
        try await link!.wait(0.06)
        let after = djay.read(deck).loopBeats ?? 0
        guard after > 0, abs(after - before / 2) < 0.001, djay.read(deck).loopOn else {
            evidence?.feature("loopHalf", deck, "failed"); throw BridgeIssue("Loop didn't halve.")
        }
        evidence?.feature("loop" + (after >= 1 ? String(Int(after)) : "Half"), deck, "on")
        refresh()
    }
    func loopOff(_ deck: Int) async throws {
        guard let djay else { throw CancellationError() }
        if djay.read(deck).loopOn { try djay.press(djay.deckName("Loop", deck)) }
        try await link!.wait(0.08)
        guard !djay.read(deck).loopOn else { throw BridgeIssue("The loop didn't release.") }
        ownedLoop.remove(deck)
        evidence?.feature("loopExit", deck, "restored")
    }
    func restoreLoopLength(_ deck: Int) async {
        guard let want = loopLength[deck] else { return }
        try? await loopSize(deck, want)
        loopLength[deck] = nil
    }

    func roll(_ deck: Int, size: Int, seconds: Double) async throws {
        guard let link else { throw CancellationError() }
        try await link.hold(.loopRoll(deck, size), seconds: seconds)
        evidence?.feature("roll", deck, "held")
    }
}

/// Loops aspect state (part 7 adds fields here).
struct LoopsState {}

extension Engine {
    func tidyLoops(_ deck: Int) async {
        if ownedLoop.contains(deck) { try? await loopOff(deck) }
        await restoreLoopLength(deck)
    }
    func cleanUpLoops() async { for deck in 0...1 { await tidyLoops(deck) } }
    /// Namespaced steps `loop.*`.
    func performLoops(_ step: MoveStep, _ ctx: StepContext) async throws {
        throw BridgeIssue("Unknown loop step \(step.action).")
    }
    /// Live feature check (--extras) of this aspect's controls. Runs with both
    /// decks loaded and paused; must leave them paused and restored.
    func extrasLoops(_ attempt: (String, () async throws -> Void) async throws -> Void) async throws {}
}
