/* Optional lightweight guest-function profiler (DAYTONA_PROFILE=1).
 *
 * Hooked from fast_mem.h by overriding RECOMP_ENTER / RECOMP_REGS_OUT in the
 * generated lift. Keeps inclusive and exclusive CPU time per guest function
 * address and prints the top consumers every 200 frames. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define SLOTS 8192
typedef struct {
    uint32_t va;
    double self_ms, total_ms;
    unsigned calls;
} entry_t;
static entry_t g_tab[SLOTS];
static uint32_t g_stack[512];
static double g_start[512];       /* last child-return time for self accounting */
static double g_began[512];       /* entry time for inclusive accounting */
static int g_depth, g_enabled = -1;
static unsigned g_frames;

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

static entry_t *slot(uint32_t va) {
    unsigned h = (va * 2654435761u) & (SLOTS - 1);
    while (g_tab[h].va && g_tab[h].va != va) h = (h + 1) & (SLOTS - 1);
    if (!g_tab[h].va) g_tab[h].va = va;
    return &g_tab[h];
}

void daytona_profile_enter(uint32_t va) {
    if (g_enabled < 0) g_enabled = getenv("DAYTONA_PROFILE") != NULL;
    if (!g_enabled) return;
    double t = now_ms();
    if (g_depth > 0 && g_depth < 512) {
        entry_t *parent = slot(g_stack[g_depth - 1]);
        parent->self_ms += t - g_start[g_depth - 1];
    }
    if (g_depth < 512) {
        g_stack[g_depth] = va;
        g_start[g_depth] = t;
        g_began[g_depth] = t;
        g_depth++;
    }
    slot(va)->calls++;
}

void daytona_profile_exit(void) {
    if (!g_enabled || g_depth <= 0) return;
    double t = now_ms();
    g_depth--;
    uint32_t va = g_stack[g_depth];
    entry_t *e = slot(va);
    e->self_ms += t - g_start[g_depth];
    e->total_ms += t - g_began[g_depth];
    if (g_depth > 0) g_start[g_depth - 1] = t;
    /* A flip is a natural reporting boundary. */
    if (va == 0x00457F20u && ++g_frames % 50 == 0) {
        double sum = 0;
        fprintf(stderr, "[prof] after %u frames (stack depth %d):\n", g_frames, g_depth);
        for (int k = 0; k < 24; k++) {
            int best = -1;
            for (int i = 0; i < SLOTS; i++)
                if (g_tab[i].va && (best < 0 || g_tab[i].self_ms > g_tab[best].self_ms)) best = i;
            if (best < 0 || g_tab[best].self_ms < 0.05) break;
            fprintf(stderr, "  0x%08X self=%8.1f ms total=%8.1f ms calls=%u\n",
                    g_tab[best].va, g_tab[best].self_ms, g_tab[best].total_ms, g_tab[best].calls);
            g_tab[best].self_ms = -1e9; /* mark used for this pass */
        }
        for (int i = 0; i < SLOTS; i++) sum += g_tab[i].self_ms < 0 ? 0 : g_tab[i].self_ms;
        fprintf(stderr, "[prof] remaining self sum=%.1f ms\n", sum);
        memset(g_tab, 0, sizeof g_tab);
    }
}
