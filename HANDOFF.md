# Relay: how it works

Relay is a free, local automatic DJ for djay Pro 6 on macOS. It reads an Apple Music playlist inside djay, plans a set, loads both decks and mixes with djay's own free controls. It addresses one process: djay (`com.algoriddim.djay-iphone-free`).

Current state, rules and next steps: [plan_overhaul.md](plan_overhaul.md). Requirements with evidence: [DJ-CHECKLIST.md](DJ-CHECKLIST.md). What djay exposes, as measured: [docs/djay-controls.md](docs/djay-controls.md).

## How a set runs

1. **Start.** Both decks are loaded and mapped while silent. Music starts after about 10 s, in the build before the first drop. If one deck plays already, Relay joins that song.
2. **Ride.** The song plays alone. Relay brings its tempo towards the set's plan, plays accents on phrase lines, and prepares the next song on the silent deck.
3. **Plan.** `planHandoff` picks a move, the bar to leave the old song and the section to enter the new one, from both songs' maps.
4. **Mix.** Every move is prep, layer, swap on the 1, exit. Steps run on the bar grid. Ramps for the crossfader, EQ, filter, faders and tempo move at the same time.
5. **Recover.** If a mix fails, one song plays on, both decks' settings go back and the mix is tried again, then with another song. Three failures in a row end the set.

## Code map (`Mac/`)

| File | Role |
|---|---|
| `Planner.js` | Pure planning: song order, pace, styles, move library, `planHandoff`, and `validateMove`, which checks every plan against the banned patterns |
| `techniques/*.js` | One module per technique: phrases, structure, loops, tempo, effects, accents inside songs (`solo.js`) and so on |
| `DjayLink.swift` | The only bridge to djay. `ensureControl()` runs before every key and every action. `recoveringWindow` waits out redraws, menus and search |
| `DjayControls.swift`, `Shortcuts.swift` | djay's named controls, their values, and its keyboard shortcuts |
| `Engine+Flow.swift` | Start, loading, song choice, the set loop, the ride and the pace |
| `Engine+Moves.swift`, `MoveRunner.swift` | Plays a planned move. `guardMixInput` runs before every input in a mix |
| `Engine+Solo.swift` | Accents inside songs |
| `Engine+Automation.swift`, `AutomationLanes.swift` | Ramps that run next to each other, one tick every 8 to 10 ms |
| `Engine+Cleanup.swift` | `recoverMix`, and putting the owner's settings back |
| `Engine+Transport.swift` | Play, Pause and the proof that a song moves |
| `Aspects/*.swift` | The Swift side of each technique |
| `BarGrid.swift` | The bar grid of a playing deck |
| `RelayDecks.swift`, `LiveViews.swift`, `StatusPanel.swift` | Window, live board and the HUD over djay |
| `LiveCheck.swift` | Evidence for `report.json`: readings and outcomes, no titles or audio |

Each technique has a page in [docs/aspects/](docs/aspects), with the step vocabulary in [CONTRACT.md](docs/aspects/CONTRACT.md) and the moves in [transitions.md](docs/aspects/transitions.md).

## Facts about djay that shape the code

- djay redraws its clock and bar countdown **once a second**. The bar grid fits itself to these changes. Play, loops and rolls are sent slightly early and land on the beat through djay's Quantize.
- djay **starts every song it loads** 0.75 to 0.9 s after the title appears. Relay pauses it on the silent deck and rewinds it.
- djay ignores 1 to 2 % of keys. Relay reads every value back and makes up for a lost key a limited number of times.
- One tempo key is 0.1 BPM, not 0.1 %.
- SYNC goes on the silent deck only. It is on only while two songs overlap; afterwards the song glides on alone.
- djay often turns down a load right after a mix and accepts the same song seconds later, so Relay asks once more.
- `AXEnabled` is false for every control, also for working ones. Never use it as evidence.
- A locked screen hides djay's window. That ends a set.

## Tests

- `bash Test-Relay-Mac.command` runs everything offline in about 35 s, in parallel parts.
- `node --test Tests/*.test.js` covers the planner, the rules and the Swift replays. A replay compiles **slices of the production Swift** against a simulated djay. If you add a function that a slice calls, add it to that test's slice list or to its stand-in.
- `Tests/StyleRunner.swift` plays every move of every style in both deck directions. `Tests/RuntimeRunner.swift` checks parsers, policies and the accent schedule.
- Run the suite at normal priority. The replays have a 90 s limit and fail for no real reason in the background.
- Live: `bash Check-Relay-Mac.command` builds, starts Relay, waits for the report and returns 0 = PASS, 3 = ASSISTED or INCONCLUSIVE, 1 = FAILED, 2 = BLOCKED.

## Signing

`Build-Relay-Mac.command` signs with "Relay Decks Local Signing", a self-signed identity in its own keychain in `~/Library/Application Support/Relay Decks/Signing/`. It keeps the Accessibility permission valid across rebuilds. If that folder is deleted, macOS asks once more.

## Known limits

- Relay can't hear. It works from section labels, bar counts and meters. Only a recording or a listener can judge the sound.
- Labels can be a bar off, and some songs have none. Those get simpler moves.
- A small playlist, or one with tempos far apart, runs out of matching songs. Then the songs played longest ago come again.
