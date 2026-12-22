"""Relay's local development tool. Output is numeric QA evidence only."""
import argparse
import json
import math
import re
from pathlib import Path
import subprocess

import numpy as np

from metrics import Levels, rhythm, rounded


def decode(path):
    """Decode audio only from a local regular file, retaining the media clock."""
    path = Path(path).resolve(strict=True)
    if not path.is_file():
        raise ValueError("regular files only")
    limits = ["-v", "error", "-protocol_whitelist", "file", "-format_whitelist", "mov,wav,aiff,caf,flac"]
    probe = subprocess.check_output(["ffprobe", *limits, "-select_streams", "a:0",
                                     "-show_entries", "stream=start_time,channels", "-of", "json",
                                     str(path)], stderr=subprocess.DEVNULL)
    track = json.loads(probe)["streams"][0]
    if track["channels"] not in (1, 2):
        raise ValueError("expected mono or stereo")
    cmd = ["ffmpeg", "-nostdin", "-xerror", *limits, "-i", str(path), "-map", "0:a:0",
           "-vn", "-af", "asetpts=PTS-STARTPTS,aresample=48000:async=1:first_pts=0:min_hard_comp=0.01",
           "-ac", "2", "-f", "f32le", "-"]
    with subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as proc:
        levels = Levels.read(proc.stdout)
        if proc.wait():
            raise ValueError("decode failed")
    return levels, float(track.get("start_time", 0))


def seconds(value):
    return type(value) in (int, float) and 0 <= value < 86400


def timeline(report):
    """Resolve exact report fields, with a conservative fallback for the old slam log."""
    history = []
    for item in report.get("history", []):
        match = re.fullmatch(r"\s*(\d+\.\d+)\s+(.+)", item)
        if match:
            history.append((float(match[1]), match[2]))
    starts = [t for t, text in history if text.startswith("Set started on deck ")]
    ends = [t for t, text in history if text.startswith(("Set complete", "The live deck stopped."))]
    start = report.get("musicStartSeconds", starts[0] if len(starts) == 1 else None)
    end = report.get("musicEndSeconds", ends[0] if len(ends) == 1 else None)
    rows = report["handoffs"]
    if not isinstance(rows, list):
        raise ValueError("handoffs missing")
    legacy = [(t, text) for t, text in history if text == "▸ Drop · crossfader slam"]
    events = []
    for i, h in enumerate(rows):
        fields = ("incomingStartSeconds", "keySeconds", "outgoingPauseSeconds")
        a, k, b = map(h.get, fields)
        source, drop = "report", h.get("designedDrop") is True
        if not any(f in h for f in fields) and len(legacy) == len(rows) and type(h.get("slamMs")) in (float, int):
            slam = legacy[i][0]
            prev = legacy[i-1][0] if i else 0
            nxt = legacy[i+1][0] if i+1 < len(rows) else slam+30
            plays = [t for t, text in history if prev < t <= slam and text == "▸ Start incoming"]
            pauses = [t for t, text in history if slam <= t < nxt and text == f"Deck {h['from']} paused"]
            if len(plays) == 1 and pauses:
                a, k, b = plays[0], rounded(slam-h["slamMs"]/1000), pauses[0]
                source, drop = "estimated from drop slam history", True
        if not all(map(seconds, (a, k, b))) or not a <= b or not a-1 <= k <= b+1:
            events.append(None)
        else:
            events.append((a, k, b, source, drop))
    return start, end, events


def analyze(levels, report, origin):
    """origin is the position (seconds) of report t=0 in the decoded sample stream."""
    if not math.isfinite(origin):
        raise ValueError("missing clock")
    start, end, events = timeline(report)
    n = len(levels.raw)
    if n < 1000 or np.max(levels.raw) < 2e-6:
        raise ValueError("no usable audio")

    def ms(t):
        return round((origin+t)*1000)

    def gaps(a, b):
        if not 0 <= a < b <= n:
            return {"state": "unknown", "reason": "outside recording"}
        found = levels.gaps(a, b)
        for gap in found:
            gap["startMs"] -= ms(0)  # All output uses the report clock.
        return {"state": "fail" if found else "pass", "count": len(found), "first": found[:10]}

    scope = (seconds(start) and seconds(end) and start < end)
    if scope and 0 <= ms(start) < ms(end) <= n and np.max(levels.raw[ms(start):ms(end)]) < 2e-6:
        raise ValueError("silent session")
    set_gaps = gaps(ms(start), ms(end)) if scope else {"state": "unknown", "reason": "missing music bounds"}
    whole = scope and 0 <= ms(start) < ms(end) <= n
    busy = levels.moments(ms(start), ms(end)) if whole else {"state": "unknown", "reason": "missing music bounds"}
    out = []
    for i, event in enumerate(events):
        row = {"handoff": i+1, "state": "unknown"}
        out.append(row)
        if event is None:
            row["reason"] = "missing or inconsistent timing"
            continue
        a, k, b, source, drop = event
        row.update(timing=source, start=rounded(a), key=rounded(k), stop=rounded(b))
        left, key, right = ms(min(a,k)), ms(k), ms(max(b,k))
        if scope and not start <= a <= b <= end:
            row["reason"] = "outside set"
            continue
        row["gaps"] = gaps(left-1000, right+1000)
        # Refuse to use another handoff or an incomplete capture as a solo reference.
        low = ms(start) if scope else 0
        high = ms(end) if scope else n
        if i:
            low = ms(events[i-1][2]) if events[i-1] else n
        if i+1 < len(events):
            high = ms(events[i+1][0]) if events[i+1] else 0
        if left-8250 < max(low, 0) or right+8250 > min(high, n):
            row["reason"] = "insufficient isolated audio"
            if row["gaps"]["state"] == "fail":
                row["state"] = "fail"
            continue
        row["lowEnd"], row["loudness"] = levels.dynamics(left, right, drop)
        row.update(rhythm(levels, key))
        states = [row[m]["state"] for m in ("lowEnd", "loudness", "kickContinuity", "tempoStep", "gaps")]
        row["state"] = "fail" if "fail" in states else "unknown" if "unknown" in states else "pass"

    counts = {s: sum(h["state"] == s for h in out) for s in ("pass", "unknown", "fail")}
    if set_gaps["state"] == "fail" or counts["fail"] > .1 * len(out):
        decision = "fail"
    elif out and set_gaps["state"] == "pass" and counts["pass"] >= .9 * len(out):
        decision = "pass"
    else:
        decision = "unknown"
    return {"audioQA": decision, "relayPassed": report.get("result") == "PASS",
            "interDeckPhase": "unobservable in a stereo mix",
            "recordedSeconds": n/1000, "reportOriginInAudioSeconds": rounded(origin),
            "setGaps": set_gaps, "moments": busy, "counts": counts,
            "passPercent": rounded(100*counts["pass"]/len(out)) if out else None,
            "handoffs": out}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="mode", required=True)
    offline = modes.add_parser("analyze", help="read an existing local recording")
    offline.add_argument("--audio", type=Path, required=True)
    offline.add_argument("--report", type=Path, required=True)
    offline.add_argument("--offset", type=float, required=True, help="media time minus report time, seconds")
    live = modes.add_parser("capture", help="measure authorized djay output on one check")
    live.add_argument("--report", type=Path, required=True, help="new report path, must not exist yet")
    live.add_argument("--seconds", type=int, required=True, help="hard limit, 1–1800")
    live.add_argument("--authorized-djay-audio", action="store_true",
                      help="only use for djay output authorized and permitted to record")
    args = parser.parse_args()
    try:
        if args.mode == "capture":
            from capture import capture
            levels, first = capture(args.report, args.seconds, args.authorized_djay_audio)
            data = json.loads(args.report.read_text())
            origin = data["startedUnixSeconds"] - first
            if not 0 <= origin < len(levels.raw)/1000:
                raise ValueError("wrong report")
        else:
            data = json.loads(args.report.read_text())
            levels, first = decode(args.audio)
            origin = args.offset - first
        result = analyze(levels, data, origin)
        print(json.dumps(result, allow_nan=False, indent=2))
        return {"pass": 0, "fail": 1, "unknown": 3}[result["audioQA"]]
    except (OSError, KeyError, AttributeError, IndexError, ValueError, TypeError, OverflowError,
            subprocess.SubprocessError, KeyboardInterrupt):
        # Keep file names, application diagnostics and report text out of QA evidence.
        print(json.dumps({"audioQA": "unavailable", "reason": "unsupported material, clock, report or capture"}))
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
