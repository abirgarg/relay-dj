# Song structure and the live board

djay exposes a section label, a bar countdown and a whole-second clock. Phrase-sized Beat Jump Forward lands on the next section. The waveform controls expose no sample data. The two deck strips draw the labelled structure, with one column per beat and heights based on the section role. Vocal risk is a label-based estimate. No recording, stem isolation or analysis edits are involved.

## Preparing a deck

- `scanStructure(deck)` reads the opening, then walks up to 32 phrases. Preparation has a 3.5 s budget, including at most 1.1 s waiting for analysis. The flow deadline or link reserve can stop it sooner. Polls are spaced by 55 ms. Slow Accessibility responses may extend wall time.
- Before a seek Relay verifies that the target is paused. Either both decks must be paused or the target must be on the silent side of the crossfader. Relay leaves the beat jump size untouched and only jumps at Phrase.
- Each jump requires a forward clock change and two matching readings of the section, bars and clock. The duration of the previous section checks the jump distance after Trim. An unconfirmed landing ends the scan, with no second press. Relay returns only the verified prefix. A guarded Go to Beginning gets up to ten 50 ms polls to verify the rewind. Release, lost control, a changed track or lost silence preclude further seeks.
- The session cache keys on title, artist, duration and analysed BPM, checked against the opening section. Only maps that reached closing Trim or account for the remaining duration enter the cache. Neither the cache nor its keys go into reports. The sections feature reports count, source and duration.
- `cueSection(deck, index)` verifies the path from the opening to the requested raw map index, with a four-second budget. A mismatch invalidates the cache, attempts a safe rewind and throws. Replan from a verified entry before starting playback. `cueFirstBeat(deck)` can skip an opening Trim when a full map is unavailable. A failed jump returns to the beginning.
- These are preparation calls. No `struct.*` steps run during the overlap, and no hot cues are written.

## For the transition designer

Use `RelayTechniques.structure` with the raw `[{name, bars}]` map. A prefix ending at bar 32 only tells you what happens up to bar 32. Check the deck clock separately for available runway.

| Helper | Result |
| --- | --- |
| `profile(map)` | Sections with raw cue index, name, role, start, end, bars, energy and vocal risk. Start is zero at the first downbeat after Trim. End is exclusive. An invalid section ends the prefix. |
| `role(name)` | trim, intro, build, break, drop, hook, verse, groove, outro or unknown. Energy ranges from 0 to 1 and is null for unknown roles. |
| `drops(map)`, `breakdowns(map)` | All matching profile entries in order. A chorus alone does not establish a drop. |
| `vocalRisk(name)`, `vocalSections(map)` | Labelled vocals and possible vocals such as a hook or verse appear in the list. Other sections may have low or unknown risk. |
| `vocalClash(outMap, outBar, inMap, inBar, bars)` | True when two likely vocal sections intersect during the specified overlap. The two offsets are song bars at overlap start. False cannot certify the absence of vocals. |

For Mainstage, align the build exit and an explicit incoming drop, leaving one bass line on the downbeat. For hard techno, layer a drum groove over an intro for 16 bars. For hypnotic sets, trade a 16 or 32 bar instrumental phrase with a long sweep. For festival moves, pair a breakdown or build with a verified drop and keep potential vocal hooks apart. Avoid choosing the next occurrence by name alone.

## Live board

Call `view.updateGrid(gridSnapshot(i))` during refresh. The view extrapolates from the monotonic bar grid for up to five seconds, coalesces redundant samples and respects Reduce Motion. Only the section strips request 30 fps. Without a grid they use the section countdown. The white playhead sits four bars into the sixteen-bar viewport. The flag marks the key moment and the number next to the move measures bars from that deck's playhead.

Call `markMove(p, from: live, in: &shown)` when publishing a plan and again with the outgoing deck at handoff. It places the marker at the outgoing section end and incoming entry plus key offset. The two markers stay in song coordinates through tempo changes.

## Verification

The Node tests exercise roles, repeated drops, Trim offsets, invalid prefixes and vocal overlap. Offline Swift simulations exercised cache reuse, stalled jumps, expiry, cue mismatch, track changes, loss of silence and interpolation. Live checks still need to measure AX redraw latency and scan duration with streams, and confirm flag timing and frame pacing during real handoffs.
