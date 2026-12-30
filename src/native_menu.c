#include "native_menu.h"

#if defined(__ANDROID__) || defined(DAYTONA_IOS) || defined(DAYTONA_MENU_SELFTEST)

#include <stdatomic.h>
#include <stdio.h>
#include <string.h>

#include "win32hle.h"
#include "input_bridge.h"
#include "menu_i18n.h"
#include "touch_pad.h"

/* ID_FULLSCREEN in game_menu.c: phones are always full screen. */
#define MENU_ID_SKIP_FULLSCREEN 1000

static int s_open;
static void (*s_chosen)(int id);

/* ---- SPSC ring: produced on the UI thread, consumed on the game thread ---- */
#define EV_RING_SIZE 64u
static atomic_int s_ev_head = ATOMIC_VAR_INIT(0);
static atomic_int s_ev_tail = ATOMIC_VAR_INIT(0);
static int s_ev_ring[EV_RING_SIZE];
enum { EV_CLOSE = -1 };

static void ring_push(int v)
{
    int h = atomic_load_explicit(&s_ev_head, memory_order_relaxed);
    int t = atomic_load_explicit(&s_ev_tail, memory_order_acquire);
    if ((unsigned)(h - t) >= EV_RING_SIZE)
        return;                 /* queue full: ignore duplicate taps */
    s_ev_ring[(unsigned)h % EV_RING_SIZE] = v;
    atomic_store_explicit(&s_ev_head, h + 1, memory_order_release);
}

void daytona_native_menu_post_choose(int id)
{
    if (id > 0)
        ring_push(id);
}

void daytona_native_menu_notify_closed(void)
{
    ring_push(EV_CLOSE);
}

/* ---- JSON serialization ------------------------------------------------- */

typedef struct { char *p; size_t used, cap; int failed; } jw_t;

static void jw_raw(jw_t *w, const char *s, size_t len)
{
    if (w->failed || w->used + len + 1 > w->cap) {
        w->failed = 1;
        return;
    }
    memcpy(w->p + w->used, s, len);
    w->used += len;
    w->p[w->used] = 0;
}

static void jw_puts(jw_t *w, const char *s) { jw_raw(w, s, strlen(s)); }

static void jw_esc(jw_t *w, const char *s)
{
    unsigned char c;
    char u[8];
    jw_puts(w, "\"");
    if (!s) {
        jw_puts(w, "\"");
        return;
    }
    while ((c = (unsigned char)*s++) != 0) {
        switch (c) {
        case '"':  jw_puts(w, "\\\""); break;
        case '\\': jw_puts(w, "\\\\"); break;
        case '\n': jw_puts(w, "\\n"); break;
        case '\r': jw_puts(w, "\\r"); break;
        case '\t': jw_puts(w, "\\t"); break;
        default:
            if (c < 0x20) {
                snprintf(u, sizeof u, "\\u%04x", (unsigned)c);
                jw_puts(w, u);
            } else {
                char ch[2] = { (char)c, 0 };
                jw_raw(w, ch, 1);
            }
            break;
        }
    }
    jw_puts(w, "\"");
}

static void serialize_items(jw_t *w, const hle_menu_item_t *items, int n)
{
    int first = 1;
    jw_puts(w, "[");
    for (int i = 0; i < n; i++) {
        const hle_menu_item_t *it = &items[i];
        char zh[512];
        if (!it->label) {
            if (!first) jw_puts(w, ",");
            first = 0;
            jw_puts(w, "{\"sep\":1}");
            continue;
        }
        if (it->id == MENU_ID_SKIP_FULLSCREEN)
            continue;

        if (!first) jw_puts(w, ",");
        first = 0;
        jw_puts(w, "{\"label\":");
        jw_esc(w, it->label);
        jw_puts(w, ",\"l\":");
        if (daytona_menu_prompt_zh(it->label, zh, sizeof zh) ||
            daytona_menu_label_zh(it->label, zh, sizeof zh))
            jw_esc(w, zh);
        else
            jw_esc(w, it->label);
        if (it->hint && *it->hint) {
            jw_puts(w, ",\"h\":");
            jw_esc(w, it->hint);
        }
        jw_puts(w, ",\"id\":");
        {
            char num[24];
            snprintf(num, sizeof num, "%d", it->id);
            jw_puts(w, num);
        }
        if (it->checked)
            jw_puts(w, ",\"c\":1");
        if (it->sub && it->nsub > 0) {
            jw_puts(w, ",\"sub\":");
            serialize_items(w, it->sub, it->nsub);
        }
        jw_puts(w, "}");
    }
    jw_puts(w, "]");
}

/* ---- backend ------------------------------------------------------------ */

static int backend_open(const hle_menu_item_t *items, int n, void (*chosen)(int id))
{
    static char json[65536];
    jw_t w = { json, 0, sizeof json, 0 };

    if (!items || n <= 0)
        return 1;
    serialize_items(&w, items, n);
    if (w.failed)
        return 0;               /* fall back to the SDL menu on absurd overflow */

    s_open = 1;
    s_chosen = chosen;
    daytona_touch_set_bits(0);  /* release virtual GAS/BRK while the drawer is up */
    daytona_native_menu_show_ui(json);
    return 1;
}

static int backend_is_open(void)
{
    return s_open ? 1 : 0;
}

static void backend_close(void)
{
    int was = s_open;
    s_open = 0;
    if (was)
        daytona_native_menu_hide_ui();
}

static const hle_menu_backend_t k_backend = {
    backend_open, backend_is_open, backend_close
};

static void native_menu_poll(void)
{
    for (;;) {
        int t = atomic_load_explicit(&s_ev_tail, memory_order_relaxed);
        int h = atomic_load_explicit(&s_ev_head, memory_order_acquire);
        if (t == h)
            break;
        int v = s_ev_ring[(unsigned)t % EV_RING_SIZE];
        atomic_store_explicit(&s_ev_tail, t + 1, memory_order_release);
        if (v == EV_CLOSE) {
            s_open = 0;
        } else if (v > 0) {
            void (*cb)(int) = s_chosen;
            s_open = 0;         /* desktop menu_choose() closes before chosen() */
            if (cb)
                cb(v);          /* may call hle_screen_menu() to re-open */
        }
    }
}

void daytona_native_menu_install(void)
{
    hle_screen_set_menu_backend(&k_backend);
    daytona_input_register_poll(native_menu_poll);
}

#ifdef __ANDROID__
#include <jni.h>
#include <SDL2/SDL.h>

/* NativeMenu.java callbacks (called on Android's UI thread): only enqueue. */
JNIEXPORT void JNICALL
Java_org_libsdl_app_NativeMenu_nativeChoose(JNIEnv *env, jclass cls, jint id)
{
    (void)env; (void)cls;
    daytona_native_menu_post_choose((int)id);
}

JNIEXPORT void JNICALL
Java_org_libsdl_app_NativeMenu_nativeClosed(JNIEnv *env, jclass cls)
{
    (void)env; (void)cls;
    daytona_native_menu_notify_closed();
}

static void sdl_activity_call(const char *name, const char *str_arg)
{
    JNIEnv *env = (JNIEnv *)SDL_AndroidGetJNIEnv();
    if (!env)
        return;
    jclass cls = (*env)->FindClass(env, "org/libsdl/app/SDLActivity");
    if (!cls) {
        (*env)->ExceptionClear(env);
        return;
    }
    jmethodID mid = (*env)->GetStaticMethodID(env, cls, name,
                                              str_arg ? "(Ljava/lang/String;)V" : "()V");
    if (!mid) {
        (*env)->ExceptionClear(env);
        (*env)->DeleteLocalRef(env, cls);
        return;
    }
    if (str_arg) {
        jstring js = (*env)->NewStringUTF(env, str_arg);
        (*env)->CallStaticVoidMethod(env, cls, mid, js);
        if (js) (*env)->DeleteLocalRef(env, js);
    } else {
        (*env)->CallStaticVoidMethod(env, cls, mid);
    }
    if ((*env)->ExceptionCheck(env))
        (*env)->ExceptionClear(env);
    (*env)->DeleteLocalRef(env, cls);
}

void daytona_native_menu_show_ui(const char *json)
{
    sdl_activity_call("nativeMenuShow", json ? json : "[]");
}

void daytona_native_menu_hide_ui(void)
{
    sdl_activity_call("nativeMenuHide", NULL);
}
#endif /* __ANDROID__ */

#endif /* __ANDROID__ || DAYTONA_IOS || DAYTONA_MENU_SELFTEST */
