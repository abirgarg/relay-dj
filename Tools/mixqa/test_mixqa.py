"""Run with python3 -B -m unittest discover -s Tools/mixqa."""
from contextlib import redirect_stderr
from io import BytesIO, StringIO
import subprocess
import sys
from unittest.mock import patch
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
import wave

import numpy as np

from capture import capture, ingest
from metrics import Levels, RATE, estimate
from mixqa import analyze, decode, timeline


def fixture(shift=0, period=.5, bass=True):
    t = np.arange(RATE*24)/RATE
    y = .05*np.sin(2*np.pi*1000*t)
    if bass:
        age = np.where(t < 12, t % .5, (t-12-shift) % period)
        y += .4*np.sin(2*np.pi*64*age)*np.exp(-age*26)
    # Deliberate opposite polarity to catch unintended cancellation in a mono fold.
    return np.column_stack([y, -y]).astype("<f4")


def measure(x):
    return Levels.read(BytesIO(x.tobytes()))


def report(**changes):
    event = dict(incomingStartSeconds=10, keySeconds=12, outgoingPauseSeconds=14)
    event.update(changes)
    return {"result": "PASS", "musicStartSeconds": 0, "musicEndSeconds": 24,
            "handoffs": [event], "history": ["0.0  Private text"]}


class QA(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.clean = measure(fixture())

    def test_stable(self):
        result = analyze(self.clean, report(), 0)
        self.assertNotIn("Private", json.dumps(result))
        self.assertEqual(result["audioQA"], "pass")
        h = result["handoffs"][0]
        self.assertAlmostEqual(h["pulseAfter"]["bpm"], 120, delta=.05)
        self.assertAlmostEqual(h["kickContinuity"]["offsetMs"], 0, delta=1)

    def test_moments(self):
        plain = analyze(self.clean, report(), 0)["moments"]
        self.assertEqual(plain["perMinute"], 0)
        self.assertEqual(plain["quietPercent"], 100)
        # The bass goes for a bar and comes back, twice.
        x, quiet = fixture(), fixture(bass=False)
        for at in (6, 16):
            x[at*RATE:(at+2)*RATE] = quiet[at*RATE:(at+2)*RATE]
        busy = analyze(measure(x), report(), 0)["moments"]
        self.assertEqual(busy["perMinute"], 5)       # out and back within 2 s is one moment
        self.assertLess(busy["quietPercent"], 50)
        self.assertEqual(measure(fixture()).moments(0, 5000)["state"], "unknown")

    def test_shift(self):
        for shift, expected in [(.009, "pass"), (.032, "fail"), (-.027, "fail")]:
            h = analyze(measure(fixture(shift)), report(), 0)["handoffs"][0]
            self.assertEqual(h["kickContinuity"]["state"], expected)
            self.assertAlmostEqual(h["kickContinuity"]["offsetMs"], shift*1000, delta=1)
        self.assertEqual(estimate(14, 2, 15, "ms")["state"], "unknown")

    def test_tempo_and_half_time(self):
        for period, expected in [(.49, "pass"), (.47, "fail"), (1, "fail")]:
            h = analyze(measure(fixture(period=period)), report(), 0)["handoffs"][0]
            self.assertEqual(h["tempoStep"]["state"], expected)
            self.assertAlmostEqual(h["tempoStep"]["percent"], 100*(.5/period-1), delta=.1)

    def test_band_and_level(self):
        x = fixture()
        x[10*RATE:14*RATE] *= 2
        levels = measure(x)
        h = analyze(levels, report(), 0)["handoffs"][0]
        self.assertEqual(h["state"], "fail")
        self.assertAlmostEqual(h["lowEnd"]["peakDeltaDb"], 6.02, delta=.1)
        self.assertAlmostEqual(h["loudness"]["maxDeltaLU"], 6.02, delta=.1)
        drop = analyze(levels, report(designedDrop=True), 0)["handoffs"][0]
        self.assertEqual(drop["loudness"]["state"], "exempt")
        self.assertEqual(drop["lowEnd"]["state"], "fail")

    def test_only_treble_grows(self):
        x = fixture()
        x[10*RATE:14*RATE] += .35*np.sin(2*np.pi*4000*np.arange(4*RATE)/RATE)[:, None]
        h = analyze(measure(x), report(), 0)["handoffs"][0]
        self.assertEqual(h["loudness"]["state"], "fail")
        self.assertEqual(h["lowEnd"]["state"], "pass")

    def test_no_pulse_and_reference_level(self):
        h = analyze(measure(fixture(bass=False)), report(), 0)["handoffs"][0]
        self.assertEqual(h["kickContinuity"]["state"], "unknown")
        self.assertEqual(h["tempoStep"]["state"], "unknown")
        # 1 kHz stereo, each channel at -26.02 dBFS peak.
        self.assertAlmostEqual(h["loudness"]["soloLUFS"][0], -26.02, delta=.1)
        self.assertEqual(h["state"], "unknown")
        with self.assertRaises(ValueError):
            analyze(measure(np.zeros((RATE, 2), "<f4")), report(), 0)

    def test_gaps(self):
        x = fixture()
        x[2*RATE:2*RATE+4800] = 0
        result = analyze(measure(x), report(), 0)
        self.assertEqual(result["audioQA"], "fail")
        self.assertEqual(result["setGaps"]["first"], [{"startMs": 2000, "durationMs": 100}])
        self.assertEqual(result["handoffs"][0]["gaps"]["state"], "pass")
        x[12*RATE:12*RATE+2400] = 0
        row = analyze(measure(x), report(designedDrop=True), 0)["handoffs"][0]
        self.assertEqual(row["gaps"]["state"], "fail")
        self.assertEqual(row["state"], "fail")

    def test_short_digital_dropout_and_sustained_bass(self):
        x = fixture(bass=False)
        x += .15*np.sin(2*np.pi*90*np.arange(24*RATE)/RATE)[:, None]
        x[12*RATE:12*RATE+480] = 0
        row = analyze(measure(x), report(), 0)["handoffs"][0]
        self.assertEqual(row["gaps"]["first"][0]["durationMs"], 10)
        self.assertEqual(row["tempoStep"]["state"], "unknown")
        self.assertEqual(row["kickContinuity"]["state"], "unknown")

    def test_bad_or_unavailable_clock(self):
        for bad in [report(keySeconds=None), report(keySeconds=19),
                    report(outgoingPauseSeconds=9), report(incomingStartSeconds=.2)]:
            self.assertEqual(analyze(self.clean, bad, 0)["audioQA"], "unknown")
        self.assertEqual(analyze(self.clean, report(), 10)["audioQA"], "unknown")
        self.assertEqual(analyze(self.clean, {"handoffs": []}, 0)["audioQA"], "unknown")

    def test_legacy_estimate(self):
        data = {"handoffs": [{"from": 1, "slamMs": 172}],
                "history": [" 172.5  ▸ Start incoming", " 187.8  ▸ Drop · crossfader slam", "188.1 Deck 1 paused"]}
        self.assertEqual(timeline(data)[2][0][:3], (172.5, 187.628, 188.1))
        data["history"] *= 2
        self.assertEqual(timeline(data)[2], [None])

    def test_capture_refuses_missing_opt_in_and_existing_report(self):
        with TemporaryDirectory() as folder, patch("capture.build") as build:
            path = Path(folder, "report.json")
            with self.assertRaises(ValueError):
                capture(path, 10, False)
            path.touch()
            with self.assertRaises(ValueError):
                capture(path, 10, True)
            build.assert_not_called()

    def test_audio_pipe_and_report_shutdown(self):
        # A synthetic writer replaces the entire CoreAudio helper. No tap is created.
        script = """
import signal, sys, time, pathlib
signal.signal(signal.SIGUSR1, lambda *_: sys.exit(0))
print("READY", flush=True)
time.sleep(.1)
print("1234.125 44100", flush=True)
sys.stdout.buffer.write(b'\\0\\0\\0?' * 2 * 44100)
sys.stdout.flush()
pathlib.Path(sys.argv[1]).touch()
time.sleep(8)
sys.exit(1)
"""
        with TemporaryDirectory() as folder, redirect_stderr(StringIO()) as status:
            path = Path(folder, "report.json")
            with subprocess.Popen([sys.executable, "-c", script, path],
                                  stdout=subprocess.PIPE, bufsize=0) as proc:
                levels, first = ingest(proc, path, 5)
                self.assertEqual(first, 1234.125)
                self.assertEqual(len(levels.raw), 1000)
                self.assertAlmostEqual(levels.raw[500], .5, delta=.001)
                self.assertEqual(status.getvalue(), "MIXQA_READY\n")

    def test_decode(self):
        with TemporaryDirectory() as folder:
            path = Path(folder, "synthetic.wav")
            with wave.open(str(path), "wb") as wav:
                wav.setparams((2, 2, RATE, 0, "NONE", ""))
                wav.writeframes((fixture()*32767).astype("<i2").tobytes())
            levels, start = decode(path)
            self.assertEqual(start, 0)
            self.assertEqual(analyze(levels, report(), 0)["audioQA"], "pass")


if __name__ == "__main__":
    unittest.main()
