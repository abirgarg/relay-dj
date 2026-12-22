# Effects from djay's FX tab

Relay plays three effects from djay's FX tab: **Echo**, **Flanger** and **Gate**. All three are free. They go on the outgoing deck during a mix, or on the only playing deck between mixes.

Files: `Mac/Aspects/SongFX.swift`, `Mac/techniques/songfx.js`, `Tests/songfx.test.js`.

## What djay shows (measured live on 6.0.2, 22 Dec)

- The effect controls exist only while the **FX bar** is open. Its switch is one of four view switches in the toolbar (help text `FX Bar`, value 0 or 1).
- With the bar open, each deck N has three slots n:

| Control | Role | Values |
|---|---|---|
| `Echo, FX 1, Deck N`, `Flanger, FX 2, Deck N`, `Gate, FX 3, Deck N` | button that names the effect in the slot | read only, never press it |
| `Enabled, FX n, Deck N` | button | `Active` while on |
| `Wet/dry, FX n, Deck N` | slider | 5 % steps, 100 % by default |
| `Parameter, FX n, Deck N` | slider | 5 % steps |
| `FX n Parameter minus` / `plus, Deck N` | buttons | walk the divisions |
| `FX n Parameter, Deck N` | text | the division, for example `1 BEAT` |

- Echo divisions: 1/16, 1/8, 1/4, 1/2, 3/4, 1 beat. Gate: 1/16, 1/8, 1/4, 1/2, 1 beat. The flanger has none: its parameter is a plain slider.
- **Deck N ▸ FX ▸ FX n Assignment** lists what the effect plays on (Deck, Drums, Harmonic, Vocals), **not** which effect it is. Relay used to look for "Echo" there, so no effect was ever played (finding L24). It now only checks that `Deck` is ticked. The other three are stems and stay untouched.
- Never press `Previous`/`Next, FX n`, `Manual FX` or `Instant FX`: they change the owner's effect selection.

## How they sound (recorded and measured)

| Effect | Result | What follows from it |
|---|---|---|
| Echo | Keeps the dry sound, falls 6 dB per beat, and rings on after a slam, after it is switched off and after the deck is paused | It only rings if it hears the old song **before** the crossfader takes that song away |
| Flanger | Keeps the level | Safe over any instrumental layer |
| Gate | Locked to the beat: open for the first half of each division, silent for the second half at 100 % wet | Needs the other song underneath, or a drop to lead into |

## Builders (`RelayTechniques.songfx`)

Each returns steps for the outgoing deck, or an empty list if this deck has not proven the effect (`caps.echo`, `caps.flanger`, `caps.gate`, and `caps.fx` not false). `at` is the beat on which the effect ends.

| Builder | Defaults | You hear |
|---|---|---|
| `echoOut({at, beats, wet, rate, release})` | 2 beats, 70 %, 1 beat | The last beats ring over the new song |
| `gateBuild({at, beats, wet})` | 8 beats, 100 % | Half-beat chops that double their speed half way and stop on `at` |
| `gateOut({at, beats, wet, rate})` | 8 beats, 90 %, 1/2 beat | Even chops while the old song fades out |
| `flangerRise({at, beats, wet})` | 16 beats, 70 % | A jet sweep that grows and lets go on `at` |
| `swirl({at, beats, wet})` | 32 beats, 35 % | One slow swell up and back |

`fxViolations(steps, ctx)` checks every plan: one use of each effect per move, two beats between setting it up and switching it on, ranges and divisions, switched off before the deck stops, at most two effects at once, no echo with a gate, and no gate over silence (`fx-gap`) unless it leads into a proven drop.

## Where they play

- **Into a drop or cut** (drop swap, switch-up, tension build, anthem rise, phrase cut): a flanger rise or gate chops before the 1, then an echo of the last two beats over the new song.
- **At the end of a blend** (`leave` in `Planner.js`): echo, dotted echo, chops or a swirl. The crossfader waits until the effect has caught the old song, then closes underneath it. Two mixes in a row don't use the same exit.
- **Hypnotic blends**: a slow swirl under the mid trade and a dotted echo of the old percussion.
- **Between mixes**: short accents on phrase lines and builds into the song's own drops ([solo](solo.md)).

## Steps

All with `deck: "out"` and `arg.effect` = `echo`, `flanger` or `gate`.

| Step | Fields | What Swift does |
|---|---|---|
| `fx.set` | `wet`, and `rate` or `param` | While the effect is off: remember the owner's settings, move the sliders, step the division |
| `fx.on` | | Check that the sliders have arrived, one press, read back |
| `fx.ramp` | `lane` (`wet` or `param`), `to`, `beats`, `curve` | An automation lane in 5 % steps |
| `fx.rate` | `rate` | Step the division with minus and plus |
| `fx.off` | | One press; the menu's `FX n Enabled` is the fallback |

- **Set-up** (`prepareEffects`): once per set, while the first song plays alone, so it adds nothing to the start. Relay opens the FX bar only if no other djay panel is open, finds each effect by name, and requires it to be switched off, readable and assigned to `Deck`.
- **Effects are decoration.** One that doesn't answer is skipped, reported as `skipped · …` and put back. It never stops the music. After two misses it is left alone for the rest of the set.
- **Putting back** (`tidySongFX`, `cleanUpSongFX`): switch off, wait 2.6 s for an echo to fade, then return division, wet level and parameter to the owner's settings. `closeEffectsBar` closes the bar last, and only if Relay opened it.
- Release, a takeover or a cancelled set stops all input, including the way back.

## Verification

- Offline: `Tests/songfx.test.js` (builders, validator, the Swift handler with simulated controls, slow and missing readings, takeover, exact return), `Tests/safety.test.js` (the exact list of controls that effects may press) and the style runner.
- Live: names, divisions, switches, slider steps and sound were measured with scratch probes on 22 Dec. **Not yet proven live:** these effects inside a Relay set, and changing the gate's division while it is on.
