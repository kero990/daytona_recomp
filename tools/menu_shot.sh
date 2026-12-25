#!/usr/bin/env bash
# Screenshot the settings menu without a desktop: a private Xvfb, the game in a
# real SDL window, a key or two, and ImageMagick's grab of the root window.
#
# Usage:
#   tools/menu_shot.sh                 # tap Alt, then grab
#   KEYS="alt" tools/menu_shot.sh      # the key sequence sent before the grab
#   WAIT=12 OUT=work/menu/after.png tools/menu_shot.sh
#
# The menu is drawn by the presenter into the SDL window, so it is not in the
# guest's frame buffer and tools/run_baseline.sh cannot see it. That is why this
# exists next to the frame-capture path rather than inside it.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-$ROOT/build}"
GAME_DIR="${GAME_DIR:-$ROOT/game}"
# shellcheck source=tools/lib.sh
. "$ROOT/tools/lib.sh"
[ -n "$(find_file "$GAME_DIR" DAYTONA.EXE)" ] || { echo "no DAYTONA.EXE in $GAME_DIR (set GAME_DIR)" >&2; exit 2; }
OUT="${OUT:-$ROOT/work/menu/shot.png}"
WAIT="${WAIT:-9}"
KEYS="${KEYS-alt}"
D="${DISPLAY_NUM:-$((120 + RANDOM % 40))}"

mkdir -p "$(dirname "$OUT")"
rm -f "/tmp/.X$D-lock" "/tmp/.X11-unix/X$D"

Xvfb ":$D" -screen 0 1280x960x24 -nolisten tcp > "$(dirname "$OUT")/xvfb.log" 2>&1 &
XV=$!
sleep 1.5
export DISPLAY=":$D"

( cd "$BUILD_DIR" && exec env \
    DAYTONA_INTERACTIVE=1 \
    SDL_VIDEODRIVER=x11 SDL_VIDEO_X11_XFIXES=0 SDL_AUDIODRIVER=dummy \
    ./daytona_recomp "$GAME_DIR" ) > "$(dirname "$OUT")/game.log" 2>&1 &
GAME=$!

cleanup() {
    kill "$GAME" 2>/dev/null
    sleep 0.2
    kill "$XV" 2>/dev/null
}
trap cleanup EXIT INT TERM

sleep "$WAIT"

WID="$(xdotool search --name Daytona 2>/dev/null | tail -1)"
if [ -z "${WID:-}" ]; then
    echo "no game window on :$D (see $(dirname "$OUT")/game.log)" >&2
    exit 1
fi
xdotool windowfocus "$WID" 2>/dev/null || true
sleep 0.3

for k in $KEYS; do
    case "$k" in
        alt) xdotool key --window "$WID" alt 2>/dev/null || xdotool key alt ;;
        *)   xdotool key --window "$WID" "$k" 2>/dev/null || xdotool key "$k" ;;
    esac
    sleep 0.5
done
sleep 0.6

import -window "$WID" "$OUT" 2>/dev/null || import -window root "$OUT"
echo "$OUT"
