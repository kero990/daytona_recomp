#!/usr/bin/env bash
# Desktop self-check for src/gamepad.c (no physical controller, no X server).
#
# Compiles the real gamepad + input bridge against minimal SDL2/win32hle stubs
# and checks the default XInput layout, stick/trigger deadzones, menu hook,
# hotplug-free idle behaviour and DAYTONA_PADMAP overrides.
#
# Usage: tools/gamepad_check.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/SDL2"
cat > "$TMP/SDL2/SDL.h" <<'C'
#ifndef DAYTONA_STUB_SDL_H
#define DAYTONA_STUB_SDL_H
#include <stdint.h>
typedef int32_t SDL_JoystickID;
typedef struct SDL_GameController { int dummy; } SDL_GameController;
#define SDL_INIT_GAMECONTROLLER 0x00002000u
#define SDL_HINT_NO_SIGNAL_HANDLERS "SDL_NO_SIGNAL_HANDLERS"
int SDL_SetHint(const char *name, const char *value);
typedef enum {
    SDL_CONTROLLER_BUTTON_A, SDL_CONTROLLER_BUTTON_B, SDL_CONTROLLER_BUTTON_X,
    SDL_CONTROLLER_BUTTON_Y, SDL_CONTROLLER_BUTTON_LEFTSHOULDER,
    SDL_CONTROLLER_BUTTON_RIGHTSHOULDER, SDL_CONTROLLER_BUTTON_BACK,
    SDL_CONTROLLER_BUTTON_START, SDL_CONTROLLER_BUTTON_LEFTSTICK,
    SDL_CONTROLLER_BUTTON_RIGHTSTICK, SDL_CONTROLLER_BUTTON_DPAD_UP,
    SDL_CONTROLLER_BUTTON_DPAD_DOWN, SDL_CONTROLLER_BUTTON_DPAD_LEFT,
    SDL_CONTROLLER_BUTTON_DPAD_RIGHT, SDL_CONTROLLER_BUTTON_INVALID
} SDL_GameControllerButton;
typedef enum {
    SDL_CONTROLLER_AXIS_LEFTX, SDL_CONTROLLER_AXIS_LEFTY,
    SDL_CONTROLLER_AXIS_TRIGGERLEFT, SDL_CONTROLLER_AXIS_TRIGGERRIGHT
} SDL_GameControllerAxis;
int SDL_InitSubSystem(uint32_t flags);
const char *SDL_GetError(void);
int SDL_NumJoysticks(void);
int SDL_IsGameController(int index);
SDL_JoystickID SDL_JoystickGetDeviceInstanceID(int index);
SDL_GameController *SDL_GameControllerOpen(int index);
void SDL_GameControllerClose(SDL_GameController *c);
int SDL_GameControllerGetAttached(SDL_GameController *c);
SDL_JoystickID SDL_JoystickInstanceID(void *joystick);
void *SDL_GameControllerGetJoystick(SDL_GameController *c);
const char *SDL_GameControllerName(SDL_GameController *c);
int SDL_GameControllerGetButton(SDL_GameController *c, SDL_GameControllerButton b);
int16_t SDL_GameControllerGetAxis(SDL_GameController *c, SDL_GameControllerAxis a);
uint32_t SDL_GetTicks(void);
#endif
C

cat > "$TMP/win32hle.h" <<'C'
#ifndef DAYTONA_STUB_WIN32HLE_H
#define DAYTONA_STUB_WIN32HLE_H
#include <stdint.h>
extern void (*hle_screen_poll_hook)(void);
extern int (*hle_screen_key_hook)(int scancode, int down);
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
#include <SDL2/SDL.h>
#include "win32hle.h"
#include "input_bridge.h"
#include "gamepad.h"

void (*hle_screen_poll_hook)(void);
int (*hle_screen_key_hook)(int scancode, int down);

static const char *const k_names[10] = {
    "LEFT","RIGHT","UP","DOWN","ACCEL","BREAK","V1","V2","V3","V4"
};
static const int k_defs[10] = {0x25,0x27,0x26,0x28,0x58,0x5A,0x74,0x75,0x76,0x77};
int hle_ini_get_int(const char *file, const char *sec, const char *key, int def) {
    if (strcmp(file, "DAYTONA.INI") || strcmp(sec, "Input") || !key) return def;
    for (int i = 0; i < 10; i++) if (!strcmp(key, k_names[i])) return k_defs[i];
    return def;
}
static uint8_t g_state[256];
int g_calls;
int g_last_vk, g_last_down;
void hle_input_key_state(uint32_t vk, int down) {
    vk &= 0xFF;
    g_state[vk] = down ? 0x80 : 0;
    g_last_vk = (int)vk; g_last_down = down; g_calls++;
}
int hle_input_phys_down(uint32_t vk) { (void)vk; return 0; }

static int g_menu_calls, g_menu_sc, g_menu_down;
static int menu_hook(int sc, int down) { g_menu_calls++; g_menu_sc = sc; g_menu_down = down; return 0; }

/* ---- SDL stubs ---- */
#define MAX_B SDL_CONTROLLER_BUTTON_INVALID
#define MAX_A 16
typedef struct {
    int present, attached, buttons[MAX_B], axes[MAX_A];
} fake_pad_t;
static uint32_t g_ticks;
uint32_t SDL_GetTicks(void) { return g_ticks; }
static fake_pad_t g_pad;
static SDL_GameController g_handle;
int SDL_InitSubSystem(uint32_t f) { (void)f; return 0; }
int SDL_SetHint(const char *n, const char *v) { (void)n; (void)v; return 1; }
const char *SDL_GetError(void) { return "stub"; }
int SDL_NumJoysticks(void) { return g_pad.present ? 1 : 0; }
int SDL_IsGameController(int i) { return i == 0 && g_pad.present; }
SDL_JoystickID SDL_JoystickGetDeviceInstanceID(int i) { (void)i; return 1; }
SDL_GameController *SDL_GameControllerOpen(int i) { (void)i; return g_pad.present ? &g_handle : NULL; }
void SDL_GameControllerClose(SDL_GameController *c) { (void)c; }
int SDL_GameControllerGetAttached(SDL_GameController *c) { (void)c; return g_pad.attached; }
SDL_JoystickID SDL_JoystickInstanceID(void *j) { (void)j; return 1; }
void *SDL_GameControllerGetJoystick(SDL_GameController *c) { return c; }
const char *SDL_GameControllerName(SDL_GameController *c) { (void)c; return "stub pad"; }
int SDL_GameControllerGetButton(SDL_GameController *c, SDL_GameControllerButton b) {
    (void)c; return b < MAX_B ? g_pad.buttons[b] : 0;
}
int16_t SDL_GameControllerGetAxis(SDL_GameController *c, SDL_GameControllerAxis a) {
    (void)c; return a < MAX_A ? (int16_t)g_pad.axes[a] : 0;
}

#define CHECK(cond, msg) do { if (!(cond)) { fprintf(stderr, "FAIL: %s\n", msg); exit(1); } } while (0)
#define DOWN(vk) ((g_state[(vk)] & 0x80) != 0)

int main(void) {
    hle_screen_key_hook = menu_hook;
    daytona_input_bridge_init();
    daytona_gamepad_init();

    /* no controller present: nothing is injected (desktop behaviour unchanged) */
    daytona_input_poll();
    CHECK(g_calls == 0 && g_menu_calls == 0, "idle without a controller");

    /* hotplug: the pad opens on the 60-poll scan */
    g_pad.present = 1; g_pad.attached = 1;
    for (int i = 0; i < 60; i++) daytona_input_poll();

    /* A -> ACCEL (0x58) */
    g_pad.buttons[SDL_CONTROLLER_BUTTON_A] = 1;
    daytona_input_poll();
    CHECK(DOWN(0x58) && g_last_vk == 0x58 && g_last_down == 1, "A = ACCEL");
    g_pad.buttons[SDL_CONTROLLER_BUTTON_A] = 0;
    daytona_input_poll();
    CHECK(!DOWN(0x58), "A released");

    /* sticks: LEFT at -20000, dead zone at -1000 */
    g_pad.axes[SDL_CONTROLLER_AXIS_LEFTX] = -20000;
    daytona_input_poll();
    CHECK(DOWN(0x25), "left stick = LEFT");
    g_pad.axes[SDL_CONTROLLER_AXIS_LEFTX] = -1000;
    daytona_input_poll();
    CHECK(!DOWN(0x25), "stick dead zone");

    /* triggers: RT = 20000 -> ACCEL, LT = 13000 -> BREAK, LT = 8000 -> up */
    g_pad.axes[SDL_CONTROLLER_AXIS_TRIGGERRIGHT] = 20000;
    g_pad.axes[SDL_CONTROLLER_AXIS_TRIGGERLEFT] = 13000;
    daytona_input_poll();
    CHECK(DOWN(0x58) && DOWN(0x5A), "RT = ACCEL, LT = BREAK");
    g_pad.axes[SDL_CONTROLLER_AXIS_TRIGGERLEFT] = 8000;
    daytona_input_poll();
    CHECK(!DOWN(0x5A) && DOWN(0x58), "trigger dead zone");

    /* Start is Enter (VK 0x0D): the game's start screen needs it and no
     * [Input] binding covers it. A short tap must not open the menu. */
    g_menu_calls = 0;
    g_pad.buttons[SDL_CONTROLLER_BUTTON_START] = 1;
    daytona_input_poll();
    CHECK(DOWN(0x0D), "Start = ENTER");
    CHECK(g_menu_calls == 0, "short Start does not open the menu");
    g_pad.buttons[SDL_CONTROLLER_BUTTON_START] = 0;
    daytona_input_poll();
    CHECK(!DOWN(0x0D), "Start released");

    /* Back tap opens the menu once per press */
    g_pad.buttons[SDL_CONTROLLER_BUTTON_BACK] = 1;
    daytona_input_poll();
    CHECK(g_menu_calls == 2 && g_menu_sc == 67 && g_menu_down == 0, "Back = menu tap (F10 scancode 67)");
    daytona_input_poll();
    CHECK(g_menu_calls == 2, "menu does not repeat while Back held");
    g_pad.buttons[SDL_CONTROLLER_BUTTON_BACK] = 0;
    daytona_input_poll();

    /* Holding Start for 700 ms opens the menu once, Enter stays held */
    g_menu_calls = 0;
    g_ticks = 1000;
    g_pad.buttons[SDL_CONTROLLER_BUTTON_START] = 1;
    daytona_input_poll();
    CHECK(DOWN(0x0D) && g_menu_calls == 0, "Start press = ENTER, menu waits");
    g_ticks = 1701;
    daytona_input_poll();
    CHECK(g_menu_calls == 2 && g_menu_sc == 67 && g_menu_down == 0, "long Start = menu tap (F10 scancode 67)");
    g_ticks = 1800;
    daytona_input_poll();
    CHECK(g_menu_calls == 2, "menu does not repeat while Start held");
    g_pad.buttons[SDL_CONTROLLER_BUTTON_START] = 0;
    daytona_input_poll();
    CHECK(!DOWN(0x0D), "long Start released");

    /* hot-unplug releases actions */
    g_pad.attached = 0;
    daytona_input_poll();
    CHECK(!DOWN(0x58), "unplug releases actions");

    /* DAYTONA_PADMAP: A -> LEFT, B -> RIGHT */
    g_pad.attached = 1;
    setenv("DAYTONA_PADMAP", "LEFT,RIGHT,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-", 1);
    daytona_gamepad_init();
    g_pad.buttons[SDL_CONTROLLER_BUTTON_A] = 1;
    daytona_input_poll();
    CHECK(DOWN(0x25) && !DOWN(0x58), "PADMAP override A = LEFT");

    puts("gamepad check: OK");
    return 0;
}
C

CC="${CC:-cc}"
"$CC" -std=c11 -Wall -Wextra -Werror \
    -I"$TMP" -I"$ROOT/src" \
    "$TMP/test.c" "$ROOT/src/input_bridge.c" "$ROOT/src/gamepad.c" \
    "$ROOT/src/touch_pad.c" -o "$TMP/check"
"$TMP/check"
