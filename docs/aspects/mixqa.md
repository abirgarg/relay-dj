# Mix QA

This development tool measures the stereo mix. It has no control verbs, AX access or integration into the Relay build. It never starts a set, changes djay or saves audio. JSON on stdout contains timings and numerical evidence, with no track names, file paths, audio samples or report text.

## Offline use

Use Python 3.10+, NumPy, SciPy, FFmpeg and ffprobe. From the repository root, run the tests and analyze a local mono or stereo file.

```sh
python3 -B -m unittest discover -s Tools/mixqa -v
python3 -B Tools/mixqa/mixqa.py analyze --audio "$recording" --report "$report" --offset 1.4
```

The offset is media time minus report time in seconds. The decoder accounts for the audio stream's own start time, preserves timestamp discontinuities and ignores video. Use 0 for a recording starting exactly at the report origin.

## Optional capture on macOS 14.2+

Run only for output authorized and permitted to record. The helper needs the Command Line Tools and macOS audio capture permission. Supply the exact new report path for a single check, with the same UUID assigned to that check. The report must not exist yet.

```sh
python3 -B Tools/mixqa/mixqa.py capture --authorized-djay-audio \
    --report "Checks/$token/report.json" --seconds 900
```

Wait for `MIXQA_READY` on **stderr** before starting the separate check. This marks a started tap, with audibility still unverified. The helper stops about a second after the report appears, or when the time limit expires (1–1800 seconds). It aligns the first audio buffer's host timestamp to `startedUnixSeconds`. The capture command returns a single JSON result on stdout.

A private CoreAudio process tap includes just the verified process object for the sole running `com.algoriddim.djay-iphone-free` PID. A temporary private aggregate device contains only that tap. The helper checks the PID, bundle and input activity repeatedly, never mutes playback and uses no microphone, screen, network or system-wide capture. It accepts 44.1/48 kHz stereo float PCM over a pipe. The executable and usage plist live in temporary scratch space. Audio stays in memory. Stale reports, unsupported formats, lost frames, denied access and silent sessions yield `unavailable`. A protected stream may produce silence. Do not retry via another recording method. The tool cannot determine rights from audio, or distinguish a muted segment from an actual gap.

The helper was compiled and linked, and synthetic PCM tested the pipe and report-triggered shutdown. **No live tap was run during offline validation.** Verify permission, readiness, audio continuity and timing in a separate authorized run.

## Scoring

Use `musicStartSeconds` and `musicEndSeconds` to delimit the set. Each handoff needs `incomingStartSeconds`, `keySeconds`, `outgoingPauseSeconds` relative to session start and an explicit `designedDrop` boolean. The incoming start and outgoing pause bound a conservative overlap. This interval can include inaudible deck time. Adjacent handoffs or insufficient recording time invalidate the required 8 s solo references plus 250 ms guards.

| Measure | Rule |
|---|---|
| Kick continuity | Fit dominant low-band attack grids independently over 8 s on each side, with a 100 ms guard. Compare predicted attacks at the key modulo a beat. Positive offsets mean late. Require absolute shift <15 ms. |
| Confidence | Require periodicity ≥0.30, six or more matches, ≥70% beat coverage and an attack near the boundary. Reject competing phases and >5 ms residual scatter for phase. Report fit margins of two standard errors, with a 2 ms floor for phase. Borderline estimates stay unknown. These margins exclude recording latency and changes in kick timbre. |
| Tempo step | Require <3% absolute change in fitted BPM around the key. No tempo folding or planned BPM substitution. This measures local pulse change. It can miss changes elsewhere in a long overlap. |
| Low end | Peak 1 s power through a sixth-order 150 Hz low-pass must be ≤3 dB above the louder solo's 95th percentile. Channel powers add independently. |
| Loudness | Ungated 3 s K-weighted loudness every 100 ms across the overlap, plus incoming solo median, within ±3 LU of outgoing solo median. Designed drops retain readings but are exempt from this limit. |
| Gaps | Check the whole set and each overlap with 1 s guards. Flag ≥50 ms below −60 dBFS or ≥10 ms below −90 dBFS using stereo RMS in 1 ms frames. Shorter dropouts and noisy interruptions can escape detection. |

`moments` counts how much happens: changes of more than 6 dB in the bass or 3 dB in the whole mix within a second, at least 2 s apart. `quietPercent` is the share of the set in stretches of over 8 s without one. The definition comes from the owner's audio model (`tomorrowlandtransformer`), which needs no part in the tool. On its 250 ms features sets 24 to 29 had 6 to 11 a minute with 53 to 80 % quiet, and 73 plain songs had 14 a minute with 33 % quiet. This tool measures with its own filters, so compare sets with sets measured here.

A mixed stereo signal cannot verify independent deck phase. Kick continuity is a proxy. Missing attacks, ambiguous grids and incomplete references never earn a pass. Known failures override unknown measures. Audio passes with ≥90% verified handoffs among **all** reported handoffs and no set gaps. Check Relay's own verdict separately. Exit codes are 0 pass, 1 fail, 2 unavailable and 3 unknown.

## Legacy baseline only

Run `20ABAEFA` used a 900.08 s decoded recording with +1.4 s media offset and a 19.938 ms audio track start. The old report lacks the new clock fields. The analyzer paired each logged incoming start with its drop slam and outgoing pause, then subtracted the signed slam error to estimate the planned key. The history rounds times to 0.1 s. All three explicitly logged drop slams receive the loudness exemption.

| Handoff | Estimated key (s) | Peak bass Δ (dB) | Loudness range (LU) | Kick and tempo |
|---|---:|---:|---:|---|
| Drop swap | 187.63 | +0.20 | −0.76 to +3.26 | Unknown, two pre-key attacks |
| Loop build | 293.38 | +0.70 | −3.51 to −1.27 | Unknown, competing phases and 66% post-key coverage |
| Drop swap | 380.33 | −1.37 | −3.14 to +5.16 | Unknown, two pre-key attacks |

**Legacy set failed.** No handoff had a detected gap. After the last one, two brief quiet intervals (66 and 58 ms) preceded 4.603 s of sustained near-silence from report time 427.397 s until release at 432.0 s. No handoff earned a fully verified pass. These numbers give no evidence of current-build performance.

## For the transition designer

Start mapping early enough to cover a 43 s scan plus cueing and overlap. Shorten the plan before the active song runs out. For hypnotic and hard techno blends, retain one audible kick through the bass exchange. For Mainstage and festival drops, log the deliberate loudness contrast and review the gain into the new groove. Check the reported slam timing independently of audio continuity. The legacy swaps were sent 172 and 272 ms late.
