#!/usr/bin/env bash
# Audio bring-up matrix: which combination crashes?
# Usage: tools/audio_matrix.sh [seconds]
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GAME_DIR="${GAME_DIR:-$ROOT/game}"
BUILD_DIR="$ROOT/build"
SECS="${1:-20}"
OUT="$ROOT/work/audio"
mkdir -p "$OUT"
cd "$BUILD_DIR" || exit 1

one() {
    name="$1"
    aud="$2"
    cap="$3"
    d="$OUT/cap_$name"
    rm -rf "$d"
    mkdir -p "$d"
    if [ "$cap" = yes ]; then
        export DAYTONA_CAPTURE_DIR="$d"
        export DAYTONA_CAPTURE_FRAMES="1,2,3,10,30"
    else
        unset DAYTONA_CAPTURE_DIR
    fi
    SDL_DISKAUDIOFILE="$OUT/$name.raw" \
    SDL_AUDIODRIVER="$aud" SDL_VIDEODRIVER=dummy \
        timeout "${SECS}s" ./daytona_recomp "$GAME_DIR" > "$OUT/$name.log" 2>&1
    rc=$?
    printf '%-10s audio=%-5s capture=%-3s rc=%-4s last=%s\n' \
        "$name" "$aud" "$cap" "$rc" "$(tail -1 "$OUT/$name.log")"
}

one dum_cap  dummy yes
one disk_cap disk  yes
one disk_nocap disk no
one dum_nocap dummy no

echo "--- audio dumps ---"
ls -l "$OUT"/*.raw 2>/dev/null || echo "(none)"
