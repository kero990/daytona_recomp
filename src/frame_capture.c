#define _DEFAULT_SOURCE
#include "frame_capture.h"

#include <ctype.h>
#include <pthread.h>
#include <setjmp.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "win32hle.h"

#define MAX_WANTED 64
#define MAX_INPUTS 32

typedef struct {
    unsigned at;
    unsigned vk;
    unsigned hold;
    unsigned release_at;
    int down;
} input_event_t;

static pthread_t s_thread;
static volatile int s_running;
static char s_dir[1024];
static unsigned s_every;
static unsigned s_interval_ms = 25;
static unsigned s_max = 24;
static unsigned s_want[MAX_WANTED];
static size_t s_want_n;
static unsigned s_frames;
static unsigned s_saved;
static input_event_t s_inputs[MAX_INPUTS];
static size_t s_input_n;

static uint32_t fnv1a(const uint8_t *p, size_t n, uint32_t h)
{
    for (size_t i = 0; i < n; ++i) {
        h ^= p[i];
        h *= 16777619u;
    }
    return h;
}

static void parse_frames(const char *s)
{
    if (!s || !*s) {
        s_every = 60;
        return;
    }
    if (strncmp(s, "every:", 6) == 0) {
        unsigned v = (unsigned)strtoul(s + 6, NULL, 10);
        s_every = v ? v : 60;
        return;
    }
    const char *p = s;
    while (*p && s_want_n < MAX_WANTED) {
        while (*p == ',' || isspace((unsigned char)*p)) ++p;
        if (!*p) break;
        char *end = NULL;
        unsigned long v = strtoul(p, &end, 10);
        if (end == p) break;
        s_want[s_want_n++] = (unsigned)v;
        p = end;
    }
    if (!s_want_n && !s_every) s_every = 60;
}

/* DAYTONA_INPUT_SCRIPT: "at:vk[:hold],..." in decimal or 0x hex.
 * at/hold are frame-change counts; vk is a Win32 virtual key code. */
static void parse_inputs(const char *s)
{
    if (!s || !*s) return;
    const char *p = s;
    while (*p && s_input_n < MAX_INPUTS) {
        while (*p == ',' || isspace((unsigned char)*p)) ++p;
        if (!*p) break;
        char *end = NULL;
        unsigned long at = strtoul(p, &end, 0);
        if (end == p || *end != ':') break;
        p = end + 1;
        char *end2 = NULL;
        unsigned long vk = strtoul(p, &end2, 0);
        if (end2 == p) break;
        unsigned hold = 2;
        if (*end2 == ':') {
            char *end3 = NULL;
            unsigned long h = strtoul(end2 + 1, &end3, 0);
            if (end3 != end2 + 1) hold = (unsigned)h;
            end2 = end3;
        }
        input_event_t *e = &s_inputs[s_input_n++];
        e->at = (unsigned)at;
        e->vk = (unsigned)vk;
        e->hold = hold ? hold : 1;
        e->release_at = 0;
        e->down = 0;
        p = end2;
    }
}

static void drive_inputs(unsigned n)
{
    for (size_t i = 0; i < s_input_n; ++i) {
        input_event_t *e = &s_inputs[i];
        if (!e->down && !e->release_at && n >= e->at) {
            hle_input_key(1, e->vk, 0);
            e->down = 1;
            e->release_at = n + e->hold;
            fprintf(stderr, "[input] frame %u: down vk=0x%02X (release at %u)\n",
                    n, e->vk, e->release_at);
        } else if (e->down && n >= e->release_at) {
            hle_input_key(0, e->vk, 0);
            e->down = 0;
            fprintf(stderr, "[input] frame %u: up vk=0x%02X\n", n, e->vk);
        }
    }
}

static int wanted(unsigned n)
{
    if (s_every && n % s_every == 0) return 1;
    for (size_t i = 0; i < s_want_n; ++i)
        if (s_want[i] == n) return 1;
    return 0;
}

static uint8_t scale5(uint8_t v) { return (uint8_t)((v << 3) | (v >> 2)); }
static uint8_t scale6(uint8_t v) { return (uint8_t)((v << 2) | (v >> 4)); }

/* ---- reading the live primary surface safely -------------------------------
 * hle_dd_frame() hands back the primary's own pixels, and this game recreates
 * its primary surface constantly (every "CreateSurface 640x480 ... primary"
 * line in the log is a fresh allocation, often at the same guest address).
 * The surface can therefore be freed between that call and the first pixel
 * read, which shows up as a SIGSEGV inside the capture thread while the game
 * itself keeps running.
 *
 * The copy is wrapped in a per-thread sigsetjmp guard: a fault while reading
 * abandons that one frame and the loop carries on. Faults outside the guarded
 * window fall through to the host-wide crash reporter in crash_report.c.
 */
static struct sigaction s_prev_fault;
static int s_guard_installed;
static __thread sigjmp_buf *t_guard_jmp;
static __thread volatile sig_atomic_t t_guarded;

static void capture_fault(int sig, siginfo_t *info, void *ctx)
{
    if (t_guarded && t_guard_jmp) {
        t_guarded = 0;
        siglongjmp(*t_guard_jmp, 1);
    }
    if (s_guard_installed && s_prev_fault.sa_sigaction)
        s_prev_fault.sa_sigaction(sig, info, ctx);
    /* No earlier handler: put the default back and let the signal kill us. */
    signal(sig, SIG_DFL);
    raise(sig);
}

static int guard_install(void)
{
    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_sigaction = capture_fault;
    sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigemptyset(&sa.sa_mask);

    if (sigaction(SIGSEGV, &sa, &s_prev_fault) != 0)
        return -1;
    sigaction(SIGBUS, &sa, NULL);
    s_guard_installed = 1;
    return 0;
}

/* Convert whatever the surface holds into packed RGB, tolerating a surface
 * that disappears mid-read. Returns 0 on success, -1 if the frame was lost. */
static int snapshot_rgb(const uint8_t *px, int w, int h, int pitch, int bpp,
                        const uint32_t *pal, uint8_t *rgb)
{
    sigjmp_buf jb;

    t_guard_jmp = &jb;
    if (sigsetjmp(jb, 1)) { /* faulted inside the guarded window */
        t_guard_jmp = NULL;
        return -1;
    }
    t_guarded = 1;

    for (int y = 0; y < h; ++y) {
        const uint8_t *row = px + (size_t)y * (size_t)pitch;
        uint8_t *out = rgb + (size_t)y * (size_t)w * 3;
        for (int x = 0; x < w; ++x) {
            uint8_t r = 0x80, g = 0x80, b = 0x80;
            if (bpp == 8) {
                uint32_t e = pal ? pal[row[x]] : 0;
                r = (uint8_t)(e & 0xFF);
                g = (uint8_t)((e >> 8) & 0xFF);
                b = (uint8_t)((e >> 16) & 0xFF);
            } else if (bpp == 16) {
                uint16_t v = (uint16_t)(row[2 * x] | ((uint16_t)row[2 * x + 1] << 8));
                r = scale5((uint8_t)((v >> 11) & 0x1F));
                g = scale6((uint8_t)((v >> 5) & 0x3F));
                b = scale5((uint8_t)(v & 0x1F));
            } else if (bpp == 24) {
                b = row[3 * x]; g = row[3 * x + 1]; r = row[3 * x + 2];
            } else if (bpp == 32) {
                b = row[4 * x]; g = row[4 * x + 1]; r = row[4 * x + 2];
            }
            out[3 * x] = r;
            out[3 * x + 1] = g;
            out[3 * x + 2] = b;
        }
    }

    t_guarded = 0;
    t_guard_jmp = NULL;
    return 0;
}

static int save_ppm(unsigned n, unsigned seq, const uint8_t *px,
                    int w, int h, int pitch, int bpp, const uint32_t *pal)
{
    if (!px || w <= 0 || h <= 0 || pitch <= 0) return -1;
    /* A surface that lost its geometry is a surface that is being torn down. */
    if (w > 4096 || h > 4096 || bpp < 8 || bpp > 32 ||
        pitch < w || pitch > 65536)
        return -1;

    size_t npix = (size_t)w * (size_t)h;
    uint8_t *rgb = (uint8_t *)malloc(npix * 3);
    if (!rgb) return -1;

    if (snapshot_rgb(px, w, h, pitch, bpp, pal, rgb) != 0) {
        fprintf(stderr, "[capture] frame %u skipped: primary surface went away mid-read\n", n);
        free(rgb);
        return -1;
    }

    uint32_t hash = 2166136261u;
    hash = fnv1a((const uint8_t *)&w, sizeof w, hash);
    hash = fnv1a((const uint8_t *)&h, sizeof h, hash);
    hash = fnv1a((const uint8_t *)&bpp, sizeof bpp, hash);
    hash = fnv1a(rgb, npix * 3, hash);

    char name[128];
    char path[1200];
    snprintf(name, sizeof name, "frame_%05u.ppm", n);
    snprintf(path, sizeof path, "%s/%s", s_dir, name);

    FILE *f = fopen(path, "wb");
    if (f) {
        fprintf(f, "P6\n%d %d\n255\n", w, h);
        fwrite(rgb, 1, npix * 3, f);
        fclose(f);
    }

    char manifest[1200];
    snprintf(manifest, sizeof manifest, "%s/frames.jsonl", s_dir);
    FILE *m = fopen(manifest, "a");
    if (m) {
        fprintf(m, "{\"frame\":%u,\"seq\":%u,\"w\":%d,\"h\":%d,\"bpp\":%d,\"hash\":\"%08X\",\"file\":\"%s\"}\n",
                n, seq, w, h, bpp, hash, name);
        fclose(m);
    }

    fprintf(stderr, "[capture] frame %u seq %u %dx%d x%d hash=%08X -> %s%s\n",
            n, seq, w, h, bpp, hash, path, f ? "" : " (write failed)");
    free(rgb);
    return f ? 0 : -1;
}

static void *capture_thread(void *arg)
{
    (void)arg;
    unsigned last_seq = 0xFFFFFFFFu;

    /* The fault guard needs a stack of its own when the read overruns the
     * guest surface rather than merely pointing at freed memory. */
    static char altstack[64 * 1024];
    stack_t ss;
    ss.ss_sp = altstack;
    ss.ss_size = sizeof altstack;
    ss.ss_flags = 0;
    sigaltstack(&ss, NULL);

    while (s_running) {
        const uint8_t *px = NULL;
        const uint32_t *pal = NULL;
        int w = 0, h = 0, pitch = 0, bpp = 0;
        unsigned seq = 0;

        if (hle_dd_frame(&px, &w, &h, &pitch, &bpp, &pal, &seq) && seq != last_seq) {
            last_seq = seq;
            unsigned n = ++s_frames;
            drive_inputs(n);
            if (wanted(n) && s_saved < s_max) {
                if (save_ppm(n, seq, px, w, h, pitch, bpp, pal) == 0) ++s_saved;
            }
        }
        usleep(s_interval_ms * 1000u);
    }
    return NULL;
}

void daytona_frame_capture_start(void)
{
    const char *dir = getenv("DAYTONA_CAPTURE_DIR");
    if (!dir || !*dir) return;

    snprintf(s_dir, sizeof s_dir, "%s", dir);
    mkdir(s_dir, 0755);

    const char *spec = getenv("DAYTONA_CAPTURE_FRAMES");
    if (!spec || !*spec) spec = "every:60";
    parse_frames(spec);
    parse_inputs(getenv("DAYTONA_INPUT_SCRIPT"));

    const char *v = getenv("DAYTONA_CAPTURE_MAX");
    if (v && *v) s_max = (unsigned)strtoul(v, NULL, 10);
    if (!s_max) s_max = 24;

    v = getenv("DAYTONA_CAPTURE_INTERVAL_MS");
    if (v && *v) s_interval_ms = (unsigned)strtoul(v, NULL, 10);
    if (!s_interval_ms) s_interval_ms = 25;

    char manifest[1200];
    snprintf(manifest, sizeof manifest, "%s/frames.jsonl", s_dir);
    FILE *m = fopen(manifest, "w");
    if (m) fclose(m);

    s_running = 1;
    if (guard_install() != 0)
        fprintf(stderr, "[capture] could not install the surface-read guard\n");
    if (pthread_create(&s_thread, NULL, capture_thread, NULL) != 0) {
        s_running = 0;
        fprintf(stderr, "[capture] could not start frame thread\n");
        return;
    }
    fprintf(stderr, "[capture] enabled dir=%s max=%u interval=%ums frames=%s every=%u wanted=%zu\n",
            s_dir, s_max, s_interval_ms, spec, s_every, s_want_n);
}

void daytona_frame_capture_stop(void)
{
    if (!s_running) return;
    s_running = 0;
    pthread_join(s_thread, NULL);
    for (size_t i = 0; i < s_input_n; ++i)
        if (s_inputs[i].down) {
            hle_input_key(0, s_inputs[i].vk, 0);
            s_inputs[i].down = 0;
        }
    fprintf(stderr, "[capture] done: %u changes observed, %u files written\n",
            s_frames, s_saved);
}
