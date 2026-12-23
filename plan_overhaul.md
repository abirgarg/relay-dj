# Relay DJ overhaul: plan and live handoff

Read this first, then [HANDOFF.md](HANDOFF.md) for how the code works. Update the status table after every step. The owner keeps the older logs and the numbered findings (R, T, L) outside the repository.

## What the owner wants

A crazy Tomorrowland, hard techno and hypnotic DJ, not a music mixer: much happening all the time, songs changing fast, both decks always loaded, and no glitches while they use other apps. Their words on 23 Dec: "there arent enough shi yk and youre still playing songs for a while".

## Status · 23 Dec

Work is on `relay-dj-overhaul`. It was merged into `main` on 23 Dec, after all five styles passed live.

| Step | State | Evidence |
|---|---|---|
| Songs change faster | **live** (sets 31 to 35), simulated | Typical time from swap to swap: Mainstage, Auto, Festival, Live edits and Cuts 45 s, Techno 60 s, Latin 53 s, Hypnotic 83 s on purpose. A long section may now be left on an eight-bar line inside it. One dead end in Hypnotic, none elsewhere |
| Every mix opens with a gesture on the old song | played live, simulated | Echo, chops, flanger swirl or a bass drop as the new song comes in, in every layered mix of all 8 styles |
| Fast loops also lead into a chorus | built, simulated | And into a song up to 3 % slower while SYNC holds the tempo. Never at a song's end |
| Choruses count as landings | **bug fixed** | The planner scored them as "other". Landings on a drop or chorus: Mainstage 56 → 65 %, Festival 51 → 61 % |
| More happens inside songs | **live** (sets 31 to 35) | An accent every 4 bars in the loud styles (was every 8 to 16), also during the tempo ride after a mix. New: bass drops, small drops, stutters, quick echoes. Accents were skipped because the engine checked the section playing now, not the one they land in |
| Part of the playlist was never read | **bug fixed**, replayed | It ended set 30 (`AE0FEC50`, Mainstage, 23 Dec) at 122 s. The Mac was busy, so Relay read 8 of 25 songs before the music and never the rest. Now it reads the missing ones as soon as the first song plays alone. If two or three songs share a tempo they take turns, so the music doesn't stop |
| Quiet half minutes after a mix | **reduced**, no such drop in sets 33 to 35 | Sets 31 and 32 dropped 8 to 16 dB for about 30 s after three mixes: the new song came in on its intro or on the thin verse after it. The planner and the blind entry (`FlowPolicy.entry`) now look for a chorus, drop or groove first |
| Sets 31 to 35 (23 Dec), 10 minutes each, recorded | **PASS** in all five styles | Mainstage (`DD3A361C`) PASS: 11 mixes, 48 s from swap to swap (median), 9 accents, 28 audible actions a minute, quiet stretches over 8 s 54 % of the time. Techno (`749DA565`) PASS: 10 mixes, 57 s, 14 accents, 24 a minute, 57 %. Festival (`5F4A0BFE`) PASS: 11 mixes, 46 s, 12 accents, 29 a minute, 62 %. Hypnotic (`8AF1A517`) PASS: 8 mixes, 66 s, 3 accents on purpose, 22 a minute, 55 %. Auto (`387FDD49`) PASS: 9 mixes, 59 s, 17 accents, 25 a minute, 58 %. Before (sets 25 to 29): 13 to 21 a minute, 1 to 3 accents, 61 to 72 % |
| djay starts the parked song by itself | **bug fixed**, replayed | It ended set 29 (`3D2E0C26`, Festival) at 448 s. Relay stops the silent song and mixes again. If it happens twice in a row, somebody is at the controls and Relay lets go |
| djay redraws a deck in the middle of a fade | **bug fixed**, replayed | A Play button that can't be read for up to 0.6 s no longer counts as a takeover |
| The owner opens a menu, the search or another playlist | **bug fixed**, replayed | Two of the owner's runs of 22 Dec ended this way. Relay presses nothing and waits: 20 s while one song plays, 2.5 s in a mix. The next load waits for the playlist as long as the song allows |
| The owner's audio model (`tomorrowlandtransformer`) | checked, one idea used | It learned from 73 songs and one Relay recording, not from DJ sets. It hears Relay's gestures no better than chance (0.53, a plain loudness change scores the same), and Relay has no audio while it plays, so it can't steer a set. Used: its definition of a noticeable moment, now `moments` in Mix QA, and the length of gaps in the bass, which shortened Relay's bass drops to one or two bars |
| Sets 25 to 28 on the previous build | played | Techno (`73B3322D`) and Hypnotic (`04B857E3`) PASS. Auto (`DC016AB2`) played to the end with one mix tried twice. Quiet stretches over 8 s made up 61 to 69 % of the time, which is what this step changes |

**Open**
- More than half of each set is still in stretches of over 8 s without a new audible action. This is the next thing to improve.
- djay refuses the first load after a mix about half the time (1 to 9 times in a 10-minute set). Relay closes the alert and asks again. The time since the mix makes no clear difference.
- With 25 songs, the loud styles play every fitting song in about 9 minutes, then the earliest ones return.
- Mainstage and Techno were recorded before the landing change. Latin, Live edits and Cuts have no recorded set on this build.
- djay's window went missing for about 4 s in a mix (`run-2026-12-22T15-43-31Z`). Cause unknown. Relay now waits longer once the mix has been stopped.
- Loudness dips around some swaps (L12, L15, L17).
- A 30-minute Techno set from 24 songs still runs out of matching songs in some simulations.

## How to continue

1. Check `git log` and `git status` first: another contributor may be working in the same folder. Only one session at a time may drive djay.
2. Offline: `bash Test-Relay-Mac.command` (about 35 s, all tests) and `bash Build-Relay-Mac.command --build-only` with Relay closed.
3. Live: djay open on a playlist, both decks paused, screen unlocked. Then `bash Check-Relay-Mac.command --autostart --background --hide-window --set-current --minutes 12 --style mainstage`.
4. Read `Checks/<run>/report.json`: `result`, `recoveredMixes`, `songAccents` (each with a `reason` if it was skipped), the `fx.*` and `roll` features and each mix's `landing`. A set with `recoveredMixes` above 0 counts as INCONCLUSIVE.
5. A fix needs a test that failed before it. Only a live run counts as live proof.

## Rules

**The owner's decisions**
- **Trigger pads:** Relay places temporary hot cues and deletes only those when the set ends. The owner's cues are never touched.
- **Live tests:** run and record whenever ready, without asking. Recordings are temporary files, deleted after the analysis. Wait while the owner plays music in djay.
- **Tempo:** one lane of ±4 to 6 % per step that rises slowly. Never half-time, never a slow switch.
- **"Could not load track":** Relay may press OK on that exact alert and load a different song. Any other dialog stops Relay.
- **Git:** push `relay-dj-overhaul` when the work is done (their go-ahead of 22 Dec). Merged into `main` on 23 Dec with the owner's yes. Each later merge needs a new one. Commits carry only the owner's name. `Checks/` and `Video/` are never committed.

**Banned in every mix**, each with a unit test (C3)
- halving a loop below 1 beat at a song's end
- a half-time song, or one that plays 6 % slower or more
- an overlap under 8 bars, except a planned drop cut
- a sudden full EQ kill on an audible song, except stabs and the bass swap on the 1
- a crossfader jump to a song that isn't audible yet, except a drop slam
- any gap of silence

**Safety**, enforced by `Tests/safety.test.js`
- djay is the only app Relay controls, and keys go to djay's process only, each after a fresh check.
- No purchases, trials or PRO features. No network, and no screen or audio capture inside Relay. The recorder is a separate tool for tests.
- A dialog, menu or search field in djay stops all input. Relay waits a short time for it to close and presses nothing meanwhile.
- Never press Shift Downbeat, Reset Sections, Toggle Section Editing, BPM Half or Double, Clear Cue Points, or the FX assignment buttons.
- If the owner moves the crossfader or stops the playing song, Relay lets go.
- No song titles in logs or reports.

## Requirements

[DJ-CHECKLIST.md](DJ-CHECKLIST.md) holds the status and evidence of each row.

**A. App flow (Relay ↔ djay)**
- A1. Both decks are loaded and mapped every start. Music starts within ~15 s of Start.
- A2. No glitches while you work in other apps:
  - Relay is kept awake (App Nap off) during a session.
  - The report records tick jitter (target p99 < 15 ms).
- A3. Brief djay redraws during loads never release control. Relay pauses its automation and waits them out; the live deck keeps playing. Only a real dialog that persists makes Relay wait and then release.
- A4. Closing Relay's window doesn't stop the set. Release from the HUD or a menu-bar item.
- A5. Starting while a deck is already playing adopts that song as the live deck.
- A6. A song never runs out mid-plan:
  - The next song is mapped early.
  - A runway guard plans an emergency move when time gets short.
  - "Deck stopped" needs three readings plus a still clock.
- A7. A song that fails to load (Apple Music hiccup) is skipped, and the set continues.
- A8. Smooth UI: the board animates from the bar grid at 30 fps, with no publish storms.

**B. DJ craft**
- B1. **Crossfader:** eased curves (S, sharp, constant-power feel), centre rides, cuts and slams on the 1, and quick-cut stabs. All non-blocking.
- B2. **EQ (lows, mids, highs):** smooth sweeps over beats instead of only kills, bass swap on the 1, mid/high trading, and kills used only as deliberate stabs.
- B3. **Knobs and FX:** eased filter sweeps (HPF out / LPF in), echo throws on the last beat, flanger/gate builds, brake.
- B4. **Beats and phrasing:**
  - Every overlap is phrase-aligned (8/16/32 bars on both songs).
  - Kicks stay in phase.
  - Key moments are chosen from phrase structure.
  - The bar grid stays accurate.
- B5. **Waveforms and structure:**
  - Song maps are fast and cached per session.
  - Drops, breakdowns and vocal sections are known.
  - Relay's board shows both decks as scrolling section "waveforms" with the planned move overlaid.
- B6. **Loops:**
  - 4/8/16-bar loops extend intros and outros and release on the phrase.
  - Loops are never halved below 1 beat at the end of a song.
  - Rolls only as short fills.
- B7. **Tempo, BPM and sync:**
  - Tempo lane of ±4–6% per step.
  - Gradual ramps (both decks meet over the overlap).
  - No half-time switches.
  - Sync only while songs overlap, then a glide home.
  - Key lock stays on.
- B8. **Trigger pads:**
  - Temporary hot cues on the drop, build and hook.
  - Cue drops exactly on the 1.
  - Pad stabs and juggles in builds.
  - Cleanup at the end (and after a crash, the next time that song loads).
  - Fallback to loop-roll pads and beat jumps if djay won't set cues on streams.
- B9. **Jog and nudges:** phase correction when drift shows. Pitch bend is done with real bend controls if djay exposes them, otherwise with timed ±0.1% tempo nudges.
- B10. **Faders and tuners:**
  - Channel volume faders for blends.
  - Gain matching between songs.
  - Match Key / key shift when keys clash.

- B11. **Song FX tab**. Discover the dedicated per-deck FX view and remember the prior view. Use only individually verified free Gate, Echo, Reverb and any other positively identified free effects. Confirm the slot, assignment, on/off state, beat value and wet/dry and parameter readings. Verify 5% steps on those sliders and restore every owned setting. part 4 keeps the transition filters and brake. part 12 consumes `fxtab.*` for rhythmic builds, spatial breakdowns and echo tails.

**C. Transitions and vibe**
- C1. A new default style, **Mainstage techno** (Tomorrowland + hard techno + hypnotic), that picks per section pair:
  - breakdown → drop swap or double drop;
  - groove → 16–32-bar layered blend;
  - build → switch-up with a pad cue drop.
- C2. Every transition is *prep → layer → swap → exit*. No non-transitions and no abrupt endings.
- C3. Banned patterns, each enforced by a unit test:
  - loop halving below 1 beat at a song's end;
  - a switch to a half-time or ≥ 6% slower song;
  - an overlap shorter than 8 bars, except a planned drop cut;
  - an un-eased full EQ kill on an audible layer, except stabs and the bass swap on the 1;
  - the crossfader jumping to a song that isn't already audible, except a drop slam;
  - any silence gap.
- C4. Variety: no move twice in a row, and every style uses at least 4 distinct moves per 30 minutes.
- C5. The set's energy builds to a peak: tempo and intensity ramp across the set.

**D. Evidence**
- D1. Unit tests, static safety tests and offline Swift simulations pass.
- D2. A live feature check of every new control: pads, EQ sweeps, faders, nudges, key match.
- D3. Live 12-minute background sets in Mainstage, Techno, Hypnotic and Festival:
  - reports PASS with no releases;
  - Relay's window hidden;
  - audio QA within thresholds on ≥ 90% of transitions;
  - zero banned patterns.
- D4. A short listening session for you, with ratings marked in `Relay-djay-Checklist.html`.
