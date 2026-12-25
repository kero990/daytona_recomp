#!/usr/bin/env python3
"""Draw a spectrogram of a raw PCM dump, as a PPM/PNG.

Numbers say whether there is energy; a picture says what it is. An engine is a
ladder of harmonics whose spacing widens as the car revs; a clipped mix shows a
solid broadband wall; a wrong sample rate shows everything stretched or
squeezed against a known reference tone.

    python3 tools/audio_spectrogram.py work/audio/mix.raw out.png --from 8
    python3 tools/audio_spectrogram.py work/audio/mix.raw out.ppm --height 300

Needs numpy; writes PNG through ImageMagick's `convert` when it is installed and
a .png path is asked for.
"""

import argparse
import os
import subprocess
import sys

import numpy as np

RATE = 44100


def load(path):
    pcm = np.fromfile(path, dtype="<i2")
    if pcm.size % 2:
        pcm = pcm[:-1]
    mono = pcm.reshape(-1, 2).mean(axis=1) / 32768.0
    return mono


def spectrogram(x, nfft=1024, hop=256):
    win = np.hanning(nfft)
    frames = 1 + max(0, (len(x) - nfft)) // hop
    cols = np.empty((nfft // 2 + 1, frames), dtype=np.float32)
    for i in range(frames):
        seg = x[i * hop: i * hop + nfft] * win
        spec = np.abs(np.fft.rfft(seg)) ** 2
        cols[:, i] = spec
    return cols


def to_ppm(cols, width, height, floor_db=None, ceil_db=None, log_freq=True):
    bins, frames = cols.shape
    # pick a column for each output pixel column
    xs = (np.arange(width) * frames // width).astype(int)
    # log or linear frequency axis, bottom = low
    if log_freq:
        f = np.geomspace(40, RATE / 2, height)
    else:
        f = np.linspace(0, RATE / 2, height)
    ys = (f / (RATE / 2) * (bins - 1)).astype(int)
    db = 10.0 * np.log10(cols[np.ix_(ys, xs)] + 1e-12)
    # auto-range on the loud part of the picture: a fixed range saturates,
    # because a game's mix sits within a few dB of its own peak
    loud = db[np.isfinite(db)]
    if ceil_db is None:
        ceil_db = float(np.percentile(loud, 99.0))
    if floor_db is None:
        floor_db = ceil_db - 60.0
    t = np.clip((db - floor_db) / (ceil_db - floor_db), 0, 1)
    # five-stop heat ramp: black, deep blue, magenta, orange, white
    stops = np.array([
        [0.00, 0.00, 0.00],
        [0.10, 0.05, 0.35],
        [0.62, 0.06, 0.55],
        [0.98, 0.45, 0.10],
        [1.00, 0.98, 0.85],
    ])
    pos = np.array([0.0, 0.15, 0.45, 0.75, 1.0])
    img = np.stack([np.interp(t, pos, stops[:, c]) for c in range(3)], axis=2)
    img = img[::-1]        # row 0 = top of picture
    return (img * 255).astype(np.uint8)


def write_ppm(path, img):
    h, w, _ = img.shape
    with open(path, "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (w, h))
        f.write(img.tobytes())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("raw")
    ap.add_argument("out")
    ap.add_argument("--from", dest="t0", type=float, default=0.0)
    ap.add_argument("--to", dest="t1", type=float, default=1e9)
    ap.add_argument("--width", type=int, default=1100)
    ap.add_argument("--height", type=int, default=360)
    ap.add_argument("--nfft", type=int, default=1024)
    args = ap.parse_args()

    x = load(args.raw)
    a, b = int(args.t0 * RATE), min(int(args.t1 * RATE), len(x))
    x = x[a:b]
    if len(x) < args.nfft:
        sys.exit("window too short")
    cols = spectrogram(x, args.nfft)
    img = to_ppm(cols, args.width, args.height)
    tmp = args.out if args.out.lower().endswith(".ppm") else args.out + ".ppm"
    write_ppm(tmp, img)
    if tmp != args.out:
        exe = "convert" if subprocess.call(["which", "convert"], stdout=subprocess.DEVNULL) == 0 else "magick"
        subprocess.check_call([exe, tmp, args.out])
        os.unlink(tmp)
    print(f"{args.out}  {len(x) / RATE:.2f} s, {img.shape[1]}x{img.shape[0]}, "
          f"axis 0-{RATE // 2} Hz")


if __name__ == "__main__":
    main()
