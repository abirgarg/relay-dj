# Beats and phrasing

## What djay exposes

Relay reads the per-deck Time, Current Section countdown, live BPM and transport. The clock and countdown repaint about once a second, sometimes in different frames. A countdown change places a bar line somewhere in the preceding display interval. Several such intervals can narrow the range. At exactly 120 BPM the same two clock phases can repeat indefinitely. The original anchor then carries the timing.

The Quantize menu has a checkmark. Relay reads each original setting, toggles only a known off setting, checks the result and records `caps["quantize"]`. Session cleanup verifies restoration on decks Relay changed. `extrasPhrase(attempt)` checks both decks and restores them without starting playback. If the mark is unavailable, skip moves that depend on quantized starts. This setting does not verify pad quantization.

## For the transition designer

Use `RelayTechniques.phrase.candidates(ctx, options)` to enumerate ranked pairs or `alignEntry(ctx, options)` to take the best pair. They take the same `ctx` as `planHandoff`, including both maps, the outgoing section index, fractional bars left, BPMs, capabilities, style and the key-moment window in bars from now. Tempo and harmony checks still belong to the planner. The helper rejects known mismatches over 6% up or at least 6% down.

```js
const phrase = globalThis.RelayTechniques.phrase;
const pair = phrase.alignEntry(ctx, { lead: 16, tail: 8, preRollBeats: 8, delaySeconds: 0.4 });
```

- Restrict `boundary` to the outgoing section ending at beat zero and `entry` to the incoming section to cue. Both indices are zero-based in the original maps, including Trim. Repeated names never identify a cue.
- Set `lead` to 8, 16 or 32 bars, or omit it to rank all three. Start the incoming deck at beat `-4 * lead`. Play send-ahead is separate. At beat zero, use `keyOffset` bars of actual song progress for inheritance.
- Reserve `prepBars` (default 3), plus any additional `preRollBeats` before Play and `delaySeconds` of known setup time. Include the full outgoing `tail` in bars. The helper keeps one extra outgoing bar and four incoming bars in reserve. Recheck available time after cueing. If a deadline passed, choose a later viable pair.
- `loop: {bars, passes}` repeats a 4, 8 or 16-bar opening drum phrase. Passes include the first traversal. The extra passes extend wall time only. The actual landing must remain on an eight-bar line. Use the loop module to schedule engagement and release.
- `dropCut: true` explicitly requests a zero-lead cut from a build or peak into a labelled Drop. Mixed labels and Pre-Drop cannot authorize a cut. A missing pair yields `null` or an empty list. Do not shorten a layer or infer a drop as a fallback.
- Returned `outBar` and `inBar` are the two musical bar numbers at beat zero, counted after leading Trim. Both must be multiples of eight. `bars` is the fractional distance to the outgoing boundary. `landing` is the incoming section index there, or null for a phrase inside one long groove. Scores favor mapped boundaries, drop arrivals, and proximity to the target window.
- `check({at: -4})` builds a read-only `phrase.check` step on the mixer with zero send-ahead. The optional beat must be on the quarter-beat grid. It records display estimates or insufficient evidence in `phraseChecks`. Keep it away from simultaneous performance controls.

| Style | Suggested pairing |
|---|---|
| Mainstage techno | A 16-bar drum layer leading to a breakdown or build boundary, with incoming Drop on beat zero |
| Hard techno | Eight or sixteen bars of percussion, one bass swap at the shared downbeat |
| Hypnotic | A 32-bar groove with a gradual handover, preserving a full tail |
| Festival | A build into a double drop, or an explicit verified drop cut if there is no layered pair |

## Timing and jog integration

1. After confirmation of Play from a known cue, call `anchorIncomingGrid(into, entry: entry, at: intendedDownbeat, period: period)`. Use the scheduled musical instant and live seconds per bar after tempo preparation. The early send and UI confirmation times can each differ from that instant. The opening deck uses `anchorGrid(_:at:)` with the historical 12 ms press allowance.
2. Poll `sampleGrid` on each playing deck during the overlap. Retiming pivots on the current phase. Keep the fitted grid through handoff unless a cue or loop changed the song position. In that case re-anchor at the known landing using the actual `keyOffset`. If the cue is unconfirmed, discard its grid.
3. Each fit scores up to 48 valid intervals. A new clock tick settles for 250 ms. Missing readings, skipped seconds, section resets and late repaints cannot vote as normal intervals. Shared or ambiguous solutions suppress correction. A valid update moves at most 25 ms per observation.
4. `phraseDrift(from:to:)` returns nil without two fresh fits. Positive `offsetMs` means the incoming downbeat is late. `rateMsPerSecond` projects relative drift from the two current periods. `uncertaintyMs` includes both phase ranges and a 20 ms per-deck allowance. `confidence` is a heuristic from 0 to 1.
5. Only consider a jog when `canCorrect` is true. This requires confidence of at least 0.75, live tempo confirmation, both decks running outside loops and Sync, rate within 3 ms/s, and an offset larger than uncertainty plus 15 ms. Offset plus uncertainty must stay under 0.45 beat. Recheck before a further adjustment.

The estimates cannot identify an audio transient or verify the kick offset. Use recorded audio QA for that measurement. The offline Swift simulation in `Tests/phrase.test.js` exercises the estimator with synthetic clocks, including missed samples, rounding, seeks and delayed countdowns. Live readback, start latency and recorded phase remain to be verified.
