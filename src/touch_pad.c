/*
 * touch_pad.c - native half of the on-screen controls.
 *
 * TouchPad.java (ported from re3-recomp's MIT TouchPad.java) sends a bitmask
 * of the DAYTONA_ACT_* actions only when it changes. This feeds the same
 * DAYTONA_SRC_TOUCH source as the gamepad, so the bridge merges both and
 * injects the virtual keys from DAYTONA.INI [Input].
 */
#include <stdint.h>
#include "win32hle.h"
#include "input_bridge.h"
#include "touch_pad.h"

/* Matches game_menu.c's SC_F10 (SDL_SCANCODE_F10 = USB HID usage 0x43) */
#define TOUCH_MENU_SCANCODE 67

static int g_bits;
static volatile int g_menu_request;

void daytona_touch_set_bits(int bits) {
    g_bits = bits;
    for (int a = 0; a < DAYTONA_ACT_COUNT; a++)
        daytona_input_set(DAYTONA_SRC_TOUCH, a, (bits & (1 << a)) != 0);
}

int daytona_touch_get_bits(void) { return g_bits; }

void daytona_touch_request_menu(void) { g_menu_request = 1; }

static void touch_poll(void) {
#if defined(DAYTONA_IOS)
    /* The overlay needs SDL's window, which exists only after the first
     * pumps: retry occasionally until it can be added. */
    extern int daytona_ios_touch_attach(void);
    static int attached;
    static unsigned tries;
    if (!attached && (tries++ % 30u) == 0u)
        attached = daytona_ios_touch_attach();
#endif
    if (g_menu_request) {
        g_menu_request = 0;
        if (hle_screen_key_hook) {          /* the gamepad sends F10 the same way */
            hle_screen_key_hook(TOUCH_MENU_SCANCODE, 1);
            hle_screen_key_hook(TOUCH_MENU_SCANCODE, 0);
        }
    }
}

void daytona_touch_pad_init(void) { daytona_input_register_poll(touch_poll); }

#if defined(__ANDROID__)
#include <jni.h>
__attribute__((visibility("default")))
JNIEXPORT void JNICALL
Java_com_daytona_recomp_TouchPad_nativeHold(JNIEnv *env, jclass cls, jint bits) {
    (void)env; (void)cls;
    daytona_touch_set_bits((int)bits);
}
#endif
