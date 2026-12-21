# EQ sweeps and exchanges

djay 6.0.2 exposes Low EQ, Mid EQ and High EQ per deck as AX percentage sliders. The controls read 50% at neutral and 0% at kill. The existing kill shortcuts toggle each band. The 21 Dec paused probe measured a 5% step on each band. Timing still needs a live mix. Relay uses the automation lane's learned quantum and never changes EQ Type.

## Step vocabulary

Use the following object arguments. Beat positions are relative to the key moment. All controls use the runner's instant-control lead. A single-band step targets `in` or `out`.

| Step | Arguments and behavior |
| --- | --- |
| `eq.ramp` | `{band, to, beats:4, curve:"sCurve"}` starts a nonblocking sweep. Band is low, mid or high. Values range from 0 to 1. For a full cut allow at least one beat and use an eased curve. |
| `eq.restore` | `{band, beats:4, curve:"sCurve"}` sweeps back to the saved reading. |
| `eq.swap` | `mix` with `{band, floor, beats:1}` starts two complementary ramps together. The incoming deck must already be ducked by Relay to the floor. Bass swaps start at beat zero. |
| `eq.trade` | `{bands:"mid,high", floor:0.3, beats:8, curve:"sCurve"}`. Pair the outgoing duck with a return to each saved incoming level. Prepare the incoming bands first. |
| `eq.carve` | `{band:"mid", depth:0.45, beats:4}` dips an original level by a fraction to clear space for a vocal. |
| `eq.check` | `{band}` verifies the pending endpoint on one deck or both for `mix`. Schedule a quarter beat after the sweep. An early check defers to the handoff. |
| `eq.stab`, `eq.release` | Separate `{band}` steps toggle a brief rhythmic cut and return to the pre-stab value. Keep both steps together. |

The first change saves the actual knob value in `originalEQ`. A stab during a settled duck preserves that duck on release. Relay leaves existing kills alone. Classic kill and restore commands share this ownership tracking. Tidy and session cleanup stop owned ramps and restore the first reading, retaining failed restores for retry. Verification uses actual slider readings within 0.6 of a learned step. The paused extras check sweeps each band on deck 2 and back. It records the learned step as `eqStep`.

The move runner should call `try await finishEQMoves()` after the timed steps to drain any checks still pending. Use `startEQSweep(_:_:to:beats:beat:curve:)` for generic EQ lane dispatch so the original is saved.

## Round 2 builders

Use `highsFirstEntry({entry:-32})` or `hypnoticWeave({bars:16})` for an entire paired exchange. The weave also supports 8 or 32 bars. `bassSwapOn1` uses a one, two or four beat exchange. `midTrade`, `pumpBass` and `eqFadeOut` are optional accents. Test combined schedules with `eqViolations(steps,{inAudibleAt,outSilentAt})`. The validator flags hard cuts, long stabs, double bass and unrestored bands. Preserve an owner's off-centre settings by targeting only values reachable in 5% steps. The paused extras check compares the final readings to the exact original values.

## For the transition designer

Use `RelayTechniques.eq` when both decks have readable, enabled EQ and no user kills. Each builder takes one options object and returns timed steps. Keep positions and lengths on the quarter-beat grid. Include the checks when budgeting a move.

- `sweep({at:0, deck:"out", band:"low", to:0.2, beats:8, curve:"sCurve"})` ducks a band. Supply the destination. Curves include linear, easeIn, easeOut, sCurve, exp and log.
- `restore({at:0, deck:"in", band:"low", beats:8, curve:"sCurve"})` reopens a duck smoothly.
- `bassSwap({at:0, beats:1, prep:-32})` ducks incoming bass to 5% over four beats at prep. On the one, the incoming bass returns as the outgoing bass falls to 5%. Prep defaults to 32 beats before the swap.
- `trade({at:-16, band:"mid", beats:8, prep:-32, floor:0.3})` exchanges mids or highs using the same four-beat prep. Prep defaults to 16 beats before the exchange.
- `stab({at:-0.5, deck:"out", band:"mid", beats:0.5})` cuts one band for a quarter beat to one beat. Reserve this for a deliberate accent while the other layer remains audible.

Start prep before bringing the incoming channel up. Keep both channels audible through the swap and take the outgoing channel fully down before tidy. Leave at least eight bars for a layered overlap. Avoid overlapping commands on the same band, cutting both kicks together, or stabbing a moving knob. If sweeps are unavailable, omit EQ steps and use the faders.

| Style | Suggested sequence |
| --- | --- |
| Mainstage techno | Duck incoming lows and mids at −32, trade mids at −16, swap bass on 0. |
| Hard techno | Trade highs early, stab outgoing mids on the last offbeat, then exchange kicks on 0. |
| Hypnotic | Layer for 16–32 bars, trade highs over 16 beats and widen the bass exchange to four beats. |
| Festival | Open mids for the incoming hook, then swap bass at the drop with both channels up. Skip a prepared exchange for an unlayered drop cut. |
