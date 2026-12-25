#!/usr/bin/env python3
"""Inspect a raw PCM dump written by SDL's disk audio driver.

win32hle mixes through SDL, so SDL_AUDIODRIVER=disk plus SDL_DISKAUDIOFILE
captures exactly what a sound card would have received: s16 stereo at 44100 Hz.
This prints a per-second level timeline, peak/RMS for the whole file, and flags
whether anything audible ever happened - the difference between "audio path
wired up" and "audio path wired up and silent".

Usage:
    python tools/analyze_audio_dump.py work/audio/disk_nocap.raw [--wav out.wav]
"""

import argparse
import array
import math
import os
import struct
import sys

RATE = 44100
CHANNELS = 2
WIDTH = 2


def blocks(path, chunk_frames=4096):
    with open(path, "rb") as f:
        while True:
            data = f.read(chunk_frames * CHANNELS * WIDTH)
            if not data:
                return
            yield data


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("raw")
    ap.add_argument("--wav", default=None, help="write a playable WAV copy here")
    ap.add_argument("--rate", type=int, default=RATE)
    ap.add_argument("--channels", type=int, default=CHANNELS)
    args = ap.parse_args()

    if not os.path.exists(args.raw):
        sys.exit(f"no such file: {args.raw}")

    size = os.path.getsize(args.raw)
    frame_bytes = WIDTH * args.channels
    total_frames = size // frame_bytes
    print(f"file      : {args.raw}")
    print(f"bytes     : {size:,}  ({total_frames:,} frames, "
          f"{total_frames / args.rate:.2f} s at {args.rate} Hz)")

    if total_frames == 0:
        sys.exit("dump is empty")

    if args.wav:
        with open(args.wav, "wb") as out:
            data_size = total_frames * frame_bytes
            out.write(b"RIFF")
            out.write(struct.pack("<I", 36 + data_size))
            out.write(b"WAVEfmt ")
            out.write(struct.pack("<IHHIIHH", 16, 1, args.channels, args.rate,
                                  args.rate * frame_bytes, frame_bytes, 16))
            out.write(b"data")
            out.write(struct.pack("<I", data_size))
            with open(args.raw, "rb") as src:
                while True:
                    chunk = src.read(1 << 20)
                    if not chunk:
                        break
                    out.write(chunk)
        print(f"wav       : {args.wav}")

    # Per-second level timeline plus global statistics.
    per_second = args.rate
    sec_sumsq = 0.0
    sec_count = 0
    sec_peak = 0
    sec_silent_samples = 0
    timeline = []
    overall_peak = 0
    overall_sumsq = 0.0
    overall_count = 0
    nonzero = 0

    for chunk in blocks(args.raw):
        samples = array.array("h")
        samples.frombytes(chunk[:len(chunk) - (len(chunk) % WIDTH)])
        if sys.byteorder == "big":
            samples.byteswap()
        for s in samples:
            a = abs(s)
            if a > sec_peak:
                sec_peak = a
            if a == 0:
                sec_silent_samples += 1
            else:
                nonzero += 1
            sec_sumsq += float(s) * float(s)
            sec_count += 1
            if sec_count >= per_second * args.channels:
                rms = math.sqrt(sec_sumsq / sec_count) / 32768.0
                timeline.append((rms, sec_peak / 32768.0, sec_silent_samples))
                overall_peak = max(overall_peak, sec_peak)
                overall_sumsq += sec_sumsq
                overall_count += sec_count
                sec_sumsq = 0.0
                sec_count = 0
                sec_peak = 0
                sec_silent_samples = 0

    if sec_count:
        rms = math.sqrt(sec_sumsq / sec_count) / 32768.0
        timeline.append((rms, sec_peak / 32768.0, sec_silent_samples))
        overall_peak = max(overall_peak, sec_peak)
        overall_sumsq += sec_sumsq
        overall_count += sec_count

    print("\n  sec   rms      peak     silent-frac  bar")
    for i, (rms, peak, silent) in enumerate(timeline):
        frac = silent / float(per_second * args.channels)
        bar = "#" * int(min(1.0, rms * 8) * 40)
        print(f"  {i:3d}   {rms:0.5f}  {peak:0.4f}   {frac:0.3f}       {bar}")

    overall_rms = math.sqrt(overall_sumsq / overall_count) / 32768.0
    print(f"\noverall rms   : {overall_rms:.5f}  ({20 * math.log10(overall_rms + 1e-12):.1f} dBFS)")
    print(f"overall peak  : {overall_peak / 32768.0:.4f}")
    print(f"non-silent    : {nonzero:,} / {overall_count:,} samples")

    loud = [i for i, (rms, _p, _s) in enumerate(timeline) if rms > 0.001]
    if not loud:
        print("verdict       : SILENT - the mixer produced no audible output")
        return 1
    print(f"verdict       : AUDIBLE in {len(loud)}/{len(timeline)} seconds "
          f"(first at {loud[0]}s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
