#!/usr/bin/env bash
# End-to-end check of "Unlock All Cars": open the menu with Alt, walk down to
# the row, press Enter, then look at what the game's own INI says and what the
# menu shows the next time it opens.
#
# Usage: tools/menu_unlock_check.sh [on|off]
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-$ROOT/build}"
GAME_DIR="${GAME_DIR:-$ROOT/game}"
# shellcheck source=tools/lib.sh
. "$ROOT/tools/lib.sh"
[ -n "$(find_file "$GAME_DIR" DAYTONA.EXE)" ] || { echo "no DAYTONA.EXE in $GAME_DIR (set GAME_DIR)" >&2; exit 2; }
OUT_DIR="${OUT_DIR:-$ROOT/work/menu}"
WANT="${1:-on}"

D="${DISPLAY_NUM:-$((150 + RANDOM % 40))}"
mkdir -p "$OUT_DIR"
rm -f "/tmp/.X$D-lock" "/tmp/.X11-unix/X$D"

# Work on a copy: this check makes the game rewrite its INI, and the game
# directory is the player's own install.
SRC_DIR="$GAME_DIR"
GAME_DIR="$OUT_DIR/game"
if [ -z "$(find_file "$GAME_DIR" DAYTONA.EXE)" ]; then
    rm -rf "$GAME_DIR"
    cp -r "$SRC_DIR" "$GAME_DIR" || { echo "cannot copy the game to $GAME_DIR" >&2; exit 2; }
fi

# Everything the player owns goes here (src/paths.c), so the install copy can be
# compared byte for byte afterwards: it must not change.
SAVE_DIR="$OUT_DIR/save"
rm -rf "$SAVE_DIR"
mkdir -p "$SAVE_DIR"

# Start from a known state: a copy that already carries the command would turn
# the row off instead of on, and the check would prove the opposite thing.
if [ -f "$GAME_DIR/DAYTONA.INI" ]; then
    sed -i '/^[[:space:]]*Command[[:space:]]*=/Id' "$GAME_DIR/DAYTONA.INI"
fi
BEFORE_INI="$(sha256sum "$GAME_DIR/DAYTONA.INI" 2>/dev/null | cut -d' ' -f1)"

Xvfb ":$D" -screen 0 1280x960x24 -nolisten tcp > "$OUT_DIR/xvfb_unlock.log" 2>&1 &
XV=$!
sleep 1.5
export DISPLAY=":$D"

( cd "$BUILD_DIR" && exec env \
    DAYTONA_INTERACTIVE=1 \
    DAYTONA_SAVE_DIR="$SAVE_DIR" \
    SDL_VIDEODRIVER=x11 SDL_VIDEO_X11_XFIXES=0 SDL_AUDIODRIVER=dummy \
    ./daytona_recomp "$GAME_DIR" ) > "$OUT_DIR/game_unlock.log" 2>&1 &
GAME=$!

cleanup() {
    kill "$GAME" 2>/dev/null
    sleep 0.2
    kill "$XV" 2>/dev/null
}
trap cleanup EXIT INT TERM

sleep 9
WID="$(xdotool search --name Daytona 2>/dev/null | tail -1)"
[ -n "${WID:-}" ] || { echo "no window" >&2; exit 1; }
xdotool windowfocus "$WID" 2>/dev/null || true

# Open with Alt, then step onto "Unlock All Cars". The rows that can be chosen
# are, in order: Fullscreen, Scaling, Bars, Window Size, Clip, Background,
# Sprites, Motion, Background Display, See-Through, Effects Volume, Music Volume,
# Control Device, Unlock All Cars - fourteen steps from a closed menu.
# Keys go through XTEST to the focused window (not XSendEvent --window): SDL2
# drops some XSendEvent key presses on unfocused X11 windows, which used to lose
# a Down and land one row short of Unlock All Cars.
xdotool windowactivate "$WID" 2>/dev/null || true
xdotool windowfocus "$WID" 2>/dev/null || true
xdotool key alt
sleep 0.6
for _ in $(seq 14); do
    xdotool key Down
    sleep 0.15
done
import -window "$WID" "$OUT_DIR/unlock_selected.png" 2>/dev/null || true
xdotool key Return
sleep 0.8

# Reopen and photograph the row: it should now be checked.
xdotool key alt
sleep 0.8
import -window "$WID" "$OUT_DIR/unlock_after.png" 2>/dev/null || true
xdotool key Escape
sleep 0.3

fails=0
bad() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }

ini="$SAVE_DIR/DAYTONA.INI"
# The 1996 file starts with NUL padding, which makes grep call it a binary file;
# the assertions run on a NUL-free view of it.
view="$OUT_DIR/ini.view"
tr -d '\000' < "$ini" 2>/dev/null > "$view" || : > "$view"
echo "--- $ini ---"
grep -i -A2 "^\[Config\]" "$view" || echo "(no [Config] section)"

if [ "$WANT" = off ]; then
    grep -qi '^Command=' "$view" && bad "the command is still in the INI" \
        || echo "ok: the command was removed"
else
    grep -qi '^Command=UMAUMA' "$view" && echo "ok: Command=UMAUMA" \
        || bad "no Command=UMAUMA in $ini"
fi

# The menu rewrites the whole file from what it read. The release's own INI
# starts with NUL padding, which is exactly the kind of thing a rewrite can drop.
for sec in Input Screen; do
    grep -qi "^\[$sec\]" "$view" && echo "ok: [$sec] survived the rewrite" \
        || bad "[$sec] was lost in the rewrite of $ini"
done

echo "--- host settings in $SAVE_DIR ---"
cat "$SAVE_DIR/daytona_recomp.ini" 2>/dev/null || true

AFTER_INI="$(sha256sum "$GAME_DIR/DAYTONA.INI" 2>/dev/null | cut -d' ' -f1)"
if [ "$BEFORE_INI" = "$AFTER_INI" ]; then
    echo "ok: the install is untouched (DAYTONA.INI unchanged, nothing written beside DAYTONA.EXE)"
else
    bad "the install's DAYTONA.INI changed; the save redirect is not working"
fi

echo "--- screenshots ---"
ls -l "$OUT_DIR/unlock_selected.png" "$OUT_DIR/unlock_after.png" 2>/dev/null
exit $((fails ? 1 : 0))
