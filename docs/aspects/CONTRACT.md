# Relay DJ overhaul: the contract every part follows

Read with `plan_overhaul.md` (goals, checklist) and `docs/djay-controls.md` (what djay exposes).

## 1. Architecture after Phase 0

| Layer | Files | Owner |
|---|---|---|
| Core engine: lifecycle, published UI state, `refresh()`, waiting | `Mac/Engine.swift` | part 1 (app flow) |
| Connect, playlist, loading, set runner | `Mac/Engine+Flow.swift` | part 1 |
| Play / pause / motion proof | `Mac/Engine+Transport.swift` | part 1 |
| The only bridge to djay (guard, keys, AX writes) | `Mac/DjayLink.swift`, `Mac/AX.swift` | part 1 |
| App window, HUD, launch flags | `Mac/RelayDecks.swift`, `Mac/StatusPanel.swift`, `Mac/Info.plist` | part 1 |
| Handoff planning bridge and move runner on the bar grid | `Mac/Engine+Moves.swift`, `Mac/MoveRunner.swift` | part 12 (designer) |
| Set planner, move library, styles, song selection | `Mac/Planner.js` | part 12 |
| Offline Swift simulation of moves | `Tests/StyleRunner.swift` | part 12 |
| Smooth control moves (lanes) | `Mac/Engine+Automation.swift` | lead (ask via your report) |
| Namespace router | `Mac/Engine+Router.swift` | lead (fixed) |
| Restore after move/session | `Mac/Engine+Cleanup.swift` | lead (calls your hooks) |
| Live checks | `Mac/Engine+Checks.swift` | lead (calls your `extras…` hook) |
| Aspect *N* | `Mac/Aspects/<Aspect>.swift`, `Mac/techniques/<aspect>.js`, `Tests/<aspect>.test.js`, `docs/aspects/<aspect>.md` | aspect owner |

**Only edit files you own.** Two shared files accept small, append-only additions when you truly need them. Say so in your report.
- `Mac/Shortcuts.swift`: a new `DjayKey` case.
- `Mac/DjayControls.swift`: a new reading in `DeckReading` / `read()`.

Prefer `extension DjayControls { … }` in your own file: `element(_:)`, `value(_:)`, `title(_:)`, `press(_:)`, `step(_:up:times:)`, `menu(_:)`, `menuChecked(_:)` and `deckName(_:_:)` are all internal.

Everything in `Engine` is internal, not private, so extensions in other files see it. Per-aspect state lives in `struct <Aspect>State` in your own file. `Engine` holds one instance (`padsState`, `eqState`, …), reset at every session start. Add fields freely.

## 2. Transition steps

A move is a list of steps produced by `Planner.js`:

```js
{ beat: -16, do: "eq.swap", deck: "out" | "in" | "mix", arg: <number | string | {…}>, label: "Bass swap", lead: 0.3 }
```

- `beat` is measured in beats from the **key moment** (beat 0): the outgoing song's section boundary where the drop, swap or cut lands. Negative values come before it.
- `deck`: `"out"` = outgoing, `"in"` = incoming, `"mix"` = both or the mixer (the context's `deck` is then the incoming deck).
- `label` (optional) is shown in Relay's step list. Write it for a DJ: "Bass swap", "Echo throw", "Cue drop".
- `lead` (optional) is the send-ahead **in beats**:
  - Quantized actions (play, loops, pad presses with Quantize Cues on) are sent early and land on the beat; default 0.3 beat for play/loopSet.
  - Instant controls default to a 30 ms lead.
  - Return `lead` for anything new that djay quantizes.
- Classic single-word actions (`play`, `slam`, `xfade`, `fade`, `eqKill`, `eqRestore`, `filterStep`, `loopSet`, `loopHalf`, `loopOff`, `roll`, `fxOn`, `fxOff`, `brake`, `sync`, `pause`, `transition`, `cutTo`, `lowKill`, `lowRestore`) still work and keep their meaning.
- **New actions are namespaced** `"<ns>.<verb>"`. `MoveRunner` sends them to `Engine.performExtended`, which routes by namespace:

| Namespace | Handler | Owner |
|---|---|---|
| `xf.*` | `performCrossfader` | part 2 |
| `eq.*` | `performEQ` | part 3 |
| `knob.*`, `fx.*` | `performKnobs` for filters, transition effects and brake | part 4 |
| `fxtab.*` | `performSongFX` for the separate per-deck song FX panel | part 14 |
| `phrase.*` | `performPhrase` | part 5 |
| `struct.*` | `performStructure` | part 6 |
| `loop.*` | `performLoops` | part 7 |
| `tempo.*` | `performTempo` | part 8 |
| `pad.*` | `performPads` | part 9 |
| `jog.*` | `performJog` | part 10 |
| `fader.*`, `key.*` | `performFaders` | part 11 |
| `lane.ramp` | `performLane` (generic smooth move, below) | lead |

**`MoveStep`** (Swift) gives you:
- `action`, `deck`, `beat`;
- `number` (numeric arg), `text` (string arg);
- `options` (numeric fields of an object arg; booleans become 1/0) and `strings` (string fields);
- `customLabel`, `leadBeats`, `namespace`.

**`StepContext`** gives you:
- `from` (outgoing deck) and `to` (incoming deck);
- `deck` (this step's deck);
- `beat` (seconds per beat of the outgoing deck);
- `holdLimit` (seconds until the next step is due; a held control must let go by then).

Rules for a handler:
1. **Verify, don't hope.** Read djay back and throw `BridgeIssue("…")` if the control didn't move. djay's `AXEnabled` is always false: never use it.
2. **Never block longer than the move allows.** Anything continuous is a lane ramp (section 3), which returns at once.
   - Use the existing blocking `fade` only for the legacy blend moves.
   - A held key (`link.hold`) must stop before `ctx.holdLimit`.
3. **Record evidence:** `evidence?.feature("<control>", deck, "<outcome>")`, e.g. `("cue", 1, "set 3")`. Measurements for the report go in `evidence?.extra["<key>"]`. **Never put song titles in logs, evidence or errors.**
4. **Restore what you change:**
   - `tidy<Aspect>(deck)` runs on the now silent outgoing deck after every handoff.
   - `cleanUp<Aspect>()` runs at the end of a set, a check or a failure.
   - Both must leave the user's own settings exactly as Relay found them, so remember originals in your state struct.
5. **Feature check:** implement `extras<Aspect>(attempt)`. It runs with both decks loaded and paused (deck 1 crossfader side). Exercise each new control, read it back, and leave decks paused and restored. Run each item as `try await attempt("label") { … }`.

## 3. Lanes: smooth, non-blocking control moves (`Mac/Engine+Automation.swift`)

```swift
ramp(.eq(deck, .low), to: 0.0, beats: 4, beat: ctx.beat, curve: .sCurve)   // returns immediately
ramp(.crossfader, to: 0.5, seconds: 6, curve: .easeIn)
rampActive(.filter(deck)) / rampsActive
try await settle(.volume(deck), timeout: 4)   // block until it arrives (rarely needed)
cancelRamps(on: deck)                          // or nil for all
try await confirmLane(.gain(deck), at: 0.5)   // final readback with a correction
laneValue(.tempo(deck))                        // current reading
```

**Lanes:**
- `.crossfader` (0 = deck 1 … 1 = deck 2, absolute);
- `.eq(deck, band)` (0.5 neutral, 0 killed);
- `.filter(deck)` (0.5 neutral, > 0.5 high-pass);
- `.volume(deck)` (line volume, 1 = full);
- `.gain(deck)` (0.5 unity);
- `.tempo(deck)` (pitch offset fraction).
- `.songFX(deck, slot, .wetDry)` / `.songFX(deck, slot, .parameter)` are private to `fxtab.*`. Key the increment by deck, slot and parameter, then verify each endpoint. No direct `lane.ramp` entry.

**Curves:** `linear`, `easeIn`, `easeOut`, `sCurve`, `exp`, `log`.

**How it steps:**
- One tick, run every ~8 ms from every wait loop (move runner, ride loop, idle, waitUntil, fades), sends the steps due on every lane.
- The crossfader steps 2 % per key press; tempo 0.1 % per nudge key.
- The paused 21 Dec probe measured 5% steps for line volume, gain, EQ and filter. Measure FX tab controls separately.
- Values are re-read four times a second.
- The report gets `tickJitterMs` (p50/p90/p99/max) and lane counts.

From the planner, the generic step is:

```js
{ beat: -16, do: "lane.ramp", deck: "out", arg: { lane: "eq.low" | "eq.mid" | "eq.high" | "filter" | "volume" | "gain" | "xf" | "tempo", to: 0.2, beats: 8, curve: "sCurve", wait: 0 } }
```

Aspect verbs (`eq.ramp`, `knob.filter`, `fader.ramp`, `xf.ramp`, …) should build on `ramp` and add the musical meaning: originals for restore, kill semantics, evidence.

### 3.1 Song FX tab

part 14 owns `Mac/Aspects/SongFX.swift`, `Mac/techniques/songfx.js`, `Tests/songfx.test.js` and `docs/aspects/songfx.md`. The lead owns routing in `MoveRunner` via `Engine.performExtended`, state, lane execution, cleanup and extras hooks.

1. Discover the FX tab only with both decks stopped, snapshot the prior view, and rescan after any verified switch. A generic FX bar or a slot number cannot identify a free effect.
2. `fxtab.prepare` checks the exact deck, slot, free assignment, original switch and parameters. `fxtab.on`, `fxtab.ramp`, `fxtab.off`, `fxtab.restore` must share the same ownership. The ramp carries `arg.parameter` of `wetDry` or `parameter`, plus `to`, `beats` and `curve`. Never expose a paid, unknown or user-enabled slot to writes.
3. The designer can add `songfx.gateChop`, `echoTail` or `reverbWash` only on a verified capable deck. Keep pads and transition FX clear on that side. The base move must remain viable when every optional overlay is absent.
4. Return the mix to dry and restore the exact original readings, assignment and view. A loss of control or operator takeover ends input. Mark unconfirmed restoration in the report.

## 4. Technique modules (`Mac/techniques/<aspect>.js`)

These are pure functions, with no djay access. Each module registers itself:

```js
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const api = { /* builders */ };
    T.<aspect> = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
```

- The app's JavaScriptCore evaluates every `techniques/*.js` in name order, then `Planner.js`.
- Under Node, `Planner.js` requires `techniques/index.js`. Tests can require a module directly.
- Don't reference another module at load time. Reach it at call time via `globalThis.RelayTechniques.<other>`.
- Export builders that return arrays of steps, e.g. `RelayTechniques.eq.bassSwap({ at: 0, beats: 1 })`, plus any helpers the designer needs (`tempo.laneScore`, `phrase.alignEntry`, `structure.vocalSections`, …).
- Document each builder's arguments and musical intent in `docs/aspects/<aspect>.md`.
- Keep step beats on the beat grid (multiples of ¼ beat). Group events on bar lines (multiples of 4) and phrase lines (multiples of 32 = 8 bars).

## 5. Musical rules (owner's decisions, 20 Dec 2026): non-negotiable

- **Vibe:** a Tomorrowland / hard techno / hypnotic DJ, not a music mixer. Layered, beat-locked, phrase-aligned transitions; never "song ends → switch".
- **Tempo lane:**
  - Each next song stays within ±4–6 % of the current tempo.
  - The set's tempo ramps up slowly.
  - **No half-time or double-time switches. No switch to a much slower song.**
- **Banned patterns** (each gets a unit test in the designer's suite; aspect modules must never produce them):
  1. Loop halving below 1 beat, or any loop-halving build at the end of a song (the hated "loop it, 1/8, 1/16, then a slow song").
  2. A switch to a half-time song, or one ≥ 6 % slower.
  3. An overlap shorter than 8 bars, except a planned drop cut (incoming starts on its drop at a peak/build boundary).
  4. An un-eased full EQ kill on an audible layer. Allowed: deliberate rhythmic stabs, and the bass swap exactly on the 1.
  5. The crossfader jumping to a song that isn't already audible, except the drop slam on the 1.
  6. Any silence gap.
- **Rolls** are short fills only (≤ 1 beat long, at phrase ends). **Loops** extend intros and outros by whole bars and release exactly on a phrase line.
- **Trigger pads:**
  - Relay may place **temporary** hot cues (drop, build, hook) on empty pads only. The owner's own cues are never touched.
  - It deletes only the cues it placed, at set end. After a crash, they are deleted when that song next loads.
  - `Clear Cue Points` is **never permitted**. Place a temporary cue only when an individual delete operation and ownership are both verifiable.

## 6. Safety invariants (`Tests/safety.test.js` enforces them)

- djay (`com.algoriddim.djay-iphone-free`) is the only AX target. One `AXUIElementCreateApplication` exists.
- Keys go to djay's pid only, through `DjayLink.press` / `hold`.
- Every AX write or action is preceded by `ensureControl` (it is, if you use `DjayLink` / `DjayControls` helpers).
- **Never press:**
  - PRO, Neural Mix, Sampler, Looper, Slice, Pitch Cue, Crossfader FX, Precue, Acapella / Instrumental / Percussive / Tonal, DVS, Hardware Pads, Presets;
  - "Unlock All PRO Features";
  - Shift Downbeat, Reset Sections, Toggle Section Editing, BPM Half / Double (these edit djay's analysis).
- No network, no screen or audio capture, no subprocesses inside Relay.

## 7. Live evidence and unknowns

- **Verified earlier:** transport, crossfader keys (2 % steps, jumps), EQ kills, filter 5 % steps, loops 4→64, loop half/double, rolls (⌃1…5), FX 1 echo, brake, sync, tempo nudge 0.1 %, phrase beat jump, Quantize menu.
- **21 Dec probe** measured 5% slider increments and a reversible beat jump length change. Treat the original jump mode as an owner setting. Flow owns Phrase mode and restoration. A hidden pad view can hide cue controls.
- **Still unmeasured**
  - cue pad state readout;
  - Set Cue Point via ⌥W;
  - pressing an empty pad;
  - Edit mode delete;
  - Magic Cue Points;
  - Pitch Bend button effect;
  - Raise/Lower/Match Key;
  - Free FX tab slots and identities, wet/dry and parameter travel, beat selectors and prior-view restoration.
  - Instant Double;
  - FX 2/3.
- **Code defensively:** detect at runtime, read back, and degrade gracefully (e.g. pads → beat jump + loop roll fallback), with a capability flag in `caps`.

## 8. Your deliverables

1. Code in your files (Swift typecheck must pass: `xcrun --sdk macosx swiftc -typecheck -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" Mac/*.swift Mac/Aspects/*.swift`).
2. `Tests/<aspect>.test.js` (Node `node:test`). `node --test Tests/*.test.js` must stay green.
3. `docs/aspects/<aspect>.md`:
   - what djay allows;
   - the primitives you built (step verbs, args, timing, restore);
   - the technique builders;
   - **"For the transition designer"**: do/don't rules and recommended combinations for Mainstage techno / hard techno / hypnotic / festival.
4. Commit with a plain message under the owner's name. Don't push.
5. A final report (under 300 words):
   - what you built;
   - the step verbs and their args;
   - what still needs live verification;
   - requests for other owners.
