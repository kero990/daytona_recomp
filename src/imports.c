/*
 * Project-local shims for imports win32hle does not register.
 *
 * These are safe bring-up defaults, not final behaviour. tools/gen_import_bridge.py
 * audits the game's import table against what win32hle registers and reports
 * which ones still need real implementations (config/import_bridge.json, a local
 * artifact - run it with --analysis-dir populated by pcrecomp's pe_analyze).
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "import_bridge.h"
#include "mci.h"
#include "win32hle.h"

#define MAX_ORIGINALS 8

static struct { const char *name; uint32_t va; } g_originals[MAX_ORIGINALS];
static int g_originals_n;

void daytona_set_original(const char *name, uint32_t va)
{
    for (int i = 0; i < g_originals_n; ++i) {
        if (!strcmp(g_originals[i].name, name)) {
            g_originals[i].va = va;
            return;
        }
    }
    if (g_originals_n < MAX_ORIGINALS) {
        g_originals[g_originals_n].name = name;
        g_originals[g_originals_n].va = va;
        g_originals_n++;
    }
}

void daytona_set_messagebox_original(uint32_t va)
{
    daytona_set_original("MessageBoxA", va);
}

/* Run the original shim with the same guest stack. It pops its own arguments
 * and sets eax, so the caller must return without a second RET. */
static void forward_original(const char *name)
{
    for (int i = 0; i < g_originals_n; ++i) {
        if (!strcmp(g_originals[i].name, name)) {
            recomp_func_t fn = recomp_lookup_import(g_originals[i].va);
            if (fn) {
                fn();
                return;
            }
        }
    }
}

void daytona_MessageBoxA(void)
{
    const char *text = ASTR(1);
    if (text && strstr(text, "Please insert DAYTONA USA CD.")) {
        fprintf(stderr, "[daytona] bypassing CD dialog\n");
        RET(4u, 4); /* IDRETRY */
    }
    forward_original("MessageBoxA");
}

void daytona_GetDriveTypeA(void)
{
    const char *path = ASTR(0);
    if (path && path[0] && path[1] == ':') {
        char drive = path[0];
        if (drive == 'C' || drive == 'c') {
            RET(5u, 1); /* DRIVE_CDROM */
        }
    }
    forward_original("GetDriveTypeA");
}

void daytona__lopen(void)
{
    const char *path = ASTR(0);
    if (path && strstr(path, "GAME\\MINI\\DAYTONA.EXE")) {
        RET(0xC0FFEEu, 2); /* fake but stable handle */
    }
    forward_original("_lopen");
}

void daytona__lclose(void)
{
    if (A32(0) == 0xC0FFEEu) {
        RET(0u, 1);
    }
    forward_original("_lclose");
}

void daytona_k_GetSystemDefaultLangID(void)
{
    RET(0x0409u, 0); /* en-US */
}

void daytona_u_CharUpperBuffA(void)
{
    uint32_t va = A32(0);
    uint32_t len = A32(1);
    char *p = va ? (char *)hle_ptr(va) : NULL;
    uint32_t i;

    if (p) {
        for (i = 0; i < len && p[i]; ++i) {
            if (p[i] >= 'a' && p[i] <= 'z')
                p[i] = (char)(p[i] - 32);
        }
    }
    RET(len, 2);
}

void daytona_u_EnumWindows(void)
{
    /* Bring-up stub: no guest top-level windows are enumerated. Replace with
     * hle_call_guest callbacks once the window manager surface is available. */
    RET(1u, 2); /* TRUE */
}

/* Windows answers TRUE while the calling thread's queue holds an unprocessed
 * mouse or keyboard message. The old stub always said FALSE, which is what a
 * game checks before it bothers to drain the queue: with it, the race loop
 * never saw a key press at all, while the menus (which peek unconditionally)
 * still worked. Answering TRUE whenever the guest owns a focused window makes
 * the game drain the queue every frame; PeekMessageA stays authoritative, so a
 * loop that re-tests this after draining still terminates. */
void daytona_u_GetInputState(void)
{
    RET(hle_focus_window() ? 1u : 0u, 0);
}

void daytona_u_GetWindowThreadProcessId(void)
{
    uint32_t hwnd = A32(0);
    uint32_t out = A32(1);
    (void)hwnd;
    if (out)
        MEM32(out) = 1u; /* stable pseudo process id */
    RET(1u, 2);          /* stable pseudo thread id */
}

/* acmMetrics(hao, metric, &out) - only the size query matters here.
 *
 * The sound engine uses it as the first step of DirectSound bring-up:
 * sub_00452950 asks for ACM_METRIC_MAX_SIZE_FORMAT, GlobalAlloc()s exactly
 * that many bytes for a WAVEFORMATEX, and treats any non-zero return as
 * "ACM Metrics failed, aborting" - which surfaced as the game's
 * "Cannot create primary buffer" dialog and left DirectSound uninitialised.
 * Reporting MMSYSERR_NOTSUPPORTED here therefore disabled all sound. */
#define ACM_METRIC_COUNT_DRIVERS      0x0001
#define ACM_METRIC_COUNT_CODECS       0x0002
#define ACM_METRIC_COUNT_CONVERTERS   0x0003
#define ACM_METRIC_COUNT_FILTERS      0x0004
#define ACM_METRIC_COUNT_HARDWARE     0x0005
#define ACM_METRIC_COUNT_LOCAL_DRIVERS 0x0014
#define ACM_METRIC_COUNT_LOCAL_CODECS 0x0015
#define ACM_METRIC_MAX_SIZE_FORMAT    0x0032
#define ACM_METRIC_MAX_SIZE_FILTER    0x0033
#define MMSYSERR_NOERROR              0
#define MMSYSERR_INVALPARAM           11

void daytona_acmMetrics(void)
{
    uint32_t out = A32(2);
    uint32_t metric = A32(1);

    if (!out)
        RET(MMSYSERR_INVALPARAM, 3);

    switch (metric) {
    case ACM_METRIC_MAX_SIZE_FORMAT:
        /* sizeof(WAVEFORMATEX): what the caller allocates for one format. */
        MEM32(out) = 18u;
        break;
    case ACM_METRIC_MAX_SIZE_FILTER:
        MEM32(out) = 0u;   /* no codecs installed, so no filter blobs either */
        break;
    case ACM_METRIC_COUNT_DRIVERS:
    case ACM_METRIC_COUNT_CODECS:
    case ACM_METRIC_COUNT_CONVERTERS:
    case ACM_METRIC_COUNT_FILTERS:
    case ACM_METRIC_COUNT_HARDWARE:
    case ACM_METRIC_COUNT_LOCAL_DRIVERS:
    case ACM_METRIC_COUNT_LOCAL_CODECS:
        MEM32(out) = 0u;   /* nothing compressed: the game ships PCM only */
        break;
    default:
        RET(MMSYSERR_INVALPARAM, 3);
    }
    RET(MMSYSERR_NOERROR, 3);
}

void daytona_mciSendCommandA(void)
{
    /* All eight call sites in DAYTONA.EXE push exactly four arguments before
     * this call (verified against the original bytes), so stdcall must pop 4,
     * not the 5 the modern Win32 prototype suggests. Popping 5 leaves a 4-byte
     * surplus on every return, which shifts the caller's saved ebp by one slot
     * and eventually crashes it. */
    uint32_t rc = daytona_mci_send_command_a(A32(0), A32(1), A32(2), A32(3));
    RET(rc, 4);
}

void daytona_k_CreateFileA(void)
{
    /* Daytona's asset loader goes through CreateFileA for everything except
     * the few _lopen calls. Logging each name is how the audio path was
     * traced: DAYTONA_CDDA.TBL lists the CD tracks, and the effect bank comes
     * from the same table, so a missing file also means a silent game. */
    const char *path = ASTR(0);
    if (path && *path && getenv("DAYTONA_LOG_FILES"))
        fprintf(stderr, "[file] CreateFileA(\"%s\")\n", path);
    forward_original("CreateFileA");
}

static const win32hle_shim daytona_missing_shims[] = {
    { "GetSystemDefaultLangID",   daytona_k_GetSystemDefaultLangID },
    { "CharUpperBuffA",           daytona_u_CharUpperBuffA },
    { "EnumWindows",              daytona_u_EnumWindows },
    { "GetInputState",            daytona_u_GetInputState },
    { "GetWindowThreadProcessId", daytona_u_GetWindowThreadProcessId },
    { "acmMetrics",               daytona_acmMetrics },
    { "mciSendCommandA",          daytona_mciSendCommandA },
    { "daytona_MessageBoxA",      daytona_MessageBoxA },
    { "daytona_GetDriveTypeA",    daytona_GetDriveTypeA },
    { "daytona__lopen",           daytona__lopen },
    { "daytona__lclose",          daytona__lclose },
    { "daytona_CreateFileA",      daytona_k_CreateFileA },
    { NULL, NULL }
};

int daytona_register_missing_shims(void)
{
    return win32hle_register(daytona_missing_shims);
}
