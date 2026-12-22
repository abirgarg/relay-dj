# Solo phrase accents

These gestures shape the middle of a song while the other deck is parked and masked. They use the filter, the EQ, short rolls and the free effects from djay's FX tab, and build into the song's own drops. Beat 0 is a phrase line that Swift has verified. The next mix always takes priority.

## When they play

`Engine+Solo.swift` looks for a line on a four-bar grid, counted from the start of the section that the line lies in.

- **Spacing:** 4 bars in Mainstage, Auto, Festival, Techno and Cuts, 8 in Latin and Live edits, 16 in Hypnotic.
- **Lines in the middle of a phrase** (every other one) get a short gesture of two bars at most: `short: true`.
- **During the tempo ride** accents play too. The engine retimes the bar grid from the tempo it has sent, because djay's display trails.
- **The section that counts** is the one the gesture plays in, not the one that plays while it is being planned.
- **Before a drop** the run-up stays free for the drop build, if the drop comes before the next mix.
- A gesture that can't play is skipped, and its `reason` goes into `songAccents` in the report and into the log.

## Planner contract

`planSoloAccent({style, role, nextRole, energy, progress, recent, index, caps, barsAhead, bpm})` returns `null` or `{id, name, steps}`. `validateSoloAccent(plan, ctx)` returns an empty array on success or an array of issues. Both functions are globals in JavaScriptCore and members of `RelayTechniques.solo`. The Node module exports both.

- Give the planner the current and next section labels or roles. Optionally pass `vocal: true` when a role omits a vocal warning in the original label. Energy and progress are fractions. `index` counts accent opportunities. `recent` is an array of accent IDs, newest last.
- Pass finite `bpm` from 40 through 250 and positive `barsAhead`. The planner never schedules more than 32 beats ahead. Dry gestures need at least 1½ bars. Allow four bars for the longer builds and eight bars for a full hypnotic swell. Pass `short: true` for a line in the middle of a phrase.
- Keep the original context until validation is complete. The validator rebuilds the permitted gestures and compares every step, including its label, lead, arguments, readbacks and order. Update history after performance. If only the previous gesture fits, leave that phrase alone.
- Native transitions, Trim, Outro and an approaching Trim get no accent. Under a likely voice only the bass and the hats move: a bass drop that comes back on the 1, a hat dip, or an echo of the last beat when the next section is instrumental. The soft styles keep to a barely audible shade. An instrumental Drop that plays on may get a stutter, an echo, a bass drop or gate chops at a phrase end.
- **Into the song's own drop** (`ownDrop`: the line is the end of the section, the next one is a Drop, or a chorus after an instrumental build) the planner may build with fast loops, gate chops, a flanger rise and an echo, all let go exactly on the 1. Pass `atEnd` and `barsAfter` (the bars left after the drop): fast loops need more than 16.

## What changes on the live deck

All steps use `deck: "out"`. Outside a drop build a gesture uses one control, or two that let go on the same line. The two-part Latin patterns use the same lane twice, with a confirmed return between the two parts.

| Style | In a groove | On a line in mid-phrase | Into the song's own drop |
|---|---|---|---|
| Mainstage | Echo answer, bass drop with a stutter, flanger rise and bass drop, gate chops, small drop | Gate chops, quick echo, last-beat roll, bass cut | Fast loops, flanger rise with fast loops, gate chops |
| Festival | Flanger rise and bass drop, small drop, echo answer, stutter | Quick echo, gate chops, bass cut | Flanger rise with fast loops, fast loops, flanger rise into an echo |
| Hard techno | Gate chops, stutter, drum lift, echo answer, bass drop | Last-beat roll, gate chops, bass cut | Fast loops, gate chops, flanger rise with fast loops |
| Hypnotic | Slow flanger swirl, eight-bar low-pass swell, echo answer | nothing | Flanger rise into an echo, gate chops |
| Live edits | Echo answer, stutter, the melody revealed over two bars | nothing | Quick loops, flanger rise into an echo |
| Latin groove | Echo answer, two short percussive gestures, bass cut | nothing | Quick loops, gate chops |
| Cuts | Gate chops, stutter, last-beat roll, echo answer | Last-beat roll, quick echo, gate chops | Quick loops, fast loops |

A **small drop** thins the song with a high-pass over four bars and stutters the last beat; everything returns on the 1. A **bass drop** takes the bass out for two bars, a **bass cut** for one, and both bring it back on the 1. In 73 measured songs a gap in the bass lasted 1.2 s at the median and 2.2 s at the upper quarter, so longer ones would sound like a fault. A held roll blocks the next step, so gestures with a roll start their way back 1½ beats before the line.

These are preferences. A quiet intro or break favours a wider, softer gesture. Builds resolve into the next one. The recent four accents influence selection. The scheduler controls rests and frequency.

## Control and recovery obligations

- `caps.eq === true` allows a single low, mid or high band. `eq.ramp` moves to 30–45% (bass drops go down to 10–15 %) and `eq.restore` returns to the saved original. Both have an `eq.check` half a beat after arrival. Select only verified neutral, unowned controls. Finish deferred EQ checks in Swift before marking the gesture complete.
- Positive `filter` and `fx` flags allow `knob.filter` with a verified neutral start. Use 5% steps from 35 to 70 %, with at least two beats per sweep, except the return of a small drop (1½ beats). Each endpoint has a `knob.confirm` half a beat later. The last target is 50%.
- Positive `loops`, `rolls` and `quantize` allow one `loop.fill` during a groove clear of likely vocals and an approaching Drop. Size 4 repeats a half beat for one beat, ending at 0. Allow the existing 0.12-beat send-ahead. Skip a late press and verify the loop is off afterward.
- Positive `fx` plus `echo`, `flanger` or `gate` allows that effect ([songfx](songfx.md)). An effect that doesn't answer is skipped and put back; the accent goes on without it.
- Fast loops into a drop also need the filter: the bass is thinned while they run.

Leave room through +2 for final checks. If the beat grid, live transport, masked deck, capability or ownership changes, Swift must withhold further optional steps. Recover only settings still owned under the live guard. Preserve any unconfirmed result in the report.

## Verification

`node --test Tests/solo.test.js` checks module loading, style differences, dry and effect combinations, drop builds, confirmation timing, unavailable controls, role restrictions and altered plans. These checks do not measure AX latency, control restoration or audible results on djay.
