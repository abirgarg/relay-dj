# Solo phrase accents

These gestures shape the middle of a song while the other deck is parked and masked. Beat 0 is an eight-bar phrase line already verified by Swift. A timing estimate alone cannot authorize an accent. The handoff takes priority.

## Planner contract

`planSoloAccent({style, role, nextRole, energy, progress, recent, index, caps, barsAhead, bpm})` returns `null` or `{id, name, steps}`. `validateSoloAccent(plan, ctx)` returns an empty array on success or an array of issues. Both functions are globals in JavaScriptCore and members of `RelayTechniques.solo`. The Node module exports both.

- Give the planner the current and next section labels or roles. Optionally pass `vocal: true` when a role omits a vocal warning in the original label. Energy and progress are fractions. `index` counts accent opportunities. `recent` is an array of accent IDs, newest last.
- Pass finite `bpm` from 40 through 250 and positive `barsAhead`. The planner never schedules more than 32 beats ahead. Dry gestures need at least 1½ bars. Allow four bars for the longer builds and eight bars for a full hypnotic swell.
- Keep the original context until validation is complete. The validator rebuilds the permitted gestures and compares every step, including its label, lead, arguments, readbacks and order. Update history after performance. If only the previous gesture fits, leave that phrase alone.
- Native transitions, Trim, Outro and an approaching Trim get no accent. Possible vocals and a playing Drop restrict the options to a one-step high EQ or filter dip. No vocal, drop or cue inference is made from timing alone.

## What changes on the live deck

All steps use `deck: "out"`. Choose one gesture and one control at a time. The two-part Latin patterns use the same lane twice, with a confirmed return between the two parts.

| Style | Musical emphasis |
|---|---|
| Mainstage | Short drum lift or hat return in a groove. A dip in the lows creates room for the next heavy beat. |
| Festival | Raise the high-pass from −16 to −4 using an exponential curve, hold two beats and reopen over the final two. |
| Hard techno | Take the hats down to 30% over three beats and open over the last two. A brief roll can answer a driving groove. |
| Hypnotic | An eight-bar low-pass swell or six-bar fade of the highs. Let the entire return unfold over several bars. |
| Live edits | Soften the backing and reveal the melody over the last two bars. Leave likely lyrics clear. |
| Latin groove | Two short percussive gestures. The second enters a beat after the bar line and goes one step deeper. |

These are preferences. A quiet intro or break favours a wider, softer gesture. Builds resolve into the next one. The recent four accents influence selection. The scheduler controls rests and frequency.

## Control and recovery obligations

- `caps.eq === true` allows a single low, mid or high band. `eq.ramp` moves to 30–45% and `eq.restore` returns to the saved original. Both have an `eq.check` half a beat after arrival. Select only verified neutral, unowned controls. Finish deferred EQ checks in Swift before marking the gesture complete.
- Positive `filter` and `fx` flags allow `knob.filter` with a verified neutral start. Use 5% steps from 35–65%, with at least two beats per sweep. Each endpoint has a `knob.confirm` half a beat later. The last target is 50%.
- Positive `loops`, `rolls` and `quantize` allow one `loop.fill` during a groove clear of likely vocals and an approaching Drop. Size 4 repeats a half beat for one beat, ending at 0. Allow the existing 0.12-beat send-ahead. Skip a late press and verify the loop is off afterward.
- Positive `fx` plus the corresponding `songFXEcho` or `songFXReverb` allows the existing verified envelope at 20% wet. Echo targets −2, Reverb targets 0. Wet returns to zero before bypass. `fxtab.restore` starts the disabled sliders' one-beat return at −1 or −0.5. Swift must verify original readings, ownership and panel restoration. Do not infer success from a generated schedule.

Leave room through +2 for final checks. If the beat grid, live transport, masked deck, capability or ownership changes, Swift must withhold further optional steps. Recover only settings still owned under the live guard. Preserve any unconfirmed result in the report.

## Verification

`node --test Tests/solo.test.js` checks module loading, style differences, 672 dry combinations, confirmation timing, unavailable controls, role restrictions and altered plans. These checks do not measure AX latency, control restoration or audible results on djay.
