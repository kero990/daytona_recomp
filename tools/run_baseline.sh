#!/usr/bin/env bash
# Repeatable Linux bring-up baseline for the Daytona USA recompilation.
# Builds, boots the game for a fixed time, captures DirectDraw primary frames,
# converts them to PNG when ImageMagick is present, and prints a short summary.
#
# Override: PCRECOMP, GAME_DIR, RUN_SECONDS, CAPTURE_DIR, FRAMES, MAX,
#           INPUT_SCRIPT, SDL_VIDEODRIVER, SDL_AUDIODRIVER, JOBS, LOG.

set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PCRECOMP="${PCRECOMP:-}"
GAME_DIR="${GAME_DIR:-$ROOT/game}"
BUILD_DIR="${BUILD_DIR:-$ROOT/build}"
RUN_SECONDS="${RUN_SECONDS:-30}"
CAPTURE_DIR="${CAPTURE_DIR:-$ROOT/work/captures/baseline}"
FRAMES="${FRAMES:-1,2,3,10,30,60,90,120}"
MAX="${MAX:-16}"
JOBS="${JOBS:-2}"
LOG="${LOG:-$ROOT/work/baseline/run.log}"
VIDEO="${SDL_VIDEODRIVER:-dummy}"
AUDIO="${SDL_AUDIODRIVER:-dummy}"
INPUT_SCRIPT="${INPUT_SCRIPT:-}"

mkdir -p "$(dirname "$LOG")" "$CAPTURE_DIR/png"

cmake -S "$ROOT" -B "$BUILD_DIR" \
    -DPCRECOMP="$PCRECOMP" \
    -DDAYTONA_ORIGINAL_DIR="$GAME_DIR" \
    -DDAYTONA_BASED_MEMORY=OFF >/dev/null || exit 10

if ! cmake --build "$BUILD_DIR" --parallel "$JOBS" > "$LOG.build" 2>&1; then
    echo "build failed; tail of $LOG.build:" >&2
    tail -40 "$LOG.build" >&2
    exit 11
fi

rm -f "$CAPTURE_DIR"/*.ppm "$CAPTURE_DIR"/*.png "$CAPTURE_DIR"/frames.jsonl "$CAPTURE_DIR"/png/*

(
    cd "$BUILD_DIR" || exit 12
    DAYTONA_CAPTURE_DIR="$CAPTURE_DIR" \
    DAYTONA_CAPTURE_FRAMES="$FRAMES" \
    DAYTONA_CAPTURE_MAX="$MAX" \
    DAYTONA_INPUT_SCRIPT="$INPUT_SCRIPT" \
    SDL_VIDEODRIVER="$VIDEO" \
    SDL_AUDIODRIVER="$AUDIO" \
        timeout "${RUN_SECONDS}s" ./daytona_recomp "$GAME_DIR"
) > "$LOG" 2>&1
rc=$?

if command -v convert >/dev/null 2>&1; then
    for f in "$CAPTURE_DIR"/*.ppm; do
        [ -e "$f" ] || continue
        convert "$f" "$CAPTURE_DIR/png/$(basename "${f%.ppm}").png"
    done
fi

echo "=== baseline run: ${RUN_SECONDS}s, rc=$rc ==="
echo "log: $LOG"
echo "captures: $CAPTURE_DIR"
grep -E '\[pe\] bound|booted|mapped|capture\] (enabled|frame|done)|\[input\]|\[ddraw\] SetDisplayMode|\[guest\] (cdda_init|cd_play)|unresolved|SIGSEGV|error' "$LOG" | head -60 || true
echo "--- frame manifest ---"
cat "$CAPTURE_DIR/frames.jsonl" 2>/dev/null || true

# timeout(124) and a clean game exit(0) are both acceptable for a smoke run.
[ "$rc" -eq 0 ] || [ "$rc" -eq 124 ]
