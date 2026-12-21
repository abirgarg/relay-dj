# Relay DJ overhaul

Work is on `relay-dj-overhaul`. **Built** means implementation is present. **Live-verified** requires measurements from the same build on djay. Offline simulations never qualify as a live result. **Blocked** indicates that the environment could not run the check. **Pending** indicates work that still needs implementation or verification.

[Live plan](plan_overhaul.md). Last recorded step at 21 Dec 15:32 IST. Integrated part 5 · phrase grid and quantize.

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
| A8 Live board and smooth updates | In progress | Scroll the section map independently of AX polling |

## Performance controls

| Requirement | Status | Evidence or next check |
|---|---|---|
| B1 Crossfader | Built | Round 2 passed 13 focused tests. Verify live step travel, stabs, cuts and curve restoration. |
| B2 Low, mid and high EQ | Built | Round 2 EQ builder and validator tests passed in isolation. 5% increment measured 21 Dec. Full live exchanges pending. |
| B3 Filter and FX | Built | Offline sweeps, breathing, throw and brake guards. All slot toggles skipped on saved empty assignment menus. |
| B4 Beat grid and phrasing | Built | Observed-grid and quantize checks tested in simulation. Measure both live phases and actual drift. |
| B5 Song maps and scrolling sections | Built in isolation | Bounded map cache and timeline markers. Test seeks, redraw pacing and audio on djay. |
| B6 Loops and rolls | Built in isolation | Paused extras for 16, 32 and 64 beats. Still need audible roll and release verification. |
| B7 Tempo | Built in isolation | Both native and audible lanes, reversible Key Lock and guarded SYNC preparation. Test on hardware. |
| B8 Temporary hot cues | Unavailable on measured layout | Individual delete and occupancy unconfirmed. Verified fallback logic offline. Actual jumps and short rolls need live confirmation. |
| B9 Jog and pitch correction | Pending | Require drift evidence |
| B10 Channel faders, gain and key | Pending | Measure and restore controls |
| B11 Song FX tab, part 14 | Built in isolation | Paused discovery and verified restoration for Gate, Echo and Reverb. Slots need explicit free labels and assignment checks. No current live evidence. |

## Mixing

| Requirement | Status | Evidence or next check |
|---|---|---|
| C1 Mainstage techno | Pending | New default and per-section selection |
| C2 Prep, layer, swap, exit | Pending | Simulate each direction |
| C3 Six banned patterns | Pending | Rule tests for loops, tempo, duration, EQ, fader and gaps |
| C4 Variety | Pending | Four moves per 30 minutes on compatible material, no adjacent repeats |
| C5 Energy progression | Pending | Tempo lane and rising intensity |

## Evidence

| Requirement | Status | Evidence or next check |
|---|---|---|
| D1 Offline checks | In progress | The previous handoff reports 102 tests. Rerun after integration. Seven curves × eight lanes × five readback delays simulated |
| D2 Live feature check | Pending | Paused checks now have an input interlock. No Phase 3 attempt has been made against the new build. |
| D3 Ten starts and four hidden 12-minute sets | Pending | Mainstage, Techno, Hypnotic and Festival. Verify timing, transport, fader, reloads, sound and rule compliance |
| D4 Listening session | Pending | Only measured runs and actual listener choices count |

The prior recording and reports provide comparison material. No earlier success is carried forward to this build.
