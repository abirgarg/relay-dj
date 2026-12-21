# Filters and deck effects

## What djay exposes

On djay 6.0.2 the Filter slider moves in 5% steps. Neutral is 50%, higher values high-pass the signal and lower values low-pass it. Relay leaves Filter Effects and FX routing alone. The previous inventory observed Echo in slot 1, Flanger in slot 2 and Gate in slot 3. A DJ can change those assignments.

`knobCapabilities(deck)` checks the current deck's menus for `echo`, `flanger` and `gate`. For each effect Relay requires its exact checked name under **Deck N → FX → FX n Assignment**, an available assignment and toggle, and the **FX n Enabled** switch initially off. The FX preference must also be on. Relay repeats the checks at execution and never selects an effect. A missing, locked, unreadable, different or already active effect keeps its current state. The saved inventory has empty assignment submenus, so effects are unavailable on that snapshot. Earlier Echo and Brake checks predate these guards. The live probe still needs to verify assignment visibility, permission and switch readback for each effect.

## For the transition designer

Builders live in `RelayTechniques.knobs`. Each returns steps for an existing phrase-aligned move. Merge steps by beat, preserving the order of ties. Times are quarter-beat multiples relative to the swap. The standard instant-control lead applies.

| Builder with defaults | Placement and intent |
| --- | --- |
| `hpfOut({at: 0, beats: 8, to: 0.7})` | Ease up during the last two bars of the outgoing layer. Accepts 55–75% in 5% steps. The silent outgoing deck is restored by tidy. |
| `lpfIn({at: 0, beats: 16, from: 0.3})` | Reserve four beats before the opening sweep while the incoming channel is masked. Ease down for two beats, then open from 25–45% to neutral over the requested duration. |
| `echoThrow({at: 0})` | Catch the last beat at −1 and switch Echo off at +1. Keep the incoming channel open throughout the tail. |
| `build({at: 0, beats: 8, effect: "flanger"})` | Engage the outgoing effect at −8 and release at −1. Use `"gate"` only over an audible, steady incoming layer. |
| `brake({at: 1})` | Schedule on the outgoing deck **after** the crossfader reaches the incoming end. Allow one second for readback with no intervening steps, or make this the last step. |

- **Mainstage techno** pairs a 16-beat LPF opening with an eight-beat HPF rise and a bass swap on the one.
- **Hard techno** uses one short Gate build over an established kick layer. Keep the incoming deck audible through release.
- **Hypnotic** can open a mild 40% LPF over 32 beats and lift the outgoing deck to 60% over 16 beats.
- **Festival** can use one last-beat Echo throw or a Flanger build. Keep a planned drop cut independent of effect availability.
- Leave at least half a beat after every sweep for its confirmation. Keep the incoming filter neutral at plan time. Avoid overlapping effects on the same deck. Never rely on an effect to provide overlap or to cover a transport gap.

## Runner and restoration

`knob.filter` takes `{to, beats, curve}` on `in` or `out`. It starts a non-blocking automation lane. The builders emit `knob.confirm {to}` half a beat after arrival to check that same goal with a fresh reading. Generic `lane.ramp` for filter delegates to `performFilterLane` and can request `wait: 1` for a synchronous check. Every sweep saves the first original before starting. A target unreachable from that original in 5% steps fails before a write. Legacy `filterStep` and `filterReset` use the same ownership and readback.

`fx.on` and `fx.off` take one string, `echo`, `flanger` or `gate`, on `out`. Legacy `fxOn` and `fxOff` use Echo. Only Relay-owned switches are released. Missing readback after a write raises an error and retains ownership for guarded cleanup. If an assignment changes or the guard fails, Relay leaves that control alone. `fx.brake` and legacy `brake` require a playing outgoing deck, a fully crossed fader, an available Brake command and a playing incoming deck with time left and an open signal path. A skipped brake leaves normal handoff cleanup in charge. A sent brake must read back stopped with the incoming deck still playing.

`extrasKnobs` checks both filter directions and eligible switches on both paused decks and restores them. It never starts playback or presses Brake. Verify Brake separately during a covered handoff. Inspect evidence for skipped or unavailable controls before claiming live coverage.

## Additional moves

Explicit `echoThrow({at, beats, caps})` schedules a timed switch and release. `gateBuild` and `flangerSweep` reserve slots 3 and 2 respectively. Capability data must affirm that a slot is safe. Never combine these menu accents with a Song FX tab move on the same deck. The measured snapshot only established a free Echo in slot 1, with no current assignment checkmark. With that snapshot, all three builders are skipped at runtime.

`breathe({at, deck, depth: 0.1, every: 8, beats: 32})` eases back and forth from the original cutoff. Depth must be a nonzero 5% multiple through ±20%. Use whole cycles and keep the lane free until the return is confirmed. `lowpassIntro` opens in two stages. `filterRise` and `tensionBuild` fit the end of a phrase. Run `knobViolations(steps)` on the combined score for overlaps, abrupt audible changes, unpaired effects and residual filters.
