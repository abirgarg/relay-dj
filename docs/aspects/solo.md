# Solo phrase accents

These gestures shape the middle of a song while the other deck is parked and masked. They use the filter, the EQ, short rolls and the free effects from djay's FX tab, and build into the song's own drops. Beat 0 is an eight-bar phrase line already verified by Swift. A timing estimate alone cannot authorize an accent. The handoff takes priority.

## Planner contract

`planSoloAccent({style, role, nextRole, energy, progress, recent, index, caps, barsAhead, bpm})` returns `null` or `{id, name, steps}`. `validateSoloAccent(plan, ctx)` returns an empty array on success or an array of issues. Both functions are globals in JavaScriptCore and members of `RelayTechniques.solo`. The Node module exports both.

- Give the planner the current and next section labels or roles. Optionally pass `vocal: true` when a role omits a vocal warning in the original label. Energy and progress are fractions. `index` counts accent opportunities. `recent` is an array of accent IDs, newest last.
- Pass finite `bpm` from 40 through 250 and positive `barsAhead`. The planner never schedules more than 32 beats ahead. Dry gestures need at least 1½ bars. Allow four bars for the longer builds and eight bars for a full hypnotic swell.
- Keep the original context until validation is complete. The validator rebuilds the permitted gestures and compares every step, including its label, lead, arguments, readbacks and order. Update history after performance. If only the previous gesture fits, leave that phrase alone.
- Native transitions, Trim, Outro and an approaching Trim get no accent. Possible vocals and a playing Drop stay clean: a one-step high EQ or filter dip at most, or an echo of the last beat when the next section is instrumental. No vocal, drop or cue inference is made from timing alone.
- **Into the song's own drop** (`ownDrop`: the line is the end of the section, the next one is a Drop, or a chorus after an instrumental build) the planner may build with fast loops, gate chops, a flanger rise and an echo, all let go exactly on the 1. Pass `atEnd` and `barsAfter` (the bars left after the drop): fast loops need more than 16.

## What changes on the live deck

All steps use `deck: "out"`. Outside a drop build, one gesture and one control at a time. The two-part Latin patterns use the same lane twice, with a confirmed return between the two parts.

| Style | In a groove | Into the song's own drop |
|---|---|---|
| Mainstage | Echo answer, gate chops, flanger swell, drum lift, hat return | Fast loops, flanger rise with fast loops, gate chops |
| Festival | Flanger swell, echo answer, high-pass rise from −16 to −4 | Flanger rise with fast loops, fast loops, flanger rise into an echo |
| Hard techno | Gate chops, echo answer, hats down to 30 % and back, a last-beat roll | Fast loops, gate chops, flanger rise with fast loops |
| Hypnotic | Slow flanger swirl, eight-bar low-pass swell, echo answer | Flanger rise into an echo, gate chops |
| Live edits | Echo answer, the melody revealed over the last two bars | Quick loops, flanger rise into an echo |
| Latin groove | Echo answer, two short percussive gestures | Quick loops, gate chops |
| Cuts | Gate chops, a last-beat roll, echo answer | Quick loops, fast loops |

These are preferences. A quiet intro or break favours a wider, softer gesture. Builds resolve into the next one. The recent four accents influence selection. The scheduler controls rests and frequency.

## Control and recovery obligations

- `caps.eq === true` allows a single low, mid or high band. `eq.ramp` moves to 30–45% and `eq.restore` returns to the saved original. Both have an `eq.check` half a beat after arrival. Select only verified neutral, unowned controls. Finish deferred EQ checks in Swift before marking the gesture complete.
- Positive `filter` and `fx` flags allow `knob.filter` with a verified neutral start. Use 5% steps from 35–65%, with at least two beats per sweep. Each endpoint has a `knob.confirm` half a beat later. The last target is 50%.
- Positive `loops`, `rolls` and `quantize` allow one `loop.fill` during a groove clear of likely vocals and an approaching Drop. Size 4 repeats a half beat for one beat, ending at 0. Allow the existing 0.12-beat send-ahead. Skip a late press and verify the loop is off afterward.
- Positive `fx` plus `echo`, `flanger` or `gate` allows that effect ([songfx](songfx.md)). An effect that doesn't answer is skipped and put back; the accent goes on without it.
- Fast loops into a drop also need the filter: the bass is thinned while they run.

Leave room through +2 for final checks. If the beat grid, live transport, masked deck, capability or ownership changes, Swift must withhold further optional steps. Recover only settings still owned under the live guard. Preserve any unconfirmed result in the report.

## Verification

`node --test Tests/solo.test.js` checks module loading, style differences, dry and effect combinations, drop builds, confirmation timing, unavailable controls, role restrictions and altered plans. These checks do not measure AX latency, control restoration or audible results on djay.
