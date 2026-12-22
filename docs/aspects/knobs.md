# Filters and the brake

The effects from djay's FX tab (Echo, Flanger, Gate) have their own page: [songfx](songfx.md).

## What djay exposes

On djay 6.0.2 the Filter slider moves in 5% steps. Neutral is 50%, higher values high-pass the signal and lower values low-pass it. Relay leaves Filter Effects alone.

## For the transition designer

Builders live in `RelayTechniques.knobs`. Each returns steps for an existing phrase-aligned move. Merge steps by beat, preserving the order of ties. Times are quarter-beat multiples relative to the swap. The standard instant-control lead applies.

| Builder with defaults | Placement and intent |
| --- | --- |
| `hpfOut({at: 0, beats: 8, to: 0.7})` | Ease up during the last two bars of the outgoing layer. Accepts 55–75% in 5% steps. The silent outgoing deck is restored by tidy. |
| `lpfIn({at: 0, beats: 16, from: 0.3})` | Reserve four beats before the opening sweep while the incoming channel is masked. Ease down for two beats, then open from 25–45% to neutral over the requested duration. |
| `filterRise({at: 0, beats: 16, to: 0.75, release: 0})` | Festival rise: barely moving at first, steepest in the last bar, landing on the drop. |
| `liftIntoDrop({at: 0, beats: 8, to: 0.65})` | Under fast loops: the bass thins out while they run (a loop doubles the kick), and the full sound is back exactly on the drop. |
| `lowpassIntro({at: 0, beats: 32, from: 0.3})` | Opens in two stages, the top end arrives with the swap. |
| `breathe({at, deck, depth: 0.1, every: 8, beats: 32})` | Eases back and forth from the original cutoff. Depth is a nonzero 5% multiple through ±20%. Use whole cycles and keep the lane free until the return is confirmed. |
| `brake({at: 1})` | Schedule on the outgoing deck **after** the crossfader reaches the incoming end. Allow one second for readback with no intervening steps, or make this the last step. |

- **Mainstage techno** pairs a 16-beat LPF opening with an eight-beat HPF rise and a bass swap on the one.
- **Hypnotic** can open a mild 40% LPF over 32 beats and lift the outgoing deck to 60% over 16 beats.
- Leave at least half a beat after every sweep for its confirmation. The only filter that may open at once is the outgoing one, on a proven drop (`dropAt` in `knobViolations`).
- Run `knobViolations(steps)` on the combined score for overlaps, abrupt audible changes and residual filters.

## Runner and restoration

`knob.filter` takes `{to, beats, curve}` on `in` or `out`. It starts a non-blocking automation lane. The builders emit `knob.confirm {to}` half a beat after arrival to check that same goal with a fresh reading. Generic `lane.ramp` for filter delegates to `performFilterLane` and can request `wait: 1` for a synchronous check. Every sweep saves the first original before starting. A target unreachable from that original in 5% steps fails before a write. Legacy `filterStep` and `filterReset` use the same ownership and readback.

`fx.brake` and legacy `brake` require a playing outgoing deck, a fully crossed fader, an available Brake command and a playing incoming deck with time left and an open signal path. A skipped brake leaves normal handoff cleanup in charge. A sent brake must read back stopped with the incoming deck still playing.

`extrasKnobs` checks both filter directions on both paused decks and restores them. It never starts playback or presses Brake.
