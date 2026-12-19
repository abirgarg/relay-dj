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

## Live checks

```bash
bash Check-Relay-Mac.command --autostart                 # 3 songs, 2 handoffs
bash Check-Relay-Mac.command --autostart --extras        # loops, EQ, filter, FX, tempo, brake
bash Check-Relay-Mac.command --autostart --background --set "Playlist" --minutes 30 --style auto
```

Each run writes `Checks/<run>/report.json`, with readings and outcomes only: no song titles, audio or screenshots.

## Tests

```bash
node --test Tests/*.test.js
```

## Documentation

| File | What's in it |
|---|---|
| `START-HERE.txt` | Setup and everyday use |
| `HANDOFF.md` | How Relay works, what djay exposes and the live results |
| `Relay-djay-Checklist.html` | 110 djay features, with status and evidence |
