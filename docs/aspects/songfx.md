# Song FX on a deck

## What djay exposes

The saved djay 6.0.2 inspection shows an `FX, Deck N` button with help text “Shows options”, a separate toolbar `FX Bar` toggle at 0, and three deck FX Enabled and Assignment menu paths. The saved assignment submenus were empty. The deck button had no selected-state proof. No free effect, beat slider or wet/dry increment was verified on that surface. The 5% measurements for the mixer do not establish the FX increments.

The saved paused check `837E06A7` opened and restored the shared toolbar twice in 0.820 s of discovery. On both decks Relay found `FX 1 Parameter` and `FX 3 Parameter` by description. That report did not distinguish absent controls from duplicates or establish slider roles. It could not verify any assignment, wet/dry, beat setting, switch or reversible deck tab. **Gate, Echo and Reverb remain unavailable on that evidence.** No safe writable aliases have been established.

## Paused discovery and reporting

- A regular set may call `try await discoverSongFX(budget: 0.8)` once before Play when Relay owns both loaded songs, both decks are paused, FX is enabled and startup has time left. Skip a live adoption. Pass a smaller budget when necessary. The final 0.25 s is reserved for reversal and rescanning. Budgets at or below that reserve skip discovery. The limit is soft because a dispatched AX operation and verified restoration may take longer.
- The shared toolbar is checked once for both decks, using independent deck and slot descriptions. Each deck tab still needs a separate selector. Before every discovery input Relay checks both owned titles, Apple Music, both paused transports and the guarded link. A takeover stops even restoration. The prior view must be confirmed before an accent can be planned.
- Only `--extras` records `songFXInventory.before` and, when accessible, `songFXInventory.tab.1`, `songFXInventory.tab.2` and `songFXInventory.bar`. Each contains `controls` and `truncated`. The bounded scan skips library tables and menus, reports visible AX roles, allowlisted control labels, lock indicators and on/off/unknown switch readings. Unrecognized sliders use a fixed placeholder. It never emits raw titles, help, identifiers or free-form values. The label vocabulary includes possible alternate spellings for diagnosis only. A false lock flag confers no entitlement.
- `songFX.<deck>.<view>.<slot>` separates missing, hidden, ambiguous, locked and identified controls. Compare the panel `switch` with `menuSwitch` during extras. A disagreement, missing assignment or absent explicit free marker blocks all slot writes.

## Requirements for a usable slot

The implementation treats the following as a **runtime acceptance contract**, pending a paused check. A layout that fails a check leaves the musical transition intact without the accent.

- The deck tab must have explicit selection state. To switch away from a prior view, Relay needs one selected, safe, directly pressable tab and a way to confirm both selections. It skips unknown prior views and pop-ups. A separately identified toolbar FX Bar can be opened when its other three toggles are off. Both views require the same deck-specific slot proof.
- Every control must have a unique visible deck and slot description, such as `FX 2 Assignment, Deck 1`, with the corresponding Enabled, Wet/Dry and Parameter roles. Gate and Echo also require a Beats slider. An absent, ambiguous, locked or unrecognized control is ineligible.
- The assignment must match a checked, accessible menu leaf for this deck and slot. The assignment must explicitly say “(Free)” or the assignment or matching menu leaf must have help text “Free”. Names, slot order, an unlocked-looking UI and previous availability are insufficient. Each usable slot is already assigned, switched off in both views and tied to the loaded Apple Music source. The selector is read-only. Relay preserves the assignment and verifies it again on return. It cannot safely recover hidden effect-specific defaults after reassigning a slot.
- With both decks paused, `discoverSongFX(budget:)` measures one inward step and its inverse on each percentage slider separately. Both must return exactly and move by five percentage points. Off-grid positions are skipped. A beat control can stay at the requested division or move by one adjacent step while disabled, with target and restoration readback. Discovery stops starting new work when its budget runs out and finishes restoration. The default budget is 20 seconds.
- `extrasSongFX` also checks activation and deactivation against the switch and menu, exercises both lanes, and confirms the original levels, division, assignment and view. A skip is never proof of support. Reports include `songFXDiscoverySeconds`, `songFXExtrasSeconds`, per-slot status and measured deltas, and `songFXCapabilities` in deck order. Other effects need independent evidence before use.

## For the transition designer

Merge `songFXCapabilities(out)` into the outgoing deck's capabilities. Use the matching effect flag below. `songFXTab`, `songFXBar`, `songFXSlot1`–`songFXSlot3`, `songFXWetDry`, `songFXParameter` and `songFXBeats` summarize measured controls. A flag does not authorize a write. The runtime checks the current assignment, free marker, levels and switch again.

All builders are under `RelayTechniques.songfx`. Each accepts `{ at = 0, caps, wet }`, returns an array of outgoing steps and returns an empty array without its explicit capability. Place `at` on a quarter beat, usually the phrase boundary. Wet is optional, from 0.15 through the listed maximum in 0.05 steps.

| Builder | Capability | Prepare / on / dry off, relative beats | Maximum wet | Suggested use |
|---|---|---|---|---|
| `gateChop` | `songFXGate` | −8 / −4 / −0.5 | 0.35 | Hard techno or Mainstage build with the incoming groove already audible. The half-beat gate clears before the downbeat. |
| `echoTail` | `songFXEcho` | −6 / −2 / +1 | 0.25 | Festival or Mainstage vocal exit with a one-beat echo. Allow the outgoing deck to run through the release. |
| `reverbWash` | `songFXReverb` | −12 / −8 / −0.5 | 0.30 | Hypnotic breakdown. Open the space over a bar, leave room for the incoming bass and dry out before the drop. |

Use one accent over an independently viable overlap. Leave the full envelope inside the move. Do not overlap it with another deck FX operation, a pad view switch, a brake, or an early pause. Keep event order at identical beats. Gate requires an audible playing incoming layer with at least 40% fader share. A skip must never create a hole in the arrangement.

## Steps and ownership

All steps use `deck: "out"` and `arg.effect` equal to `gate`, `echo` or `reverb`. The planner cannot name an arbitrary control or force a slot.

1. `fxtab.prepare` takes `rate` 0.5 for Gate or 1 for Echo. Omit it for Reverb. Resolve the verified slot, save its exact current state, select the division while disabled, then ease wet/dry to 10% and parameter to 25% over three beats.
2. `fxtab.on` verifies arrival, coverage and the switch. If preparation was unavailable or the activation conditions do not hold, skip the accent.
3. `fxtab.ramp` takes `parameter` (`wetDry` or `parameter`), `to`, `beats` (0.5–16) and `curve`. The two slider lanes run concurrently. The parameter is capped at 50%. A second target on one lane requires confirmed arrival.
4. `fxtab.off` checks dry arrival and verifies bypass. `fxtab.restore` starts returning the disabled sliders. Tidy after handoff and guarded cleanup cancel only the owned FX lanes, finish the exact return and confirm the original view. Every slider step checks the expected level and beat setting. A manual change prevents a queued step or cleanup from overwriting that setting. A lost guard stops further input and an unverifiable return is reported as a failure.

`Tests/songfx.test.js` checks the builders, envelope timing, capability gates, interrupted readbacks and both deck directions offline. Synthetic toolbar fixtures cover the incomplete slot pattern above, hidden and duplicate controls, redaction, a bar already open, operator takeover and exact restoration. These simulations do not establish entitlement, audibility or live AX behavior.
