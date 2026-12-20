# djay probes (developer tools, never built into Relay)

- `axdump.swift`: read-only dump of djay's main window (AX tree with roles, values, actions).
- `probe.swift`:
  - `probe read`: read-only state of both decks, the mixer and the pads.
  - `probe active <out.json>`: the Phase 0 capability probe on deck 2 (silent: crossfader on deck 1). It only runs when both decks are paused. It measures:
    - hot cue set / jump / empty-pad press / Edit-mode delete;
    - slider step sizes;
    - key raise / lower / match;
    - beat-jump lengths;
    - FX 2/3;
    - pitch bend readouts.

    It restores what it changed. A cue it placed is removed with Edit mode or, only when the song had no other cues, Clear Cue Points.
- `wait-idle.sh`: polls `probe read` until both decks have been paused and unchanged for 3 minutes.

Build: `xcrun swiftc -O probe.swift -o probe`. Running it from Terminal needs Terminal's Accessibility permission.
