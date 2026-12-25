#!/usr/bin/env bash
# Drive the game into a race and capture the audio it makes.
#
# Music comes from the CD (MCI) and effects from DirectSound. Running with no
# virtual CD therefore leaves only effects: if anything is audible in the dump,
# the DirectSound path works and the mixer is not silent. Point DAYTONA_CD_DIR at
# a virtual CD (tools/make_test_cd.py) to capture music and effects together.
#
# Usage: tools/audio_sfx_probe.sh [seconds] [name]
#   name selects work/audio/<name>.raw and <name>.log (default "sfx")
#
# Example: DAYTONA_CD_DIR=$PWD/work/testcd_music tools/audio_sfx_probe.sh 45 mix
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GAME_DIR="${GAME_DIR:-$ROOT/game}"
BUILD_DIR="$ROOT/build"
SECS="${1:-45}"
NAME="${2:-sfx}"
export DAYTONA_CD_DIR="${DAYTONA_CD_DIR:-}"
OUT="$ROOT/work/audio"
CAP="$OUT/${NAME}_cap"
mkdir -p "$OUT" "$CAP"
cd "$BUILD_DIR" || exit 1

# Enter starts the attract mode, then the mode/course/car menus; the arrows
# pick entries so the run does not sit on one screen. Frame numbers are frame
# changes as counted by frame_capture.c (roughly 25 ms apart while the game
# redraws).
INPUT="60:0x0D:2,140:0x0D:2,220:0x0D:2,300:0x0D:2,380:0x25:2,420:0x0D:2,500:0x0D:2,560:0x0D:2,640:0x58:30,700:0x26:20,760:0x0D:2,820:0x0D:2"

rm -f "$OUT/$NAME.raw"
DAYTONA_CAPTURE_DIR="$CAP" DAYTONA_CAPTURE_FRAMES="120,240,360,480,600,720,840" \
DAYTONA_CAPTURE_MAX=8 \
DAYTONA_INPUT_SCRIPT="$INPUT" \
SDL_DISKAUDIOFILE="$OUT/$NAME.raw" SDL_AUDIODRIVER=disk SDL_VIDEODRIVER=dummy \
    timeout "${SECS}s" ./daytona_recomp "$GAME_DIR" > "$OUT/$NAME.log" 2>&1
echo "rc=$?"
grep -E "\[input\]|\[guest\]|mci\] play|dsound" "$OUT/$NAME.log" | tail -20
ls -l "$OUT/$NAME.raw" 2>/dev/null
