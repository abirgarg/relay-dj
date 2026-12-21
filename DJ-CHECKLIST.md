# Relay DJ overhaul

Work is on `relay-dj-overhaul`. **Built** means implementation is present. **Live-verified** requires measurements from the same build on djay. Offline simulations never qualify as a live result. **Blocked** indicates that the environment could not run the check. **Pending** indicates work that still needs implementation or verification.

[Live plan](plan_overhaul.md). Last recorded step at 21 Dec 15:35 IST. Integrated part 11 · channel faders, gain and key guards.

## App flow

| Requirement | Status | Evidence or next check |
|---|---|---|
| A1 Both decks prepared and sound within 15 seconds | Built | Startup clock and both-decks-ready timings recorded. Test 10 launches under 15 seconds. |
| A2 Background mixing and tick p99 below 15 ms | Built | Tick and wake histograms, deferred HUD updates. Measure p99 live. |
| A3 Wait for redraws and stop on genuine dialogs | Built | Same-window redraw guard and strict menu allowlist. Verify real redraw and dialog behavior. |
| A4 Closing the board leaves the set running | Built | Window close keeps session, menu bar Release remains. Live interaction pending. |
| A5 Adopt one live deck only from the UI | Built | Automatic runs require pause. Adoption is reserved for the UI. |
| A6 Monitor remaining time and confirm a stall | Built | Confirmed two-sample stalls, watchdog and eight-bar runway. Live test pending. |
| A7 Recover from an unavailable stream | Built | Skip limited to silent deck with verified pause. Verify recoverable stream failures. |
| A8 Live board and smooth updates | Built | Dual scrolling strips, cue and move markers with map completeness. Offline rendering passed. Live pacing pending. |

## Performance controls

| Requirement | Status | Evidence or next check |
|---|---|---|
| B1 Crossfader | Built | Round 2 passed 13 focused tests. Verify live step travel, stabs, cuts and curve restoration. |
| B2 Low, mid and high EQ | Built | Round 2 EQ builder and validator tests passed in isolation. 5% increment measured 21 Dec. Full live exchanges pending. |
| B3 Filter and FX | Built | Offline sweeps, breathing, throw and brake guards. All slot toggles skipped on saved empty assignment menus. |
| B4 Beat grid and phrasing | Built | Observed-grid and quantize checks tested in simulation. Measure both live phases and actual drift. |
| B5 Song maps and scrolling sections | Built | Section map budget and cache tested offline. Verify actual seek latency and board refresh. |
| B6 Loops and rolls | Built | Loop extension, one-beat shortening floor and short fills. Need real timing and restoration evidence. |
| B7 Tempo | Built | Native and audible tempo checks with paused SYNC guards. Pending live readback. |
| B8 Temporary hot cues | Unavailable on measured layout | No proof of single-slot deletion and identity. Guarded fallback code integrated, offline-tested. |
| B9 Jog and pitch correction | Built | Reversible ±0.1% jog under proven drift only. Simulated timing and readbacks passed. Dedicated Pitch Bend and real response unverified. |
| B10 Channel faders, gain and key | Built | Verified in Swift simulation. Channel overlays and gain trim need live evidence. Key writes remain unavailable. |
| B11 Song FX tab, part 14 | Built in isolation | Paused discovery and verified restoration for Gate, Echo and Reverb. Slots need explicit free labels and assignment checks. No current live evidence. |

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
| D1 Offline checks | In progress | The previous handoff reports 102 tests. Rerun after integration. Seven curves × eight lanes × five readback delays simulated |
| D2 Live feature check | Pending | Paused checks now have an input interlock. No Phase 3 attempt has been made against the new build. |
| D3 Ten starts and four hidden 12-minute sets | Pending | Mainstage, Techno, Hypnotic and Festival. Verify timing, transport, fader, reloads, sound and rule compliance |
| D4 Listening session | Pending | Only measured runs and actual listener choices count |

The prior recording and reports provide comparison material. No earlier success is carried forward to this build.
