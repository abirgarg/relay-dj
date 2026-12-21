# Crossfader

djay exposes a percentage slider. Its shortcuts jump to either end or centre and step by 2%. Relay leaves the user's mixer curve and Crossfader FX untouched. The shape controls travel over time. Actual loudness also depends on djay's mix curve and the two channels.

## Steps and builders

Use `RelayTechniques.crossfader` in the planner. Each builder returns fresh mixer steps on a quarter-beat grid. Targets are relative to the incoming song in either direction. Zero selects outgoing, 0.5 centres the mix, and one selects incoming. The generic `lane.ramp` uses absolute deck positions.

| Builder with defaults | Result |
|---|---|
| `ramp({at:-32, beats:32, to:1, curve:"sCurve"})` | `xf.ramp` takes `{beats,to,curve}`. Travel starts at the observed position. The target rounds to 2% and duration must be at least one beat. |
| `ride({at:-32, beats:16, hold:16, exit:16, curve:"sCurve"})` | Two ramps reach centre at −16, hold there until zero and complete the exit at +16. |
| `cut({at:0, to:1})` | `xf.cut` takes `{to}` of 0 or 1. Both sides must already contribute at the crossfader. |
| `slam({at:0})` | `xf.slam` takes `{to:1}`. Reserved for a planned drop at beat zero. |
| `stab({at:-2, beats:0.5, to:0})` | `xf.cut` with `stab:1` requires centre. Isolate one deck for ¼ to 1 beat, then use a one-beat ease-out ramp to restore centre. |

Use `sCurve` for a slow entrance and landing, `sharp` for late acceleration (cubic), or `constantPower` for a sine-shaped entrance. Linear, quadratic and cubic variants use `linear`, `easeIn`, `easeOut`, `exp` and `log`.

Each step returns immediately after scheduling or pressing. The destination must be playing with its line fader open. Start playback early enough to confirm it. Tick verification records incoming-relative readings in `faderPath` and outcomes in feature evidence. Reversed, stalled or missing readings fail the move. The runner drains the last pending movement before pausing the outgoing deck. Cleanup cancels automation and leaves the live position alone. The paused feature check requires an endpoint and returns to that side.

## For the transition designer

- **Mainstage techno** pairs the default ride with a bass swap on the one.
- **Hard techno** can isolate the outgoing kick with a stab during a centre hold. Allow at least one extra beat after the return ramp before another cut.
- **Hypnotic** can extend the ride to 32 beats in, 32 held and 32 out over compatible percussion.
- **Festival** can slam into a confirmed playing drop at zero. Reserve the short overlap exception for this planned drop.
- Otherwise layer for at least eight bars. Keep one bass source and check channel gain and EQ separately. An open line fader alone cannot prove audible signal.
- Leave readback time between movements. Never overlap two crossfader owners, including a generic lane, legacy fade or djay transition. A stab needs a centre hold, followed later by a full exit.

## Round 2

- `xf.curve` selects a readable Mixer → Crossfade Curve entry while parked at a side. Select `curveFor(style, {at})` before the first blend and allow at least a bar for readback. Each menu entry is checked. The original is restored only when Relay still owns the current setting. A user's later change takes priority.
- `stabs({at:-8,beats:4,every:0.5,gate:"in",bpm:140})` schedules `xf.stab` from a measured centre hold. The shared tick alternates isolation and centre. The shortest permitted time between keys is 80 ms. Every stroke must be observed before the next, including the last return. Missing strokes and late bursts fail. Keep a spare beat before the next crossfader step. Other lanes continue throughout.
- `blendIn`, `blendOut`, `centreHold`, `slamOn1` and `xfViolations` support the designer. Use one continuous owner and no jumps out of silence. A slam requires an explicit mapped drop. Never apply a Cut mixer curve to a ramp.
- The paused feature check tries a reversible curve change and a ride with repeated stabs. This build still needs actual djay readback in both directions.
