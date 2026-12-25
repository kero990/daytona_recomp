#!/usr/bin/env bash
# All desktop input checks in one command (CI-friendly, no real hardware).
#
#   tools/input_check.sh
#
# Runs:
#   * input_bridge_check.sh   [Input] key map, multi-source OR merge, overlay
#   * gamepad_check.sh        SDL GameController mapping, deadzones, menu hook
#   * touch_pad_check.sh      TouchPad.java bit contract + nativeHold -> VK
#   * paths_check.sh          case-insensitive paths and save overlay
#   * menu_unlock_check.sh    Alt menu + Unlock All Cars (only when a game dir is present)
#
# Override: GAME_DIR, BUILD_DIR, CC.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export GAME_DIR="${GAME_DIR:-$ROOT/game}"
export BUILD_DIR="${BUILD_DIR:-$ROOT/build}"

echo "== input bridge =="
"$ROOT/tools/input_bridge_check.sh"
echo "== gamepad =="
"$ROOT/tools/gamepad_check.sh"
echo "== touch pad =="
"$ROOT/tools/touch_pad_check.sh"
echo "== paths =="
"$ROOT/tools/paths_check.sh" "$GAME_DIR"

# shellcheck source=tools/lib.sh
. "$ROOT/tools/lib.sh"
if [ -n "$(find_file "$GAME_DIR" DAYTONA.EXE)" ] && [ -x "$BUILD_DIR/daytona_recomp" ]; then
    echo "== menu and unlock =="
    "$ROOT/tools/menu_unlock_check.sh" on
else
    echo "== menu and unlock skipped (no game files or build) =="
fi

echo "input_check: OK"
