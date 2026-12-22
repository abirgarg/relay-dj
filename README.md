# Relay

Relay is a free, local automatic DJ for djay Pro on macOS. It reads an Apple Music playlist inside djay, plans a set in one tempo lane (harmonic keys, tempo, energy shape, artist spacing), maps every song's sections and mixes with djay's own free controls:
- drop swaps, double drops and switch-ups that land on the new song's drop
- fast loops (1, 1/2, 1/4 beat) that build into a drop and let go on it, never at a song's end
- echo, flanger and gate from djay's FX tab: one opens every mix, others play inside the songs
- bass drops, stutters and small drops every few bars while a song plays alone
- layered drum, filter and hypnotic blends with a bass swap on the 1
- an opening in the build before the first drop, then a new song every 45 to 60 seconds (Hypnotic stays longer)

Every move is timed on a bar grid and lands on a section boundary of the playing song. If a mix fails, one song plays on, both decks' settings go back and Relay tries again.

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
| Mainstage techno (default) | `mainstage` | Drop swaps and double drops with fast loops, layered grooves that swap the bass on the 1, echo exits. |
| Hard techno · Charlotte de Witte | `techno` or `charlotte` | Rolling and pressure swaps, gate chops, flanger rises, short rolls. |
| Hypnotic · Boris Brejcha | `hypnotic` or `boris` | 32 to 64 bar weaves, a slow flanger swirl, a dotted echo and one long bass glide. |
| Festival | `festival` | Rises, slams and switch-ups on the drop, the old song ringing out over it. |
| Live edits · Fred again.. | `edit` or `fred` | A hook peeks through, rolls answer it, echo leads to a phrase cut. |
| Latin groove · HUGEL | `latin` or `hugel` | Percussion trades, two-bar swells and an offbeat answer. |

These are interpretations using the songs in the chosen playlist. Relay works from section labels and EQ bands. It cannot hear the mix or isolate individual instruments. Leave Sync, EQ and loops on for the full range. The planner adapts to the section lengths, tempo, key, available controls and recent moves. Auto, djay transition and Cut remain available.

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
bash Test-Relay-Mac.command           # everything offline, about 30 seconds
node --test Tests/*.test.js           # the planner, the rules and the Swift replays
```

The replays compile Relay's own Swift against a simulated djay: starts with late songs, mixes in both directions, frozen songs, lost clocks, takeovers and recoveries. They don't prove anything about the sound. Live results are in [plan_overhaul.md](plan_overhaul.md) and [DJ-CHECKLIST.md](DJ-CHECKLIST.md).

## Documentation

| File | What's in it |
|---|---|
| `plan_overhaul.md` | Current state, rules and next steps: read this first |
| `DJ-CHECKLIST.md` | What the owner wants, with status and evidence |
| `docs/djay-controls.md` | Every djay control Relay can reach, and what was measured |
| `docs/aspects/` | One page per DJ technique: effects, loops, EQ, phrasing, tempo … |
| `START-HERE.txt` | Setup and everyday use |
| `HANDOFF.md` | How the code works, and the facts about djay behind it |
| `Relay-djay-Checklist.html` | 110 djay features, with status and evidence |
