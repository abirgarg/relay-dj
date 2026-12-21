# Jog and pitch correction

The 21 December inventory shows Pitch Bend buttons, but their free availability, direction, effect and release are unverified. The jog wheel exposes no AX action. Relay uses the measured 0.1% tempo shortcuts. Each step can temporarily shift one deck by one increment. At native speed a 1.5 s pulse gains or loses about 1.5 ms. A later grid reading determines whether another pulse is warranted. Verified pitch travel alone cannot prove audible alignment.

## Steps and builders

Use `RelayTechniques.jog`. Each builder returns an array. Beat positions are relative to the transition boundary and snap to quarter beats. The default target is `in`. Use `out` to affect the outgoing deck.

| Builder | Live behavior |
|---|---|
| `align({at, deck, toleranceMs, label})` | `jog.align` checks once. The minimum tolerance is 15 ms plus measured uncertainty. |
| `bend({at, deck, dir, ms, label})` | `jog.bend` accepts +1 to speed up or −1 to slow down. Only a matching measured direction can trigger it. Duration defaults to 1500 ms and is capped there. |
| `watch({from, beats, everyBars, deck, toleranceMs})` | `jog.watch` checks at the start. Explicit `jog.check` steps remeasure on beat two every requested number of bars, default one. No background timer persists. |
| `forLayer({from, beats, sync, bpmA, bpmB, toleranceMs})` | Skips synced layers and waits 32 beats for grid observations. Schedules a watch if projected drift including rounding reaches tolerance, otherwise one alignment check. |

`driftPerBar` and `needsWatch` estimate scheduling needs from tempo. `phaseFix` estimates possible phase gain for a hypothetical bend. Its optional press and size parameters are for offline calculations only.

## Evidence and restoration

Every live decision requires fresh `phraseDrift` with `canCorrect`. Positive offset means incoming late. The incoming deck speeds up or the outgoing deck slows down. The handler rejects potential beat slips and checks song ownership, both SYNC readings, target Key Lock, pitch range and tempo automation. No step changes SYNC or Key Lock. Planned direction, tempo differences and prior checks cannot authorize a pulse.

The runner reserves 320 ms for readback and scheduling, skips windows with under 120 ms left for travel and samples both grids during the pulse. It verifies the temporary pitch before reversing and checks the original value after reversal. If ownership, pitch or SYNC changes, it refuses a blind inverse. Cleanup can verify an outstanding return without repeating the inverse. An interrupted pulse can leave pitch displaced when control is lost. Check for unverified restoration in the report.

Paused extras test both directions on deck 2 and check return after each pulse. They skip an unavailable lane and stop on unresolved pitch. The offline Swift simulation covers direction, short windows, missing drift, unavailable SYNC readings, missed keys and takeover. Actual timing, restoration and the next measured offset still need djay verification.

## For the transition designer

- Mainstage techno and festival moves can place a single check in an exposed percussion layer with room before the bass swap or drop.
- Hard techno can give the incoming deck a check after the loop releases and both display grids settle.
- Hypnotic blends can use a watch through a long unsynced overlap.
- Keep checks clear of simultaneous cuts and tempo changes. Never unlock SYNC for a jog or rely on these small pulses to repair a beat slip.
