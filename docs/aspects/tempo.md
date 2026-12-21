# Tempo, BPM and SYNC

## Reading djay

`DeckReading.bpm` is the analysed track tempo. `tempo` is the current playing tempo and can show the other deck's speed even on a paused follower. `pitch` is the Tempo slider fraction. A reading of −0.7% is −0.007. A nudge moves the slider by 0.001. If the live display disappears, Relay can derive playing BPM from analysed BPM and the slider.

djay links both SYNC buttons. A follower can snap back to native BPM when switched off. The first tempo nudge releases that link in steps of 0.1%. Nudging either side during a linked blend risks breaking beat lock. Relay therefore brings the two speeds together in the lead-in, holds them through the blend, then eases the incoming deck home.

## Song selection

Use `RelayTechniques.tempo` from JavaScriptCore or require `Mac/techniques/tempo.js` in Node.

- `inLane(current, next, limit = 0.06)` requires finite BPM from 40 to 250. The next analysed BPM must be **above 94% and at most 106%** of the current one. A style can tighten this to 4 or 5%. The limit cannot expand beyond 6%. There is no folding by a factor of two.
- `laneScore(current, next, progress = 0)` returns zero outside that lane. Inside, it prefers rises of about 0.5% at the opening and finish and 1% around the middle. Progress is a fraction of set length. Downward moves cost more than equal upward moves.
- Filter before ranking. Unknown BPM may be auditioned on the silent deck. Recheck after loading and reject even the last candidate on failure. Compare the candidate's **analysed** BPM against both the outgoing analysed BPM and live BPM so that linked SYNC can't hide a slow switch. Use the same gate for a drop cut, short runway or fallback.

## For the transition designer

```js
const steps = RelayTechniques.tempo.overlap({ at: -64, beats: 80, sync: true });
```

Merge these steps into a move that starts the incoming deck at −64 and pauses the outgoing deck by +16. The builder owns tempo only. It requires at least eight bars in whole bars, plus two bars of preparation. Set `sync` from the actual capability and user preference. Inherit the outgoing grid for moves containing `tempo.sync`.

| Step | Example beat | Action |
|---|---:|---|
| `tempo.prepare`, mix, `{beats:5}` | −72 | Check both locks and native BPM, then ease both lanes to a common speed. The incoming side must still be paused. A faster track can lift the outgoing tempo by up to 0.4% from neutral. |
| `tempo.sync`, in | −66 | Verify both pitch targets before linking the incoming deck. The short silent lead-in leaves time for the AX display to update. Omitted if disabled. |
| `tempo.check`, mix, `{sync:1}` | −65 and −24 | Recheck the lane, Key Lock, both SYNC indicators and live BPM. With `sync:0`, check both manual slider targets and live BPM instead. |
| `tempo.glide`, in, `{beats:64}` | +16 | Arm a return after the outgoing deck has paused. The first nudge releases SYNC. A linear lane finishes the return over at least the requested beats, with roughly one nudge per beat at most. |

`glide({at:0, beats:64})` builds just the exit step. Use 8–256 beats in whole bars. `ramp({at:-32, deck:"in", to:-0.012, beats:16})` builds a standalone `tempo.ramp` and a `tempo.check` one beat after it finishes. Use a free, unlinked deck. Targets are pitch fractions in (−0.06, 0.06] rounded to 0.1%, with 4–256 beats in whole bars. Leave jog corrections clear of these lanes.

- **Mainstage techno** pairs a 16-bar lead and four-bar exit with a bass swap on the one.
- **Hard techno** favors the tightest lane and a small lift before a double drop.
- **Hypnotic** gives a 32-bar layer time to breathe. Use a longer glide if the next cue allows.
- **Festival** can use a shorter phrase-aligned layer. For a true simultaneous drop cut, check the lane first and skip the overlap builder.

## Engine integration and restoration

Call `try await prepareTempoSession()` before the first play or when adopting a deck. Keep the initial SYNC snapshot taken at connection. Check `try validateTempoLane(from: live)` after each audition and just before a handoff. Route generic tempo ramps to `performTempo` and pair them with a deck-specific `tempo.check`. Keep the automation tick running during waits and poll `glideStep()` while riding and finishing the last song. Run `tidyTempo` after pause and `cleanUpTempo` at the end of a successful session as well as a failure.

Relay records manual pitch offsets and which locks it enabled. It refuses to change an unlocked pitched deck on air. Missing, unexpected or unconfirmed controls stop the affected operation. A manual pitch is the glide destination when safe. Otherwise Relay returns to native tempo and restores the slider after pause. Restoration checks the linked SYNC lights again after each change. A playing deck may keep a setting if restoring it now would cause an audible jump. Relay reports that exception. Taking over or releasing control stops further input.

## Verification

`node --test Tests/tempo.test.js` covers lane boundaries, gradual ranking and schedules. The paused `extrasTempo` checks exercise Key Lock, a paired meeting, SYNC, a three-nudge move and a return. Run them with two tracks inside the lane. Live verification is still needed for pre-roll timing, SYNC release with an offset, both deck directions, manual offsets, lock restoration and beat drift under load. The offline tests cannot establish audio alignment.
