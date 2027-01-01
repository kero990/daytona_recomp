#!/usr/bin/env bash
# Desktop self-check for src/input_bridge.c (no game files, no X server).
#
# Compiles the real bridge against small win32hle stubs and checks:
#   * [Input] key map is read through hle_ini_get_int()
#   * multiple sources are OR-merged, and VKs are committed only on edges
#   * releasing a synthetic VK does not clear a key held by the keyboard
#   * two actions bound to the same VK do not release each other
#
# Usage: tools/input_bridge_check.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Minimal win32hle surface so this check needs neither a pcrecomp checkout
# nor a lifted game tree. Only the four symbols input_bridge.c uses.
cat > "$TMP/win32hle.h" <<'C'
#ifndef DAYTONA_STUB_WIN32HLE_H
#define DAYTONA_STUB_WIN32HLE_H
#include <stdint.h>
extern void (*hle_screen_poll_hook)(void);
int  hle_ini_get_int(const char *file, const char *sec, const char *key, int def);
void hle_input_key_state(uint32_t vk, int down);
int  hle_input_phys_down(uint32_t vk);
#endif
C

cat > "$TMP/stub.c" <<'C'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include "win32hle.h"

void (*hle_screen_poll_hook)(void);

/* A stand-in for DAYTONA.INI [Input], override with DAYTONA_TEST_KEYS="LEFT=0x25,..." */
static const char *const k_names[10] = {
    "LEFT","RIGHT","UP","DOWN","ACCEL","BREAK","V1","V2","V3","V4"
};
static const int k_defs[10] = {0x25,0x27,0x26,0x28,0x58,0x5A,0x74,0x75,0x76,0x77};
static int kmap[10];
static void parse_keys(void) {
    const char *s = getenv("DAYTONA_TEST_KEYS");
    if (!s) return;
    char buf[1024];
    snprintf(buf, sizeof buf, "%s", s);
    for (char *p = strtok(buf, ","); p; p = strtok(NULL, ",")) {
        char name[32]; int vk;
        if (sscanf(p, "%31[^=]=%i", name, &vk) == 2)
            for (int i = 0; i < 10; i++)
                if (!strcmp(name, k_names[i])) kmap[i] = vk;
    }
}
int hle_ini_get_int(const char *file, const char *sec, const char *key, int def) {
    if (strcmp(file, "DAYTONA.INI") || strcmp(sec, "Input") || !key) return def;
    parse_keys();
    for (int i = 0; i < 10; i++)
        if (!strcmp(key, k_names[i])) return kmap[i] ? kmap[i] : k_defs[i];
    return def;
}

static uint8_t state[256], phys[256];
int calls;
struct { int vk, down; } trace[256];
void hle_input_key_state(uint32_t vk, int down) {
    vk &= 0xFF;
    state[vk] = down ? 0x80 : 0;
    if (calls < 256) { trace[calls].vk = (int)vk; trace[calls].down = down; }
    calls++;
}
int hle_input_phys_down(uint32_t vk) { return (phys[vk & 0xFF] & 0x80) != 0; }

void set_phys(int vk, int down) { phys[vk & 0xFF] = down ? 0x80 : 0; }
int vk_state(int vk) { return (state[vk & 0xFF] & 0x80) != 0; }
int log_vk(int i) { return trace[i].vk; }
int log_down(int i) { return trace[i].down; }
C

cat > "$TMP/test.c" <<'C'
#define _POSIX_C_SOURCE 200809L
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "win32hle.h"
#include "input_bridge.h"

void set_phys(int vk, int down);
int vk_state(int vk);
int log_vk(int i);
int log_down(int i);
extern int calls;

#define CHECK(cond, msg) do { if (!(cond)) { fprintf(stderr, "FAIL: %s\n", msg); exit(1); } } while (0)

int main(void) {
    daytona_input_bridge_init();
    CHECK(hle_screen_poll_hook == daytona_input_poll, "poll hook registered");
    CHECK(daytona_input_action_vk(DAYTONA_ACT_LEFT)  == 0x25, "LEFT from [Input]");
    CHECK(daytona_input_action_vk(DAYTONA_ACT_ACCEL) == 0x58, "ACCEL from [Input]");
    CHECK(daytona_input_action_vk(DAYTONA_ACT_BREAK) == 0x5A, "BREAK from [Input]");
    CHECK(daytona_input_action_vk(DAYTONA_ACT_ENTER) == 0x0D, "ENTER fixed to VK_RETURN");

    /* 0. the fixed ENTER action drives VK_RETURN and releases cleanly */
    calls = 0;
    daytona_input_set(DAYTONA_SRC_TOUCH, DAYTONA_ACT_ENTER, 1);
    daytona_input_poll();
    CHECK(calls == 1 && log_vk(0) == 0x0D && log_down(0) == 1 && vk_state(0x0D), "ENTER down");
    daytona_input_set(DAYTONA_SRC_TOUCH, DAYTONA_ACT_ENTER, 0);
    daytona_input_poll();
    CHECK(calls == 2 && log_vk(1) == 0x0D && log_down(1) == 0 && !vk_state(0x0D), "ENTER up");

    /* 1. one edge on press, one on release, nothing on steady frames */
    calls = 0;
    daytona_input_set(DAYTONA_SRC_GAMEPAD, DAYTONA_ACT_ACCEL, 1);
    daytona_input_poll();
    CHECK(calls == 1 && log_vk(0) == 0x58 && log_down(0) == 1, "edge on press");
    daytona_input_poll();
    CHECK(calls == 1, "no repeat while held");
    CHECK(vk_state(0x58), "ACCEL VK down");

    /* 2. multi-source OR merge */
    daytona_input_set(DAYTONA_SRC_TOUCH, DAYTONA_ACT_ACCEL, 1);
    daytona_input_set(DAYTONA_SRC_GAMEPAD, DAYTONA_ACT_ACCEL, 0);
    daytona_input_poll();
    CHECK(calls == 1 && vk_state(0x58), "touch keeps ACCEL down");
    daytona_input_clear(DAYTONA_SRC_TOUCH);
    daytona_input_poll();
    CHECK(calls == 2 && log_vk(1) == 0x58 && log_down(1) == 0, "release after all sources clear");
    CHECK(!vk_state(0x58), "ACCEL VK up");

    /* 3. physical keyboard held at the same time is never cleared */
    set_phys(0x58, 1);
    daytona_input_set(DAYTONA_SRC_SCRIPT, DAYTONA_ACT_ACCEL, 1);
    daytona_input_poll();
    daytona_input_set(DAYTONA_SRC_SCRIPT, DAYTONA_ACT_ACCEL, 0);
    daytona_input_poll();
    CHECK(vk_state(0x58), "physical key survives synthetic release");
    set_phys(0x58, 0);
    hle_input_key_state(0x58, 0);

    /* 4. two actions bound to the same VK */
    setenv("DAYTONA_TEST_KEYS", "LEFT=0x58,ACCEL=0x58", 1);
    daytona_input_bridge_init();
    daytona_input_set(DAYTONA_SRC_GAMEPAD, DAYTONA_ACT_LEFT, 1);
    daytona_input_set(DAYTONA_SRC_TOUCH, DAYTONA_ACT_ACCEL, 1);
    daytona_input_poll();
    CHECK(vk_state(0x58), "shared VK down");
    daytona_input_set(DAYTONA_SRC_GAMEPAD, DAYTONA_ACT_LEFT, 0);
    daytona_input_poll();
    CHECK(vk_state(0x58), "shared VK stays down while other action holds it");
    daytona_input_clear(DAYTONA_SRC_TOUCH);
    daytona_input_poll();
    CHECK(!vk_state(0x58), "shared VK released when no action holds it");

    /* 5. runtime rebind (menu Key Bindings) moves held sources to the new VK */
    unsetenv("DAYTONA_TEST_KEYS");
    daytona_input_bridge_init();
    daytona_input_set(DAYTONA_SRC_GAMEPAD, DAYTONA_ACT_ACCEL, 1);
    daytona_input_poll();
    CHECK(vk_state(0x58), "ACCEL held on original VK before rebind");
    daytona_input_set_action_vk(DAYTONA_ACT_ACCEL, 'C');
    CHECK(daytona_input_action_vk(DAYTONA_ACT_ACCEL) == 'C', "action VK updated");
    daytona_input_poll();
    CHECK(!vk_state(0x58) && vk_state('C'), "rebind releases old VK and drives new VK");
    daytona_input_set(DAYTONA_SRC_GAMEPAD, DAYTONA_ACT_ACCEL, 0);
    daytona_input_poll();
    CHECK(!vk_state('C'), "new VK released on action release");
    daytona_input_set_action_vk(-1, 1);
    daytona_input_set_action_vk(DAYTONA_ACT_ACCEL, 999);

    puts("input_bridge check: OK");
    return 0;
}
C

CC="${CC:-cc}"
"$CC" -std=c11 -Wall -Wextra -Werror \
    -I"$TMP" -I"$ROOT/src" \
    "$TMP/stub.c" "$ROOT/src/input_bridge.c" "$TMP/test.c" -o "$TMP/check"
"$TMP/check"

# ---- optional end-to-end check through the real win32hle INI/overlay ----
# shellcheck source=tools/lib.sh
. "$ROOT/tools/lib.sh"
GAME_DIR="${GAME_DIR:-$ROOT/game}"
BIN="${BUILD_DIR:-$ROOT/build}/daytona_recomp"
if [ -x "$BIN" ] && [ -n "$(find_file "$GAME_DIR" DAYTONA.EXE)" ] && command -v Xvfb >/dev/null 2>&1; then
    ITMP="$(mktemp -d)"
    trap 'rm -rf "$TMP" "$ITMP"' EXIT
    INI="$(find_file "$GAME_DIR" DAYTONA.INI)"
    [ -n "$INI" ] && cp "$INI" "$ITMP/DAYTONA.INI"
    # Overlay copy rebinds ACCEL to VK_A (65); the bridge must read 0x41,
    # not the game install's 0x58.
    python3 - "$ITMP/DAYTONA.INI" <<'PY'
import re, sys
p = sys.argv[1]
b = open(p, 'rb').read()
b = re.sub(rb'(?m)^ACCEL=\d+', b'ACCEL=65', b)
open(p, 'wb').write(b)
PY
    D=$((180 + RANDOM % 40))
    rm -f "/tmp/.X$D-lock" "/tmp/.X11-unix/X$D"
    Xvfb ":$D" -screen 0 1280x960x24 -nolisten tcp > "$ITMP/xvfb.log" 2>&1 &
    XV=$!
    sleep 1
    ( cd "$(dirname "$BIN")" && exec env DISPLAY=":$D" \
        DAYTONA_INTERACTIVE=1 DAYTONA_SAVE_DIR="$ITMP" \
        DAYTONA_INPUT_BRIDGE_DEBUG=1 \
        SDL_VIDEODRIVER=x11 SDL_VIDEO_X11_XFIXES=0 SDL_AUDIODRIVER=dummy \
        timeout 8 "./$(basename "$BIN")" "$GAME_DIR" ) > "$ITMP/log" 2>&1 || true
    kill "$XV" 2>/dev/null || true
    if ! grep -Fq '[input] ACCEL -> VK 0x41' "$ITMP/log"; then
        echo "FAIL: overlay [Input] key map not applied" >&2
        grep -F '[input]' "$ITMP/log" >&2 || tail -30 "$ITMP/log" >&2
        exit 1
    fi
    echo "input_bridge overlay check: OK"
else
    echo "input_bridge integration check skipped (no game files or Xvfb)"
fi
