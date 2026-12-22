# Loops and rolls

## For the transition designer

Use `RelayTechniques.loops` when the song map, Quantize and the appropriate control capability are available. Beat zero is the planned key moment. Phrase exits are multiples of 32 beats. Align the underlying material on **both** songs through the phrase planner. Reserve the earliest prep beat in the scheduling window.

| Style | Suggested combination |
|---|---|
| Mainstage techno | Extend four clean intro bars to eight. Play the incoming deck at beat −32, introduce its high end and swap bass on zero. |
| Hard techno | Hold eight bars of outgoing percussion from −64 through zero while layering incoming drums. Keep only one kick audible. |
| Hypnotic | Hold a 16-bar groove twice from −128. Trade mids and hats over the two passes. Avoid vocal repeats. |
| Festival | Use a single half-beat roll over the last beat of a phrase, or fast loops into a drop. |

### Fast loops into a drop

`rollBuild({drop = 0, beats = 8, intoDrop, outEndBeat})` holds djay's loop rolls on the outgoing deck: 1 beat from −8, 1/2 from −4, 1/4 from −2, and lets go exactly on the drop (`beats: 4` starts at −4). The song runs on silently underneath a roll, so nothing shifts.

- **Only into a proven drop** with more than 64 beats of the song left after it. In a layered mix a chorus counts too; a drop cut needs a labelled Drop. Never at a song's end, never into a slower song, except up to 3 % slower while SYNC holds the tempo (`fastLoops` in `Planner.js` also checks the tempo), never faster than 1/4 beat.
- Thin the bass while they run: a roll doubles the kick. Measured: 1/4 rolls are 4 to 6 dB louder on deck 1 and 1 to 2 dB on deck 2. `knobs.liftIntoDrop` raises the high-pass and gives the full sound back on the drop.
- The next key goes down 15 ms before the last one comes up. Letting go first lost the 1/2-beat roll (measured live: 10 of 10 builds locked with overlapping keys).
- While a roll is held djay's clock and bar count freeze or flicker, so Relay ignores that deck's display until 0.3 s after the release (`rollHidesClock`).
- `loop.rollOff` is never skipped: every failure, Release and takeover lets the key go first.

The builders return loop steps only. Merge the actual transport, EQ and fader steps and run `loopViolations` on that merged list. The intro example below assumes the incoming deck is cued, paused and ready.

```js
const loops = RelayTechniques.loops;
const steps = [
    ...loops.introExtension({ playAt: -32, bars: 4, passes: 2 }),
    { beat: -32, do: "play", deck: "in" }
].sort((a, b) => a.beat - b.beat);
const errors = loops.loopViolations(steps);
```

## Builder arguments

- `introExtension({deck = "in", playAt, bars = 4, passes = 2})` arms the paused loop four beats before Play. For an already playing deck use `{deck: "out", paused: false, at, bars, passes}`. The extension adds `(passes - 1) * bars` bars to the transition clock. Subtract those repetitions when computing the incoming song's key offset.
- `outroHold({deck = "out", at, bars = 8, releaseAt = 0})` holds a playing groove for at least two complete passes. Both builders accept 4, 8 or 16 bars.
- `loopReleaseOn({deck = "in", start, beats, at, label})` computes the release press from the first audible pass of the current size. The exit must be both a pass boundary and a phrase line.
- `buildIntoDrop({intoDrop, outEndBeat, drop = 0, from = 4, halvings = 1})` starts a 4- or 2-beat outgoing loop. It halves at most twice, with a one-beat floor. Only set `intoDrop` for a real build leading to the incoming drop. Compute `outEndBeat` from the mapped outgoing song end relative to beat zero. The builder returns an empty list if the drop lacks a confirmed margin of more than 64 beats before that end. Choose a regular layer in that case.
- `phraseFill({deck = "out", end = 0, size = 4, beats = 1})` rolls whole cycles for up to one beat. Sizes 3, 4 and 5 correspond to ¼, ½ and 1 beat. Keep other steps out of the hold and allow for the next action's send-ahead.
- `recipes.introLoop({playAt, loop: {bars, passes}})`, `recipes.loopBuild({intoDrop, outEndBeat, halvings})` and `recipes.rollCut()` adapt these builders to the planner. The roll recipe returns one fill.
- `loopViolations(steps, {intoDrop, outEndBeat})` returns an array of `{beat, deck, rule, message}`. Reject a move on any finding. It checks both namespaces and legacy steps, including early pauses, missing Play, overlapping loops, undeclared size changes, incorrect passes or exits, shortening near the end, roll cascades and holds cut short by another step. Unknown runway forbids shortening.

## Timing and bridge

Call `try await prepareLoops(p.steps, from: out)` once before computing the move clock. It validates pass timing and sets each inactive preset using the guarded Loop Half and Loop Double buttons. The timed actions make at most one press. Keep the final pass playing until its intended exit, including after the release command.

| Step | Numeric arg fields | Timing |
|---|---|---|
| `loop.prep` | `beats` | Read-only confirmation before engage |
| `loop.extend` | `bars, passes` | Paused before Play or 0.3 beats early when playing |
| `loop.hold` | `bars` | 0.3 beats early on a playing deck |
| `loop.build` | `from, halvings, drop, min: 1` | 0.3 beats early with live remaining-time check |
| `loop.halve` | `min: 1` | 0.1 beat after a wrap, recheck remaining time |
| `loop.release` | `at, beats` | Send inside the final pass, at `at - min(4, beats / 2)` |
| `loop.fill`, `loop.roll` | `size, beats` | 0.12 beats early, capped by the next step's hold limit and the deck tempo |
| `loop.rollTo` | `size` (5, 4, 3 = 1, 1/2, 1/4 beat), `drop` | 0.12 beats early. Doesn't block other steps. Left out if the deck isn't free for it |
| `loop.rollOff` | `drop` | 0.05 beats early. `settleRolls` then reads back that djay has left the roll |

The release model assumes disabling a loop lets the playhead continue through the remainder of the pass. A four-bar loop played from −32 wraps at −16. Sending Loop off at −4 lets the second pass finish at zero. A press exactly at the wrap risks an extra repetition.

The [control inventory](../djay-controls.md) identifies the Loop button's title as the length and its Active value as the switch state. The handler checks both, polls delayed readback without repeating a press, and records verified loop sizes and release. Before each press Relay verifies the loaded pair, the original deck title, the active switch and the expected length. A changed loop invalidates ownership. An unreadable state blocks writes.

Relay waits up to 30 eight-millisecond intervals for readback. An unconfirmed engage leaves the loop unowned and blocks further presses. Cleanup can release a confirmed Relay loop at its last verified length. Only an outstanding Half press also permits exactly half that length. A release timeout permits further readback only. After confirming release, cleanup restores the saved inactive preset, including fractional lengths. If a resize times out, cleanup waits for that specific new length before continuing. A command that never appears can require manual inspection in djay. A roll uses the guarded momentary shortcut and confirms that the loop is inactive and the preset unchanged afterward.

## Verification

`node --test Tests/loops.test.js` exercises the JavaScript builders and validator. On macOS it compiles the production Swift handler and MoveStep parser against simulated controls. It covers both directions, delayed or missing readback, ownership, interrupted cleanup and paused checks.

`extrasLoops` tests the three extension sizes on both paused decks, verifies release and restores the original preset. It never starts playback or holds a roll. Live verification still needs the paused check, the audible phrase exit, wrap timing during shortening and the sound and duration of a roll. AX exposes no dedicated proof of the audible roll.
