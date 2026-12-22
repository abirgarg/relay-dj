# Song structure and the live board

djay exposes a section label, a bar countdown and a whole-second clock. Phrase-sized Beat Jump Forward lands on the next section. The waveform controls expose no sample data. The two deck strips draw the labelled structure, with one column per beat and heights based on the section role. Vocal risk is a label-based estimate. No recording, stem isolation or analysis edits are involved.

## Preparing a deck

- `scanStructure(deck)` reads the opening, then walks up to 32 phrases. Preparation has an eight-second budget, including at most 1.1 s waiting for analysis. The flow deadline or link reserve can stop it sooner. Polls are spaced by 55 ms. Slow Accessibility responses may extend wall time.
- Before a seek Relay verifies that the target is paused. Either both decks must be paused or the target must be on the silent side of the crossfader. Flow owns Beat Jump size preparation and restoration. Structure checks for Phrase immediately before each jump.
- **Lengths come from djay's clock** (`SectionRuler`), not from its bar count. On a paused deck the count was wrong after 9 of 11 disagreeing jumps (it keeps the previous section's length), while names and clock were right every time.
- Each jump requires two matching readings of the section, bars and clock. The clock must advance unless a changed label or countdown proves departure from a subsecond Trim. A backwards clock always fails. The duration of the previous section checks the jump distance after Trim. An unconfirmed landing ends the scan, with no second press. Relay returns only the verified prefix. A guarded Go to Beginning gets up to 1.65 seconds to find two stable paused readings at the start. Release, lost control, a changed track or lost silence preclude further seeks.
- The session cache keys on title, artist, duration and analysed BPM, checked against the opening section. A complete map requires a measured closing Trim or a final countdown that accounts for the remaining duration. On a repeat scan, a matching complete map skips the walk. A longer cached prefix is reused only if every newly observed section matches. Neither the cache nor its keys go into reports. The sections feature reports count, source and duration.
- `cueSection(deck, index)` verifies the path from the opening to the requested raw map index, with an allowance based on the number of jumps, capped at 14 seconds and the available preparation time. A mismatch clears that map and its cached entry. Only a confirmed rewind permits one new scan and plan. A second mismatch uses a separately validated eight-bar blend from a confirmed first phrase. A silent deck that cannot be rewound or verified stays stopped. No change to a plan’s lead can substitute for a new schedule. The report records the expected role and count, observed seek distance and elapsed time without song names.
- **Run-up** (`runUp`, `cueSection(…, back:)`): to start 8, 16 or 32 bars before a drop, Relay sets djay's beat jump to 32, 64 or 128 beats, jumps back once from the drop, proves the landing by clock and section name, and sets the length back to Phrase. If it fails, run-ups stay off for the rest of the set and the mix is planned again without one.
- Finished maps are kept in `~/Library/Application Support/Relay Decks/section-maps.json`: hashed song keys, section names and times only, tied to djay's version and checked against the song's opening before use.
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
| `sectionAt(map, bar)`, `energyAt(map, bar)` | Section or estimated energy at a mapped bar. Builds rise from 0.4 to 1. Missing data gives null. |
| `findDrop(map, {from, minBars, setUp})` | Prefer a drop after a build or break. Defaults are bar 0 and four bars. Set `setUp` to require that preparation. |
| `findBreakdown(map, {from, minBars, instrumental})` | Find a break from bar 0 lasting at least eight bars by default. The instrumental filter excludes likely vocals, with no guarantee about unknown labels. |
| `complete(map)` | True only with a closing Trim. JS has no duration clock to confirm other endings. |
| `mixableIntro(map, {minBars})`, `mixableOutro(map, {minBars})` | Windows rounded down to whole eight-bar phrases, with raw section indices. The default minimum is eight bars. The outro requires closing Trim. |
| `structureSummary(map)` | Counts, first drop and break bars, vocal and layerable lengths, duration-weighted energy and a compact role sequence without titles. |

For Mainstage, align the build exit and an explicit incoming drop, leaving one bass line on the downbeat. For hard techno, layer a drum groove over an intro for 16 bars. For hypnotic sets, trade a 16 or 32 bar instrumental phrase with a long sweep. For festival moves, pair a breakdown or build with a verified drop and keep potential vocal hooks apart. Avoid choosing the next occurrence by name alone.

On adopted playback, bar zero is relative to the first observed countdown. Use the first observed boundary as the phrase reference. Never seek that live deck or assume its first observation is the song intro.

## Live board

During refresh, set `view.mapComplete = mapIsComplete(i)`. Call `view.updateGrid(gridSnapshot(i))` during refresh. The view extrapolates from the monotonic bar grid for up to five seconds, coalesces redundant samples and respects Reduce Motion. Only the section strips request 30 fps. Without a grid they use the section countdown. The white playhead sits four bars into the sixteen-bar viewport. The flag marks the key moment and the number next to the move measures bars from that deck's playhead.

Call `markMove(p, from: live, in: &shown)` when publishing a plan and again with the outgoing deck at handoff. It places the marker at the outgoing section end and incoming entry plus key offset. The two markers stay in song coordinates through tempo changes. The green IN tag marks the incoming cue. Coloured ticks show steps at the key bar plus beat divided by four. Mixer steps appear on both strips. The emergency key uses the outgoing grid at the planned instant. Pink underlines mark possible vocals and hatching marks unmapped bars.

## Verification

The Node tests exercise roles, repeated drops, Trim offsets, invalid prefixes and vocal overlap. Offline Swift simulations exercised cache reuse, stalled jumps, expiry, cue mismatch, track changes, loss of silence and interpolation. Live checks still need to measure AX redraw latency and scan duration with streams, and confirm flag timing and frame pacing during real handoffs.
