/*
 * input_bridge.c - one "action -> VK" convergence layer for every input source.
 *
 * The Windows game reads its key bindings from DAYTONA.INI [Input] with
 * GetAsyncKeyState, and its joystick shim reports JOYERR_UNPLUGGED. So a game
 * controller or an on-screen button can drive the car by holding the same
 * virtual key the player bound to LEFT/RIGHT/ACCEL/... in the INI.
 *
 * Sources (gamepad, touch, script) set action bits independently; at each pump
 * the bridge ORs them together and drives hle_input_key_state() only on state
 * edges. A key that the physical keyboard holds is never cleared by the bridge
 * (hle_input_phys_down), so keyboard and controller can be used together.
 *
 * Nothing here touches the generated guest tree: it only uses win32hle's
 * public host API.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "win32hle.h"
#include "input_bridge.h"

/* key == NULL: fixed VK, never read from DAYTONA.INI (ENTER is not one of the
 * game's ten [Input] bindings; its menus poll VK_RETURN directly). */
static const struct { const char *key; int def_vk; } k_actions[DAYTONA_ACT_COUNT] = {
    { "LEFT",  0x25 }, { "RIGHT", 0x27 }, { "UP",   0x26 }, { "DOWN", 0x28 },
    { "ACCEL", 0x58 }, { "BREAK", 0x5A },
    { "V1",    0x74 }, { "V2",    0x75 }, { "V3",   0x76 }, { "V4",   0x77 },
    { NULL,    0x0D }, /* ENTER */
};

#define MAX_POLLERS 4
static void (*g_pollers[MAX_POLLERS])(void);
static int g_n_pollers;

static int g_vk[DAYTONA_ACT_COUNT];
static uint16_t g_src[DAYTONA_SRC_COUNT];
static uint8_t g_vk_want[256], g_vk_committed[256];
static int g_debug;

int daytona_input_register_poll(void (*fn)(void)) {
    if (!fn || g_n_pollers >= MAX_POLLERS) return 0;
    for (int i = 0; i < g_n_pollers; i++)
        if (g_pollers[i] == fn) return 1;
    g_pollers[g_n_pollers++] = fn;
    return 1;
}

void daytona_input_bridge_init(void) {
    const char *ini = getenv("DAYTONA_INPUT_INI");
    if (!ini || !*ini) ini = "DAYTONA.INI";
    g_debug = getenv("DAYTONA_INPUT_BRIDGE_DEBUG") != NULL;
    for (int a = 0; a < DAYTONA_ACT_COUNT; a++) {
        int def = k_actions[a].def_vk;
        int vk = k_actions[a].key
            ? hle_ini_get_int(ini, "Input", k_actions[a].key, def)
            : def;
        g_vk[a] = (vk > 0 && vk < 256) ? vk : 0;
        if (g_debug)
            fprintf(stderr, "[input] %-5s -> VK 0x%02X\n",
                    k_actions[a].key ? k_actions[a].key : "ENTER", g_vk[a]);
    }
    memset(g_src, 0, sizeof g_src);
    memset(g_vk_committed, 0, sizeof g_vk_committed);
    hle_screen_poll_hook = daytona_input_poll;
}

int daytona_input_action_vk(int action) {
    return (action >= 0 && action < DAYTONA_ACT_COUNT) ? g_vk[action] : 0;
}

void daytona_input_set_action_vk(int action, int vk) {
    if (action < 0 || action >= DAYTONA_ACT_COUNT) return;
    g_vk[action] = (vk > 0 && vk < 256) ? vk : 0;
}

void daytona_input_set(int source, int action, int down) {
    if (source < 0 || source >= DAYTONA_SRC_COUNT || action < 0 || action >= DAYTONA_ACT_COUNT) return;
    uint16_t bit = (uint16_t)(1u << action);
    if (down) g_src[source] |= bit;
    else g_src[source] &= (uint16_t)~bit;
}

void daytona_input_clear(int source) {
    if (source >= 0 && source < DAYTONA_SRC_COUNT) g_src[source] = 0;
}

int daytona_input_action_down(int action) {
    if (action < 0 || action >= DAYTONA_ACT_COUNT) return 0;
    uint16_t bit = (uint16_t)(1u << action);
    for (int s = 0; s < DAYTONA_SRC_COUNT; s++)
        if (g_src[s] & bit) return 1;
    return 0;
}

void daytona_input_poll(void) {
    for (int i = 0; i < g_n_pollers; i++) g_pollers[i]();
    memset(g_vk_want, 0, sizeof g_vk_want);
    for (int a = 0; a < DAYTONA_ACT_COUNT; a++) {
        if (!daytona_input_action_down(a)) continue;
        int vk = g_vk[a];
        if (vk > 0 && vk < 256) g_vk_want[vk] = 1;
    }
    for (int vk = 1; vk < 256; vk++) {
        if (g_vk_want[vk] && !g_vk_committed[vk]) {
            hle_input_key_state((uint32_t)vk, 1);
            g_vk_committed[vk] = 1;
        } else if (!g_vk_want[vk] && g_vk_committed[vk]) {
            g_vk_committed[vk] = 0;
            /* A physical key pressed at the same time stays down. */
            if (!hle_input_phys_down((uint32_t)vk)) hle_input_key_state((uint32_t)vk, 0);
        }
    }
}
