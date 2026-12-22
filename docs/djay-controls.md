# djay Pro 6.0.2: controls Relay can reach (inventory, 20 Dec 2026)

This is a read-only scan of djay's main window and menu bar through Accessibility (AX), using `axdump` (scratch tool) and `RelayMac --inspect`.
- Every deck control is described as `"<Name>, Deck N"`, with N = 1 or 2.
- Values are text.
- djay reports `AXEnabled = false` on working controls, so never use it as evidence.
- `AXWindows` is empty while djay is full screen in another space. Use `AXFocusedWindow` / `AXMainWindow`, as `currentWindow()` does.

Status key:
- **seen**: present in the AX tree, behaviour not yet measured.
- **verified**: measured live in an earlier Relay run (see HANDOFF.md).
- **probe**: needs the Phase 0 capability probe on a silent deck. It waits until you stop playing music in djay. Results will be added here.

## Per deck (Deck 1 shown; Deck 2 identical)

| AX description | Role / actions | Value | Status | Notes |
|---|---|---|---|---|
| `Play / Pause, Deck N` | button · Press | `Active` while playing | verified | keys `1` / `0` |
| `Time, Deck N` | button · Press (toggles elapsed/remaining) | `-03:42` | verified | redrawn once a second |
| `Duration, Deck N` | static text (hidden duplicate) | `04:10` | verified | |
| `Section, Deck N` | static text | `Buildup`, `Drop`, … | verified | |
| `Current Section, Deck N` | button | `-7` (bars left) | verified | redrawn once a second |
| `BPM, Deck N` | static text | `132 BPM` | verified | analysed tempo |
| `<bpm>, Deck N` | button | | verified | live tempo after pitch/sync |
| `Tempo, Deck N` | slider · Increment/Decrement | `0%`, `-0.7%` | verified | nudge keys ⌃⌥3/4, ⌃⌥7/8 = 0.1 % |
| `Sync, Deck N` (2 copies) | button · Press | `Active` | verified | linked across decks |
| `BPM Half` / `BPM Double, Deck N` | button · Press | | seen | changes djay's beatgrid tempo reading: don't use in sets |
| `Key, Deck N` | button · Press (cycles notation) | `b`, `e flat` | verified | spoken key names |
| `Raise Key` / `Lower Key` / `Match Key, Deck N` | button · Press | | **probe** | Key shift / Match Key (menu ⇧2 / ⇧9) |
| `Toggle Key Lock, Deck N` | button · Press | `Active` | verified | on by default |
| `Pitch Bend +` / `Pitch Bend -, Deck N` | button · Press | | **probe** | **real pitch bend**: jog-style phase nudge |
| `Jogwheel, Deck N` | unknown, no actions | | seen | not drivable through AX |
| `Overview waveform` / `Waveform, Deck N` | unknown, no actions | | seen | no position exposed |
| `Low` / `Mid` / `High EQ, Deck N` | slider · Increment/Decrement | `50%` = neutral, `0%` = killed | verified (kill) / **probe** (step size) | kill keys ⌃X/C/V, ⌃B/N/M; ± keys ⌃W/E/R ⌃S/D/F (deck 1) |
| `Filter, Deck N` | slider · Increment/Decrement | `50%` neutral, 5 % steps | verified | > 50 % = high-pass |
| `Gain, Deck N` | slider · Increment/Decrement | `50%` (here 42–43 %) | **probe** | gain matching |
| `Line volume, Deck N` | slider · Increment/Decrement | `100%` | **probe** (step size) | channel fader |
| `EQ Type, Deck N` | pop-up | | seen | don't change |
| `Filter Effects, Deck N` | pop-up | | seen | don't change |
| `Loop, Deck N` | button · Press (title = length) | title `4 Beats`, value `Active` | verified | keys A / L |
| `Loop Half` / `Loop Double, Deck N` | button · Press | | verified | |
| `Loop Roll, Deck N` | button · Press (pad mode) | | seen | roll keys ⌃1…5 / ⌃6…0 verified |
| `Looping, Deck N` | button (pad mode, shows options) | | seen | |
| `Beat Jump Backward` / `Forward, Deck N` | button · Press | value = jump size, `Phrase` | verified | menu Beat Jump ▸ Decrease/Increase Length changes the size (**probe**) |
| `Cue 1`…`Cue 8, Deck N` | button · Press | empty when no cue (**probe**: set state) | **probe** | **hot cue pads** |
| `Cue Points, Deck N` | pop-up (pad mode / options) | | seen | |
| `Cuepoint Range, Deck N` | pop-up | | seen | pad page |
| `Edit, Deck N` (2 copies) | button · Press | | **probe** | pad edit mode (delete one cue?) |
| `Magic Cue Points, Deck N` | button · Press | `Active` | **probe** | djay's automatic cue points |
| `Quantize Cues, Deck N` | button · Press | `Active` | seen | cue triggers snap to the beat |
| `Quantize, Deck N` | pop-up | `Beat` | seen | resolution; menu Deck ▸ Quantize is the on/off |
| `CUE, Deck N` / `Set start point` / `Jump to start point` | button · Press | | seen | Start CUE |
| `Instant FX Hold, Deck N` | button | `Active` | seen | |
| `Main Instant FX 1` / `2, Deck N` | button · Press | | **probe** | instant FX pads |
| `FX, Deck N` | button (pad mode) | | seen | menu FX 1/2/3 Enabled. See "FX tab" below |
| `Precue, Deck N` | button | | seen | headphones (PRO per checklist): don't use |
| `Phrase, Deck N`, `Phrase Actions`, `Toggle Phrase Actions` | buttons / pop-up | | seen | phrase meter |
| `Shift Downbeat Left` / `Right, Deck N`, `Reset Sections`, `Toggle Section Editing` | buttons | | seen | **edits song analysis: never press** |
| `Neural Mix …`, `Acapella`, `Instrumental`, `Percussive`, `Tonal`, `Slice …`, `Pitch Cue`, `Pre-Trigger Neural Mix Changes`, `DVS`, `Select device`, `Hardware Pads`, `Presets` | various | | — | **never press** (PRO, stems unavailable on streams, or hardware) |

## Mixer

| AX description | Role / actions | Value | Notes |
|---|---|---|---|
| `Crossfader` (2 copies) | slider · Increment/Decrement | `0%`…`100%` (0 = deck 1) | keys ⇧⌘←/↑/→ jump, ⌃←/→ 2 % steps (verified) |
| `Crossfader FX` | pop-up | | PRO: never press |
| Mixer ▸ Crossfade Curve | menu: Default, Linear, Constant Power, Dipped, Cut | `Default` checked | Relay may switch it for a set and restore it at the end |
| Mixer ▸ Linefader Curve | menu: Default, Linear, Cut | `Default` checked | same |
| Mixer ▸ Main Out Effect | menu of Apple AUs | `No Effect` | not used (affects the master, no parameter control) |
| Mixer ▸ Transition to Left / Right | ← / → | | djay's own transition (verified). **A plain arrow key starts the other deck**: never use it as a jump |

## Deck menus (Deck 1 keys; Deck 2 in brackets)

| Menu item | Shortcut | Notes |
|---|---|---|
| Play | `1` [`0`] | |
| Reverse | ⌥1 [⌥0] | |
| Brake | ⌥⌘1 [⌥⌘0] | verified |
| Go to Beginning, Repeat, Slip Mode, Quantize | — | Quantize on/off verified |
| BPM ▸ Sync / Half / Double / Restore Analyzed | `2` [`9`] | |
| Key ▸ Match Key | ⇧2 [⇧9] | |
| Key ▸ Key Lock | ⌃⌥5 [⌃⌥6] | |
| Key ▸ Pitch − / Pitch + | — | key shift by a semitone (**probe**) |
| FX ▸ FX 1/2/3 Enabled | `5` / ⌥5 / — [`6` / ⌥6 / —] | FX 3 via menu only |
| Cue Points ▸ Jump to Start CUE | Q [P] | |
| Cue Points ▸ Jump to Cue Point 1–4 | W E R T [O I U Y] | |
| Cue Points ▸ Set Start CUE | ⌥Q [⌥P] | |
| Cue Points ▸ **Set Cue Point 1–4** | ⌥W ⌥E ⌥R ⌥T [⌥O ⌥I ⌥U ⌥Y] | sets a hot cue at the playhead (**probe**) |
| Cue Points ▸ Clear Start CUE | — | |
| Cue Points ▸ **Clear Cue Points** | ⌥⇧Q [⌥⇧P] | forbidden in every case. Only individually owned cues may be removed, one pad at a time |
| Looping ▸ Auto Loop / Loop Half / Loop Double | A, ⌥S, ⌥D [L, ⌥J, ⌥K] | verified |
| Looping ▸ Loop In / Loop Out | S, D [J, K] | manual loop points |
| Looping ▸ Activate Loops on Entry | — | |
| Beat Jump ▸ Backward / Forward | 3, 4 [7, 8] | verified |
| Beat Jump ▸ Decrease / Increase Length | — | jump size: Phrase ↔ smaller (**probe**) |
| Load Previous / Next Track, Load Scratch Tools | — | |
| Instant Double | ⇧⌘D [⇧⌘J] | copies the other deck's song and position (**probe**) |
| Eject | — | |

## Other menus

- View: Two Decks …, Show FX Bar (⌘2), Show Toolbox (⌘6), Show Waveforms (⌘7), Show Phrase Meter (⌘8), Show Jog Wheel.
- Library: Analyze (single song), Preview Track (⌘§), Add Selection to Queue.
- djay Pro: "Unlock All PRO Features…": **never press**.

## Live state when scanned

At 23:45 both decks were playing:
- deck 1 in a 4-beat loop in its Buildup at 132 BPM;
- deck 2 at 130 BPM, muted by the crossfader at 0 %;
- gain 43 % / 42 %, line volume 100 %, Quantize on, Key Lock on, crossfade curve Default.

The saved scan above describes an earlier session. See the subsequent paused probe below.

## Probe results, 21 Dec 2026 12:35 (`Tools/probe/probe active`, deck 2, both decks paused)

- **AX slider step = exactly 5 %** for Line volume, Gain, Low/Mid/High EQ and Filter. Each was moved one step and restored, both read back.
- **Beat jump size is a user setting:**
  - Deck 2 showed `Loop Size` (deck 1 showed `Phrase` on 20 Dec).
  - Beat Jump ▸ Decrease Length gave `128 Beats`; Increase Length restored `Loop Size`.
  - Relay's song mapping needs `Phrase`. It must switch to Phrase for the session and restore the owner's size at the end.
- **Cue pads 1–8 can be off screen:**
  - Deck 2's `Cue 1…8` buttons were absent: its pad area showed another mode.
  - Cue shortcuts (Jump W/E/R/T, Set ⌥W…) work through djay's menus regardless.
  - Reading or pressing pads 5–8 needs the Cue Points pad view, which must be restored afterwards.
- Visible on deck 2: Pitch Bend ±, Raise/Lower/Match Key, Toggle Key Lock, Quantize Cues. The FX 1/2/3 Enabled menu items were readable.
- Not measured by this probe, by design: anything that starts audio, moves the crossfader, sets or clears cues, or changes key. Those run in the production `--extras` feature check after integration.

## FX tab, 22 Dec 2026 (measured live, both decks)

The controls exist only while the FX bar is open (toolbar switch with help text `FX Bar`, value 0 or 1, one Press; it closes another open panel).

| AX description | Role | Values and result |
|---|---|---|
| `Echo, FX 1, Deck N`, `Flanger, FX 2, Deck N`, `Gate, FX 3, Deck N` | button | Names the effect in the slot. **Never press** |
| `Enabled, FX n, Deck N` | button · Press | `Active` while on. Answers at once |
| `Wet/dry, FX n, Deck N` | slider | 5 % steps, default 100 % |
| `Parameter, FX n, Deck N` | slider | 5 % steps |
| `FX n Parameter minus` / `plus, Deck N` | button · Press | Walks the divisions |
| `FX n Parameter, Deck N` | static text | Echo 1/16, 1/8, 1/4, 1/2, 3/4, 1 BEAT. Gate 1/16, 1/8, 1/4, 1/2, 1 BEAT. The flanger has none |
| `Previous` / `Next, FX n`, `Manual FX`, `Instant FX` | buttons | Change the owner's selection. **Never press** |

- All three effects are free: no PRO prompt on switching any of them on or off.
- Menu `Deck N ▸ FX ▸ FX n Assignment` = Deck, Drums, Harmonic, Vocals: what the effect plays on. Only `Deck` is used.
- Sound: echo keeps the dry sound, falls 6 dB per beat and rings on after a slam, a switch-off and a pause. Its input is after the fader. Flanger keeps the level. Gate is open for the first half of each division and silent for the second at 100 % wet.

## Loop rolls, 22 Dec 2026 (recorded, 10 builds)

- Keys ⌃1…⌃5 (deck 1) and ⌃6…⌃0 (deck 2) = 1/16, 1/8, 1/4, 1/2, 1 beat while held. The song runs on underneath.
- Chained rolls lock only if the next key goes down before the last one comes up (15 ms overlap): 10 of 10. Letting go first lost the 1/2-beat roll.
- Loudness of 1/4 rolls: +4 to +6 dB on deck 1 (low end about +7), +1 to +2 dB on deck 2.
- While a roll is held djay's clock and bar count freeze or flicker.

## Loading, clock and beat jump, 22 Dec 2026

- djay starts every song it loads by itself, 0.75 to 0.9 s after its title appears. A newer load request for a deck cancels the older one.
- A song that Apple Music refuses shows an alert titled exactly `Could not load track` with one OK button. Seen as a separate modal dialog and as a sheet on the main window.
- `Current Section` (bars left) keeps the previous section's length after many jumps on a paused deck. The section name and the clock are right.
- When a song starts aligned to the beat, the whole-second clock may turn back by one second once.
- One tempo key press is **0.1 BPM**, whatever the song's tempo. The display rounds to 0.1 %.
- Beat jump lengths: Phrase ↔ Loop Size ↔ 128 Beats (through the menu, proven), then 64 and 32 Beats (expected, not measured yet). A Phrase jump inside the last section does nothing.

## Learned while mixing live, 22 Dec 2026

- djay rebuilds a deck's controls when a song loads. Old accessibility references go blank; a new scan takes 50 to 66 ms.
- A song that streams for the first time can start several seconds late. It ignores beat jumps until then.
- `Current Section` counts down in negative bars, exists twice, and repaints about once a second: it can be up to 1 s late, never early.
- A section label can be empty at first and arrive late. That is not a new section.
- `Tempo, Deck N` is a rounded percentage. The exact playing tempo is a button whose description is `<bpm>, Deck N`. `BPM, Deck N` is the song's own tempo.
- SYNC: press it on the silent deck only.
- The FX slots can hold effects other than Echo, Flanger and Gate. Alarm and Bit Crusher were seen on one deck, so look an effect up by name, never by slot.
- Beat jumps: 21 to 34 ms typical, 192 ms at most. 1 to 2 % of the keys are ignored; a second press recovered every one.
- While the screen is locked djay has no accessible window at all. The music plays on.
