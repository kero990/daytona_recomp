/*
 * gamepad.c - SDL GameController as the keyboard the game reads.
 *
 * Modelled on re3-recomp's runtime/host/re3_pad.c (same pcrecomp/win32hle
 * ecosystem): poll SDL_GameController state at each pump, hotplug every 60
 * polls, threshold sticks/triggers, and OR the resulting actions into the
 * input bridge. The bridge translates them into the virtual keys from
 * DAYTONA.INI [Input], so the game's own key bindings and GetAsyncKeyState
 * path are untouched.
 *
 * Default XInput-style layout (DAYTONA_PADMAP overrides it):
 *   left stick / d-pad   LEFT RIGHT UP DOWN
 *   A / RT               ACCEL
 *   B / LT               BREAK
 *   X, Y, LB, RB         V1, V2, V3, V4
 *   Start / Back         open the host menu (SC_F10)
 *
 * DAYTONA_PADMAP is a comma list of 20 action names (or "-" for unbound) in
 * the order of the P_* enum below. DAYTONA_PADTRACE logs every pressed action.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <SDL2/SDL.h>

#include "win32hle.h"
#include "input_bridge.h"
#include "gamepad.h"
#include "touch_pad.h"

/* Matches game_menu.c's SC_F10 (SDL_SCANCODE_F10 = USB HID usage 0x43) */
#define PAD_MENU_SCANCODE 67
#define MAX_PADS 4
#define STICK_DEAD 16000
#define TRIGGER_DEAD 12000

enum {
    P_A, P_B, P_X, P_Y, P_LB, P_RB, P_BACK, P_START, P_LS, P_RS,
    P_L2, P_R2, P_DUP, P_DDOWN, P_DLEFT, P_DRIGHT,
    P_LX_NEG, P_LX_POS, P_LY_NEG, P_LY_POS,
    P_N
};

/* P_START is Enter (the game's start/confirm key, not one of the ten [Input]
 * bindings). A long press of Start, or a tap of Back, opens the host menu. */
#define START_MENU_MS 700u

static const char *const k_action_names[DAYTONA_ACT_COUNT] = {
    "LEFT", "RIGHT", "UP", "DOWN", "ACCEL", "BREAK", "V1", "V2", "V3", "V4", "ENTER"
};

static const SDL_GameControllerButton k_btn[P_N] = {
    SDL_CONTROLLER_BUTTON_A, SDL_CONTROLLER_BUTTON_B,
    SDL_CONTROLLER_BUTTON_X, SDL_CONTROLLER_BUTTON_Y,
    SDL_CONTROLLER_BUTTON_LEFTSHOULDER, SDL_CONTROLLER_BUTTON_RIGHTSHOULDER,
    SDL_CONTROLLER_BUTTON_BACK, SDL_CONTROLLER_BUTTON_START,
    SDL_CONTROLLER_BUTTON_LEFTSTICK, SDL_CONTROLLER_BUTTON_RIGHTSTICK,
    SDL_CONTROLLER_BUTTON_INVALID, SDL_CONTROLLER_BUTTON_INVALID,
    SDL_CONTROLLER_BUTTON_DPAD_UP, SDL_CONTROLLER_BUTTON_DPAD_DOWN,
    SDL_CONTROLLER_BUTTON_DPAD_LEFT, SDL_CONTROLLER_BUTTON_DPAD_RIGHT,
    SDL_CONTROLLER_BUTTON_INVALID, SDL_CONTROLLER_BUTTON_INVALID,
    SDL_CONTROLLER_BUTTON_INVALID, SDL_CONTROLLER_BUTTON_INVALID,
};

/* -1 = not bound to a driving action (menu buttons are handled separately). */
static int g_map[P_N] = {
    [P_A] = DAYTONA_ACT_ACCEL, [P_B] = DAYTONA_ACT_BREAK,
    [P_X] = DAYTONA_ACT_V1,    [P_Y] = DAYTONA_ACT_V2,
    [P_LB] = DAYTONA_ACT_V3,   [P_RB] = DAYTONA_ACT_V4,
    [P_L2] = DAYTONA_ACT_BREAK, [P_R2] = DAYTONA_ACT_ACCEL,
    [P_DUP] = DAYTONA_ACT_UP,   [P_DDOWN] = DAYTONA_ACT_DOWN,
    [P_DLEFT] = DAYTONA_ACT_LEFT, [P_DRIGHT] = DAYTONA_ACT_RIGHT,
    [P_LX_NEG] = DAYTONA_ACT_LEFT, [P_LX_POS] = DAYTONA_ACT_RIGHT,
    [P_LY_NEG] = DAYTONA_ACT_UP,   [P_LY_POS] = DAYTONA_ACT_DOWN,
};

static SDL_GameController *g_pads[MAX_PADS];
static unsigned g_polls;
static int g_trace;
static int g_menu_was;
static int g_pad_active;
static uint16_t g_prev_actions;
static int g_start_down, g_start_menu_fired;
static uint32_t g_start_since;

static void open_pads(void) {
    for (int i = 0; i < SDL_NumJoysticks(); i++) {
        if (!SDL_IsGameController(i)) continue;
        SDL_JoystickID id = SDL_JoystickGetDeviceInstanceID(i);
        int have = 0, slot = -1;
        for (int j = 0; j < MAX_PADS; j++) {
            if (g_pads[j] && SDL_JoystickInstanceID(SDL_GameControllerGetJoystick(g_pads[j])) == id)
                have = 1;
            if (g_pads[j] && !SDL_GameControllerGetAttached(g_pads[j])) {
                SDL_GameControllerClose(g_pads[j]);
                g_pads[j] = NULL;
            }
            if (!g_pads[j] && slot < 0) slot = j;
        }
        if (have || slot < 0) continue;
        g_pads[slot] = SDL_GameControllerOpen(i);
        if (g_pads[slot] && g_trace)
            fprintf(stderr, "[pad] opened %s\n", SDL_GameControllerName(g_pads[slot]));
    }
}

static void load_map(void) {
    const char *m = getenv("DAYTONA_PADMAP");
    if (!m || !*m) return;
    char buf[1024];
    snprintf(buf, sizeof buf, "%s", m);
    int p = 0;
    for (char *t = strtok(buf, ","); t && p < P_N; t = strtok(NULL, ","), p++) {
        if (!strcmp(t, "-") || !strcmp(t, "none") || !*t) { g_map[p] = -1; continue; }
        int found = -2;
        for (int a = 0; a < DAYTONA_ACT_COUNT; a++)
            if (!strcmp(t, k_action_names[a])) found = a;
        if (found != -2) g_map[p] = found;
    }
}

static void pad_poll(void) {
    if ((g_polls++ % 60) == 0) open_pads();
    uint16_t actions = 0;
    int back = 0, start = 0;

    for (int j = 0; j < MAX_PADS; j++) {
        SDL_GameController *c = g_pads[j];
        if (!c || !SDL_GameControllerGetAttached(c)) continue;
        int held[P_N] = { 0 };
        for (int b = 0; b < P_N; b++)
            if (k_btn[b] != SDL_CONTROLLER_BUTTON_INVALID)
                held[b] = SDL_GameControllerGetButton(c, k_btn[b]);
        held[P_L2] = SDL_GameControllerGetAxis(c, SDL_CONTROLLER_AXIS_TRIGGERLEFT) > TRIGGER_DEAD;
        held[P_R2] = SDL_GameControllerGetAxis(c, SDL_CONTROLLER_AXIS_TRIGGERRIGHT) > TRIGGER_DEAD;
        int x = SDL_GameControllerGetAxis(c, SDL_CONTROLLER_AXIS_LEFTX);
        int y = SDL_GameControllerGetAxis(c, SDL_CONTROLLER_AXIS_LEFTY);
        held[P_LX_NEG] |= x < -STICK_DEAD;
        held[P_LX_POS] |= x >  STICK_DEAD;
        held[P_LY_NEG] |= y < -STICK_DEAD;
        held[P_LY_POS] |= y >  STICK_DEAD;

        for (int b = 0; b < P_N; b++)
            if (held[b] && g_map[b] >= 0) actions |= (uint16_t)(1u << g_map[b]);
        if (held[P_START]) start = 1;
        if (held[P_BACK]) back = 1;
    }
    if (start)
        actions |= (uint16_t)(1u << DAYTONA_ACT_ENTER);

    uint32_t now = SDL_GetTicks();
    int start_menu = 0;
    if (start) {
        if (!g_start_down) {
            g_start_down = 1;
            g_start_since = now;
            g_start_menu_fired = 0;
        } else if (!g_start_menu_fired && now - g_start_since >= START_MENU_MS) {
            g_start_menu_fired = 1;
            start_menu = 1;
        }
    } else {
        g_start_down = 0;
        g_start_menu_fired = 0;
    }
    int menu = back || start_menu;

    for (int a = 0; a < DAYTONA_ACT_COUNT; a++) {
        int down = (actions & (1u << a)) != 0;
        daytona_input_set(DAYTONA_SRC_GAMEPAD, a, down);
        if (g_trace && down && !(g_prev_actions & (1u << a)))
            fprintf(stderr, "[pad] %s\n", k_action_names[a]);
    }
    g_prev_actions = actions;

    /* Tell the on-screen controls a controller is in use, so AUTO mode can
     * get out of the way (a touch brings them back on Android/iOS). */
    {
        int active = actions != 0 || menu != 0;
        if (active && !g_pad_active)
            daytona_touch_controller_used();
        g_pad_active = active;
    }

    /* Back tap, or Start held past START_MENU_MS, opens the same host menu as F10. */
    if (menu && !g_menu_was && hle_screen_key_hook) {
        hle_screen_key_hook(PAD_MENU_SCANCODE, 1);
        hle_screen_key_hook(PAD_MENU_SCANCODE, 0);
    }
    g_menu_was = menu;
}

void daytona_gamepad_init(void) {
    g_trace = getenv("DAYTONA_PADTRACE") != NULL;
    load_map();
    /* win32hle's screen/dsound/present set this before SDL_InitSubSystem too:
     * SIGTERM must end the process rather than become an SDL_QUIT event that a
     * headless boot has no event loop to consume. */
    SDL_SetHint(SDL_HINT_NO_SIGNAL_HANDLERS, "1");
#if defined(__linux__) && !defined(__ANDROID__) && defined(SDL_HINT_JOYSTICK_DISABLE_UDEV)
    /* Same as hle_screen_open: without a running udev daemon, SDL's udev
     * backend re-dlopens libudev and opens a netlink monitor on every pump.
     * Keep the non-udev evdev backend (gamepads still work). */
    SDL_SetHint(SDL_HINT_JOYSTICK_DISABLE_UDEV, "1");
#endif
    if (SDL_InitSubSystem(SDL_INIT_GAMECONTROLLER) != 0) {
        fprintf(stderr, "[pad] SDL: %s\n", SDL_GetError());
        return;
    }
    open_pads();
    daytona_input_register_poll(pad_poll);
    fprintf(stderr, "[pad] %d joystick(s)\n", SDL_NumJoysticks());
}
