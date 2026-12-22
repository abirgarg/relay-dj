# Trigger pads

## What djay exposes

The [djay 6.0.2 inventory](../djay-controls.md) found eight cue buttons in one layout and none on deck 2 in another. A blank button value does not establish an empty slot. The measured controls expose no verified way to identify one unchanged cue and erase it individually. **Temporary cue placement, recall and deletion are disabled on this build of djay.** The planner cannot enable them. Relay leaves the pad page, Edit, Magic Cue Points and Quantize Cues alone.

The paused feature check records counts and flags in `padDeck1` and `padDeck2`. The count stops at the first missing, hidden or zero-size button. An advertised delete action is diagnostic only. No raw values, song metadata or cue IDs enter reports. Run this hook after both loads with the crossfader at an endpoint, before playback. When the silent deck is at the beginning in Phrase mode, the check verifies one forward jump and a return to the same opening clock, label and countdown. An arbitrary paused position cannot be restored precisely, so the check skips it.

## For the transition designer

Use `RelayTechniques.pads`. The entry is the zero-based **raw** section index including any initial Trim. Keep the handoff plan's entry identical. The structure mapper should already have cued the entry on the masked incoming deck. A phrase boundary is a multiple of eight bars from its first musical downbeat.

| Builder | Steps and timing |
|---|---|
| `prepare({ at: -8, entry, role: "drop" })` | Optional `pad.prepare` on the incoming deck, at least four beats before the key moment on a bar line. Roles are `drop`, `build` and `hook`. Omitting entry checks the current section. |
| `cueDrop({ at: 0, entry, quantize: true, ready: 8 })` | Required `pad.prepare` `ready` beats early (12 in the switch-up, so that a flanger or loops can run after it), followed by one normal incoming `play` with a 0.3-beat lead. Use on beat zero or an earlier multiple of 32 beats. Include no duplicate Play. |
| `stab({ at: -1, deck: "out", rolls: true })` | `pad.stab` holds the half-beat roll for at most 0.75 beat. |
| `juggle({ at: -1, deck: "out", rolls: true })` | `pad.juggle` holds the quarter-beat roll for at most one beat. |

- Pass verified quantize and roll capabilities. Required preparation accepts an actual Drop or Climax. It throws before Play if quantize, masking, track consistency or landing cannot be confirmed. Optional preparation skips an unsupported entry. Neither authorizes a crossfader cut. The runner owns Play confirmation, fader timing and the outgoing pause.
- Only a paused, fully masked, unlooped deck with a matching map may seek. If exactly one section early, Relay can send one forward Phrase jump with at least 0.6 s available. It checks elapsed travel against the countdown and native BPM, then requires two matching readings of the intended entry. A failed jump stops the move without retrying. Structure owns the jump-size setting and its restoration.
- Rolls use a 0.12-beat lead at beats −1, −33, −65 and so on. Choose one fill on a playing deck (`"out"` or `"in"`) outside loops. A short hold budget clips or skips it. A held key is released even on cancellation. Relay checks playback, loop state and length after release. If activation was invisible it marks the result unverified and suppresses further pad fills on that deck for the session. A roll is a fallback sound. It does not retrigger an existing cue.
- Mainstage and festival can use a last-beat stab into a verified drop slam. Hard techno can use one juggle at the end of a build. Hypnotic blends can check a mapped hook before the normal layered entry. Avoid vocal collisions and reserve short overlaps for planned drop cuts.

## Ownership and recovery

`PadAccess` requires conditional operations against a stable bank, a persistent media identity, an exact beat and a distinct revision per cue that changes on any edit. This contract is exercised offline. No measured djay adapter satisfies it. A future adapter must also guard every operation through the djay link and confirm a fully visible, readable bank with individual erasure on the selected slot before creation.

`PadJournal` writes and rereads the intended revision atomically in Application Support under `Relay Decks/PadJournal-v1` before any creation. It tracks at most one cue per role in slots 1–4. An existing cue at the same beat blocks creation. Only a matching media ID, slot, beat and revision allow recall or individual removal. A missing or replaced revision retires the receipt without an edit. Uncertain reads or an unconfirmed removal leave recovery pending.

Call `await recoverPads(deck)` after a successful masked, paused load. `tidyPads` and `cleanUpPads` use the same recovery path. A playing or unmasked deck defers recovery to a later safe load. The current fallback creates no receipts.

## Verification

`node --test Tests/pads.test.js` exercises the builders, static safety rules and, on macOS, the Swift handlers with simulated controls and a scratch journal. Live verification of phrase travel, the return to start, roll activation and landing timing is pending. None of the simulations establishes live cue support.
