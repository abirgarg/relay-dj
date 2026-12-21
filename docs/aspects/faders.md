# Channel blends, gain and tuning

The [paused probe](../djay-controls.md) measured a five percentage point step and exact return for Line volume and Gain on djay 6.0.2. Relay checks the app version, owner, exact description, slider role, visible size, absence of lock warnings and a unique reading. It leaves the user's linefader curve untouched.

Key commands were visible but their free status, displacement and reverse travel remain unverified. **Key writes are disabled on current evidence**, including in the feature check. A visible menu item alone cannot enable tuning.

## For the transition designer

Use a complete crossfader transition that works on its own. Add channel rides with `RelayTechniques.faders.blend({ at: -64, beats: 64, caps, key, nextKey })`. The builder returns only the additional steps. Keep the incoming deck paused behind a fully closed crossfader for the eight beats before `at`. Start it on `at` and leave both decks playing until the final check. The crossfader must reach the incoming side before outgoing pause.

| Style | Suggested use |
| --- | --- |
| Mainstage techno | Start a 16-bar layer at 75%, open through the first eight bars, then exchange bass on the downbeat. |
| Hard techno | Use eight bars and an 80% entry. Keep the groove audible beneath a short roll. |
| Hypnotic | Use 32 bars with a gradual mid/high trade. Leave space for the incoming bass. |
| Festival | Add the ride to a long instrumental build. Omit it on drop slams. |

Keep cue jumps, cuts, braking and crossfader stabs clear of these rides. Never shorten the overlap to fit a channel move. Omit the overlay if the base schedule lacks preparation time. All timings are in beats and use the quarter-beat grid.

## Builders and steps

- `blend({ at = -32, beats = 32, caps, key, nextKey, level = 0.75 })` starts on a bar, lasts 32–256 beats in whole 32-beat phrases and accepts entry levels 0.65–0.95. It runs `prepare` eight beats early. With `caps.volume`, it trims five beats early, reopens from beat one of elapsed playback through the midpoint and eases the outgoing channel toward 85% in the last quarter.
- `prepare({ at = -8, caps, key, nextKey })` combines optional tuning at `at` and gain at `at + 2`. Missing capabilities omit those steps.
- `ramp({ at, deck = "in", lane = "volume", to, beats = 4, curve = "sCurve" })` sends `fader.ramp`. `restore` takes the same arguments without `to` and sends `fader.restore`. Duration is 1–256 beats. Curves include linear, easeIn, easeOut, sCurve, exp and log. `lane.ramp` for volume and gain uses the same ownership rules. Each builder adds `fader.check` with the lane half a beat after travel.
- `matchGain({ at, beats = 4 })` sends `fader.matchGain` on the incoming deck. It compares the two gain positions, reducing the incoming gain by one step at most if it exceeds the reference by at least five points. Both readings must be within 35–65%. A direct gain target must agree with this calculation. Known auto-gain, small differences and boosts are skipped. Slider position alone cannot measure loudness. Validate the audible result with Mix QA.
- `tune({ at, caps, key, nextKey })` compares the outgoing and incoming relative majors, accepting note names or Camelot labels. A one-semitone clash can produce `key.shift` or, with matching modes and explicit support, `key.match`. Both carry `{ semitones: 1 }` or `{ semitones: -1 }`. `key.restore` requests the one verified inverse. Allow at least 0.4 seconds before another step.

## Safety and recovery

The incoming trim requires a paused, completely masked deck. The incoming opening requires two playing decks. Outgoing trim requires both playing and the destination already audible. Volume targets stay above 65% incoming and 80% outgoing, measured in whole increments from the actual setting. A 97% channel aimed at 75% reaches 77% and returns to 97%. The sliders never deliberately hit zero. Gain and key preparation require a session that pauses at the end, so the final deck can safely return to its original settings.

Tuning requires positive free evidence for pitch in both directions (`keyShiftFree`), exact reversibility (`keyRestoreSafe`) and separate free evidence for Match Key (`keyMatchFree`). Key Lock must be active. Relay must read a pitch and explicit displacement on both decks, confirm the expected semitone and observe the original pitch and displacement after the inverse. A missing offset is ambiguous. Never infer entitlement from a planner step or try an unknown control to discover its status.

The engine merges `faderCapabilities(out)` into the move capabilities. Route every volume and gain write through `sendFaderStep`. It checks track ownership, transport, the required mask or overlap and the previous command before sending an increment. `finishFaderMoves()` verifies endpoints before the handoff completes. Cleanup only returns owned settings on a paused deck behind the crossfader or with both decks confirmed paused. Loss of control, a changed track or a mismatched reading withholds further writes. Check `requireFadersRestored(out)` after tidy and before reloading. Inspect feature outcomes and `fadersRestored` in the report for incomplete returns.

## Verification

`node --test Tests/faders.test.js` covers both directions, phrase lengths, capability fallback, strict key parsing and production Swift slider travel interrupted at every step. The offline simulation includes stale, missing and manually changed values.

The paused feature check requires both tracks loaded, both decks paused and the crossfader parked at an end. It tests one decrement and exact return on the hidden deck for each slider. A key check requires independent free, reversible capability evidence and suitable material. Verify live readings and timing before marking the aspect live-verified.
