# Relay DJ overhaul

Work is on `relay-dj-overhaul`. **Built** means implementation is present. **Live-verified** requires measurements from the same build on djay. Offline simulations never qualify as a live result. **Blocked** indicates that the environment could not run the check. **Pending** indicates work that still needs implementation or verification.

[Current plan](plan_overhaul.md). Last update: 23 Dec. Sets 31 to 35 (10 minutes each, 23 Dec) are the current live evidence; their numbers are in the plan.

## App flow

| Requirement | Status | Evidence or next check |
|---|---|---|
| A1 Both decks prepared and sound within 15 seconds | Live-verified | Music after 9.5 to 12.4 s in the last start checks and sets 25 to 27, both decks ready after 11.1 to 14.9 s. |
| A2 Background mixing and tick p99 below 15 ms | Met while mixing | Late wake-ups during moves: p99 5.5 ms in set 27 (73B3322D) and 8.7 ms in set 25. While Relay only waits it wakes less often on purpose (p99 34 ms). |
| A3 Wait for redraws, menus and search; stop on real dialogs | Offline tested (23 Dec) | Relay presses nothing and waits: up to 20 s while one song plays, 2.5 s in a mix. A load waits for the set's playlist as long as the song allows. `Tests/StartReplay.swift`, `Tests/TransportReplay.swift`. A dialog that stays still ends the set. |
| A4 Closing the board leaves the set running | Built | Window close keeps session, menu bar Release remains. Live interaction pending. |
| A5 Adopt one live deck only from the UI | Built | Automatic runs require pause. Adoption is reserved for the UI. |
| A6 Monitor remaining time and confirm a stall | Built, no false stall in sets 31 to 35 | Active with an unchanged counter for 2.5 s over at least three samples halts the set. Replacement songs and manual fader movement release control. Tests/flow.test.js exercises the production monitor. A real stall hasn't happened live. |
| A7 Recover from an unavailable stream | Live-verified | Eleven turned-down loads in sets 25 to 27, none ended a set. Relay now asks once more for the same song: 3 of 3 in set 27 (73B3322D). |
| A9 A failed mix or load doesn't end the set | Loads live-verified, mixes offline tested | Loads: djay refused songs in sets 31 to 35 and every set went on. `recoverMix`: one song plays on, settings return, the mix is tried again; also when djay starts the parked song by itself, which ended set 29. `skipSong`: a song that can't be prepared is replaced (`Tests/AuditionReplay.swift`). |
| A10 Songs that arrive late at the start | Offline tested | 970 simulated starts (`Tests/StartReplay.swift`). |
| A8 Live board and smooth updates | Built, live pending | Clock uses the music deadline. The board and HUD show real levels and unknown states. Confirm redraw effort and readable progress under load. |

| A13 The whole playlist is used, also on a busy Mac | Live-verified (23 Dec) | Set 30 chose from 8 of 25 songs and stopped. Set 32 read 25 of 25 while playing, and sets 32 and 33 went on with the earliest songs once every fitting one had played. `Tests/StartReplay.swift`, `Tests/table.test.js`, `Tests/AuditionReplay.swift`. |
| A11 Playlists where one artist is on every song | Live-verified | Five mixes on the owner's playlist without "No verified song fits". `Tests/AuditionReplay.swift` covers the choice. |
| A12 Hands-off sets with nobody at the Mac | Built | The display stays on during a session. A locked screen still ends Relay's control, and the message says so. Live pending. |

## Performance controls

| Requirement | Status | Evidence or next check |
|---|---|---|
| B1 Crossfader | Offline replay passed, live pending | Delayed fader input is never resent on stale readback. Verified simulated crossings in both directions, control loss, missed cuts and clock failures. Prior 00:33 live set only crossed 1 → 2. |
| B2 Low, mid and high EQ | Built | 837E06A7 exercised all three bands and the bass exchange with parked decks. |
| B3 Filter | Built | 837E06A7 exercised filter sweeps. |
| B4 Beat grid and phrasing | Built | Observed-grid and quantize checks tested in simulation. Measure both live phases and actual drift. |
| B5 Song maps and scrolling sections | Built, live retest required | Maps and cues now follow djay's clock instead of its bar count. Start checks passed with them. A full set is pending. |
| B6 Loops and rolls | Offline tested | 837E06A7 measured parked 4, 8 and 16 bar loops. |
| B12 Fast loops into beat drops (owner, 22 Dec) | Live-verified | Eight builds with 22 loop holds in sets 25 to 27, every release verified. 1, 1/2 and 1/4 beat, let go on the drop. 23 Dec: also into a chorus, offline tested. Never at a song's end. |
| B7 Tempo | Offline recovery tested | Old build 6f713bdd returned 2 → 1 in the 15-43-31Z set. New recovery waits for the original link before restarting. Both-deck timeout and takeover cases in Tests/SyncReplay.swift. |
| B8 Temporary hot cues | Unavailable on measured layout | No proof of single-slot deletion and identity. Guarded fallback code integrated, offline-tested. |
| B9 Jog and pitch correction | Offline tested | Budgeted both 1.1 s pitch readbacks. Reversible 0.1% jog requires reliable drift and no SYNC. Live timing pending. |
| B10 Channel faders, gain and key | Built, key unavailable | 837E06A7 restored channel volumes and gain. No reversible key proof. |
| B11 Effects from the FX tab (owner, 22 Dec) | Live-verified | Sets 25 to 27: echo on 19 times, gate 8, flanger 4, each switched off and restored. Only the free effects that the owner has loaded are used. |

## Mixing

| Requirement | Status | Evidence or next check |
|---|---|---|
| C1 Mainstage techno | Live-verified (set 31) | 11 mixes in 10 minutes, no recovery. Partial grids support layered arrangements, vocal-aware entries and two-deck coverage. Timed drops stay exclusive to confirmed maps. |
| C2 Prep, layer, swap, exit | Built, live pending | Every move preps the masked incoming, layers on a phrase line, swaps on the 1 and exits on a phrase line. `Tests/StyleRunner.swift` simulates every move of every style in both deck directions with full, manual-tempo, filter-only and bare controls. Measure real step timing live. |
| C3 Six banned patterns | Built, live pending | `validateMove` covers loops, tempo, overlap, EQ, crossfader and gaps, plus phrase, FX, pads, faders, jog, lanes and capability rules. A unit test for each pattern. The 0.6 loop build and roll cut fail. Every plan passes in a property test over 420 random pairs × 9 styles. Confirm with Mix QA. |
| C4 Variety | Offline style rotation passed | 307 plans and 7,996 simulated steps in both directions: 89 use effects, 78 build into a drop with fast loops. Every layered mix opens with one of four gestures. No listening verdict. |
| C6 Performance inside a song (owner, 23 Dec: "there arent enough shi") | Live, still too many gaps | Accents in 10 minutes: Mainstage 9, Techno 14, Festival 12, Hypnotic 3 on purpose. Sets 25 to 28 had 1 to 3. Quiet stretches still fill 54 to 62 % of the time. |
| C7 Drops on real section starts | Live-verified | 7 of 12 swaps on a drop in set 25, 7 of 9 in set 27. Every labelled section start counts as a phrase line. |
| C8 Set pace (owner, 23 Dec: "still playing songs for a while") | Offline tested (23 Dec) | Typical time from swap to swap in simulation: 45 s in Mainstage, Auto, Festival, Live edits and Cuts, 60 s in Techno. Sets 25 and 27 played 31 to 91 s and 43 to 71 s. Hypnotic stays longer by design. |
| C5 Energy progression | Offline tested | Estimate relative energy across the set, use native and playing BPM in ranking and honor both during silent audition. Verify the audible tempo and energy progression live. |

## Evidence

| Requirement | Status | Evidence or next check |
|---|---|---|
| D1 Offline checks | Passed 23 Dec | Full suite in one run: JavaScript and Swift replay tests, lanes, styles, runtime, probe, mix QA. |
| D2 Live feature check | Inconclusive | 837E06A7 before mapping fixes had 15 verified items, three unavailable and two failures. New signed check required. |
| D3 Ten starts and four hidden 12-minute sets | Open, 10-minute sets played | Starts: 3 of 3 in the start check. Sets of 10 minutes on 23 Dec: Mainstage (31, DD3A361C), Techno (32, 749DA565), Festival (33, 5F4A0BFE) and Hypnotic (34, 8AF1A517) PASS. Auto (35, 387FDD49) PASS. The 12-minute length and ten counted starts are still open. |
| D4 Listening session | Pending | Only measured runs and actual listener choices count |

The prior recording and reports provide comparison material. No earlier success is carried forward to this build.
