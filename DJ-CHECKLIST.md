# Relay DJ overhaul

Work is on `relay-dj-overhaul`. **Built** means implementation is present. **Live-verified** requires measurements from the same build on djay. Offline simulations never qualify as a live result. **Blocked** indicates that the environment could not run the check. **Pending** indicates work that still needs implementation or verification.

[Live plan](plan_overhaul.md). Last recorded step at 21 Dec 22:19 IST. Connected Song FX discovery to set startup.

## App flow

| Requirement | Status | Evidence or next check |
|---|---|---|
| A1 Both decks prepared and sound within 15 seconds | Live retest required | EFC384D4 on e879b9cc reached music at 9.34 s and both maps at 13.95 s. One launch only. 44753B50 took 53.5 s for both. |
| A2 Background mixing and tick p99 below 15 ms | Failed on prior check | 837E06A7 measured 32.8 ms tick p99 and 28.1 ms wake p99. Target below 15 ms. |
| A3 Wait for redraws and stop on genuine dialogs | Built | Same-window redraw guard and strict menu allowlist. Verify real redraw and dialog behavior. |
| A4 Closing the board leaves the set running | Built | Window close keeps session, menu bar Release remains. Live interaction pending. |
| A5 Adopt one live deck only from the UI | Built | Automatic runs require pause. Adoption is reserved for the UI. |
| A6 Monitor remaining time and confirm a stall | Built | Confirmed two-sample stalls, watchdog and eight-bar runway. Live test pending. |
| A7 Recover from an unavailable stream | Built | Skip limited to silent deck with verified pause. Verify recoverable stream failures. |
| A8 Live board and smooth updates | Built | Dual scrolling strips, cue and move markers with map completeness. Offline rendering passed. Live pacing pending. |

## Performance controls

| Requirement | Status | Evidence or next check |
|---|---|---|
| B1 Crossfader | Built | 837E06A7 recorded curve restoration, crossfader travel, stabs, cut and slam on paused decks. Handoff still needs proof. |
| B2 Low, mid and high EQ | Built | 837E06A7 exercised all three bands and the bass exchange with parked decks. |
| B3 Filter and FX | Built, FX unavailable | 837E06A7 exercised filter sweeps. Empty assignments disable slot effects. |
| B4 Beat grid and phrasing | Built | Observed-grid and quantize checks tested in simulation. Measure both live phases and actual drift. |
| B5 Song maps and scrolling sections | Built, live retest required | FD0FF2FD failed its planned cue. Tests/cues.test.js now exercises the Swift scan and cue path. A fresh signed set must prove recovery. |
| B6 Loops and rolls | Built | 837E06A7 exercised 4, 8 and 16 bar loops. Shortening, fills and release timing need live playback evidence. |
| B7 Tempo | Built, retest required | 837E06A7 preserved the owner's existing SYNC. Tempo changes skipped. |
| B8 Temporary hot cues | Unavailable on measured layout | No proof of single-slot deletion and identity. Guarded fallback code integrated, offline-tested. |
| B9 Jog and pitch correction | Built | Reversible ±0.1% jog under proven drift only. Simulated timing and readbacks passed. Dedicated Pitch Bend and real response unverified. |
| B10 Channel faders, gain and key | Built, key unavailable | 837E06A7 restored channel volumes and gain. No reversible key proof. |
| B11 Song FX tab, part 14 | Integrated, live FX unavailable | 837E06A7 exposed only Parameter 1 and 3. The expanded diagnostic reports missing, hidden, locked or ambiguous controls. All Gate, Echo and Reverb writes remain gated on measured free assignment and reversal. |

## Mixing

| Requirement | Status | Evidence or next check |
|---|---|---|
| C1 Mainstage techno | Built, live pending | Default style. Breakdown → drop swap or double drop; groove → 16–32-bar layered blends; build → switch-up cue drop or tension build. Techno, Hypnotic and Festival styles added. Hear all four in the hidden 12-minute sets. |
| C2 Prep, layer, swap, exit | Built, live pending | Every move preps the masked incoming, layers on a phrase line, swaps on the 1 and exits on a phrase line. `Tests/StyleRunner.swift` simulates every move of every style in both deck directions with full, manual-tempo, filter-only and bare controls. Measure real step timing live. |
| C3 Six banned patterns | Built, live pending | `validateMove` covers loops, tempo, overlap, EQ, crossfader and gaps, plus phrase, FX, pads, faders, jog, lanes and capability rules. A unit test for each pattern. The 0.6 loop build and roll cut fail. Every plan passes in a property test over 420 random pairs × 9 styles. Confirm with Mix QA. |
| C4 Variety | Built, live pending | No move twice in a row (hard rule in planning and fallback). At least four distinct moves per simulated 30 minutes in Mainstage, Techno, Hypnotic, Festival and Auto. Count them in the live sets. |
| C5 Energy progression | Built, live pending | One tempo lane in auditions, ranking, set order and every move. Half and double time and anything 6 % or more slower are refused. Glides aim at the style's rising tempo plan and move intensity rises with set progress. Verify the live BPM climb. |

## Evidence

| Requirement | Status | Evidence or next check |
|---|---|---|
| D1 Offline checks | Retest required | Prior handoff logged 200 tests. Repeat the full suite after cue and transport fixes. |
| D2 Live feature check | Inconclusive | 837E06A7 before mapping fixes had 15 verified items, three unavailable and two failures. New signed check required. |
| D3 Ten starts and four hidden 12-minute sets | Failed on prior build | FD0FF2FD mainstage ended at 95.45 s. No outgoing pause, handoff, reload or final park proof. Restart ten launches and four sets after fixes. |
| D4 Listening session | Pending | Only measured runs and actual listener choices count |

The prior recording and reports provide comparison material. No earlier success is carried forward to this build.
