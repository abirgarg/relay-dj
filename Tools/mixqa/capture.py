"""Private development-only tap of authorized djay output."""
from pathlib import Path
import plistlib
import signal
import subprocess
import sys
import tempfile
import threading
import time

from metrics import Levels


def build(folder):
    exe = folder / "mixqa"
    plist = folder / "Info.plist"
    plist.write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "local.relay.mixqa",
        "NSAudioCaptureUsageDescription": "Measure djay output for an authorized QA run.",
    }))
    subprocess.run(["xcrun", "clang", "-Wall", "-Werror", "-fobjc-arc", "-mmacosx-version-min=14.2",
                    "-O2", str(Path(__file__).with_suffix(".m")), "-framework", "AppKit",
                    "-framework", "CoreAudio", "-Wl,-sectcreate,__TEXT,__info_plist," + str(plist),
                    "-o", str(exe)], check=True, stderr=subprocess.DEVNULL)
    return exe


def watch(proc, path, timeout, cancel):
    """Stop on this report only. Bound even an unresponsive CoreAudio helper."""
    deadline = time.monotonic()+timeout
    while not cancel.wait(.2):
        if path.is_file():
            if not cancel.wait(1):
                proc.send_signal(signal.SIGUSR1)
            break
        if time.monotonic() >= deadline:
            proc.terminate()
            break
    if not cancel.wait(3):
        proc.kill()


def ingest(proc, path, timeout):
    cancel = threading.Event()
    thread = threading.Thread(target=watch, args=(proc, path, timeout, cancel), daemon=True)
    thread.start()
    try:
        if proc.stdout.readline(64) != b"READY\n" or path.exists():
            raise ValueError("capture failed")
        print("MIXQA_READY", file=sys.stderr, flush=True)
        first, rate = proc.stdout.readline(64).split()
        if rate not in (b"48000", b"44100"):
            raise ValueError("sample rate")
        # stdout must be unbuffered above so the first PCM bytes stay in the pipe.
        with subprocess.Popen(["ffmpeg", "-nostdin", "-v", "error", "-f", "f32le", "-ar", rate,
                               "-ac", "2", "-i", "pipe:0", "-ar", "48000", "-f", "f32le", "pipe:1"],
                              stdin=proc.stdout, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as converter:
            proc.stdout.close()
            levels = Levels.read(converter.stdout)
            if converter.wait() or proc.wait(timeout=3) or not path.is_file():
                raise ValueError("capture interrupted")
            return levels, float(first)
    finally:
        cancel.set()
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()
        thread.join(timeout=1)


def capture(path, seconds, authorized):
    if not authorized or path.exists() or path.is_symlink() or not 1 <= seconds <= 1800:
        raise ValueError("invalid capture request")
    with tempfile.TemporaryDirectory(prefix="relay-mixqa-", dir="/private/tmp") as scratch:
        exe = build(Path(scratch))
        with subprocess.Popen([exe, "--authorized-djay-audio", str(seconds)], bufsize=0,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as proc:
            return ingest(proc, path, seconds+10)
