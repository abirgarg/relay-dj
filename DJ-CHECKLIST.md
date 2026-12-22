# Relay DJ overhaul

Work is on `relay-dj-overhaul`. **Built** means implementation is present. **Live-verified** requires measurements from the same build on djay. Offline simulations never qualify as a live result. **Blocked** indicates that the environment could not run the check. **Pending** indicates work that still needs implementation or verification.

[Live plan](plan_overhaul.md). Last recorded step at 22 Dec 22:40 IST. Playlist error fixed live, faster song changes built.

## App flow

| Requirement | Status | Evidence or next check |
|---|---|---|
| A1 Both decks prepared and sound within 15 seconds | Live-verified, 3 of 3 | Build `e31f089`: music after 12.4, 11.0 and 11.2 s, both decks ready after 14.8 to 14.9 s (ED764370, 66D5B371, D2C94C12). Nothing may be added to the start. |
| A2 Background mixing and tick p99 below 15 ms | Not met | The start checks measured a wake p99 of 21 to 33 ms. Earlier sets were at 30 to 46 ms. |
| A3 Wait for redraws and stop on genuine dialogs | Redraw recovery tested offline | Tests/StartReplay.swift covers missing and changed AX source, table, selection and row. A real menu, different playlist or takeover still releases control. |
| A4 Closing the board leaves the set running | Built | Window close keeps session, menu bar Release remains. Live interaction pending. |
| A5 Adopt one live deck only from the UI | Built | Automatic runs require pause. Adoption is reserved for the UI. |
| A6 Monitor remaining time and confirm a stall | Built, live retest required | Active with an unchanged counter for 2.5 s over at least three samples halts the set. Replacement songs and manual fader movement release control. Tests/flow.test.js exercises the production monitor. |
| A7 Recover from an unavailable stream | Live-verified | The owner's 18:27 set: "Could not load track" closed, another song loaded, eight mixes to the end. The sheet form of the alert has only offline tests. Set 22 (FCBA8511) closed two more alerts; refused songs are now remembered and tried last. |
| A9 A failed mix or load doesn't end the set | Offline tested | `recoverMix`: one song plays on, settings return, the mix is tried again (`Tests/TransportReplay.swift`). `skipSong`: a song that can't be prepared is replaced (`Tests/AuditionReplay.swift`). |
| A10 Songs that arrive late at the start | Offline tested | 970 simulated starts (`Tests/StartReplay.swift`). |
| A8 Live board and smooth updates | Built, live pending | Clock uses the music deadline. The board and HUD show real levels and unknown states. Confirm redraw effort and readable progress under load. |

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
| B12 Fast loops into beat drops (owner, 22 Dec) | Offline tested, sound measured | 1, 1/2 and 1/4 beat, let go on the drop: 10 of 10 test builds locked to the beat. Never at a song's end or into a slower song. Auto `15-52-43Z` shows all three roll holds and a verified release. Audio unmeasured. |
| B7 Tempo | Offline recovery tested | Old build 6f713bdd returned 2 → 1 in the 15-43-31Z set. New recovery waits for the original link before restarting. Both-deck timeout and takeover cases in Tests/SyncReplay.swift. |
| B8 Temporary hot cues | Unavailable on measured layout | No proof of single-slot deletion and identity. Guarded fallback code integrated, offline-tested. |
| B9 Jog and pitch correction | Offline tested | Budgeted both 1.1 s pitch readbacks. Reversible 0.1% jog requires reliable drift and no SYNC. Live timing pending. |
| B10 Channel faders, gain and key | Built, key unavailable | 837E06A7 restored channel volumes and gain. No reversible key proof. |
| B11 Effects from the FX tab (owner, 22 Dec) | Offline tested, controls and sound measured | Echo, Flanger and Gate are free on both decks. Rewritten after the old code looked for them in the wrong menu. Build `6f713bdd`, run `15-43-31Z`, confirms on, off and return for all three. Auto `15-52-43Z` missed Echo. Reverb remains unverified. |

## Mixing

| Requirement | Status | Evidence or next check |
|---|---|---|
| C1 Mainstage techno | Expanded offline | Partial grids support layered arrangements, vocal-aware entries and two-deck coverage. Keep timed drops exclusive to confirmed maps. Live sets pending. |
| C2 Prep, layer, swap, exit | Built, live pending | Every move preps the masked incoming, layers on a phrase line, swaps on the 1 and exits on a phrase line. `Tests/StyleRunner.swift` simulates every move of every style in both deck directions with full, manual-tempo, filter-only and bare controls. Measure real step timing live. |
| C3 Six banned patterns | Built, live pending | `validateMove` covers loops, tempo, overlap, EQ, crossfader and gaps, plus phrase, FX, pads, faders, jog, lanes and capability rules. A unit test for each pattern. The 0.6 loop build and roll cut fail. Every plan passes in a property test over 420 random pairs × 9 styles. Confirm with Mix QA. |
| C4 Variety | Offline style rotation passed | 323 plans and 8,322 simulated steps in both directions: 93 use effects, 34 build into a drop with fast loops. Exits rotate between echo, dotted echo, chops and swirl. No listening verdict. |
| C6 Performance inside a song | Offline tested | Accents on phrase lines and builds into the song's own drops, with effects and fast loops. Live pending. |
| C7 Drops on real section starts | Offline tested | Every labelled section start counts as a phrase line. Before, only 9 of 40 measured starts were usable. |
| C8 Set pace and musical contrast | Pacing replay passed, live pending | Faster since `b6bc393`: about a minute per song in simulation (Hypnotic 90 s). Tests/pace.test.js covers the two reported openings, tempo range, delayed planning and compact Techno variation. Verify real timing and sound after integration. |
| C5 Energy progression | Offline tested | Estimate relative energy across the set, use native and playing BPM in ranking and honor both during silent audition. Verify the audible tempo and energy progression live. |

## Evidence

| Requirement | Status | Evidence or next check |
|---|---|---|
| D1 Offline checks | Passed 22 Dec | Full suite in one run on `d75d3c2`: 255 JavaScript and Swift replay tests, lanes, styles, runtime, probe, mix QA. |
| D2 Live feature check | Inconclusive | 837E06A7 before mapping fixes had 15 verified items, three unavailable and two failures. New signed check required. |
| D3 Ten starts and four hidden 12-minute sets | Open | Starts: 3 of 3. Auto: set 25 (DC016AB2) played its 12 minutes with 12 transitions, one of them on the second try. Sets: Mainstage passed once (set 15). Techno failed three times (sets 18 to 20) for causes that are now fixed offline. Hypnotic and Festival not run yet. |
| D4 Listening session | Pending | Only measured runs and actual listener choices count |

The prior recording and reports provide comparison material. No earlier success is carried forward to this build.
