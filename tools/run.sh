#!/usr/bin/env bash
# Build the port if needed and run it in an ordinary window.
#
# Usage:
#   tools/run.sh [game-directory]      run (blocks until the game exits)
#   tools/run.sh --build-only          just build
#
# The game directory defaults to $DAYTONA_GAME_DIR, then to ./game. It must hold
# DAYTONA.EXE and RES_USA.DLL from the original Windows release; this project
# does not ship them.
#
# Override: PCRECOMP, GAME_DIR, BUILD_DIR, JOBS, SKIP_BUILD, SDL_AUDIODRIVER.
# For a headless machine with no display, use tools/run_rc.sh instead: it puts
# the game on a virtual display and serves it to a browser.

set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PCRECOMP="${PCRECOMP:-}"
BUILD_DIR="${BUILD_DIR:-$ROOT/build}"
JOBS="${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}"

build_only=0
if [ "${1:-}" = "--build-only" ]; then
    build_only=1
    shift
fi

GAME_DIR="${1:-${DAYTONA_GAME_DIR:-${GAME_DIR:-$ROOT/game}}}"

# shellcheck source=tools/lib.sh
. "$ROOT/tools/lib.sh"

if [ -z "$(find_file "$GAME_DIR" DAYTONA.EXE)" ]; then
    echo "run: no DAYTONA.EXE in $GAME_DIR" >&2
    echo "     put your own copy of the game there (see game/README.md), or pass the" >&2
    echo "     directory as the first argument, or set DAYTONA_GAME_DIR." >&2
    exit 2
fi

# The recompiled C is generated from the game, so a fresh clone has to lift it
# once before anything can be compiled.
if [ ! -f "$ROOT/src/recomp/gen/recomp_funcs.h" ]; then
    echo "run: no lifted code in src/recomp/gen; verifying and lifting (once)"
    setup_args=(--game-dir "$GAME_DIR")
    [ -n "${PCRECOMP:-}" ] && setup_args+=(--pcrecomp "$PCRECOMP")
    python3 "$ROOT/tools/setup.py" "${setup_args[@]}" || {
        echo "run: setup failed; see the messages above" >&2
        exit 13
    }
fi

if [ "${SKIP_BUILD:-0}" != "1" ]; then
    mkdir -p "$BUILD_DIR"
    cmake -S "$ROOT" -B "$BUILD_DIR" \
        -DPCRECOMP="$PCRECOMP" \
        -DDAYTONA_ORIGINAL_DIR="$GAME_DIR" > "$BUILD_DIR/cmake.log" 2>&1 || {
        echo "configure failed:" >&2
        tail -30 "$BUILD_DIR/cmake.log" >&2
        exit 10
    }
    cmake --build "$BUILD_DIR" --parallel "$JOBS" || exit 11
fi

[ "$build_only" = 1 ] && exit 0

cd "$BUILD_DIR" || exit 1
# The binary itself defaults to headless (so scripted tests need no display);
# the ordinary launchers open the SDL window unless headless is requested.
if [ "${DAYTONA_HEADLESS:-0}" != "1" ]; then
    export DAYTONA_INTERACTIVE=1
fi
exec ./daytona_recomp "$GAME_DIR"
