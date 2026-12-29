#!/usr/bin/env bash
# End-to-end check of Key Bindings: open the menu, walk to Key Bindings ->
# Accelerate, press C in the prompt, and verify DAYTONA.INI in the player's save
# directory gains ACCEL=67 while the install copy stays byte-for-byte identical.
# Then cancel a Brake rebind with Esc (BREAK stays 90) and reset to defaults
# (ACCEL returns to 88).
#
# Needs Xvfb, xdotool and ImageMagick's import (the same desktop test tools as
# tools/menu_unlock_check.sh).
#
# Usage: tools/menu_keys_check.sh
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-$ROOT/build}"
GAME_DIR="${GAME_DIR:-$ROOT/game}"
# shellcheck source=tools/lib.sh
. "$ROOT/tools/lib.sh"
[ -n "$(find_file "$GAME_DIR" DAYTONA.EXE)" ] || { echo "no DAYTONA.EXE in $GAME_DIR (set GAME_DIR)" >&2; exit 2; }
OUT_DIR="${OUT_DIR:-$ROOT/work/keys}"

D="${DISPLAY_NUM:-$((230 + RANDOM % 50))}"
mkdir -p "$OUT_DIR"
rm -f "/tmp/.X$D-lock" "/tmp/.X11-unix/X$D"

# Work on a copy: DAYTONA.INI writes must land in SAVE_DIR's overlay, never here.
SRC_DIR="$GAME_DIR"
GAME_DIR="$OUT_DIR/game"
if [ -z "$(find_file "$GAME_DIR" DAYTONA.EXE)" ]; then
    rm -rf "$GAME_DIR"
    cp -r "$SRC_DIR" "$GAME_DIR" || { echo "cannot copy the game to $GAME_DIR" >&2; exit 2; }
fi

SAVE_DIR="$OUT_DIR/save"
rm -rf "$SAVE_DIR"
mkdir -p "$SAVE_DIR"

BEFORE_INI="$(sha256sum "$GAME_DIR/DAYTONA.INI" 2>/dev/null | cut -d' ' -f1)"

Xvfb ":$D" -screen 0 1280x960x24 -nolisten tcp > "$OUT_DIR/xvfb_keys.log" 2>&1 &
XV=$!
sleep 1.5
export DISPLAY=":$D"

( cd "$BUILD_DIR" && exec env \
    DAYTONA_INTERACTIVE=1 \
    DAYTONA_SAVE_DIR="$SAVE_DIR" \
    SDL_VIDEODRIVER=x11 SDL_VIDEO_X11_XFIXES=0 SDL_AUDIODRIVER=dummy \
    ./daytona_recomp "$GAME_DIR" ) > "$OUT_DIR/game_keys.log" 2>&1 &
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
xdotool windowactivate "$WID" 2>/dev/null || true
xdotool windowfocus "$WID" 2>/dev/null || true

# Steps from a freshly opened menu (selection starts on -1; separators skipped):
# 15 Downs -> Key Bindings; Right -> submenu (Left); 4 Downs -> Accelerate.
step_key() {
    for k in "$@"; do
        xdotool key "$k"
        sleep 0.15
    done
}

view_ini() {
    tr -d '\000' < "$SAVE_DIR/DAYTONA.INI" 2>/dev/null || true
}

ini_val() {
    view_ini | tr -d '\r' | awk -F= -v k="$1" 'tolower($1) == tolower(k) { v = $2 } END { gsub(/^[ \t]+|[ \t]+$/, "", v); print v }'
}

fails=0
bad() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }

# Highlight Key Bindings item $1 (0 = Left ... 4 = Accelerate, 5 = Brake,
# 10 = Reset to Defaults) starting from a freshly opened main menu where
# sel = -1 (separators are skipped by the menu). Does not press Enter.
# Right on Key Bindings opens its submenu with sel = 0 (Left); only $1 extra
# Downs are needed to highlight item $1.
select_key_item() {
    n=$1
    step_key Down Down Down Down Down Down Down Down Down Down Down Down Down Down Down Right
    while [ "$n" -gt 0 ]; do step_key Down; n=$((n - 1)); done
}

# Both a successful capture and an Esc cancel call hle_screen_menu() for the
# main menu, which resets it to depth 1 with sel = -1. Each case below starts
# from a known state (initial F10 from closed menu, or that rebuilt main menu),
# never from a guessed toggle count.

# 1. Bind Accelerate to C.
step_key F10
sleep 0.6
select_key_item 4
import -window "$WID" "$OUT_DIR/keys_accel_selected.png" 2>/dev/null || true
step_key Return
sleep 0.4
import -window "$WID" "$OUT_DIR/keys_prompt.png" 2>/dev/null || true
step_key c
sleep 0.8

[ "$(ini_val ACCEL)" = "67" ] && echo "ok: ACCEL=67 in overlay INI" \
    || bad "ACCEL is '$(ini_val ACCEL)' in overlay INI, expected 67"

# Photograph the rebuilt label ("Accelerate: C") on the reopened main menu.
select_key_item 4
import -window "$WID" "$OUT_DIR/keys_label_c.png" 2>/dev/null || true

# 2. Cancel a Brake rebind with Esc: Brake must stay Z (90).
# We are on Accelerate in the submenu: Left goes back to main menu (Key
# Bindings still highlighted), Right reopens the submenu at sel = 0 (Left),
# and 5 Downs reach Brake (index 5) with no wrap-around.
step_key Left
sleep 0.3
step_key Right
sleep 0.3
step_key Down Down Down Down Down Return
sleep 0.4
step_key Escape             # cancel prompt -> main menu rebuilt with sel = -1
sleep 0.5
{ [ -z "$(ini_val BREAK)" ] || [ "$(ini_val BREAK)" = "90" ]; } \
    && [ "$(ini_val ACCEL)" = "67" ] \
    && echo "ok: Esc cancel left BREAK untouched" \
    || bad "Esc cancel disturbed bindings: BREAK='$(ini_val BREAK)' ACCEL='$(ini_val ACCEL)'"

# 3. Reset to Defaults: ACCEL returns to 88 and BREAK to 90.
select_key_item 10
import -window "$WID" "$OUT_DIR/keys_reset_selected.png" 2>/dev/null || true
step_key Return
sleep 0.8
[ "$(ini_val ACCEL)" = "88" ] && echo "ok: Reset to Defaults restored ACCEL=88" \
    || bad "after reset ACCEL is '$(ini_val ACCEL)', expected 88"

step_key F10                # close main menu cleanly
sleep 0.3

AFTER_INI="$(sha256sum "$GAME_DIR/DAYTONA.INI" 2>/dev/null | cut -d' ' -f1)"
if [ "$BEFORE_INI" = "$AFTER_INI" ]; then
    echo "ok: install DAYTONA.INI untouched"
else
    bad "install DAYTONA.INI changed; the save redirect is not working"
fi

exit $((fails ? 1 : 0))
