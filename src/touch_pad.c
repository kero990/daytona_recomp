/*
 * touch_pad.c - native half of the on-screen controls.
 *
 * TouchPad.java (ported from re3-recomp's MIT TouchPad.java) sends a bitmask
 * of the DAYTONA_ACT_* actions only when it changes. This feeds the same
 * DAYTONA_SRC_TOUCH source as the gamepad, so the bridge merges both and
 * injects the virtual keys from DAYTONA.INI [Input].
 *
 * Also owns the menu-facing controls: the platform visibility mode
 * (Auto/On/Off), the steering shape (D-Pad/Joystick), the "open layout
 * editor" action and the controller-used notification that lets AUTO hide
 * the overlay while a gamepad is in use.
 */
#include <stdint.h>
#include "win32hle.h"
#include "input_bridge.h"
#include "touch_pad.h"

#if defined(__ANDROID__)
#include <jni.h>
#include <SDL2/SDL.h>
#endif

#if defined(DAYTONA_IOS)
/* Implemented in platform/ios/daytona_ios_ui.m. */
int  daytona_ios_touch_mode(void);
void daytona_ios_touch_set_mode(int mode);
int  daytona_ios_touch_steer(void);
void daytona_ios_touch_set_steer(int steer);
void daytona_ios_touch_controller_used(void);
#endif

/* Matches game_menu.c's SC_F10 (SDL_SCANCODE_F10 = USB HID usage 0x43) */
#define TOUCH_MENU_SCANCODE 67

static int g_bits;
static volatile int g_menu_request;
static int g_touch_mode = DAYTONA_TOUCH_AUTO;
static int g_touch_steer = DAYTONA_TOUCH_STEER_DPAD;

#if defined(__ANDROID__)
/* SDLActivity static helpers (platform/android/.../SDLActivity.java). */
static JNIEnv *tp_jni(void)
{
    return (JNIEnv *)SDL_AndroidGetJNIEnv();
}

static jclass tp_activity_class(JNIEnv *env)
{
    jclass cls = (*env)->FindClass(env, "org/libsdl/app/SDLActivity");
    if (!cls)
        (*env)->ExceptionClear(env);
    return cls;
}

static void tp_activity_void(const char *name)
{
    JNIEnv *env = tp_jni();
    jclass cls;
    jmethodID mid;
    if (!env)
        return;
    cls = tp_activity_class(env);
    if (!cls)
        return;
    mid = (*env)->GetStaticMethodID(env, cls, name, "()V");
    if (mid)
        (*env)->CallStaticVoidMethod(env, cls, mid);
    else
        (*env)->ExceptionClear(env);
    if ((*env)->ExceptionCheck(env))
        (*env)->ExceptionClear(env);
    (*env)->DeleteLocalRef(env, cls);
}

static void tp_activity_int(const char *name, int arg)
{
    JNIEnv *env = tp_jni();
    jclass cls;
    jmethodID mid;
    if (!env)
        return;
    cls = tp_activity_class(env);
    if (!cls)
        return;
    mid = (*env)->GetStaticMethodID(env, cls, name, "(I)V");
    if (mid)
        (*env)->CallStaticVoidMethod(env, cls, mid, (jint)arg);
    else
        (*env)->ExceptionClear(env);
    if ((*env)->ExceptionCheck(env))
        (*env)->ExceptionClear(env);
    (*env)->DeleteLocalRef(env, cls);
}

static int tp_activity_get_int(const char *name)
{
    JNIEnv *env = tp_jni();
    jclass cls;
    jmethodID mid;
    int r = DAYTONA_TOUCH_AUTO;
    if (!env)
        return r;
    cls = tp_activity_class(env);
    if (!cls)
        return r;
    mid = (*env)->GetStaticMethodID(env, cls, name, "()I");
    if (mid)
        r = (int)(*env)->CallStaticIntMethod(env, cls, mid);
    else
        (*env)->ExceptionClear(env);
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        r = DAYTONA_TOUCH_AUTO;
    }
    (*env)->DeleteLocalRef(env, cls);
    return r;
}
#endif /* __ANDROID__ */

void daytona_touch_set_bits(int bits) {
    g_bits = bits;
    for (int a = 0; a < DAYTONA_ACT_COUNT; a++)
        daytona_input_set(DAYTONA_SRC_TOUCH, a, (bits & (1 << a)) != 0);
}

int daytona_touch_get_bits(void) { return g_bits; }

void daytona_touch_request_menu(void) { g_menu_request = 1; }

int daytona_touch_mode_query(void) {
    int m = DAYTONA_TOUCH_AUTO;
#if defined(__ANDROID__)
    m = tp_activity_get_int("getTouchMode");
#elif defined(DAYTONA_IOS)
    m = daytona_ios_touch_mode();
#endif
    if (m < DAYTONA_TOUCH_AUTO || m > DAYTONA_TOUCH_OFF)
        m = DAYTONA_TOUCH_AUTO;
    g_touch_mode = m;
    return m;
}

int daytona_touch_get_mode(void) { return g_touch_mode; }

void daytona_touch_set_mode(int mode) {
    if (mode < DAYTONA_TOUCH_AUTO || mode > DAYTONA_TOUCH_OFF)
        mode = DAYTONA_TOUCH_AUTO;
    g_touch_mode = mode;
#if defined(__ANDROID__)
    tp_activity_int("setTouchMode", mode);
#elif defined(DAYTONA_IOS)
    daytona_ios_touch_set_mode(mode);
#endif
}

void daytona_touch_controller_used(void) {
#if defined(__ANDROID__)
    tp_activity_void("touchControllerUsed");
#elif defined(DAYTONA_IOS)
    daytona_ios_touch_controller_used();
#endif
}

int daytona_touch_steer_query(void) {
    int s = DAYTONA_TOUCH_STEER_DPAD;
#if defined(__ANDROID__)
    s = tp_activity_get_int("getTouchSteer");
#elif defined(DAYTONA_IOS)
    s = daytona_ios_touch_steer();
#endif
    if (s < DAYTONA_TOUCH_STEER_DPAD || s > DAYTONA_TOUCH_STEER_STICK)
        s = DAYTONA_TOUCH_STEER_DPAD;
    g_touch_steer = s;
    return s;
}

int daytona_touch_get_steer(void) { return g_touch_steer; }

void daytona_touch_set_steer(int steer) {
    if (steer < DAYTONA_TOUCH_STEER_DPAD || steer > DAYTONA_TOUCH_STEER_STICK)
        steer = DAYTONA_TOUCH_STEER_DPAD;
    g_touch_steer = steer;
#if defined(__ANDROID__)
    tp_activity_int("setTouchSteer", steer);
#elif defined(DAYTONA_IOS)
    daytona_ios_touch_set_steer(steer);
#endif
}

void daytona_touch_open_editor(void) {
#if defined(__ANDROID__)
    tp_activity_void("touchOpenEditor");
#endif
}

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
__attribute__((visibility("default")))
JNIEXPORT void JNICALL
Java_com_daytona_recomp_TouchPad_nativeHold(JNIEnv *env, jclass cls, jint bits) {
    (void)env; (void)cls;
    daytona_touch_set_bits((int)bits);
}

__attribute__((visibility("default")))
JNIEXPORT void JNICALL
Java_com_daytona_recomp_TouchPad_nativeMenu(JNIEnv *env, jclass cls) {
    (void)env; (void)cls;
    daytona_touch_request_menu();
}
#endif
