# Relay

Relay is a free, local automatic DJ for djay Pro on macOS. It reads an Apple Music playlist inside djay, plans a set (harmonic keys, tempo, energy shape, artist spacing), maps every song's sections and mixes with djay's own free controls:
- drop swaps, double drops and switch-ups
- drum-layer and filter blends
- loop builds, rolls, echo and brake exits

Every move is timed on a bar grid and lands on a section boundary of the playing song.

Relay controls only djay, through macOS Accessibility, and sends its keystrokes to djay's process alone. It never:
- buys anything or starts trials
- opens paid features (Automix, Sampler, Neural Mix)
- records, or captures the screen or audio
- uses the network

## Requirements

- macOS with djay Pro 6 (free tier), in the Two Decks layout with the Default keyboard shortcuts
- "Relay Decks" enabled in System Settings → Privacy & Security → Accessibility
- Node.js, only for running the tests

## Build and run

```bash
bash Build-Relay-Mac.command          # builds, signs locally and opens Relay
```

In Relay, choose a set length, energy shape and mixing style, pick a playlist and press Start. With **Keep mixing while I use other apps** switched on, Relay keeps mixing while you work in other apps. Moving djay's crossfader, stopping the playing deck or pressing Release hands control back to you.

## Mixing styles

| Style | Runner option | What to listen for |
|---|---|---|
| Live edits · Fred again.. | `edit` or `fred` | A one-bar hook peeks through twice, or spaced rolls and echo lead to a phrase cut. |
| Hypnotic · Boris Brejcha | `hypnotic` or `boris` | A slow exchange of mids and highs or a darker filter opening, with a single bass handoff. |
| Driving techno · Charlotte de Witte | `techno` or `charlotte` | A 16–32 bar layer with eight bars of outgoing highs after the swap, or an 8–16 bar rise with a short roll. |
| Latin groove · HUGEL | `latin` or `hugel` | An eight-bar percussion lead, offbeat midrange exchange and a four-bar exit. |

These are interpretations using the songs in the chosen playlist. Relay works from section labels and EQ bands. It cannot hear the mix or isolate individual instruments. Leave Sync, EQ and loops on for the full range. The planner adapts to the section lengths, tempo, key, available controls and recent moves. Auto, Festival, djay transition and Cut remain available.

## Live checks

```bash
bash Check-Relay-Mac.command --autostart                 # 3 songs, 2 handoffs
bash Check-Relay-Mac.command --autostart --extras        # loops, EQ, filter, FX, tempo, brake
bash Check-Relay-Mac.command --autostart --background --set "Playlist" --minutes 30 --style auto
bash Check-Relay-Mac.command --autostart --background --set-current --minutes 6 --style techno
```

`--set-current` uses the playlist selected in djay. Both decks must be paused before starting. Timed sets leave the last song playing. Each run writes `Checks/<run>/report.json` with readings and outcomes. A set report names the selected style and the actual move for each handoff, including fallbacks. It contains no song titles, audio or screenshots.

## Tests

```bash
node --test Tests/*.test.js
```

On macOS, the offline Swift test runs all seven additional moves through JavaScriptCore and MoveRunner in both directions with simulated decks.

```bash
testdir=$(mktemp -d)
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library Mac/{AX,Shortcuts,MoveRunner}.swift Tests/StyleRunner.swift -o "$testdir/StyleRunner"
"$testdir/StyleRunner" Mac/Planner.js
```

## Documentation

| File | What's in it |
|---|---|
| `START-HERE.txt` | Setup and everyday use |
| `HANDOFF.md` | How Relay works, what djay exposes and the live results |
| `Relay-djay-Checklist.html` | 110 djay features, with status and evidence |
