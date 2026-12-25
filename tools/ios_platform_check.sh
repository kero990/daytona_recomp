#!/usr/bin/env bash
# Desktop self-check for the iOS platform logic in src/platform.c.
#
# Compiles src/platform.c + src/paths.c with -DDAYTONA_IOS against a stub of
# the Objective-C UI (daytona_ios_log_init / daytona_ios_show_import_guide)
# and checks: Documents/<files>, Documents/game/, case-insensitive names,
# incomplete-copy reasons, retry-after-copy and quit.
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
static int g_fix_mode;           /* 1: complete docs, 2: add COURSE0, 3: add INI, 0: nothing */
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
        /* lower-case names on purpose: the port must match as Windows did */
        touch(docs, "daytona.exe", "x");
        touch(docs, "res_usa.dll", "x");
        touch(docs, "daytona.ini", "[Input]\n");
        touch(docs, "course0.bin", "x");
    } else if (g_fix_mode == 2) {
        touch(docs, "COURSE0.BIN", "x");
    } else if (g_fix_mode == 3) {
        touch(docs, "DAYTONA.INI", "[Input]\n");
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

    /* 1. Empty Documents: guide shown, user copies (all lower-case), retry. */
    g_guide_calls = 0; g_fix_mode = 1; g_allow_retry = 1;
    got = daytona_platform_game_dir();
    CHECK(g_guide_calls == 1, "guide shown for empty Documents");
    CHECK(got && !strcmp(got, docs), "files under Documents/ found after retry");
    CHECK(strstr(g_reason, "Documents") != NULL, "reason names Documents");

    /* 2. Missing data file: the guide gets the specific reason, retry succeeds. */
    snprintf(p, sizeof p, "%s/course0.bin", docs);
    unlink(p);
    g_guide_calls = 0; g_fix_mode = 2; g_allow_retry = 1;
    got = daytona_platform_game_dir();
    CHECK(g_guide_calls == 1, "guide shown for incomplete copy");
    CHECK(strstr(g_reason, "COURSE0.BIN") != NULL, "reason names the missing data file");
    CHECK(got && !strcmp(got, docs), "complete after retry");

    /* 3. Missing DAYTONA.INI. */
    snprintf(p, sizeof p, "%s/daytona.ini", docs);
    unlink(p);
    g_guide_calls = 0; g_fix_mode = 3; g_allow_retry = 1;
    got = daytona_platform_game_dir();
    CHECK(g_guide_calls == 1, "guide shown for missing INI");
    CHECK(strstr(g_reason, "DAYTONA.INI") != NULL, "reason names DAYTONA.INI");
    CHECK(got && !strcmp(got, docs), "complete after INI added");

    /* 4. Game files in Documents/game/ are found without showing the guide. */
    unlink(p);
    snprintf(p, sizeof p, "%s/daytona.exe", docs); unlink(p);
    snprintf(p, sizeof p, "%s/res_usa.dll", docs); unlink(p);
    snprintf(p, sizeof p, "%s/course0.bin", docs); unlink(p);
    mkdir(sub, 0755);
    touch(sub, "DAYTONA.EXE", "x");
    touch(sub, "RES_USA.DLL", "x");
    touch(sub, "DAYTONA.INI", "[Input]\n");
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

    /* 6. Save root is Documents (save dir appends daytona_recomp). */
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
