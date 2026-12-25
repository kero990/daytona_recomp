#!/usr/bin/env bash
# Interactive browser session for the Daytona USA recompilation.
#
# Starts a private Xvfb, runs the Linux rebuild with a real SDL window, and
# serves that display to a browser through tools/rc_server.py. Keys travel from
# the page over a socket into the game's own input path, because XTEST (and
# therefore VNC/xdotool) cannot drive this port -- see src/remote_input.c.
#
# Usage:
#   tools/run_rc.sh          start (blocks until the game exits)
#   tools/run_rc.sh stop     stop everything
#
# Override: PCRECOMP, GAME_DIR, BUILD_DIR, RUN_DIR, DISPLAY_NUM, WEB_PORT,
#           INPUT_PORT, JOBS, SKIP_BUILD, SDL_AUDIODRIVER.

set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PCRECOMP="${PCRECOMP:-}"
GAME_DIR="${GAME_DIR:-$ROOT/game}"
BUILD_DIR="${BUILD_DIR:-$ROOT/build}"
RUN_DIR="${RUN_DIR:-$ROOT/work/rc}"
DISPLAY_NUM="${DISPLAY_NUM:-97}"
WEB_PORT="${WEB_PORT:-8080}"
INPUT_PORT="${INPUT_PORT:-7080}"
JOBS="${JOBS:-2}"
AUDIO_DRIVER="${SDL_AUDIODRIVER:-dummy}"
LOG="$RUN_DIR/game.log"

mkdir -p "$RUN_DIR"

stop_pidfile() {
    f="$RUN_DIR/$1.pid"
    [ -f "$f" ] || return 0
    p="$(cat "$f" 2>/dev/null || true)"
    if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then
        kill "$p" 2>/dev/null || true
    fi
    rm -f "$f"
}

if [ "${1:-}" = "stop" ]; then
    stop_pidfile web
    stop_pidfile game
    stop_pidfile xvfb
    echo "rc session stopped"
    exit 0
fi

while [ -e "/tmp/.X11-unix/X$DISPLAY_NUM" ] || [ -e "/tmp/.X$DISPLAY_NUM-lock" ]; do
    DISPLAY_NUM=$((DISPLAY_NUM + 1))
done

if [ "${SKIP_BUILD:-0}" != "1" ]; then
    cmake -S "$ROOT" -B "$BUILD_DIR" \
        -DPCRECOMP="$PCRECOMP" \
        -DDAYTONA_ORIGINAL_DIR="$GAME_DIR" \
        -DDAYTONA_BASED_MEMORY=OFF > "$RUN_DIR/cmake.log" 2>&1 || {
        echo "cmake configure failed; tail of $RUN_DIR/cmake.log:" >&2
        tail -30 "$RUN_DIR/cmake.log" >&2
        exit 10
    }
    cmake --build "$BUILD_DIR" --parallel "$JOBS" > "$RUN_DIR/build.log" 2>&1 || {
        echo "build failed; tail of $RUN_DIR/build.log:" >&2
        tail -40 "$RUN_DIR/build.log" >&2
        exit 11
    }
fi

cleanup() {
    trap - EXIT INT TERM
    stop_pidfile web
    if [ -n "${game_pid:-}" ] && kill -0 "$game_pid" 2>/dev/null; then
        kill "$game_pid" 2>/dev/null || true
        wait "$game_pid" 2>/dev/null || true
    fi
    stop_pidfile xvfb
}
trap cleanup EXIT INT TERM

# win32hle opens a fixed 1280x960 window, so the screen must be that size for
# the window to land at 0,0 and cover the root exactly; rc_server.py scales the
# grab back down to the game's native 640x480.
Xvfb ":$DISPLAY_NUM" -screen 0 1280x960x24 -nolisten tcp \
    > "$RUN_DIR/xvfb.log" 2>&1 &
echo $! > "$RUN_DIR/xvfb.pid"
export DISPLAY=":$DISPLAY_NUM"

ok=0
i=0
while [ "$i" -lt 60 ]; do
    if xdpyinfo >/dev/null 2>&1; then ok=1; break; fi
    i=$((i + 1))
    sleep 0.1
done
if [ "$ok" -ne 1 ]; then
    echo "Xvfb did not come up:" >&2
    tail -20 "$RUN_DIR/xvfb.log" >&2
    exit 12
fi

: > "$LOG"
(
    cd "$BUILD_DIR" || exit 13
    unset DAYTONA_CAPTURE_DIR
    exec env \
        DAYTONA_INTERACTIVE=1 \
        DAYTONA_INPUT_PORT="$INPUT_PORT" \
        DAYTONA_INPUT_SCRIPT= \
        SDL_VIDEODRIVER=x11 \
        SDL_VIDEO_X11_XFIXES=0 \
        SDL_AUDIODRIVER="$AUDIO_DRIVER" \
        ./daytona_recomp "$GAME_DIR"
) >> "$LOG" 2>&1 &
game_pid=$!
echo "$game_pid" > "$RUN_DIR/game.pid"

python3 "$ROOT/tools/rc_server.py" \
    --display ":$DISPLAY_NUM" --web-port "$WEB_PORT" --input-port "$INPUT_PORT" \
    > "$RUN_DIR/web.log" 2>&1 &
echo $! > "$RUN_DIR/web.pid"

# win32hle asks SDL for a 1280x960 window; grabbing that and scaling it down
# costs more than it is worth. Shrinking the window to the game's native size
# cuts the pixels grabbed per frame to a quarter, which is what took the stream
# from ~9 fps to a comfortable rate.
(
    export DISPLAY=":$DISPLAY_NUM"
    i=0
    while [ "$i" -lt 120 ]; do
        wid="$(xdotool search --onlyvisible --pid "$game_pid" 2>/dev/null | tail -1 || true)"
        if [ -n "$wid" ]; then
            xdotool windowmove --sync "$wid" 0 0 2>/dev/null || true
            xdotool windowsize --sync "$wid" 640 480 2>/dev/null || true
            echo "$wid" > "$RUN_DIR/window.id"
            break
        fi
        i=$((i + 1))
        sleep 0.1
    done
) &

ok=0
i=0
while [ "$i" -lt 100 ]; do
    if curl -fsS "http://127.0.0.1:$WEB_PORT/health" >/dev/null 2>&1; then ok=1; break; fi
    i=$((i + 1))
    sleep 0.1
done
if [ "$ok" -ne 1 ]; then
    echo "web server did not answer:" >&2
    tail -20 "$RUN_DIR/web.log" >&2
    exit 14
fi

echo "=== Daytona USA interactive session ready ==="
echo "open: http://127.0.0.1:$WEB_PORT/"
echo "display: :$DISPLAY_NUM   game pid: $game_pid"
echo "keys: X = accelerate, Z = brake/reverse, arrows = steer, Enter = start,"
echo "      F5-F8 = camera, Esc = back. Click the picture first."
echo "stop: $ROOT/tools/run_rc.sh stop"
echo "=== waiting for the game to exit ==="

wait "$game_pid" 2>/dev/null || true
