# Audio in the Daytona USA recompilation

Status: **working and verified**. DirectSound effects play and mix; CD music
plays from a virtual CD. Both reach the same SDL audio device.

## How the original makes sound

`DAYTONA.EXE` uses two completely separate audio paths.

### Effects: DirectSound

The effects engine lives around `0x452820`..`0x452D4F`:

| Address | Role |
|---|---|
| `0x452820` | `DirectSoundCreate(0, &ds, 0)`, then `SetCooperativeLevel(hwnd, DSSCL_NORMAL)` and `CreatePrimaryBuffer` |
| `0x452950` | primary buffer bring-up: `acmMetrics` → `GlobalAlloc` → `CreateSoundBuffer(DSBCAPS_PRIMARYBUFFER)` |
| `0x452A80` | per-effect buffer: `CreateSoundBuffer(flags 0xE2)` → `Lock` → copy → `Unlock` → `SetVolume` → `SetPan` → `Play` |

`DirectSoundCreate` is imported normally but reached through a `jmp [IAT]`
thunk at `0x4603F4`, which is why a plain "call the IAT slot" search finds no
callers. The COM interfaces behind it (`IDirectSound`, `IDirectSoundBuffer`,
`IDirectSound3DBuffer`, `IDirectSound3DListener`) are all vtables, so only
`DirectSoundCreate` shows up in the import table.

There is **no sound bank file** in the game directory: every effect buffer is
filled from data the EXE already holds (`DAYTONA.DAT` is only configuration).

### Music: MCI CD audio

Music is Red Book CD audio, driven through `mciSendCommandA`. All eight call
sites use a four-argument stdcall frame:

| Address | Command | Meaning |
|---|---|---|
| `0x456F30` | `MCI_OPEN 0x803` (flags `0x2100`/`0x2300`), then `MCI_SET 0x80D` (MSF) | open `cdaudio`, ask for MSF time format |
| `0x456DD0` | `MCI_STATUS 0x814` item `3`, `1`, `2` | track count, then each track's length and start position |
| `0x4571C0` | `MCI_STATUS` item `4` | play mode (`0x20D` stopped / `0x20E` playing) |
| `0x457320` | `MCI_PLAY 0x806` (flags `0xD`) | play `dwFrom`..`dwTo`, filled with the track's MSF span |
| `0x457380`, `0x4573E0`, `0x457580` | `MCI_STOP 0x808` | stop, sometimes with `MCI_NOTIFY` |
| `0x457110` | `MCI_CLOSE 0x804` | close the device |

Note the command numbers are not contiguous: `MCI_STATUS` is `0x814` while
`0x80C` is `MCI_SPIN`. Using `0x80C` makes every status query fail and the
whole CD path gives up silently - which is exactly what happened during
bring-up.

## What this port does

* `src/mci.c` - a CD-audio device backed by a **virtual CD**: a directory of
  PCM WAV tracks, one per CD track, in name order. `MCI_STATUS` answers from
  the real durations, so the game's own track table and its `MCI_PLAY` spans
  stay consistent. Playback is pushed into win32hle's host stream
  (`hle_audio_stream_*`), so music is mixed with the effects.
  A play that was given a start but no end marker runs on into the next track,
  the way a CD player does - the game asks for one track and expects the disc to
  keep playing. Without that chaining the music stopped after three minutes,
  halfway through an eight-lap race, and never came back.
  Without a virtual CD the device reports `MCIERR_DEVICE_NOT_INSTALLED`, which
  is what a machine with no CD drive does: the game keeps running with effects.
* `src/imports.c` - `acmMetrics` now answers `ACM_METRIC_MAX_SIZE_FORMAT`.
  It used to return `MMSYSERR_NOTSUPPORTED`, and the game treats that as fatal:
  `sub_00452950` aborts DirectSound bring-up before allocating the format,
  which surfaced as the ``Cannot create primary buffer`` dialog and left the
  whole effects engine uninitialised.
* `src/crash_report.c` - fault handler that prints the guest register file and
  a symbolized host backtrace, so unattended headless runs are diagnosable.
* `src/frame_capture.c` - the capture thread now snapshots the primary surface
  under a `sigsetjmp` guard. This game recreates its primary surface
  constantly, so the surface could be freed between `hle_dd_frame()` and the
  first pixel read; that used to kill the process in roughly one run in four.

## Knobs

| Variable | Effect |
|---|---|
| `DAYTONA_CD_DIR` | directory of `*.wav` tracks used as the CD (default `<game>/cdda`) |
| `DAYTONA_MASTER_GAIN` | master gain, default `1.0`; lower it for headroom |
| `DAYTONA_LOG_MCI` | trace every MCI command, its parameter block and result |
| `DAYTONA_LOG_FILES` | trace every `CreateFileA` path the game opens |
| `SDL_AUDIODRIVER` / `SDL_DISKAUDIOFILE` | `disk` writes the mixed output to a file (how the checks below were made) |

## Verification

`tools/audio_sfx_probe.sh` drives the game into a race with scripted keys and
leaves a raw dump; the dumps below are what those runs produced.

Effects only (no virtual CD):

```sh
tools/audio_sfx_probe.sh 45 sfx
python3 tools/analyze_audio_dump.py work/audio/sfx.raw --wav work/audio/sfx.wav
python3 tools/audio_quality.py work/audio/sfx.raw
```

Result: audible in 32 of 40 seconds, RMS 0.241 (-12.3 dBFS), first sound at
7 s once the race starts. The engine reads as a fundamental around 236 Hz at
low speed, moving to 370-415 Hz under throttle, with the harmonics above it -
an engine, not a buzz. 1.2 % of frames touch full scale, but only in short
clamps (median well under a millisecond, longest 1.5 ms): those are samples the
original's own summing overloads, and `DAYTONA_MASTER_GAIN=0.7` removes them.

Music (virtual CD of six 30-second arpeggio tracks, `--music`):

```sh
python3 tools/make_test_cd.py work/testcd_music --music -s 30
DAYTONA_CD_DIR=$PWD/work/testcd_music DAYTONA_LOG_MCI=1 \
  SDL_AUDIODRIVER=disk SDL_DISKAUDIOFILE=$PWD/work/audio/title.raw \
  ./build/daytona_recomp /path/to/daytona_usa
python3 tools/analyze_audio_dump.py work/audio/title.raw
```

Result: `MCI_OPEN` succeeds, the game reads six tracks, sees MSF positions
`0x0000/0x0800/0x1000/...`, asks for track 3 at 60.00 s (`dwFrom` MSF
`01:00:00`), and the dump is that track at a steady -17.1 dBFS with no clipping.
The bass of track 3 (659 Hz root, four octaves down) shows up as the dominant
peak at 165 Hz, which is the check that the sample rate and the MSF span are
both right rather than approximately right.

Mixed (music + effects, same scripted race):

```sh
DAYTONA_CD_DIR=$PWD/work/testcd_music tools/audio_sfx_probe.sh 48 mix
python3 tools/audio_quality.py work/audio/mix.raw
python3 tools/audio_spectrogram.py work/audio/mix.raw work/audio/mix_spec.png --from 7
```

Result: -11.7 dBFS overall, L/R within 0.002, no DC offset, 1.1 % of frames
clamped in 6504 runs of which one reached 1.1 ms. The spectrogram shows the
music's harmonic ladders under the engine's broadband noise, and the four black
gaps are the game's own screen transitions, not dropouts. Track 3 ends at 30 s
and track 4 (220 Hz bass) starts immediately after, which is the chaining test.

## Known gaps

* The device posts `MM_MCINOTIFY` (`hle_post_message`, `0x03B9`,
  `MCI_NOTIFY_SUCCESSFUL`) when the disc runs out, but the attract mode does not
  start another track on it - it waits for a scene change. With chaining in
  place that only happens at the end of the disc, so it no longer cuts a race
  short.
* The original CD tracks are not in the game directory and are not
  redistributable. Real music therefore needs a user-supplied virtual CD; the
  track list and durations must match the disc the game expects, or the MSF
  spans the game computes will land on the wrong tracks.
* 3D effects are mixed to stereo pan and distance attenuation; EAX-style
  reverb is not emulated.
* Effects are only audible once the game reaches gameplay; the title screen
  plays CD music only, which is why a music-less run looks silent for the first
  seconds.
