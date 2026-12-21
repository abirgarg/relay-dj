# App flow and performance

Relay controls only djay through its verified process and Accessibility window. Its transport buttons expose a playing state, and its time display updates in whole seconds. Loading can start playback automatically. The song table may have no tempo or key until a stream has been analysed. See [djay controls](../djay-controls.md).

## Starting a set

- The app defaults to Mainstage techno. The Start button can continue one live deck when the other is paused and the crossfader is fully on the playing side. The live clock must advance, the idle clock must be still, the loop must be off and the live song must have a readable tempo and more than 45 seconds left. Either deck can be live. Relay does not seek the adopted song.
- Every automated set, live check and feature check requires both decks to be paused. Relay checks both transports again after 1.2 seconds. It stops if a deck changes during preflight. An empty idle deck may have no clock.
- Startup uses 24 rows distributed across the playlist. A longer set expands the table to 240 rows when there is time. If enabled, initial taste matching samples up to 36 favourite songs. The normal set planner ranks the songs.
- Loading requires the Apple Music source, the same selected playlist, a matching row and title, a still target deck and a crossfader reading within 0.5 percentage points of the opposite end. When both decks are paused, Relay masks the destination before loading. It checks again after selecting the row, immediately before the shortcut.
- Two consistent readings of the requested title, duration and remaining clock must settle. If djay starts the track, Relay pauses it while muted. It then confirms the track is paused within 1.5 seconds of the beginning. Only a stream timeout with the deck still idle and no unexpected playback or replacement song permits trying another row.
- The opening scan uses up to 3.5 seconds of spare startup time. Late analysis and partial maps continue from labels seen during playback. Relay starts preparing the other deck as soon as the opening clock is verified. A passive map contains only observed sections, so future sections may be unknown.

## While mixing

Relay requests a user-initiated, latency-critical macOS activity for the session and ends it on success, failure or release. Active automation receives pulses during short waits and held controls. A held key always receives its key-up. The engine coalesces UI and HUD updates over 100 ms. A view can use `gridSnapshot(_:)` to interpolate the current bar and seconds per bar locally at 30 fps.

A brief loss of the verified window suspends input and automation at guarded waits and load dispatches for up to 2.5 seconds, bounded by the session deadline. A replacement AX object is accepted only when the current verified main window has the same positive native window number. If that attribute is unavailable, the original AX object must return. No shortcut is replayed after dispatch. A persistent sheet or dialog, lost trust, cancellation, deadline or an unsafe focus prevents further control.

Closing the board leaves the session running. The waveform menu can reopen Relay or release control. The passive HUD is visible only while djay is frontmost. With background mixing disabled, switching away from djay releases control. The check runner accepts `--background` and `--hide-window` for sets, feature checks and handoff checks.

The engine verifies a suspected stop against three paused readings and an unchanged readable clock across at least 1.2 seconds. An unreadable transport suspends decisions. A persistent loss of verification, manual fader move or change of live song gives control back.

## For the transition designer

1. Respect the actual and analysed tempos. Relay rejects a decrease of 6% or more, an increase over 6%, unknown analysed tempo on the incoming deck and any half-time or double-time switch. The tempo technique can further restrict the lane. A last candidate gets the same checks as the first. Repeated titles and adjacent shared artists are excluded.
2. Every style, including Mainstage, driving techno, hypnotic and festival, needs a confirmed incoming cue. Prefer a phrase-aligned layered move when both maps support it. Keep any unobserved part of a partial map out of structural predictions.
3. The scanner should inspect `flowPreparationExpired` in each wait and jump loop and restore the parked deck before it returns. The engine clears the deadline before cueing. It reserves the larger of 62 seconds or 25 bars plus 6 seconds against both the live clock and the session deadline. A scan can spend up to 35 seconds of the excess.
4. If a full plan cannot fit, `fixedPlan("emergency", …)` must provide an eight-bar overlap. Setup starts at beat −8. Play starts on beat 0, outgoing pause is at +32 and final actions finish by +35. Relay schedules a phrase line at least three bars ahead and reserves a nine-bar tail. The runner must use `flowState.emergencyKey` as the key instant without refitting it. The caller clears it on return, including failures. With insufficient verified time for that move, Relay leaves the live song playing.
5. The successful set path calls the shared cleanup hooks. Release immediately cancels control. Cleanup must never send input after a takeover or a failed guard.

## Evidence

`Tests/flow.test.js` exercises the Swift startup matrix, stopped-clock rules, tempo boundaries and phrase scheduling without linking the app. It also checks guard placement, load retries, session activity and menu-bar release. Run `node --test Tests/*.test.js` and the macOS Swift typecheck in [the contract](CONTRACT.md).

Reports include `timeToMusicSeconds` from Start to Play readback, `confirmedMotionSeconds` from Start to clock proof, `bothDecksReadySeconds`, `openingSectionCounts`, `windowRecoveries`, `loadSkips`, `runwayMoves`, `hiddenWindow` and the adopted deck number when applicable. Active ramps contribute `tickJitterMs`. A zero startup time on adoption denotes music already playing. Actual sound, a typical start near 15 seconds, both maps, background jitter below 15 ms at p99 and recovery from live redraws still need live verification.
