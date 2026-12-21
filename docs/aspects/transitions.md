# Transitions (part 12)

Relay plans every handoff from the aspect modules' verbs and checks it against the owner's banned patterns before it plays. Nothing here is live-verified yet: the offline suite simulates every move in both deck directions. The lead runs the live checks.

Files: `Mac/Planner.js` (styles, selection, move library, `validateMove`), `Mac/Engine+Moves.swift` (capabilities, the runner, evidence), `Mac/MoveRunner.swift` (step parsing), `Tests/StyleRunner.swift`, `Tests/banned.test.js`, `Tests/moves.test.js`, `Tests/styles.test.js` and `Tests/planner.test.js`.

## Shape of every move

Beat 0 is the key moment: the outgoing song's section boundary. Every move follows the same four stages on phrase lines.

1. **Prep**, while the incoming deck is parked and masked by the crossfader:
   - crossfader curve for the style (`xf.curve`, only with `xfCurve`);
   - tempo: `tempo.prepare` and `tempo.sync`, or a `tempo.match` ride when SYNC isn't verified;
   - gain match and key tune (`fader.matchGain`, `key.*`) and an incoming level of 75 %;
   - the incoming bass parks on the EQ floor and its mids (sometimes highs) duck. Without EQ, the incoming filter high-passes instead;
   - optional low-pass, intro loop extension and pad cue.
2. **Layer**: Play on a phrase line (`-4 × lead` beats), then an eased crossfader ride to the centre. The channel fader opens and the incoming mids and highs trade in (`eq.trade`). The incoming overlaps for 8 bars or more.
3. **Swap on the 1**: `eq.swap` hands over the bass at beat 0. Depending on the move, `xf.slam` or `xf.cut` land there too.
4. **Exit**: the outgoing thins out (high-pass, highs ducked, echo throw or breathing). The crossfader reaches the incoming on a phrase line (0, +32 or +64). The outgoing pauses right after, and the tempo glide arms on the same beat.

The only short-overlap exception is the switch-up. Beat quantization must be confirmed and the incoming must start on its own labelled Drop at beat 0 with 0.3 beat of send-ahead (`designedDrop`).

## Section pairs

`sectionContext(map, boundary)` reads the outgoing section that ends at beat 0.

| Context | Outgoing section ending at 0 | Move family |
|---|---|---|
| breakdown | Break, Breakdown, Bridge | Drop swap, double drop |
| build | Build, Buildup, Riser | Switch-up (cue drop), tension build, double drop |
| groove | anything else | Layered blends, swaps, weaves, echo exits |

## Moves

Timelines are for a 16-bar lead unless noted. `i` = incoming, `o` = outgoing.

### Layered blend (`layerBlend`)
- **Fits:** groove (best), breakdown, build. Lead 8, 16 or 32 bars.
- **Timeline:**
  - −72: i bass to the floor, mids duck.
  - −64: Play; crossfader eases to the centre over 4 bars.
  - −16: mids trade.
  - 0: bass swap.
  - +4: o highs duck.
  - +16 → +32: o high-pass to 65 % while the crossfader moves across.
  - +33: pause.
- **You hear:** the new hats and percussion ride under the groove, the new melody takes over a phrase before the drop, the kick and bass change hands exactly on the 1, then the old track fades away.

### Filter ride (`filterBlend`)
- **Fits:** groove, breakdown. Lead 16 or 32.
- **Timeline:**
  - −68: i low-passed to 30 % while masked.
  - −64: Play, and the filter opens over half the lead.
  - −16: mids trade; the outgoing high-passes to 65 % by 0.
  - 0: bass swap.
  - +8 → +32: exit.
- **You hear:** the new track rises out of a muffled low-pass while the old one thins to a high-pass, meeting on the 1.

### Rolling bass swap (`rollingSwap`, hard techno)
- **Fits:** groove. Lead 16 or 32.
- **Timeline:**
  - −72: i bass floored, mids deep, highs ducked.
  - −64: Play; crossfader to the centre in one bar.
  - −48: highs trade; −16: mids trade.
  - −1: ½-beat loop fill on the outgoing.
  - 0: kick swap.
  - +4 → +16: o high-pass sweep to 70 %.
  - +16: echo throw (Song FX echo or deck echo); exit to +32.
- **You hear:** a fast drum layer, hats then stabs change hands, a one-beat roll, the new kick lands on the 1, and the old track sweeps up into an echo.

### Pressure swap (`pressureSwap`, hard techno)
- **Fits:** groove, build. Lead 16.
- **Timeline:**
  - −64: Play.
  - −48: mids trade.
  - −16 → 0: o high-pass climbs to 65 % (exponential).
  - −8 → −4: crossfader ⅛-note chops on the incoming (only if the jump keys can keep up at this tempo).
  - 0: kick swap.
  - +16 → +32: exit.
- **You hear:** pressure building in the old track and a stuttering new groove, released by the kick swap.

### Drum layer (`drumLayer`)
- **Fits:** groove. Lead 32 (or 16).
- **Timeline:**
  - Prep: incoming percussion only (bass floored, mids deep).
  - −32: mids trade.
  - −16: outgoing highs dim.
  - 0: 2-beat bass roll-over.
  - +8 → +32: exit and high-pass.
- **You hear:** a long percussion bed, then a gentle bass hand-over.

### Echo exit (`echoBlend`)
- **Fits:** groove, breakdown, build. Lead 8 or 16.
- **Timeline:**
  - Layer as above; bass swap on 0.
  - +8: o high-pass.
  - +22: echo on (Song FX tab) or +23 (deck echo).
  - +24 → +32: crossfader out.
  - Without a free echo, a single loop fill at +31 when rolls and Beat quantization are verified. The pad handler only accepts negative beats.
- **You hear:** after the swap the old track is thrown into an echo as it leaves.

### Hypnotic weave (`hypnoticWeave`)
- **Fits:** groove, breakdown. Lead 32 or 64 (64 in hypnotic only).
- **Timeline (32 bars):**
  - −136: i bass floored, mids deep, highs ducked.
  - −128: Play; crossfader to the centre over 8 bars. A short intro can be looped 8 bars × 2 and released on the phrase.
  - −96: highs trade over 8 bars; −64: mids trade.
  - −8: reverb wash on the outgoing, dry by −0.5 (only with a verified free reverb).
  - 0: bass glides over 4 beats.
  - 0 → +32: o high-pass breathing.
  - +32 → +64: exit; +48: high-pass.
  - +65: pause.
- **You hear:** two tracks woven for a minute or more, the top end and then the melody migrate, the bass glides across, and the old track breathes and dissolves.

### Breathing blend (`breathingBlend`)
- **Fits:** groove, breakdown. Lead 32 (or 16).
- **Timeline:**
  - −68: i low-passed; it opens slowly until −16.
  - −32: mids trade.
  - −16 → 0: o filter breathes for 2 cycles.
  - 0: bass glide.
  - 0 → +32: slow exit.
- **You hear:** the new track emerges from a low-pass while the old one pulses, a smooth hypnotic hand-over.

### Drop swap (`dropSwap`)
- **Fits:** breakdown (best). The incoming must land on a labelled Drop at 0. Lead 8 or 16.
- **Timeline:**
  - −64: Play from the incoming run-up.
  - −16: mids trade; the outgoing rises through a high-pass to 70 %.
  - −1: pad stab (½-beat roll), or an echo when rolls are off.
  - 0: bass in and crossfader slam.
  - +1: pause.
- **You hear:** the new build under the old breakdown, rising tension, a stutter on the last beat, then the new drop instead of the old one.

### Double drop (`doubleDrop`)
- **Fits:** breakdown or build when both songs reach a Drop on 0. Lead 8 or 16.
- **Timeline:**
  - −64: Play.
  - −16: incoming mids open; −1: pad stab.
  - 0: both drops, one bass (swap).
  - +16 → +32: exit with a high-pass.
- **You hear:** both drops hit together with one bassline, then the old one fades.

### Switch-up (`switchUp`, planned drop cut)
- **Fits:** build (best). The incoming cue is its labelled Drop. Lead 0.
- **Timeline:**
  - −16: o filter rise.
  - −8: `pad.prepare` (cue drop, required) on the masked incoming; flanger from −8 to −1 when free.
  - −4: outgoing bass pulled to 15 %.
  - −1: echo throw or pad stab. Festival and edits may use a lawful mid-song 4 → 2-beat loop build when more than 16 bars remain.
  - 0: Play on the drop and slam.
- **You hear:** the old track builds and loses its bass, and the new drop hits on the 1.

### Tension build (`tensionSwitch`)
- **Fits:** build (best), breakdown. The incoming must land on a Drop. Lead 8 or 16.
- **Timeline:**
  - Layer the incoming run-up; −16: mids trade and outgoing filter rise.
  - Gate chops:
    - Song FX Gate from −4 to −0.5;
    - or deck Gate from −8 to −1;
    - or crossfader ⅛-note chops from −8 to −4.
  - 0: bass swap and slam.
- **You hear:** both builds stacked, the old one chopped by the gate, then the new drop.

### Phrase cut (`phraseCut`)
- **Fits:** any context. Used in the cut and edit styles. Lead 8.
- **Timeline:**
  - −32: Play and a quick ride to the centre.
  - −16: mids trade.
  - −1: pad stab.
  - 0: bass swap and a crossfader cut.
- **You hear:** an eight-bar tease and a clean cut on the phrase line.

### Call and response (`callResponse`)

Live edits teases the incoming hook over eight or sixteen bars. Trade mids from −24 to −20. From a settled centre, isolate the outgoing groove in eighth notes from −12 to −10 only at a supported tempo. A short filter rise ends at −4. One optional quarter-beat pad roll on the outgoing deck at −1 answers the hook before the bass swap. Exit over +4 to +32.

### Percussion trade (`percussionTrade`)

Latin groove uses an incoming share of 44%, trades hats over −24 to −20, then trades mids at −8. The bass rolls across over two beats. Two one-bar filter swells keep percussion moving before a high-pass exit. Hard techno can select this between the faster pressure swaps.

### Pulsing layer (`pulseLayer`)

Hypnotic opens the fader over 24 beats. Two four-bar low-pass swells accompany the mid exchange. Highs follow at −16, the bass glides across over four beats and the outgoing thins over six bars before the exit.

### Anthem rise (`anthemRise`)

Festival can build tension even without a mapped Drop. Start eight or sixteen bars ahead. The fader reaches 30% over eight beats, then centre over −16 to −8. Trade hats at −24, lift the outgoing high-pass over the final three bars and trade mids at −8. Both decks are audible before a phrase cut on the one. No Song FX or cue jump is needed.

### Hook reveal (`hookReveal`)

Live edits looks for a dry run-up to a Hook or Chorus. The new backing enters under a low-pass, with mids held at 15% and the crossfader at 34%. Open the incoming filter by −8. Bring the fader to centre from −12 to −4 and trade mids from −8 to −2. Roll the bass over two beats on the one. The previous backing dissolves through +32. Keep stutters and chops out of this handoff.

### Drum response (`drumAnswer`)

Latin groove brings percussion to 38% then to centre. At −24 the hats trade. A two-bar incoming filter swell from −16 to −8 is answered by a two-bar outgoing swell through beat 0. Trade mids at −8 and roll the bass over two beats. Start the final six-bar exit at +8.

### Fixed moves
- **`blend`**: the layered blend with a 16-bar lead. It is used by the live handoff check.
- **`longBlend`**: the 32-bar weave.
- **`emergency`** (short runway):
  - setup from −12 or earlier with SYNC, or −8 with a short manual match;
  - Play on 0;
  - the bass changes hands over 2 beats at +16;
  - the crossfader moves from +20 to +32, where the outgoing pauses.
- **`quickTrade`** shares the emergency setup and pause times. It brings percussion to centre in four beats, trades mids at +8 and exits with an accelerating eight-beat ride. It follows an emergency if another short runway leaves no longer move available.
- **`native`**: djay's own transition.

## Styles

| id | Name | Moves (weight) | Leads | Pace (s/song) |
|---|---|---|---|---|
| `mainstage` (default) | Mainstage techno | dropSwap, doubleDrop, switchUp, tensionSwitch, layerBlend, filterBlend, rollingSwap, echoBlend, breathingBlend | 16, 8, 32 | 75–150 |
| `techno` | Hard techno | rollingSwap, pressureSwap, percussionTrade, drumLayer, echoBlend, tensionSwitch, switchUp | 16, 32, 8 | 60–120 |
| `hypnotic` | Hypnotic | hypnoticWeave, pulseLayer, breathingBlend, filterBlend, layerBlend | 32, 64, 16 | 150–330 |
| `festival` | Festival | anthemRise, dropSwap, doubleDrop, switchUp, tensionSwitch, echoBlend, layerBlend, filterBlend, phraseCut | 8, 16 | 55–110 |
| `auto` | Auto | all library moves | 16, 8, 32 | 70–170 |
| `edit` | Live edits | hookReveal, callResponse, switchUp, echoBlend, phraseCut, layerBlend, dropSwap, tensionSwitch | 8, 16 | 45–90 |
| `latin` | Latin groove | drumAnswer, percussionTrade, layerBlend, drumLayer, filterBlend, echoBlend, dropSwap | 8, 16 | 75–145 |
| `cut` | Cuts | phraseCut, switchUp, callResponse, echoBlend, layerBlend | 8 | 45–270 |
| `native` | djay transitions | djay's own | n/a | 45–270 |

`planHandoff` scores each phrase-aligned pair from `phrase.candidates` (per lead, plus the drop-cut and intro-loop variants) for every style move that fits the section context. The score combines:
- the phrase score, the style weight and the context fit;
- the energy arc: a move's intensity against the selected energy shape (`intensityTarget`);
- variety: a move never repeats back to back, and recent use costs;
- key compatibility for long layers, vocal clashes and the energy direction.

The best candidate that passes `validateMove` wins. The previous three moves carry a recency penalty and each use in the last eight adds a smaller penalty. The same history and energy shape inform unmapped choices. Without a structure, `chooseMove` picks the style's fallback layer that fits the room left, never the previous move. A refused tempo throws in Swift and the live deck keeps playing.

## Set progression

The `shape` argument connects `planSet`, `rankNext`, `planHandoff` and `chooseMove`. Flow stays close to a middle level. Rise climbs steadily. Arc eases around 42%, peaks around 72% and then releases. Peak holds high energy with small dips. Hard techno keeps a higher floor. Hypnotic keeps a lower ceiling. Festival and Live edits allow wider contrast and favour a quieter handoff after consecutive high-intensity moves. The tempo ramp stays independent.

Use the energy rating when present. Otherwise the estimate uses genre and tempo, averaging tied ranks and leaving slow BPM readings intact. Version annotations such as Club Mix or Festival Mix can break a tie. The ranking output contains no track titles. These are metadata estimates only.

For each mapped pair, count the bars where both tracks have possible vocals, from entry to the actual crossfader exit. Repeated drum bars shift the incoming vocal timing by the loop extension. Endpoints that touch exactly on the exchange are clear. Prefer another cue if a conflict is likely. A double drop needs two unambiguous Drop labels and no predicted vocal clash. Reject a known incompatible key for that move. Spoken keys such as E flat minor use the same wheel as D♯m. Unknown keys remain unknown.

## Fallback checks

`chooseMove` uses `room` in seconds, optional `incomingRoom` in seconds and `barsLeft` to the key moment. It reserves one bar before the earliest step, then the rounded tail, two bars and three seconds on the outgoing side. Incoming playback must cover the lead, tail and two more bars. Without a boundary reading the planner estimates the earliest feasible timing. The engine must check the actual phrase after cueing.

For a partial map, pass `barsLeft` to a verified eight-bar grid line and keep that same absolute target through the run. Never invent another section or Drop. If the long arrangement cannot fit, the filter ride, rolling and pressure swaps, breathing blend and pulsing layer have eight-bar leads. The compact pulse uses two two-bar swells. Shortening a lead keeps the whole eight-bar exit.

Both emergency blends omit the mixer curve change. With SYNC the shortest preparation starts at −12. Manual matching can start at −8. Both pause at +32. `tempo.sync` must precede the readiness check by at least five beats. With manual tempo, a pitch ride longer than four beats cannot settle before the readiness check and requires a longer plan. Passing `recent` to `moveSteps("emergency", caps, context)` lets it select the alternate arrangement. A refusal returns `id: "refused"`, a reason and an empty step list. Only mapped plans may request a drop.

## One tempo lane

- `auditionReason`, `rankNext`, `planSet`, `planHandoff` and `chooseMove` all use the tempo module (`auditionReasonV2`, `nextScore`, `inLane`, `gridRelation`, `syncPlan`, `rampTarget`).
- Half and double time and any song 6 % or more slower are refused in every style. The preferred audition window for hard techno and hypnotic extends to 4% up.
- `planSet` opens near the style's starting tempo. If every remaining known neighbour is outside the lane, the order ends there. Unknown library tempos can still be auditioned silently. The playback planner needs measured tempos.
- Relay moves arm `tempo.glide` toward the highest of the current live tempo, the meeting tempo and `rampTarget(progress)`. A planned dip in intensity does not request a slowdown.

## validateMove(plan, ctx)

It returns `[{rule, beat, message}]`. The rules are:

| Rule | What it checks |
|---|---|
| `loop` | Banned 1, via `loops.loopViolations`, plus a ban on legacy halving: halving below one beat, builds at a song's end, rolls over one beat, cascades |
| `tempo` | Banned 2: half and double time, a song 6 % or more slower, more than 6 % faster |
| `overlap` | Banned 3: fewer than 8 audible bars unless it is a planned drop cut at 0, plus `phrase.phraseViolations` overlap |
| `eq` | Banned 4: `eq.eqViolations` (un-eased kills, double bass, incoming left ducked) and legacy kills |
| `crossfader` | Banned 5: `crossfader.xfViolations` jumps, legacy `xfade`, and an incoming started with the fader open |
| `gap` | Banned 6: the outgoing stopped or braked while in the mix, the fader moving toward a silent deck, or a pause before arrival |
| `transport` | One incoming start and one outgoing pause after it; the move ends with the incoming alone and the fader across |
| `phrase` | `phraseViolations`: quarter-beat grid, layer starts on bars, key moments and exits on phrase lines, map positions |
| `filter`, `fx` | `knobs.knobViolations`, plus outgoing effects released before the pause and the gate only over an audible incoming |
| `songfx` | Outgoing only, prepare and restore pairs, the gate needs ≥ 40 % incoming, and never alongside deck FX |
| `pads` | Only prepare, stab and juggle (cue writes stay disabled); required cue drops only on a planned drop cut; fills ≤ 1 beat ending on a phrase line |
| `faders` | Levels ≥ 65 % in and ≥ 80 % out; gain and key only on the masked incoming; no ride across a cut, stab or cue |
| `jog` | Never on a synced layer, and never within a beat of cuts, swaps or tempo steps |
| `lanes` | One owner per EQ band, filter, fader and tempo lane, and a beat of readback between crossfader moves |
| `caps` | Each step needs its verified capability flag |

Relay 0.6's loop build (4 → 2 → 1 → ½ then a slam) and roll cut (½, ¼, ⅛ rolls) fail `loop` and `overlap`. Every old move except djay's native transition fails.

The validator replays the full crossfader path with the live easing functions, including both halves of each stab. Deck Gate and Song FX Gate require at least 40% incoming throughout activation. Song FX must match a complete builder envelope, including a dry return and restore. The drop exception needs an outgoing build or peak and an incoming labelled Drop at the actual cue on beat zero. A flag alone cannot exempt a short overlap. Incoming bass, EQ trades, channel opening, tempo preparation and glide are checked as pairs. The incoming position after a loop must subtract exactly the repeated passes.

## Capabilities

`movingCaps(from:)` merges the following into the plan's capabilities:
- `knobCapabilities`;
- `faderCapabilities`;
- `songFXCapabilities` (new);
- the crossfader curve, quantize and pad flags.

With a flag off, the move still plays:
- no EQ: the filters swap the bass on the 1;
- no EQ and no filter: crossfader only;
- no free echo: a pad stab or loop fill;
- no gate: crossfader chops, or nothing;
- no SYNC: a tempo match and a jog watch;
- no confirmed Beat quantization means no switch-up. A known disabled state prevents every planned move.
- no Song FX: no accent.

`Tests/moves.test.js` turns each optional flag off for every move.

## Engine

- `runMove` waits on a pending crossfader move for up to 1.5 beats, ticking every lane, before the next crossfader step (lane-aware, never a blocking fade). Late jog, phrase and stab accents are skipped.
- The handoff evidence adds:
  - `move`, `moveName` and `context`;
  - `controls` (aspects used) and `stepCount`;
  - `capabilities` (flags true when planned).
- `planNext` and `fixedPlan` pass `progress` and `setStart` for the energy arc and the tempo plan. `chooseMove` also gets `barsLeft`.

## Offline coverage

`node --test Tests/{planner,moves,styles,banned}.test.js` passed 78 tests. `StyleRunner` simulated 323 plans and 7,976 steps in both directions. The dry short-window test gives each of six styles 16 bars to the exchange and requires at least four distinct arrangements across 12 moves. These checks exercise schedules and simulated control states only.

## Live pending

All of the following are unverified:
- real timing of stacked steps on the same beat;
- `xf.stabs` keyboard rate;
- Song FX slot availability;
- pad cue-drop landings;
- the glide toward the set plan;
- what the room hears.

Run the paused feature check, then the four hidden 12-minute sets (Mainstage, Techno, Hypnotic, Festival) with Mix QA.
