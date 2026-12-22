"""Offline measurements on the stereo mix. No samples are retained."""
from dataclasses import dataclass
import math

import numpy as np
from scipy import signal
from scipy.ndimage import uniform_filter1d

RATE = 48_000
# ITU-R BS.1770 K weighting at 48 kHz, shelf followed by RLB.
K = np.array([
    [1.53512485958697, -2.69169618940638, 1.19839281085285,
     1, -1.69065929318241, 0.73248077421585],
    [1, -2, 1, 1, -1.99004745483398, 0.99007225036621],
])
BASS = signal.butter(6, 150, fs=RATE, output="sos")


def db(power):
    return 10 * np.log10(np.maximum(power, 1e-12))


def rounded(value):
    return round(float(value), 3)


@dataclass
class Levels:
    raw: np.ndarray       # One sample per ms of channel-summed power
    bass: np.ndarray
    weighted: np.ndarray

    @classmethod
    def read(cls, stream):
        """Chunked float32 stereo. Keep filter state across reads."""
        kstate = np.zeros((len(K), 2, 2))
        bstate = np.zeros((len(BASS), 2, 2))
        rows = []
        while block := stream.read(RATE * 8):
            if len(block) % 8:
                raise ValueError("partial frame")
            x = np.frombuffer(block, "<f4").reshape(-1, 2)
            if not np.isfinite(x).all():
                raise ValueError("invalid samples")
            k, kstate = signal.sosfilt(K, x, axis=0, zi=kstate)
            bass, bstate = signal.sosfilt(BASS, x, axis=0, zi=bstate)
            def power(y):
                n = RATE // 1000
                return (np.square(y[:len(y)//n*n]).reshape(-1, n*2).sum(axis=1) / n)
            rows.append([power(x), power(bass), power(k)])
        if not rows:
            raise ValueError("empty stream")
        return cls(*np.concatenate(rows, axis=1))

    def gaps(self, start, stop):
        # Sample both channels together. Short quiet tails between kicks are common.
        power = self.raw[start:stop]
        def spans(threshold, minimum):
            edges = np.flatnonzero(np.diff(np.r_[False, power < threshold, False])).reshape(-1, 2)
            return [(a, b) for a, b in edges if b-a >= minimum]
        spans_found = spans(2e-6, 50) + spans(2e-9, 10)
        result, last = [], -1
        for a, b in sorted(spans_found, key=lambda pair: (pair[0], -pair[1])):
            if a >= last:
                result.append({"startMs": int(start+a), "durationMs": int(b-a)})
                last = b
        return result

    def moments(self, start, stop):
        """How much happens: times when the bass moves by more than 6 dB or the
        whole mix by more than 3 dB within a second. A song without a DJ scores
        too, so compare sets on the same playlist. It is not a verdict."""
        step, n = 250, (stop-start)//250
        if n < 40:
            return {"state": "unknown", "reason": "too short"}
        def seconds_of(x):
            blocks = x[start:start+n*step].reshape(n, step).mean(axis=1)
            return db(np.convolve(blocks, np.ones(4)/4, "valid"))
        bass, level = seconds_of(self.bass), seconds_of(self.raw)
        audible = level[4:] > level.max()-30
        hit = audible & ((abs(bass[4:]-bass[:-4]) > 6) | (abs(level[4:]-level[:-4]) > 3))
        times = []
        for i in np.flatnonzero(hit & ~np.r_[False, hit[:-1]]):
            if not times or i-times[-1] >= 8:        # two seconds apart
                times.append(int(i))
        waits = np.diff([0, *times, len(hit)])/4
        return {"perMinute": rounded(60*len(times)/(n/4)),
                "quietPercent": rounded(100*waits[waits > 8].sum()/waits.sum()),
                "longestQuietSeconds": rounded(waits.max())}

    def dynamics(self, start, stop, designed_drop):
        """Times in ms. Solo references span 8 s, with 250 ms guards."""
        def windows(x, width):
            # Include the last possible window, even for an instantaneous cut.
            s = np.r_[0, np.cumsum(x, dtype=float)]
            def measure(a, b):
                i = np.unique(np.r_[np.arange(a, b-width, 100), b-width])
                return db((s[i+width] - s[i]) / width)
            return (measure(0, 8000), measure(8250-width//2, stop-start+8250+width//2),
                    measure(stop-start+8500, len(x)))

        frame = slice(start-8250, stop+8250)
        pre, during, post = windows(self.bass[frame], 1000)
        # Compare peak 1s bass against the louder solo at its 95th percentile.
        solos = [np.percentile(y, 95) for y in (pre, post)]
        rise = np.max(during) - max(solos)
        bass = {"soloDb": list(map(rounded, solos)), "peakDeltaDb": rounded(rise),
                "state": "pass" if rise <= 3 else "fail"}
        if min(solos) < -60:
            bass.update(state="unknown", reason="weak solo bass")
        pre, during, post = windows(self.weighted[frame], 3000)
        before, after = np.median(pre)-0.691, np.median(post)-0.691
        changes = np.r_[during-0.691, after] - before
        loud = {"soloLUFS": [rounded(before), rounded(after)],
                "minDeltaLU": rounded(np.min(changes)), "maxDeltaLU": rounded(np.max(changes)),
                "state": "pass" if max(abs(changes)) <= 3 else "fail"}
        if min(before, after) < -60:
            loud.update(state="unknown", reason="weak solo reference")
        elif designed_drop:
            loud.update(state="exempt", reason="designed drop")
        return bass, loud


def pulse(bass, offset_ms):
    """Infer local kick pulse from the low-band attack envelope, unaided by deck BPM."""
    if db(np.mean(bass)) < -55:
        return {"reason": "weak bass"}
    envelope = uniform_filter1d(bass, 35)
    quiet, loud = db(np.percentile(envelope, [10, 95]))
    if loud - quiet < 3:
        return {"reason": "little attack contrast"}
    rms = np.sqrt(np.maximum(uniform_filter1d(bass, 14), 0))
    attack = np.maximum(rms - np.roll(rms, 20), 0)
    attack[:20] = 0
    peaks = signal.find_peaks(attack, distance=35, height=attack.max() * .22)[0]
    if len(peaks) < 6:
        return {"reason": "sparse attacks"}
    # Test half-time as-is. A train of kicks every second must not be folded to 120 BPM.
    autocorr = signal.correlate(attack, attack)[len(attack)-1:]
    autocorr /= autocorr[0]
    periods = signal.find_peaks(autocorr, distance=50, height=.30)[0]
    periods = periods[(periods >= 270) & (periods <= 1100)]
    if not len(periods):
        return {"reason": "weak periodicity"}
    period = periods[autocorr[periods] >= .85 * max(autocorr[periods])][0]
    observed = {"periodicity": rounded(autocorr[period])}
    # Find the phase that explains the most attack energy, retaining the runner-up.
    distance = abs((peaks[:, None] - peaks + period/2) % period - period/2)
    power = attack[peaks] ** 2
    score = (distance < 23) @ power
    best = score.argmax()
    competing = score[distance[best] > 45].max(initial=0) / score[best]
    observed["competingFraction"] = rounded(competing)
    match = distance[best] < 23
    beats = np.rint((peaks[match] - peaks[best])/period)
    times = peaks[match] + offset_ms
    # Keep only one attack per cycle, never multiply evidence by counting flams.
    if len(np.unique(beats)) != len(beats):
        return dict(observed, reason="multiple attacks per beat")
    coverage = min(1, len(beats) * period / len(bass))
    observed.update(attacks=len(times), coverage=rounded(coverage))
    if len(times) < 6 or coverage < .70 or np.min(abs(times)) > period*1.6:
        return dict(observed, reason="insufficient coverage near key")
    slope, intercept = np.polyfit(beats, times, 1)
    residual = times - (intercept + slope*beats)
    scatter = math.sqrt(sum(residual**2)/(len(times)-2))
    observed["residualMs"] = rounded(scatter)
    if scatter > 9:
        return dict(observed, reason="unstable pulse")
    # Slope uncertainty and extrapolated boundary uncertainty from a linear fit.
    spread = np.linalg.norm(beats - np.mean(beats))
    at_key = round(-intercept/slope)
    boundary = intercept + slope*at_key
    error = scatter * math.hypot(1/math.sqrt(len(beats)), (at_key-np.mean(beats))/spread)
    observed.update(bpm=rounded(60000/slope), bpmSigma=rounded(60000*scatter/(spread*slope**2)))
    if competing > .45:
        return dict(observed, reason="competing pulse phases")
    if scatter > 5:
        return dict(observed, reason="timing scatter")
    return dict(observed, phaseMs=rounded(boundary), sigmaMs=rounded(error))


def estimate(value, uncertainty, limit, units):
    # The threshold is strict. Measurements straddling it remain inconclusive.
    margin = 2 * uncertainty
    state = "pass" if abs(value)+margin < limit else "fail" if abs(value)-margin >= limit else "unknown"
    result = {"state": state, units: rounded(value), "margin": rounded(margin)}
    if state == "unknown":
        result["reason"] = "near threshold"
    return result


def rhythm(levels, key):
    # Keep a small guard around the swap so neither side can borrow the other's kick.
    pre = pulse(levels.bass[key-8100:key-100], -8100)
    post = pulse(levels.bass[key+100:key+8100], 100)
    tempo = {"state": "unknown", "reason": "unreliable pulse"}
    phase = {"state": "unknown", "reason": "unreliable kick grid"}
    if "bpm" in pre and "bpm" in post:
        ratio = post["bpm"] / pre["bpm"]
        sigma = math.hypot(pre["bpmSigma"]/pre["bpm"], post["bpmSigma"]/post["bpm"])
        tempo = estimate(100*(ratio-1), 100*ratio*sigma, 3, "percent")
        if "phaseMs" in pre and "phaseMs" in post and abs(1-ratio) < .06:
            period = 60000/pre["bpm"]
            shift = (post["phaseMs"] - pre["phaseMs"] + period/2) % period - period/2
            sigma = math.hypot(pre["sigmaMs"], post["sigmaMs"])
            phase = estimate(shift, max(1, sigma), 15, "offsetMs")
    return {"pulseBefore": pre, "pulseAfter": post, "tempoStep": tempo, "kickContinuity": phase}
