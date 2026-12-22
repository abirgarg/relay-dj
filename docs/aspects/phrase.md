# Beats and phrasing

## What djay exposes

Relay reads Time, the Current Section bar countdown, live BPM, transport, Sync and loop state. The two time displays repaint about once a second and can settle in different frames. A countdown change places a bar line somewhere in the previous display interval. Several observations can narrow the range. At exactly 120 BPM the same two clock phases can repeat indefinitely. A deck with a known Play instant can keep its original anchor. An adopted deck can remain provisional.

The Deck menu mark confirms Quantize on or off. The Quantize pop-up reports the resolution. Quantize Cues is a separate button. Relay leaves the resolution, cue switch and song analysis unchanged.

## For the transition designer

Use `RelayTechniques.phrase.candidates(ctx, options)` to rank pairs or `alignEntry(ctx, options)` to request the best one. Both accept the `planHandoff` context with section maps, outgoing index and fractional bars left, BPMs, capabilities, style and a key-moment window measured in bars from now.

```js
const phrase = globalThis.RelayTechniques.phrase;
const pair = phrase.alignEntry(ctx, { lead: 16, tail: 8, preRollBeats: 8, delaySeconds: 0.4 });
if (pair) {
    const play = phrase.layer({ lead: pair.lead, caps: ctx.caps });
    // Add layer, swap and exit controls only when Play is available.
    // Validate the complete schedule with phrase.phraseViolations(steps, { ...ctx, ...pair }).
}
```

- `sections(map)` preserves original zero-based indices and removes leading Trim from bar arithmetic. It stops at the first invalid length or interior Trim. `role(name)` classifies section names. Only a labelled Drop can serve as a drop cue.
- **Every labelled section start is a phrase line** (rule L26, `isLine`). djay's sections often last 17, 18 or 25 bars, and 31 of 40 measured starts were off a fixed eight-bar grid. Whole phrases count from the start of the section that they are in. A fixed grid used to refuse most real drops.
- `phraseLines(map, {unit: 8, originBar: 0})` lists measured boundaries, interior phrase lines and the measured end. Each entry gives its map bar, index, name, role, boundary flag, alignment and strongest dividing level from 8 through 64 bars. The end has a null index.
- **Swaps inside a long section.** `planHandoff` splits outgoing sections of 16 bars or more into 8-bar parts (`phraseParts`), except builds, Trim and Outro. A plan that leaves in the middle carries `line`, the absolute bar, next to `boundary`. It costs 1.2 points, so a section's end still wins if it is near, and it can never be a drop cut.
- `overlapFit` counts section changes of either song inside the overlap that miss the other song's four-bar or eight-bar lines. They cost points. They never rule a pair out, because a label can be a bar off.
- For a partial first section, pass `ctx.out.originBar = flowState.observedBoundary[out]` and `ctx.out.provisional = grids[out]?.provisional`. The first observed section end supplies the phrase origin. Map coordinates stay unchanged. A provisional deck or explicitly unavailable Quantize returns no pair.
- **Run-up** (`caps.earlyCue`): the incoming may start 8, 16 or 32 bars *before* its own drop, hook or groove, in the middle of a section. The pair then has a negative `entryOffset` in bars, and `entry` is the section it runs into. Offered while djay's phrase jump works on the parked deck and no run-up has failed in this set. Parking takes a few seconds more, so the pair needs four extra bars of preparation.
- Restrict `boundary` to the outgoing section ending at beat zero and `entry` to the incoming section to cue. Duplicate names never identify a cue. Pass `lead` in bars or let the helper choose 8, 16 or 32. Hypnotic also permits an extended 64-bar layer. `phraseRules(style)` supplies preferences. `scoreKeyMoment({from,to,landing,cue,lead,outBar,bars,target,style})` ranks section roles, drop arrivals and proximity to the target.
- Budget `prepBars` (default 3), additional `preRollBeats`, setup `delaySeconds` and the full outgoing `tail` in bars. The helper reserves another outgoing bar and four incoming bars. Recheck runway after cueing. `gridErrorMs` reduces confidence and rules out a half-beat uncertainty.
- `loop: {bars, passes}` repeats an opening groove. Passes include the first traversal. The loop must exit on a phrase and leave a phrase-aligned landing. A four-bar loop starting on a phrase cannot satisfy both constraints by itself. Use the loop module for actual timing.
- `dropCut: true` requests a zero-lead cut from a build or peak into a labelled Drop. Preserve the returned `designedDrop` flag. Skip an unavailable pair. Keep tempo, harmony, audible overlap and silence checks in the planner. This helper rejects known tempo mismatches over 6% up or at least 6% down.
- The pair gives `startBeat` for Play, `bars` until beat zero, `outBar` and `inBar` at beat zero, and `entryBar` for the cue. `keyOffset` measures actual song progress excluding repeated passes. After loop release, incoming bar equals outgoing bar plus `offsetBars`. `landing` is the incoming section index at beat zero or null inside a long groove.
- `quantizePolicy(caps)` reports Beat and cue readiness. `layer({lead, caps})` emits one incoming Play at minus four times the lead with 0.3 beat send-ahead only for a verified Beat pair. Empty steps mean skip this layer. A planned cut needs its own cue and slam checks.
- `check({at: -4})` emits a read-only mixer step `phrase.check` with zero send-ahead. Keep it away from simultaneous controls. It records the display estimate or insufficient evidence in `phraseChecks`.
- `phraseViolations(steps, ctx)` reports `grid`, `bar`, `keyMoment`, `phrase` and `overlap` violations. Supply both maps and the chosen pair to cross-check positions. Without map data it can only validate supplied positions and relative timing. Layer starts, swaps, cuts and exits must align. A completed crossfader ramp to incoming counts as an exit before the outgoing Pause. Custom actions can mark `layer: true` or `key: true`. Run the mixer and EQ validators separately.

| Style | Suggested pairing |
|---|---|
| Mainstage techno | A 16-bar drum layer into a build boundary with incoming Drop on beat zero |
| Hard techno | Eight or sixteen bars of percussion with a bass swap on the shared downbeat |
| Hypnotic | A 32-bar groove with a gradual handover and a full tail |
| Festival | A build into a double drop or an explicit verified drop cut |

## Runtime and restoration

1. `quantizeOn()` reads both menu marks and requires Beat resolution before touching either deck. It enables known-off marks, reads back both decks and rolls back a partial pair. Call `quantizeReady()` during move preparation before using early sends. It refreshes `caps["quantize"]` and separately checks both cue buttons for `caps["quantizeCues"]`. Session cleanup restores only changes Relay dispatched. Unconfirmed decks remain in `quantizeRestorePending` using one-based numbers. Loss of control stops writes. The paused extras check compares the original and final marks.
2. After confirming Play from a known cue, call `anchorIncomingGrid(into, entry: entry, at: intendedDownbeat, period: period)` with live seconds per bar after tempo preparation. The opening deck uses its press time plus the historical 12 ms seed. Poll `sampleGrid` on each playing deck. Retiming pivots on the current phase. Re-anchor after a position-changing loop or cue using actual song progress.
3. For an adopted deck seed Flow's grid at section end minus countdown plus 0.5 with `provisional: true`. Each settled countdown constrains the absolute position to one bar. Acquisition requires at least eight edges and a range narrower than 0.16 bar even after excluding extremes. The initial lock can replace the midpoint estimate. Avoid scheduling a precise handoff from a provisional grid.
4. Subsequent fits use up to 48 intervals. Ticks settle for 250 ms. Skips, missing labels, section resets and late repaints cannot vote as ordinary intervals. Corrections are limited to 25 ms per observation. Two independent fresh fits are needed for `BarGrid.phaseOffset(to:at:)` and `phraseDrift(from:to:)`. Positive milliseconds mean the incoming downbeat is late. The JS equivalent `phaseOffset({outBar,inBar,bpm})` takes two fractional positions at one instant and the outgoing BPM. Whole beat slips remain visible.
5. Only consider a jog when `canCorrect` is true. This requires confirmed ownership, live transport and tempo, both loops and Sync off, confidence at least 0.75, drift within 3 ms/s and offset beyond combined uncertainty plus 15 ms. The offset plus uncertainty must stay below 0.45 beat. The estimate includes a 20 ms allowance per deck. Recheck before another adjustment.

The Swift simulations in `Tests/phrase.test.js` use synthetic clocks and an in-memory menu. Live menu readback, start latency and recorded kick phase still need verification. Only audio QA can measure kick alignment.
