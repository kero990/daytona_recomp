#!/usr/bin/env bash
# Desktop self-check for src/platform.c (iOS path) and src/game_zip.c.
#
#  - Compiles src/platform.c + src/paths.c with -DDAYTONA_IOS against a stub UIKit
#    guide: Documents/ and Documents/game/ lookup, case-insensitive names,
#    COURSE0.BIN required, DAYTONA.INI optional, retry and quit.
#  - Generates real ZIPs with Python (stored + deflate, nested wrapper folder,
#    __MACOSX junk, zip-slip ../ entry, corrupted CRC) and verifies
#    daytona_extract_zip() behaviour.
#
# Usage: tools/ios_platform_check.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/test.c" <<'C'
#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "platform.h"
#include "paths.h"

static int g_guide_calls;
static int g_allow_retry = 1;
static int g_fix_mode;
static char g_reason[512];
static char g_docs[1024];

static void touch(const char *dir, const char *name, const char *body)
{
    char p[1400];
    snprintf(p, sizeof p, "%s/%s", dir, name);
    FILE *f = fopen(p, "w");
    if (f) { fputs(body, f); fclose(f); }
}

void daytona_ios_log_init(void) {}
int daytona_ios_show_import_guide(const char *docs, const char *reason)
{
    g_guide_calls++;
    snprintf(g_docs, sizeof g_docs, "%s", docs ? docs : "");
    snprintf(g_reason, sizeof g_reason, "%s", reason ? reason : "");
    if (!g_allow_retry)
        return 0;
    if (g_fix_mode == 1) {
        touch(docs, "daytona.exe", "x");
        touch(docs, "res_usa.dll", "x");
        touch(docs, "course0.bin", "x");
        /* no daytona.ini on purpose: game generates it */
    } else if (g_fix_mode == 2) {
        touch(docs, "COURSE0.BIN", "x");
    } else if (g_fix_mode == 4) {
        touch(docs, "res_usa.dll", "x");
    }
    g_fix_mode = 1;
    return 1;
}

#define CHECK(c, m) do { if (!(c)) { fprintf(stderr, "FAIL: %s (reason=%s)\n", m, g_reason); exit(1); } } while (0)

int main(void)
{
    char home[] = "/tmp/daytona_ios_home_XXXXXX";
    char docs[1024], sub[1024], p[1400];
    const char *got;

    CHECK(mkdtemp(home) != NULL, "mkdtemp");
    setenv("HOME", home, 1);
    snprintf(docs, sizeof docs, "%s/Documents", home);
    snprintf(sub, sizeof sub, "%s/Documents/game", home);
    mkdir(docs, 0755);

    /* 1. Empty Documents: guide shown, user copies EXE+DLL+COURSE0 (no INI), retry. */
    g_guide_calls = 0; g_fix_mode = 1; g_allow_retry = 1;
    got = daytona_platform_game_dir();
    CHECK(g_guide_calls == 1, "guide shown for empty Documents");
    CHECK(got && !strcmp(got, docs), "complete files without INI accepted after retry");

    /* 2. Missing COURSE0.BIN: specific reason, retry succeeds. */
    snprintf(p, sizeof p, "%s/course0.bin", docs);
    unlink(p);
    g_guide_calls = 0; g_fix_mode = 2; g_allow_retry = 1;
    got = daytona_platform_game_dir();
    CHECK(g_guide_calls == 1, "guide shown for missing COURSE0.BIN");
    CHECK(strstr(g_reason, "COURSE0.BIN") != NULL, "reason names COURSE0.BIN");
    CHECK(got && !strcmp(got, docs), "complete after COURSE0 restored");

    /* 3. DAYTONA.INI is NOT required. */
    snprintf(p, sizeof p, "%s/daytona.ini", docs);
    unlink(p);
    g_guide_calls = 0; g_fix_mode = 0; g_allow_retry = 0;
    got = daytona_platform_game_dir();
    CHECK(g_guide_calls == 0, "missing DAYTONA.INI does not trigger guide");
    CHECK(got && !strcmp(got, docs), "game dir returned without INI");

    /* 3b. Missing RES_USA.DLL does trigger guide. */
    snprintf(p, sizeof p, "%s/res_usa.dll", docs);
    unlink(p);
    g_guide_calls = 0; g_fix_mode = 4; g_allow_retry = 1;
    got = daytona_platform_game_dir();
    CHECK(g_guide_calls == 1, "guide shown for missing DLL");
    CHECK(strstr(g_reason, "RES_USA.DLL") != NULL, "reason names RES_USA.DLL");
    CHECK(got && !strcmp(got, docs), "complete after DLL restored");

    /* 4. Game files in Documents/game/ are found without showing the guide. */
    snprintf(p, sizeof p, "%s/daytona.exe", docs); unlink(p);
    snprintf(p, sizeof p, "%s/res_usa.dll", docs); unlink(p);
    snprintf(p, sizeof p, "%s/course0.bin", docs); unlink(p);
    mkdir(sub, 0755);
    touch(sub, "DAYTONA.EXE", "x");
    touch(sub, "RES_USA.DLL", "x");
    touch(sub, "COURSE0.BIN", "x");
    g_guide_calls = 0; g_fix_mode = 0; g_allow_retry = 1;
    got = daytona_platform_game_dir();
    CHECK(g_guide_calls == 0, "subfolder needs no guide");
    CHECK(got && !strcmp(got, sub), "Documents/game found");

    /* 5. Quit from the guide returns NULL. */
    snprintf(p, sizeof p, "%s/COURSE0.BIN", sub); unlink(p);
    g_guide_calls = 0; g_fix_mode = 0; g_allow_retry = 0;
    got = daytona_platform_game_dir();
    CHECK(g_guide_calls == 1, "quit still shows the guide once");
    CHECK(got == NULL, "quit returns NULL");

    snprintf(p, sizeof p, "%s", daytona_platform_save_root());
    CHECK(!strcmp(p, docs), "save root is Documents");

    puts("ios platform check: OK");
    return 0;
}
C

CC="${CC:-cc}"
"$CC" -std=c17 -Wall -Wextra -Werror -DDAYTONA_IOS \
    -I"$ROOT/src" "$ROOT/src/platform.c" "$ROOT/src/paths.c" "$TMP/test.c" \
    -o "$TMP/check"
"$TMP/check"

# ---- ZIP extraction checks ------------------------------------------------
python3 - "$TMP" <<'PY'
import sys, zipfile, os, struct
tmp = sys.argv[1]
with zipfile.ZipFile(os.path.join(tmp, "good.zip"), "w") as z:
    z.writestr("Daytona/DAYTONA.EXE", b"MZ" * 5000, compress_type=zipfile.ZIP_DEFLATED)
    z.writestr("Daytona/RES_USA.DLL", b"PE" * 3000, compress_type=zipfile.ZIP_STORED)
    z.writestr("Daytona/COURSE0.BIN", bytes(range(256)) * 300, compress_type=zipfile.ZIP_STORED)
    z.writestr("../evil.txt", "nope")
    z.writestr("/abs.txt", "nope")
    z.writestr("__MACOSX/Daytona/._DAYTONA.EXE", "junk")
with zipfile.ZipFile(os.path.join(tmp, "empty.zip"), "w") as z:
    z.writestr("__MACOSX/._x", "junk")

raw = bytearray(open(os.path.join(tmp, "good.zip"), "rb").read())
pos = 0
while True:
    pos = raw.find(b"PK\x03\x04", pos)
    if pos < 0:
        raise SystemExit("COURSE0 local header not found")
    name_len, extra_len = struct.unpack_from("<HH", raw, pos + 26)
    name = bytes(raw[pos+30:pos+30+name_len])
    if name == b"Daytona/COURSE0.BIN":
        d = pos + 30 + name_len + extra_len
        for i in range(d, d + 16):
            raw[i] ^= 0xFF
        break
    pos += 4
open(os.path.join(tmp, "badcrc.zip"), "wb").write(raw)
PY

cat > "$TMP/ztest.c" <<'C'
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "game_zip.h"

#define CHECK(c, m) do { if (!(c)) { fprintf(stderr, "ZIP FAIL: %s\n", m); return 1; } } while (0)

int main(int argc, char **argv)
{
    if (argc != 2) return 2;
    const char *tmp = argv[1];
    char zip[1024], dst[512], outside[1024], err[512];
    char p[2048], buf[256];
    FILE *f;
    snprintf(zip, sizeof zip, "%s/good.zip", tmp);
    snprintf(dst, sizeof dst, "%s/out_good", tmp);
    snprintf(outside, sizeof outside, "%s/evil.txt", tmp);
    unlink(outside);
    int n = daytona_extract_zip(zip, dst, err, sizeof err);
    if (n != 4) { fprintf(stderr, "got n=%d err=%s\n", n, err); return 1; }
    CHECK(n == 4, "extracted 4 files (3 game + /abs.txt normalised to abs.txt inside dst)");
    snprintf(p, sizeof p, "%s/Daytona/COURSE0.BIN", dst);
    CHECK(access(p, R_OK) == 0, "COURSE0.BIN present under wrapper dir");
    CHECK(access(outside, F_OK) != 0, "zip-slip ../evil.txt not written");
    snprintf(p, sizeof p, "%s/Daytona/__MACOSX", dst);
    CHECK(access(p, F_OK) != 0, "__MACOSX skipped");
    snprintf(p, sizeof p, "%s/Daytona/RES_USA.DLL", dst);
    f = fopen(p, "rb");
    CHECK(f != NULL, "RES_USA.DLL exists");
    size_t r = fread(buf, 1, sizeof buf, f); fclose(f);
    CHECK(r >= 4 && buf[0] == 'P' && buf[1] == 'E' && buf[2] == 'P' && buf[3] == 'E', "stored entry contents correct");

    snprintf(zip, sizeof zip, "%s/badcrc.zip", tmp);
    snprintf(dst, sizeof dst, "%s/out_badcrc", tmp);
    err[0] = 0;
    CHECK(daytona_extract_zip(zip, dst, err, sizeof err) == -1 && err[0] != 0, "bad CRC rejected with message");

    snprintf(zip, sizeof zip, "%s/empty.zip", tmp);
    snprintf(dst, sizeof dst, "%s/out_empty", tmp);
    err[0] = 0;
    CHECK(daytona_extract_zip(zip, dst, err, sizeof err) == -1, "junk-only zip returns -1");

    puts("game_zip check: OK");
    return 0;
}
C
"$CC" -std=c17 -Wall -Wextra -Werror -I"$ROOT/src" \
    "$ROOT/src/game_zip.c" "$TMP/ztest.c" -lz -o "$TMP/zcheck"
"$TMP/zcheck" "$TMP"
