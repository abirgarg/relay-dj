# Relay DJ overhaul

Work is on `relay-dj-overhaul`. **Built** means implementation is present. **Live-verified** requires measurements from the same build on djay. Offline simulations never qualify as a live result. **Blocked** indicates that the environment could not run the check. **Pending** indicates work that still needs implementation or verification.

[Live plan](plan_overhaul.md). Last recorded step at 22 Dec 00:33 IST. Return replay passed offline.

## App flow

| Requirement | Status | Evidence or next check |
|---|---|---|
| A1 Both decks prepared and sound within 15 seconds | Live retest required | EFC384D4 on e879b9cc reached music at 9.34 s and both maps at 13.95 s. One launch only. 44753B50 took 53.5 s for both. |
| A2 Background mixing and tick p99 below 15 ms | Failed in prior sets | B0B7B161 and 424142DF measured active tick p99 of 45.9 and 46.2 ms. Goal below 15 ms. Preserve evidence during timing changes. |
| A3 Wait for redraws and stop on genuine dialogs | Built | Same-window redraw guard and strict menu allowlist. Verify real redraw and dialog behavior. |
| A4 Closing the board leaves the set running | Built | Window close keeps session, menu bar Release remains. Live interaction pending. |
| A5 Adopt one live deck only from the UI | Built | Automatic runs require pause. Adoption is reserved for the UI. |
| A6 Monitor remaining time and confirm a stall | Built, live retest required | Active with an unchanged counter for 2.5 s over at least three samples halts the set. Replacement songs and manual fader movement release control. Tests/flow.test.js exercises the production monitor. |
| A7 Recover from an unavailable stream | Built | Skip limited to silent deck with verified pause. Verify recoverable stream failures. |
| A8 Live board and smooth updates | Built | Dual scrolling strips, cue and move markers with map completeness. Offline rendering passed. Live pacing pending. |

## Performance controls

| Requirement | Status | Evidence or next check |
|---|---|---|
| B1 Crossfader | Prior handoff measured | 424142DF recorded 26 readings to 50% and 26 to 100%, incoming 181→180 and deck 1 paused. Return handoff pending. |
| B2 Low, mid and high EQ | Built | 837E06A7 exercised all three bands and the bass exchange with parked decks. |
| B3 Filter and FX | Built, FX unavailable | 837E06A7 exercised filter sweeps. Empty assignments disable slot effects. |
| B4 Beat grid and phrasing | Built | Observed-grid and quantize checks tested in simulation. Measure both live phases and actual drift. |
| B5 Song maps and scrolling sections | Built, live retest required | FD0FF2FD failed its planned cue. Tests/cues.test.js now exercises the Swift scan and cue path. A fresh signed set must prove recovery. |
| B6 Loops and rolls | Built | 837E06A7 exercised 4, 8 and 16 bar loops. Shortening, fills and release timing need live playback evidence. |
| B7 Tempo | Offline replay passed, live pending | Tests/SyncReplay.swift exercises the production tempo code in both directions including slow SYNC, paused leader release and pitch restoration. Reproduce on the signed build with real djay. |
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
| C4 Variety | Built, live retest required | Eight style simulations rotate arrangements on dry and mapped songs. Fallback uses a different eight-bar drum trade after an emergency blend. StyleRunner passed 299 plans in both directions. |
| C5 Energy progression | Built, live pending | One tempo lane in auditions, ranking, set order and every move. Half and double time and anything 6 % or more slower are refused. Glides aim at the style's rising tempo plan and move intensity rises with set progress. Verify the live BPM climb. |

## Evidence

| Requirement | Status | Evidence or next check |
|---|---|---|
| D1 Offline checks | Retest required | Prior handoff logged 200 tests. Repeat the full suite after cue and transport fixes. |
| D2 Live feature check | Inconclusive | 837E06A7 before mapping fixes had 15 verified items, three unavailable and two failures. New signed check required. |
| D3 Ten starts and four hidden 12-minute sets | Failed on prior builds | B0B7B161 and 424142DF each completed one 1 → 2 handoff and a deck 1 reload, then failed on SYNC. CAF4F44B stopped before input when the djay window was unavailable. No complete 12-minute set. |
| D4 Listening session | Pending | Only measured runs and actual listener choices count |

The prior recording and reports provide comparison material. No earlier success is carried forward to this build.
