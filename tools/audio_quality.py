#!/usr/bin/env python3
"""Judge a raw PCM dump by more than "is it non-silent".

analyze_audio_dump.py answers "did anything come out of the mixer". This one
answers "is what came out plausible": clipping ratio, DC offset, stereo
balance, where the energy sits in the spectrum, and whether the spectrum moves
the way a car engine's should when the car accelerates.

Input is the s16 stereo 44100 Hz dump written by SDL_AUDIODRIVER=disk.

    python3 tools/audio_quality.py work/audio/sfx.raw
    python3 tools/audio_quality.py work/audio/sfx.raw --from 8 --to 24
"""

import argparse
import os
import sys

import numpy as np

RATE = 44100


def load(path):
    pcm = np.fromfile(path, dtype="<i2")
    if pcm.size % 2:
        pcm = pcm[:-1]
    return pcm.reshape(-1, 2).astype(np.float64) / 32768.0


def band_energy(power, freqs, lo, hi):
    m = (freqs >= lo) & (freqs < hi)
    return float(np.sum(power[m]))


def describe(path, t0, t1, seconds_block=2.0):
    x = load(path)
    total = len(x) / RATE
    print(f"file   : {path}  ({total:.2f} s)")
    print(f"window : {t0:.2f} .. {min(t1, total):.2f} s")

    a = int(t0 * RATE)
    b = min(int(t1 * RATE), len(x))
    seg = x[a:b]
    if len(seg) == 0:
        sys.exit("empty window")

    peak = np.max(np.abs(seg))
    rms = np.sqrt(np.mean(seg ** 2))
    # a sample at exactly full scale means the mixer clamped it
    clipped = np.mean(np.any(np.abs(seg) >= 0.9999, axis=1))
    dc = seg.mean(axis=0)
    balance = np.sqrt(np.mean(seg[:, 0] ** 2)) - np.sqrt(np.mean(seg[:, 1] ** 2))
    print(f"peak   : {peak:.4f}   rms: {rms:.4f} ({20*np.log10(rms+1e-12):.1f} dBFS)")
    print(f"clipped: {clipped*100:.3f}% of frames touch full scale")
    # Isolated peaks are inaudible; a run of clamped samples is a crunch. Report
    # the run length distribution, not just the share of samples.
    hot = np.any(np.abs(seg) >= 0.9999, axis=1)
    runs_ms, cur = [], 0
    for h in hot:
        if h:
            cur += 1
        elif cur:
            runs_ms.append(cur * 1000.0 / RATE)
            cur = 0
    if cur:
        runs_ms.append(cur * 1000.0 / RATE)
    if runs_ms:
        long_runs = [r for r in runs_ms if r >= 1.0]
        print(f"         {len(runs_ms)} runs, longest {max(runs_ms):.1f} ms, "
              f"{len(long_runs)} runs >= 1 ms")
    print(f"dc     : {dc[0]:+.5f} / {dc[1]:+.5f}   rms L-R: {balance:+.4f}")

    # Silence structure: how long the longest gap is, and how many gaps.
    frame = int(0.05 * RATE)
    n = len(seg) // frame
    level = np.sqrt(np.mean(seg[: n * frame].reshape(n, frame, 2) ** 2, axis=(1, 2)))
    quiet = level < 0.002
    runs, cur = [], 0
    for q in quiet:
        if q:
            cur += 1
        elif cur:
            runs.append(cur * 0.05)
            cur = 0
    if cur:
        runs.append(cur * 0.05)
    print(f"silence: {quiet.mean()*100:.1f}% of 50 ms blocks; longest gap "
          f"{max(runs) if runs else 0:.2f} s in {len(runs)} runs")

    print("\n  time    rms    centroid   band share  50-300 300-1k 1k-4k 4k-16k   top peak")
    step = seconds_block
    t = t0
    while t < min(t1, total) - step / 2:
        s = x[int(t * RATE): int((t + step) * RATE)]
        if len(s) < RATE // 2:
            break
        mono = s.mean(axis=1)
        w = np.hanning(len(mono))
        spec = np.abs(np.fft.rfft(mono * w)) ** 2
        freqs = np.fft.rfftfreq(len(mono), 1 / RATE)
        tot = float(np.sum(spec)) + 1e-20
        centroid = float(np.sum(freqs * spec) / tot)
        b1 = band_energy(spec, freqs, 50, 300) / tot
        b2 = band_energy(spec, freqs, 300, 1000) / tot
        b3 = band_energy(spec, freqs, 1000, 4000) / tot
        b4 = band_energy(spec, freqs, 4000, 16000) / tot
        # ignore the DC/very low bins when naming a peak
        m = freqs > 40
        top = freqs[m][int(np.argmax(spec[m]))]
        r = np.sqrt(np.mean(s ** 2))
        print(f"  {t:5.1f}  {r:6.3f}  {centroid:8.0f} Hz   "
              f"{b1*100:4.0f}% {b2*100:4.0f}% {b3*100:4.0f}% {b4*100:5.0f}%   {top:7.0f} Hz")
        t += step


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("raw")
    ap.add_argument("--from", dest="t0", type=float, default=0.0)
    ap.add_argument("--to", dest="t1", type=float, default=1e9)
    ap.add_argument("--block", type=float, default=2.0)
    args = ap.parse_args()
    if not os.path.exists(args.raw):
        sys.exit(f"no such file: {args.raw}")
    describe(args.raw, args.t0, args.t1, args.block)


if __name__ == "__main__":
    main()
