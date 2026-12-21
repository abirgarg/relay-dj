# Tempo, BPM and SYNC

## Reading djay

`DeckReading.bpm` is the analysed track tempo. `tempo` is the current playing tempo and can show the other deck's speed even on a paused follower. `pitch` is the Tempo slider fraction. A reading of −0.7% is −0.007. A nudge moves the slider by 0.001. If the live display disappears, Relay can derive playing BPM from analysed BPM and the slider.

djay links both SYNC buttons. A follower can snap back to native BPM when switched off. On djay 6.0.2 a nudge changes pitch by 0.1% and leaves the link on. Turning off the paused leader preserves the follower’s pitch. Nudging either side during a linked blend risks breaking beat lock. Relay therefore brings the two speeds together in the lead-in, holds them through the blend, then eases the incoming deck home.

## Song selection

Use `RelayTechniques.tempo` from JavaScriptCore or require `Mac/techniques/tempo.js` in Node.

- `inLane(current, next, limit = 0.06)` requires finite BPM from 40 to 250. The next analysed BPM must be **above 94% and at most 106%** of the current one. A style can tighten this to 4 or 5%. The limit cannot expand beyond 6%. There is no folding by a factor of two.
- `laneScore(current, next, progress = 0)` returns zero outside that lane. Inside, it prefers rises of about 0.5% at the opening and finish and 1% around the middle. Progress is a fraction of set length. Downward moves cost more than equal upward moves.
- Filter before ranking. Unknown BPM may be auditioned on the silent deck. Recheck after loading and reject even the last candidate on failure. Compare the candidate's **analysed** BPM against both the outgoing analysed BPM and live BPM so that linked SYNC can't hide a slow switch. Use the same gate for a drop cut, short runway or fallback.

## For the transition designer

```js
const steps = RelayTechniques.tempo.overlap({ at: -64, beats: 80, sync: true });
```

Merge these steps into a move that starts the incoming deck at −64 and pauses the outgoing deck by +16. The builder owns tempo only. It requires at least eight bars in whole bars, plus at least three bars of preparation for SYNC. Set `sync` from the actual capability and user preference. Inherit the outgoing grid for moves containing `tempo.sync`.

| Step | Example beat | Action |
|---|---:|---|
| `tempo.prepare`, mix, `{beats:4}` | −76 | Check both locks and native BPM, then ease both lanes to a common speed. The incoming side must still be paused. A faster track can lift the outgoing tempo by up to 0.4% from neutral. |
| `tempo.sync`, in | −70 | Verify both pitch targets before linking the incoming deck. Five beats before the check allow a full AX redraw. Omitted if disabled. |
| `tempo.check`, mix, `{sync:1}` | −65 and −24 | Recheck the lane, Key Lock, both SYNC indicators and live BPM. With `sync:0`, check both manual slider targets and live BPM instead. |
| `tempo.glide`, in, `{beats:64}` | +16 | Arm a return after the outgoing deck has paused. Relay first unlinks the paused leader. A linear lane finishes the return over at least the requested beats, with roughly one nudge per beat at most. |

`glide({at:0, beats:64})` builds just the exit step. Use 8–256 beats in whole bars. `ramp({at:-32, deck:"in", to:-0.012, beats:16})` builds a standalone `tempo.ramp` and a `tempo.check` one beat after it finishes. Use a free, unlinked deck. Targets are pitch fractions in (−0.06, 0.06] rounded to 0.1%, with 4–256 beats in whole bars. Leave jog corrections clear of these lanes.

- **Mainstage techno** pairs a 16-bar lead and four-bar exit with a bass swap on the one.
- **Hard techno** favors the tightest lane and a small lift before a double drop.
- **Hypnotic** gives a 32-bar layer time to breathe. Use a longer glide if the next cue allows.
- **Festival** can use a shorter phrase-aligned layer. For a true simultaneous drop cut, check the lane first and skip the overlap builder.

## Engine integration and restoration

Call `try await prepareTempoSession()` before the first play or when adopting a deck. Keep the initial SYNC snapshot taken at connection. Check `try validateTempoLane(from: live)` after each audition and just before a handoff. Route generic tempo ramps to `performTempo` and pair them with a deck-specific `tempo.check`. Keep the automation tick running during waits and poll `glideStep()` while riding and finishing the last song. Run `tidyTempo` after pause and `cleanUpTempo` at the end of a successful session as well as a failure.

Relay records manual pitch offsets and which locks it enabled. It refuses to change an unlocked pitched deck on air. Missing, unexpected or unconfirmed controls stop the affected operation. A manual pitch is the glide destination when safe. Otherwise Relay returns to native tempo and restores the slider after pause. Restoration checks the linked SYNC lights again after each change. A playing deck may keep a setting if restoring it now would cause an audible jump. Relay reports that exception. Taking over or releasing control stops further input.

## Verification

`node --test Tests/tempo.test.js` covers lane boundaries, gradual ranking and schedules. The paused `extrasTempo` checks exercise Key Lock, manual matching, SYNC, a three-nudge move and a return. Run them with two tracks inside the lane. Live verification is still needed for pre-roll timing, SYNC release with an offset, both deck directions, manual offsets, lock restoration and beat drift under load. The offline tests cannot establish audio alignment.

## Set planning and manual matching

Use `styleLane(style)` and `pickOpener(bpms, style)` to choose an opener near the style's start. `rampTarget(progress, startBpm, peakBpm, style)` takes fractional set progress. It smooths the climb to the peak by 85% and then holds, even if the opener exceeds the planned peak. The defaults are 135–145 for hard techno, 122–126 for hypnotic, 126–132 for mainstage and 126–130 for festival. These are planning choices, independent of djay's grid.

Call `auditionReasonV2(style, current, next, {live, inLive, progress, start, peak, requireKnown:true})` on loaded tracks. An empty result accepts the track. Rank with `nextScore` using the same arguments. The style window tightens the hard limit, especially for slower candidates. Compare native to native, live to native and live to live. Reject unknown readings after loading.

```js
const plan = tempo.syncPlan(128, 131, { outLive: 129, inLive: 131, sync: false, style: "mainstage" });
if (!plan.ok) throw new Error(plan.reason);
const steps = tempo.overlap({
    at: -64, beats: 80, sync: false, matchBeats: plan.rideBeats,
    glideBpm: tempo.rampTarget(0.6, 128, 132, "mainstage")
});
```

`syncPlan` takes analysed BPMs. Omitted display readings default to native for offline estimates. Pass measured values when loaded. Without a style the plan applies the hard lane only. Modes are `refuse`, `none` (already close), `sync` and `match`. Pitch targets are fractions. `rideBeats` budgets a whole-bar ride at a nominal 0.25% per beat. The builder starts `tempo.match` on mix four beats before that budget begins. Supply 4–128 beats in whole bars. The paused incoming deck adjusts over four beats. The outgoing deck rises toward the incoming native BPM or holds while the slower song lifts. Near the upper pitch stop both decks can meet slightly lower. A manual match still needs independent phase alignment.

`lock({at})` emits `tempo.lock` for both decks. `unsync({at,deck})` emits `tempo.unsync` for a Relay-owned link with both decks paused. Never unlink to prepare jog or manual matching. Check `tempoAllowsJog(d)` immediately before using the tempo nudge fallback. Keep pitch corrections out of linked layers, ramps and pending glides.

`tempo.glide` accepts an optional planned `bpm`. The target favors ±4% of native and limits a single ride to −1% or +4% of the current speed. Near a slider stop, the live speed limit takes precedence. Once its partner is paused and unlinked, the new live deck may glide with SYNC on. Relay releases its own link only within one 0.1% step of native tempo. A larger offset keeps the light on and lets the next incoming deck follow it. Native moves verify the active pair and do not repeat the paused setup. Session setup can temporarily unlink existing SYNC only with both decks paused and a recorded SYNC baseline. Cleanup defers relinking while music plays.

The paused tempo check skips pre-existing SYNC links. It verifies Key Lock, ±0.5% rides, manual matching, link and release, a paused leader release with preserved follower pitch when the songs differ, glide and restoration. Each pitch tick rechecks both transports. Missing readback or a failed restore stops further checks. The Node suite also sweeps manual and linked plans, style ramps, hidden native changes and quantized glide limits. Actual AX timing and audio remain unverified.
