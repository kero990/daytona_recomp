#!/usr/bin/env bash
# Desktop self-check for src/touch_pad.c + TouchPad.java's action-bit contract
# (no Android SDK needed).
#
# Usage: tools/touch_pad_check.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# The Java bit constants must match DAYTONA_ACT_* in src/input_bridge.h.
python3 - "$ROOT/src/input_bridge.h" "$ROOT/platform/android/app/src/main/java/com/daytona/recomp/TouchPad.java" <<'PY'
import re, sys
h = open(sys.argv[1]).read()
j = open(sys.argv[2]).read()
c_actions = re.search(r'enum\s*\{(.*?)DAYTONA_ACT_COUNT', h, re.S).group(1)
c_names = re.findall(r'DAYTONA_ACT_(\w+)', c_actions)
j_line = re.search(r'public static final int LEFT =.*?;', j, re.S).group(0)
j_names = re.findall(r'\b(LEFT|RIGHT|UP|DOWN|ACCEL|BREAK|V1|V2|V3|V4|ENTER)\s*=\s*1\s*<<\s*(\d+)', j_line)
assert [n for n, _ in j_names] == c_names, (j_names, c_names)
assert [int(b) for _, b in j_names] == list(range(len(c_names))), j_names

# Default layout: the four view buttons sit along the top edge, ENTER sits at
# bottom centre (a pad's Start spot), and the gear-shift buttons drive UP/DOWN
# (the game's gear-change keys) so manual-transmission cars can shift.
layout = re.search(r'defaultControls\(\)\s*\{.*?return new Control\[\]\s*\{(.*?)\};', j, re.S).group(1)
for name in ('v1', 'v2', 'v3', 'v4'):
    m = re.search(r'Control\.button\("%s",\s*"[^"]*",\s*V\d,\s*([0-9.]+)f,\s*([0-9.]+)f,\s*([0-9.]+)f\)' % name, layout)
    assert m and float(m.group(2)) <= 0.2, (name, m.group(0) if m else None)
m = re.search(r'Control\.button\("enter",\s*"ENTER",\s*ENTER,\s*([0-9.]+)f,\s*([0-9.]+)f,\s*([0-9.]+)f\)', layout)
assert m and float(m.group(2)) >= 0.8, m.group(0) if m else None
for bit in ('UP', 'DOWN'):
    assert re.search(r'Control\.button\("shift\w+",\s*"[^"]*",\s*%s,\s*[0-9.]+f,\s*[0-9.]+f,\s*[0-9.]+f\)' % bit, layout), bit
assert 'STEER_DPAD = 0, STEER_STICK = 1' in j, "steering mode constants"
print("touch_pad bits check: OK")
PY

cat > "$TMP/win32hle.h" <<'C'
#ifndef DAYTONA_STUB_WIN32HLE_H
#define DAYTONA_STUB_WIN32HLE_H
#include <stdint.h>
extern void (*hle_screen_poll_hook)(void);
extern int (*hle_screen_key_hook)(int sdl_scancode, int down);
int  hle_ini_get_int(const char *file, const char *sec, const char *key, int def);
void hle_input_key_state(uint32_t vk, int down);
int  hle_input_phys_down(uint32_t vk);
#endif
C

cat > "$TMP/test.c" <<'C'
#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include "win32hle.h"
#include "input_bridge.h"
#include "touch_pad.h"

void (*hle_screen_poll_hook)(void);
int (*hle_screen_key_hook)(int sdl_scancode, int down);
static int g_menu_down, g_menu_up;
static int test_key_hook(int sc, int down) {
    if (sc == 67) {
        if (down) g_menu_down++; else g_menu_up++;
    }
    return 0;
}
static const char *const k_names[10] = {
    "LEFT","RIGHT","UP","DOWN","ACCEL","BREAK","V1","V2","V3","V4"
};
static const int k_defs[10] = {0x25,0x27,0x26,0x28,0x58,0x5A,0x74,0x75,0x76,0x77};
int hle_ini_get_int(const char *file, const char *sec, const char *key, int def) {
    if (strcmp(file, "DAYTONA.INI") || strcmp(sec, "Input") || !key) return def;
    for (int i = 0; i < 10; i++) if (!strcmp(key, k_names[i])) return k_defs[i];
    return def;
}
static uint8_t g_state[256], g_phys[256];
void hle_input_key_state(uint32_t vk, int down) {
    vk &= 0xFF;
    g_state[vk] = down ? 0x80 : 0;
}
int hle_input_phys_down(uint32_t vk) { return (g_phys[vk & 0xFF] & 0x80) != 0; }

#define CHECK(cond, msg) do { if (!(cond)) { fprintf(stderr, "FAIL: %s\n", msg); exit(1); } } while (0)
#define DOWN(vk) ((g_state[(vk)] & 0x80) != 0)

int main(void) {
    daytona_input_bridge_init();
    hle_screen_key_hook = test_key_hook;
    daytona_touch_pad_init();
    daytona_touch_set_bits(0);
    daytona_input_poll();
    CHECK(!DOWN(0x25) && !DOWN(0x58), "idle");

    /* TouchPad.LEFT | TouchPad.ACCEL = (1<<0)|(1<<4) */
    daytona_touch_set_bits((1 << DAYTONA_ACT_LEFT) | (1 << DAYTONA_ACT_ACCEL));
    daytona_input_poll();
    CHECK(DOWN(0x25) && DOWN(0x58), "LEFT + ACCEL");
    CHECK(daytona_touch_get_bits() == ((1 << 0) | (1 << 4)), "get_bits");

    /* Release LEFT, keep ACCEL */
    daytona_touch_set_bits(1 << DAYTONA_ACT_ACCEL);
    daytona_input_poll();
    CHECK(!DOWN(0x25) && DOWN(0x58), "LEFT released, ACCEL held");

    /* Merge with gamepad source */
    daytona_input_set(DAYTONA_SRC_GAMEPAD, DAYTONA_ACT_RIGHT, 1);
    daytona_input_poll();
    CHECK(DOWN(0x27) && DOWN(0x58), "touch + gamepad OR merged");
    daytona_input_clear(DAYTONA_SRC_GAMEPAD);
    daytona_touch_set_bits(0);
    daytona_input_poll();
    CHECK(!DOWN(0x27) && !DOWN(0x58), "all released");

    /* Physical keyboard is not cleared by touch release */
    g_phys[0x58] = 0x80;
    daytona_touch_set_bits(1 << DAYTONA_ACT_ACCEL);
    daytona_input_poll();
    daytona_touch_set_bits(0);
    daytona_input_poll();
    CHECK(DOWN(0x58), "physical key survives touch release");

    /* ENTER button bit drives VK_RETURN (0x0D), the start-screen key. */
    daytona_touch_set_bits(1 << DAYTONA_ACT_ENTER);
    daytona_input_poll();
    CHECK(DOWN(0x0D), "ENTER = VK_RETURN");
    daytona_touch_set_bits(0);
    daytona_input_poll();
    CHECK(!DOWN(0x0D), "ENTER released");

    /* SHIFT+/- buttons drive UP/DOWN, the game's gear-change keys. */
    daytona_touch_set_bits((1 << DAYTONA_ACT_UP) | (1 << DAYTONA_ACT_DOWN));
    daytona_input_poll();
    CHECK(DOWN(0x26) && DOWN(0x28), "SHIFT+/- = UP/DOWN");
    daytona_touch_set_bits(0);
    daytona_input_poll();
    CHECK(!DOWN(0x26) && !DOWN(0x28), "shift keys released");

    /* MENU button queues an F10 tap delivered by the poller. */
    g_menu_down = g_menu_up = 0;
    daytona_touch_request_menu();
    daytona_input_poll();
    CHECK(g_menu_down == 1 && g_menu_up == 1, "MENU sends F10 down then up");

    /* Touch Controls mode API (desktop stub). */
    CHECK(daytona_touch_mode_query() == DAYTONA_TOUCH_AUTO, "desktop query defaults to auto");
    CHECK(daytona_touch_get_mode() == DAYTONA_TOUCH_AUTO, "default cached mode is auto");
    daytona_touch_set_mode(DAYTONA_TOUCH_OFF);
    CHECK(daytona_touch_get_mode() == DAYTONA_TOUCH_OFF, "mode off remembered");
    daytona_touch_set_mode(DAYTONA_TOUCH_ON);
    CHECK(daytona_touch_get_mode() == DAYTONA_TOUCH_ON, "mode on remembered");
    daytona_touch_set_mode(99);
    CHECK(daytona_touch_get_mode() == DAYTONA_TOUCH_AUTO, "invalid mode clamps to auto");
    daytona_touch_controller_used();
    daytona_touch_open_editor();

    /* Touch Steering shape API (desktop stub): D-Pad default, Joystick kept. */
    CHECK(daytona_touch_steer_query() == DAYTONA_TOUCH_STEER_DPAD, "steer query defaults to D-Pad");
    CHECK(daytona_touch_get_steer() == DAYTONA_TOUCH_STEER_DPAD, "default cached steer is D-Pad");
    daytona_touch_set_steer(DAYTONA_TOUCH_STEER_STICK);
    CHECK(daytona_touch_get_steer() == DAYTONA_TOUCH_STEER_STICK, "joystick steering remembered");
    daytona_touch_set_steer(99);
    CHECK(daytona_touch_get_steer() == DAYTONA_TOUCH_STEER_DPAD, "invalid steer clamps to D-Pad");

    puts("touch_pad check: OK");
    return 0;
}
C

CC="${CC:-cc}"
"$CC" -std=c11 -Wall -Wextra -Werror \
    -I"$TMP" -I"$ROOT/src" \
    "$TMP/test.c" "$ROOT/src/input_bridge.c" "$ROOT/src/touch_pad.c" -o "$TMP/check"
"$TMP/check"
