import CoreGraphics

// djay Pro for Mac, Settings → Keyboard & Mouse → Shortcut set "Default
// (built-in)". Every entry below comes from Algoriddim's published table.
// Events are only ever posted to the verified djay process (see DjayLink).
// Nothing here edits the library, sets cue points or opens PRO tools.
enum Side: Int { case left = 0, middle, right }
enum Band: String, CaseIterable { case low, mid, high }

enum DjayKey: Hashable, CustomStringConvertible {
    case playPause(Int)
    case sync(Int)
    case beatJump(Int, forward: Bool)
    case autoLoop(Int)                 // toggles a loop of the selected length
    case loopHalf(Int)
    case loopDouble(Int)
    case reloopOff(Int)                // "Reloop / Loop off"
    case cue(Int, Int)                 // jump to an existing cue point 1…4
    case startCue(Int)                 // jump to Start CUE
    case eqUp(Int, Band), eqDown(Int, Band), eqKill(Int, Band)
    case fx1(Int), fx2(Int)
    case tempo(Int, up: Bool)
    case keyLock(Int)
    case matchKey(Int)
    case brake(Int)                    // "Brake transition FX"
    case loopRoll(Int, Int)            // size 1…5 = 1/16, 1/8, 1/4, 1/2, 1 beat
    case transition(Side)              // djay's own timed transition
    case crossfade(Side)               // jump to an endpoint or centre
    case crossfadeStep(Side)           // one crossfader step (left/right only)
    case load(Int)                     // load the selected library row
    // Added for the DJ overhaul (menus of djay 6.0.2, see docs/djay-controls.md).
    case setCue(Int, Int)              // Set Cue Point 1…4 at the playhead
    case clearCues(Int)                // Clear Cue Points: EVERY cue of the loaded song (Pads aspect only, guarded)
    case loopIn(Int), loopOut(Int)     // manual loop in / out points
    case instantDouble(Int)            // copy the other deck's song and position onto this deck
    case reverse(Int)                  // play backwards while on

    var description: String {
        switch self {
        case .playPause(let d): return "Deck \(d + 1) play/pause"
        case .sync(let d): return "Deck \(d + 1) sync"
        case .beatJump(let d, let f): return "Deck \(d + 1) beat jump \(f ? "forward" : "back")"
        case .autoLoop(let d): return "Deck \(d + 1) auto loop"
        case .loopHalf(let d): return "Deck \(d + 1) loop ÷2"
        case .loopDouble(let d): return "Deck \(d + 1) loop ×2"
        case .reloopOff(let d): return "Deck \(d + 1) loop off"
        case .cue(let d, let n): return "Deck \(d + 1) cue \(n)"
        case .startCue(let d): return "Deck \(d + 1) start cue"
        case .eqUp(let d, let b): return "Deck \(d + 1) \(b.rawValue) +"
        case .eqDown(let d, let b): return "Deck \(d + 1) \(b.rawValue) −"
        case .eqKill(let d, let b): return "Deck \(d + 1) \(b.rawValue) kill"
        case .fx1(let d): return "Deck \(d + 1) FX 1"
        case .fx2(let d): return "Deck \(d + 1) FX 2"
        case .tempo(let d, let up): return "Deck \(d + 1) tempo \(up ? "+" : "−")"
        case .keyLock(let d): return "Deck \(d + 1) key lock"
        case .matchKey(let d): return "Deck \(d + 1) match key"
        case .brake(let d): return "Deck \(d + 1) brake"
        case .loopRoll(let d, let s): return "Deck \(d + 1) roll \(["1/16", "1/8", "1/4", "1/2", "1"][max(0, min(4, s - 1))])"
        case .transition(let s): return "Transition \(["left", "middle", "right"][s.rawValue])"
        case .crossfade(let s): return "Crossfader \(["left", "centre", "right"][s.rawValue])"
        case .crossfadeStep(let s): return "Crossfader step \(s == .left ? "left" : "right")"
        case .load(let d): return "Load deck \(d + 1)"
        case .setCue(let d, let n): return "Deck \(d + 1) set cue \(n)"
        case .clearCues(let d): return "Deck \(d + 1) clear cue points"
        case .loopIn(let d): return "Deck \(d + 1) loop in"
        case .loopOut(let d): return "Deck \(d + 1) loop out"
        case .instantDouble(let d): return "Deck \(d + 1) instant double"
        case .reverse(let d): return "Deck \(d + 1) reverse"
        }
    }

    // ANSI virtual key codes. djay matches its shortcut table by key.
    private static let digit: [Int: CGKeyCode] = [0: 29, 1: 18, 2: 19, 3: 20, 4: 21, 5: 23, 6: 22, 7: 26, 8: 28, 9: 25]
    private static let letter: [Character: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38,
        "k": 40, "n": 45, "m": 46]
    static let left: CGKeyCode = 123, right: CGKeyCode = 124, up: CGKeyCode = 126

    private static func d(_ n: Int) -> CGKeyCode { digit[n]! }
    private static func l(_ c: Character) -> CGKeyCode { letter[c]! }

    /// Key code and modifiers, or nil for a deck index outside 0…1.
    var chord: (code: CGKeyCode, flags: CGEventFlags)? {
        let ctrl = CGEventFlags.maskControl, opt = CGEventFlags.maskAlternate
        let cmd = CGEventFlags.maskCommand, shift = CGEventFlags.maskShift
        func deck(_ i: Int, _ one: (CGKeyCode, CGEventFlags), _ two: (CGKeyCode, CGEventFlags)) -> (code: CGKeyCode, flags: CGEventFlags)? {
            switch i { case 0: return one; case 1: return two; default: return nil }
        }
        typealias K = DjayKey
        switch self {
        case .playPause(let i): return deck(i, (K.d(1), []), (K.d(0), []))
        case .sync(let i): return deck(i, (K.d(2), []), (K.d(9), []))
        case .beatJump(let i, let f): return deck(i, (K.d(f ? 4 : 3), []), (K.d(f ? 8 : 7), []))
        case .autoLoop(let i): return deck(i, (K.l("a"), []), (K.l("l"), []))
        case .loopHalf(let i): return deck(i, (K.l("s"), opt), (K.l("j"), opt))
        case .loopDouble(let i): return deck(i, (K.l("d"), opt), (K.l("k"), opt))
        case .reloopOff(let i): return deck(i, (K.l("a"), opt), (K.l("l"), opt))
        case .cue(let i, let n):
            guard (1...4).contains(n) else { return nil }
            return deck(i, (K.l(Array("wert")[n - 1]), []), (K.l(Array("oiuy")[n - 1]), []))
        case .startCue(let i): return deck(i, (K.l("q"), []), (K.l("p"), []))
        case .eqUp(let i, let b):
            return deck(i, (K.l(["w", "e", "r"][Band.allCases.firstIndex(of: b)!]), ctrl), (K.l(["u", "i", "o"][Band.allCases.firstIndex(of: b)!]), ctrl))
        case .eqDown(let i, let b):
            return deck(i, (K.l(["s", "d", "f"][Band.allCases.firstIndex(of: b)!]), ctrl), (K.l(["h", "j", "k"][Band.allCases.firstIndex(of: b)!]), ctrl))
        case .eqKill(let i, let b):
            return deck(i, (K.l(["x", "c", "v"][Band.allCases.firstIndex(of: b)!]), ctrl), (K.l(["b", "n", "m"][Band.allCases.firstIndex(of: b)!]), ctrl))
        case .fx1(let i): return deck(i, (K.d(5), []), (K.d(6), []))
        case .fx2(let i): return deck(i, (K.d(5), opt), (K.d(6), opt))
        case .tempo(let i, let up): return deck(i, (K.d(up ? 4 : 3), [ctrl, opt]), (K.d(up ? 8 : 7), [ctrl, opt]))
        case .keyLock(let i): return deck(i, (K.d(5), [ctrl, opt]), (K.d(6), [ctrl, opt]))
        case .matchKey(let i): return deck(i, (K.d(2), shift), (K.d(9), shift))
        case .brake(let i): return deck(i, (K.d(1), [opt, cmd]), (K.d(0), [opt, cmd]))
        case .loopRoll(let i, let s):
            guard (1...5).contains(s) else { return nil }
            return deck(i, (K.d(s), ctrl), (K.d([6, 7, 8, 9, 0][s - 1]), ctrl))
        case .transition(let s):
            switch s {
            case .left: return (K.left, [])
            case .middle: return (K.up, cmd)
            case .right: return (K.right, [])
            }
        case .crossfade(let s):
            let both: CGEventFlags = [shift, cmd]
            switch s {
            case .left: return (K.left, both)
            case .middle: return (K.up, both)
            case .right: return (K.right, both)
            }
        case .crossfadeStep(let s):
            guard s != .middle else { return nil }
            return (s == .left ? K.left : K.right, ctrl)
        case .load(let i): return deck(i, (K.left, cmd), (K.right, cmd))
        case .setCue(let i, let n):
            guard (1...4).contains(n) else { return nil }
            return deck(i, (K.l(Array("wert")[n - 1]), opt), (K.l(Array("oiuy")[n - 1]), opt))
        case .clearCues(let i): return deck(i, (K.l("q"), [opt, shift]), (K.l("p"), [opt, shift]))
        case .loopIn(let i): return deck(i, (K.l("s"), []), (K.l("j"), []))
        case .loopOut(let i): return deck(i, (K.l("d"), []), (K.l("k"), []))
        case .instantDouble(let i): return deck(i, (K.l("d"), [shift, cmd]), (K.l("j"), [shift, cmd]))
        case .reverse(let i): return deck(i, (K.d(1), opt), (K.d(0), opt))
        }
    }

    /// Arrow keys carry the numeric-pad and function flags a real keyboard sets.
    var isArrow: Bool { guard let c = chord?.code else { return false }; return c >= 123 && c <= 126 }
}
