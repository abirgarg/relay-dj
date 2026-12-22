# Relay 0.6 · engineering handoff

> The current state of the work is in [plan_overhaul.md](plan_overhaul.md). This page describes version 0.6 and its live runs.

Relay is a free, local automatic DJ for djay Pro on macOS. It reads an Apple Music playlist inside djay, plans a set (harmonic keys, tempo, energy shape, artist spacing), loads songs onto the two decks and performs varied, phrase-aligned transitions using only djay's own free controls. It addresses one process: djay (`com.algoriddim.djay-iphone-free`). No paid features, trials, Automix, Sampler, Neural Mix, screen capture, audio capture, network or other apps.

## Live status on this Mac (djay 6.0.2, macOS 27.2)

| Run | Kind | Result | Evidence |
|---|---|---|---|
| [8FA11298](Checks/8FA11298-00FF-458E-AC61-ACE1449AA47F/report.json) | Driving techno, build `d03a0cd3` | **BLOCKED** | Launch Services failed in the build session. Accessibility was unavailable and no djay instance was visible. Zero keys sent. All seven new moves passed offline Swift simulations in both directions. Live playback, timing and sound remain unverified for this build. |
| `Checks/05238EC1…` | 7-minute set, Hypnotic, build `176d839d` | **PASS** | **drum layer blend** at about 5:43 into the music: next song from its Groove 16 bars early with bass and mids cut (hats and percussion only), mids in halfway, bass swap on the 1 at Chorus → Post-Chorus, filter rise, slam; **filter blend** at about 1:34: next song low-passed under the Drop, opening up while the outgoing filters up, bass swap on the 1 at Drop → Outro. The third song wasn't mapped (djay took longer than 10 s to analyse it) and was half-time against the last, so the middle two moves were fallbacks: echo out and a 32-bar bass-swap blend on the countdown. Longer analysis waits fixed in `d25bbe71` (not yet live-tested) |
| `Checks/D6EB3E2C…` | 6-minute set, Auto, build `28d801eb` | **PASS** | music from 30 s (the second song loads behind the first); switch-up on a Buildup → Drop boundary with filter rise and ½ → ¼ rolls; roll ½ → ¼ → ⅛ into a drop; loop build 4 → 2 → 1 → ½ into a drop. All on the bar grid (slams 27–28 ms before the predicted beat, i.e. the 30 ms lead), no skipped steps; songs 7–15 % apart in tempo got cuts, not layers; glide to own tempo; Sync and Quantize as found |
| `Checks/830FCD6E…` | 6-minute set, Festival, build `dcd7fe88` | **PASS** | double drop on Breakdown → Chorus (incoming Pre-Chorus 10 bars early, bass swap on the 1, 8 bars of both, slam); switch-up on Pre-Chorus → Chorus (filter rise, roll); double drop on Buildup → Drop (17-bar intro underneath); drop swap on Break → Groove (both basses out, filter rise, roll, bass and slam on the 1). Every song mapped (9–13 sections), every new song glided back to its own tempo, grid needed no corrections. One roll skipped as late (UI redraw); fixed in `28d801eb` |
| `Checks/FB9A89BB…`, `Checks/4011DA66…` | Festival sets, earlier builds | released | trackpad space swipes stopped them at 6:27 and 3:18. They showed new songs must be mapped only after djay finishes analysing them, and led to finding djay's once-a-second bar countdown (below) |
| `Checks/6F3D25F3…` | 6-minute set, Auto, build `66415e99` | **PASS** | 4 loads (decks 1, 2, 1, 2), hypnotic long blend 1→2, loop build 4→2→1→½ into the drop 2→1, hypnotic long blend 1→2; keys Db→Ab→Eb→Bb (harmonic +1 each), tempos held at 122 BPM by Sync; outgoing paused every time. At the end Relay switched idle deck 1's Sync back off and kept the playing deck 2's (−2.4 % offset), as designed; Sync before `[off, off]`, after `[off, on]`, kept `[2]` |
| `Checks/E1CD9EDF…` | handoff check, **current build `66415e99`** (Sync restore; Relay's own grant survived the rebuild) | **PASS** | 3 loads (decks 1, 2, 1), bass-swap blend 1→2 (52 readings, 36 s), djay transition 2→1 (101 readings, 30 s), outgoing paused each time; while deck 1 still played Relay restored deck 2's Sync and kept deck 1's (switching it off would have changed its speed), then restored deck 1 once paused: Sync before `[off, off]`, after `[off, off]` |
| `Checks/3013519D…` | same check, earlier | stopped | gave up before taking control: trackpad space swipes to Safari while Relay was bringing djay forward; nothing sent |
| `Checks/D4AD9AB1…` | handoff check on **Relay's own Accessibility grant** (launched through Launch Services, as from Finder), build `ad6f2a58` | **PASS** | 3 loads (decks 1, 2, 1), bass-swap blend 1→2 (0→100 % in 2 % steps over 46 s, F→Bb, 123→123.4 BPM), djay transition 2→1 (101 readings, 18 s), outgoing paused each time, both paused at the end |
| `Checks/3987B996…` | same check, a minute earlier | released | stopped at 12 s, before any key: the system log shows a trackpad space swipe that brought Terminal to the front |
| `Checks/3AFC7290…` | handoff check, **delivered build `ad6f2a58`** | **PASS** | 3 loads (decks 1, 2, 1), Relay bass-swap blend 1→2 (52 crossfader readings), djay transition 2→1 (101 readings), one deck moving at a time, both paused at the end |
| `Checks/78CDA5F7…` | feature check | **PASS** | Sync, bass kill, filter sweep, 4→2→1 loop build, echo, phrase jump, roll, blend, brake — all read back |
| `Checks/B572B975…` | 6-minute set, Auto | **PASS** | hypnotic long blend, loop build into drop, bass-swap blend; keys Gb→Db→Ab→Eb, tempos within 2.5 %, every move on a section boundary |
| `Checks/25DD7740…` | 6-minute set, Live edits | **PASS** | roll and cut, phrase cut, brake and drop, echo out; drops on section ends |
| `Checks/D519D759…` | 4-minute set via `Check-Relay-Mac.command` | **PASS** | runner built, probed access, ran, reported, quit (exit 0) |
| `Checks/64B8F42B…` | 6-minute set | released | 4 handoffs, then stopped when Relay's own window was clicked — the control boundary works |

`Relay-djay-Checklist.html` tracks all 110 djay features (Tested / Implemented / Unavailable / Pending) with run IDs.

## What djay 6.0.2 actually exposes (verified live)

Every deck control has an accessibility description `"<Name>, Deck N"`; values are text.

* Transport: `Play / Pause, Deck N` — value `Active` while playing, empty when paused. AXPress toggles it. Keys `1` / `0` also work.
* Clock: `Time, Deck N` = remaining time `-03:42` (1 s steps), `Duration, Deck N` (hidden), so elapsed = duration − remaining.
* Sections: `Section, Deck N` (Trim, Intro, Verse, Buildup, Drop, Chorus, Instrumental, …) and `Current Section, Deck N` = bars left in the section (`-8`). A change of the countdown is a downbeat; a jump upwards is a new section. Relay's phrase lock is built on this.
* Mixer: `Crossfader` 0 %–100 % (0 = deck 1); `Low/Mid/High EQ, Deck N`, `Filter, Deck N` (50 % = neutral), `Line volume, Deck N`, `Gain`, `Tempo`. Sliders are **not AX-settable** but accept AXIncrement/AXDecrement (5 % steps). djay reports **AXEnabled = false for every control**, even working ones — never use it as evidence.
* Loops: `Loop, Deck N` (title = length, e.g. `4 Beats`; value `Active` when looping), `Loop Half`, `Loop Double`. Beat jump size here is `Phrase`.
* Other: `Sync, Deck N` (`Active`), `Key, Deck N` (spoken: `d flat`), `BPM, Deck N` (`122 BPM` after analysis), `Toggle Key Lock`, Cue 1–8 pads, FX state via menu checkmarks (Deck N ▸ FX ▸ FX 1 Enabled). FX assignments read from the FX bar: FX 1 Echo, FX 2 Flanger, FX 3 Gate.
* Sync is linked across decks. Pressing `Sync` on a deck makes it follow the other deck's tempo, and the other deck switches on too as the leader with its tempo unchanged. Switching the leader off changes nothing; switching a follower off returns it to its own tempo (`Tempo, Deck N` shows the offset, e.g. `-0.7%`, and goes back to `0%`). A paused deck that is synced follows the playing deck, so a song loaded onto it is tempo-matched at once.
* Library: `Library` table (sources, Apple Music selected), `Playlists` outline (sidebar), `Playlist` table with column ids `name, artist, bpm, key, duration, genre, album`. BPM/key are empty until djay analyses a song on load (batch analysis is PRO).
* Menus give keyless commands: Deck N ▸ Go to Beginning, Deck N ▸ Quantize (checkmark), Mixer ▸ Transition to Left/Right, View ▸ Show FX Bar.
* **The bar countdown and the clock are redrawn once a second, together.** Measured: the countdown changed at 2,000 / 1,000 ms intervals, never at the true bar length (1,945 ms at 123.4 BPM); the clock flips exactly every 1,000 ms (±1 ms) at whole seconds of song time. A countdown change is therefore up to a second late; it only says a bar line happened in the last displayed second. The waveform, overview and jog wheel expose no position. See *Timing* below.
* **The beat jump size is "Phrase": one press jumps to the start of the next section.** On a paused deck this maps a song: at each landing the countdown shows that section's length in bars. Labels appear only after djay has analysed a newly loaded song (BPM, then sections).
* Mid and high EQ kill toggles (⌃C/⌃V, ⌃N/⌃M) work like the bass kill; ⇧⌘↑ jumps the crossfader to the centre; tempo nudge keys (⌃⌥3/4, ⌃⌥7/8) move 0.1 % per press; loops go 4 → 64 beats and engage on a paused deck; Key Lock is on for both decks.

### Behaviours that broke 0.4.x

1. **Arrow-key flags.** A real arrow keypress carries NumericPad + SecondaryFn (`0x20A00000`). 0.4.x replaced the flags with `[]`, so djay ignored "Transition to Right" while "0" still started deck 2 → both decks playing, crossfader stuck left. `DjayLink.press` now keeps those bits and only adds modifiers.
2. **Wrong data model.** 0.4.x expected numeric slider values with min/max, `AXEnabled`, a sidebar "Apple Music" row with sibling sources, and time labels with words; none match djay 6.
3. **djay plays a song as soon as it loads** on this setup. Relay pauses the idle (silent) deck right after loading and returns it to the beginning.
4. **Ad-hoc signing** tied the Accessibility grant to one binary hash, so every rebuild silently revoked deck access. Builds are now signed with a stable local identity (see below).
5. **djay's own transition has a variable, musical duration** (2 s to ~27 s observed) and keeps animating after a pause. Relay drives its own timed fades and keeps djay's transition as one move among several, finishing it after 12 s if needed (marked ASSISTED).

### Timing

Relay can't hear and djay shows bar lines once a second, so 0.5 timed moves on a signal that was up to two beats late. 0.6 keeps a **bar grid** per playing deck (`BarGrid.swift`): it starts from a bar line Relay knows exactly (the first song started by Relay on its first downbeat, or a song djay's Quantize started on the beat), runs at the deck's tempo, and is fitted to every displayed second, read every 10 ms: a second in which the countdown changed held one bar line, the others none. Because a bar isn't a whole number of seconds, each bar narrows the fit. Simulated against djay's display (118–132 BPM, start errors up to ±450 ms, tempo rounding ±0.05 BPM) it stays within 31 ms after a minute; at exactly 120 BPM the display adds nothing and the start anchor carries it. Play, loops and rolls are sent a fraction of a beat early and land on the beat through djay's Quantize, which Relay switches on for a set and restores; slams and EQ kills are sent on the beat. The window doesn't redraw in the last second before a timed step.

### Sync

Sync is on only while two songs overlap. After a handoff the new song glides back to its own tempo 0.1 % at a time (tempo nudges; with Key Lock the pitch stays), and Sync is released silently, so a set's tempo follows its songs instead of staying at the first song's tempo.

## Architecture (Mac/)

* `AX.swift` — tiny AX helpers, the single `AXUIElementCreateApplication` (djay only), window/sheet checks.
* `DjayLink.swift` — the only bridge. `ensureControl()` before every keystroke, AX write and AX action: djay frontmost, same main window, no sheet/dialog/menu/text field focused, deadline, not cancelled, still trusted. Keystrokes go to djay's PID only.
* `Shortcuts.swift` — djay's Default shortcut set as a typed table (ANSI key codes + modifiers).
* `DjayControls.swift` — maps djay's named controls, parses values, reads both decks and the library, presses named buttons and menu items.
* `Engine.swift` — the performer: transport with readback, loading (+ auto-play handling), song maps (silent section jumps), cueing at a section, crossfader jumps and fades, EQ kills on all bands, filter steps, loops of any length, rolls, echo, brake, sync and tempo glide, Quantize on/restore; the move runner on the bar grid; adaptive next-song picking with tempo auditioning; set runner; handoff and feature checks.
* `BarGrid.swift` — a playing deck's bar grid in wall-clock time, fitted to djay's once-a-second display.
* `MoveRunner.swift` — performs one planned step and its readback; per-step send-ahead for quantized actions.
* `Planner.js` — pure, unit-tested policy: Camelot keys, tempo relations (incl. half/double time), energy model, set shapes (Flow, Rise, Arc, Peak), beam-search set order with local improvement, `rankNext`, section roles and song shapes, `planHandoff` (move + landing boundary + entry section from both songs' structure), move steps, pacing per style, report verdicts.
* `LiveViews.swift`, `RelayDecks.swift`, `StatusPanel.swift` — SwiftUI window, live board (deck cards, EQ, crossfader, move steps, energy curve, plan) and a click-through HUD over djay.
* `LiveCheck.swift` — local evidence (`Checks/<run>/report.json`): readings and outcomes only, no titles, audio or screenshots.
* `Inspector.swift` — read-only developer dump of djay's AX tree (`--inspect <uuid>`), limited to 3 song-table rows.
* `Archive/0.4.3-engine/` keeps the previous engine and its tests for reference; it is not built.

## Moves (Planner.js `planHandoff`)

Every move is timed from its **key moment**: a section boundary of the playing song, chosen from its map (a peak ending into a break or outro, or a build into a drop). The incoming song is cued at the section that makes its own key part land there (its drop, its run-up, or its intro).

| Move | Style | What happens |
|---|---|---|
| Hook call & response | Live edits | Two brief centre-fader windows reveal a one-bar loop. The fifth pass continues into the full phrase. |
| Broken-beat exit | Live edits | Three separated rolls, optional echo, then a bass gap before the cut. |
| Minimal spiral | Hypnotic | Introduce the midrange, trade it for highs and bring it back before the bass swap. |
| Shadow blend | Hypnotic | Open, dip and reopen a low-pass filter, then fade the outgoing deck. |
| Rolling percussion | Driving techno | Extend a short drum section in whole four-bar passes. Swap highs, mids and bass, then keep the old highs for eight bars. |
| Pressure release | Driving techno | Layer 8–16 bars, thin the last two bars with the filter, roll briefly and bring the bass in on the downbeat. |
| Percussion exchange | Latin groove | Eight-bar lead with an offbeat midrange answer and a four-bar exit. |
| Drop swap | Festival (Garrix) | the next song's run-up plays under the last bars, its bass cut; the crossfader goes to centre; both basses out and the outgoing filters up for the last 4 bars; a roll on the last beats; bass in and crossfader slam on the 1 |
| Switch-up | Festival / edit | the outgoing builds (filter rise, rolls or echo) and the next song's drop lands where its own drop would have been |
| Double drop | Festival | the next song's run-up is synced so both drops hit together; bass swap on the 1; 8 bars of both; slam |
| Drum layer blend | Hypnotic (Brejcha) | the next song's hats and percussion ride under the groove (low and mid killed), mids join halfway, basses swap on the 1, the outgoing thins out and leaves on the next phrase; a short intro is looped and released on the bar so its main part lands on the 1 |
| Filter blend | Hypnotic | the next song opens up from a low-pass while the outgoing rises to a high-pass; bass swap on the 1 |
| Loop build into drop | Festival / Auto | the outgoing's last 4 bars loop 4 → 2 → 1 → ½ beat into the next drop |
| Roll into drop, Echo out, Brake and drop, Phrase cut | Edit (Fred again..) | short, sharp changes for clashing keys or tempos |
| Bass-swap blends, djay transition | live check | gradual moves kept for the handoff check |

The new layers use a straight beat grid and reject known key clashes. With Sync, the tempo allowance is 4% for Driving techno and 5% for Hypnotic, Latin groove and the Live edits hook. Without Sync the decks must already be within 0.05%. Unknown keys are allowed. Loop repeats extend the lead without advancing the inherited bar grid. For the one-bar teaser the inherited offset is zero. If a slow cue misses the setup window, Relay keeps the incoming deck silent until a phrase cut.

## Testing

* Unit and static safety tests: `node --test Tests/*.test.js` (planner, verdicts, safety invariants).
* Live runner: `bash Check-Relay-Mac.command [--autostart] [--extras | --set "Playlist" --minutes 6 --style auto]`. It builds, probes where deck access lives (Relay itself, or this Terminal), runs, waits for `Checks/<run>/report.json`, prints the verdict and exits 0 = PASS, 3 = ASSISTED/INCONCLUSIVE, 1 = FAILED, 2 = BLOCKED.
* `bash Check-Relay-Mac.command --autostart --background --set-current --minutes 6 --style techno` uses the selected djay playlist. An app switch releases control unless background mode is enabled. A timed set leaves the final song playing.
* See the README for the offline JavaScriptCore and MoveRunner test. Only a desktop run can verify djay's actual playback counters, crossfader positions, deck pauses and reloads.
* Relay's own Accessibility grant was re-added on 19 Dec 2026 and verified live (D4AD9AB1), so the runner now launches Relay through Launch Services rather than from Terminal.

## Signing and permissions

`Build-Relay-Mac.command` signs with "Relay Decks Local Signing", a self-signed code-signing identity kept in its own keychain at `~/Library/Application Support/Relay Decks/Signing/` (not the login keychain; no trust settings changed). The designated requirement is `identifier "in.abirgarg.relay.decks043" and certificate leaf = H"0e5c…"`, so one Accessibility grant survives rebuilds. If that folder is deleted, the next build creates a new identity and macOS asks once more. `RELAY_ADHOC=1` forces an ad-hoc signature.

## Known limits

* BPM/key exist only for songs djay has analysed; Relay learns them as it loads songs and auditions another song when a loaded one clashes in tempo.
* djay shows bar lines once a second; Relay's bar grid keeps moves within a few tens of milliseconds in simulation and in the live logs, but nothing measures the audio itself. At exactly 120 BPM the display can't refine the grid.
* Song maps take 10–40 s per song (djay's labels follow each jump once a second, and new songs must be analysed first). They happen while the deck is silent.
* After analysis, the layered styles can audition another track on the silent deck when a better candidate and sufficient time remain. Auditioned tracks remain available for later, more compatible pairs.
* A song djay hasn't analysed before can take more than 10 s to get its BPM and sections; without them Relay can't map it and falls back to countdown-timed moves. `d25bbe71` waits up to 15 s for the BPM and 25 s for the sections (silent deck); not yet live-tested.
* Hot cues are only used if present; the tested songs had none, so drops come from djay's section labels.
* When a check, feature check, set or failed run ends, Relay puts each deck's Sync back the way it found it, reading djay after every press (verified live in E1CD9EDF). The one exception is a deck still playing at the end of a set: if switching its Sync off would change the song's speed, Relay leaves it on and says so in the log. If you take over mid-set (Relay releases control), Relay sends nothing more, so Sync stays as it was at that moment.
* Taste from Favourite Songs and Relay's takeover of a slow djay transition are implemented and unit-tested but have not run live yet.
* No automatic check judges how a mix sounds. Listen, and mark rows in the checklist.
