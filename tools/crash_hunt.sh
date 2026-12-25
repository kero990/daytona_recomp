#!/usr/bin/env bash
# Run the host repeatedly until it faults, then print the crash report.
# Usage: tools/crash_hunt.sh [attempts] [seconds] [audio-driver]
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GAME_DIR="${GAME_DIR:-$ROOT/game}"
BUILD_DIR="$ROOT/build"
TRIES="${1:-8}"
SECS="${2:-20}"
AUDIO="${3:-dummy}"
CAP="$ROOT/work/audio/crash_hunt"
mkdir -p "$CAP"
cd "$BUILD_DIR" || exit 1

for i in $(seq 1 "$TRIES"); do
    rm -rf "$CAP"
    mkdir -p "$CAP"
    DAYTONA_CAPTURE_DIR="$CAP" \
    DAYTONA_CAPTURE_FRAMES="1,2,3,10,30" \
    SDL_AUDIODRIVER="$AUDIO" SDL_VIDEODRIVER=dummy \
        timeout "${SECS}s" ./daytona_recomp "$GAME_DIR" > "$ROOT/work/audio/hunt.log" 2>&1
    rc=$?
    echo "attempt $i rc=$rc"
    if [ "$rc" -ge 128 ] && [ "$rc" -ne 124 ]; then
        echo "=== crash report ==="
        sed -n '/\[crash\]/,$p' "$ROOT/work/audio/hunt.log" | head -50
        exit 0
    fi
done
echo "no fault in $TRIES attempts"
