#!/usr/bin/env python3
"""Build a synthetic "CD" so the MCI CD-audio path can be heard and measured.

The game's own soundtrack lives on the original CD, which a recompiled port
does not have. This writes tracks that stand in for it, laid out exactly like a
CD: track 1 first, then track 2, and so on. Point DAYTONA_CD_DIR at the output
directory and the game's MCI calls will play these tracks instead.

Two flavours:

    python tools/make_test_cd.py work/testcd              # a different sine per track
    python tools/make_test_cd.py work/testcd --music -s 40  # a small arpeggio loop

The sine version is for measurement: a pure tone shows up as one clean spike in
a spectrum, so a wrong sample rate or a wrong track span is obvious. The music
version is for listening: it has a beat and a bass line, which makes it far
easier to tell music from effects when both are playing at once.
"""

import argparse
import math
import os
import struct

RATE = 44100


def write_wav(path, data, sample_rate=RATE, channels=2, bits=16):
    block_align = channels * bits // 8
    with open(path, "wb") as f:
        f.write(b"RIFF")
        f.write(struct.pack("<I", 36 + len(data)))
        f.write(b"WAVEfmt ")
        f.write(struct.pack("<IHHIIHH", 16, 1, channels, sample_rate,
                            sample_rate * block_align, block_align, bits))
        f.write(b"data")
        f.write(struct.pack("<I", len(data)))
        f.write(bytes(data))


def tone_track(tone_hz, seconds, sample_rate=RATE, channels=2):
    frames = int(seconds * sample_rate)
    data = bytearray()
    for i in range(frames):
        # Short fade in/out so the tone does not click at track boundaries.
        env = min(1.0, i / (0.05 * sample_rate), (frames - i) / (0.05 * sample_rate))
        v = int(0.35 * env * 32767 * math.sin(2 * math.pi * tone_hz * i / sample_rate))
        for _ in range(channels):
            data += struct.pack("<h", v)
    return data


def square(phase):
    return 1.0 if phase % 1.0 < 0.5 else -1.0


def music_track(root_hz, seconds, sample_rate=RATE, bpm=132.0):
    """A four-chord arpeggio with a bass line and a hat, 8 bars of 4/4.

    Deliberately simple and obviously synthetic: it is a stand-in whose only
    job is to be unmistakably music next to the engine noise, and to change
    pitch at a known rate so it can be located in a recording.
    """
    beat = 60.0 / bpm
    bar = 4 * beat
    # minor-ish progression, semitone offsets from the root
    chords = [(0, 3, 7, 12), (-2, 3, 5, 10), (-4, 0, 3, 8), (-5, -1, 2, 7)]
    frames = int(seconds * sample_rate)
    out = bytearray(frames * 4)
    voiced = [0.0] * frames

    def add(i, v):
        voiced[i] += v

    # arpeggio: one note per half beat, up and down the chord
    step = int(beat / 2 * sample_rate)
    n = 0
    i = 0
    while i < frames:
        ch = chords[(i // int(bar * sample_rate)) % len(chords)]
        semi = ch[[0, 1, 2, 3, 2, 1][n % 6]]
        hz = root_hz * 2 ** (semi / 12.0)
        for k in range(min(step, frames - i)):
            t = k / sample_rate
            env = math.exp(-3.2 * t) * min(1.0, k / 220.0)
            add(i + k, 0.16 * env * square(hz * (i + k) / sample_rate))
        i += step
        n += 1

    # bass: root of the chord on every beat
    n = 0
    i = 0
    while i < frames:
        ch = chords[(i // int(bar * sample_rate)) % len(chords)]
        hz = root_hz / 4 * 2 ** (ch[0] / 12.0)
        for k in range(min(int(beat * sample_rate), frames - i)):
            t = k / sample_rate
            env = math.exp(-2.0 * t) * min(1.0, k / 180.0)
            add(i + k, 0.28 * env * math.sin(2 * math.pi * hz * (i + k) / sample_rate))
        i += int(beat * sample_rate)
        n += 1

    # hat: a short noise burst on the offbeat, deterministic (no random module
    # state, so the same CD is generated every time)
    seed = 12345
    for b in range(int(seconds / beat)):
        base = int((b + 0.5) * beat * sample_rate)
        for k in range(min(int(0.03 * sample_rate), frames - base)):
            seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF
            noise = (seed / 0x3FFFFFFF) - 1.0
            add(base + k, 0.10 * noise * math.exp(-90.0 * k / sample_rate))

    for i in range(frames):
        v = max(-1.0, min(1.0, voiced[i]))
        s = int(v * 0.85 * 32767)
        # a little width: the lead leans right, the bass sits centre
        out[4 * i:4 * i + 4] = struct.pack("<hh", s, int(s * 0.92))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("outdir")
    ap.add_argument("-s", "--seconds", type=float, default=8.0)
    ap.add_argument("--music", action="store_true",
                    help="arpeggio loop instead of one sine per track")
    args = ap.parse_args()

    os.makedirs(args.outdir, exist_ok=True)
    tones = [440.0, 554.4, 659.3, 880.0, 329.6, 493.9]
    for i, hz in enumerate(tones, 1):
        path = os.path.join(args.outdir, f"track{i:02d}.wav")
        if args.music:
            data = music_track(hz, args.seconds)
        else:
            data = tone_track(hz, args.seconds)
        write_wav(path, data)
        print(f"{path}  {'music @' if args.music else ''} {hz:.1f} Hz  {args.seconds:.1f}s")
    print(f"\n{len(tones)} tracks, {len(tones) * args.seconds:.1f}s total")
    print(f"run with: DAYTONA_CD_DIR={os.path.abspath(args.outdir)}")


if __name__ == "__main__":
    main()
