# djay capability checks

Build with `bash Tools/probe/build.sh` from the repository root. An optional absolute output path places the binary in scratch storage.

- `Tools/probe/probe read` reads both play states, clocks, mixer and tempo through the same guarded connection as Relay.
- `Tools/probe/probe idle` reports an idle fingerprint only if both buttons are readable and paused. Loaded songs need a readable clock.
- `bash Tools/probe/wait-idle.sh` waits for seven identical positive readings over three minutes. Any error or changed reading resets the timer. This watcher never starts a test itself.
- `Tools/probe/probe active /path/to/new-capabilities.json` takes two readings 1.25 seconds apart. On stable paused decks, it measures slider increments and beat-jump length changes, verifies restoration and inventories buttons and FX menus. It does not move the crossfader, start audio, clear cues or change keys. Only choose an unused output path.
- `bash Check-Relay-Mac.command --autostart --background --extras` is the separate performance check. It exercises the actual production handlers, including controls that require playback or cue ownership. Run only on idle decks.

The command-line probe needs Accessibility in the session that launches it. A probe that stops before measuring anything establishes no capabilities. The raw AX tree from `axdump.swift` is local debugging material and can include song metadata. Never include the dump in a public report.
