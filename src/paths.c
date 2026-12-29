/*
 * Where the player's own files live, and how this port finds the game's.
 *
 * Two problems, one file:
 *
 *   - The 1996 release writes its save block next to DAYTONA.EXE, because it
 *     passes a bare "DAYTONA.DAT" to CreateFileA and lets Windows resolve it
 *     against the current directory. That was fine on a single-user C:\GAME
 *     install in 1996; on a read-only /usr/share or a shared multiuser box it
 *     is not. daytona_save_dir() names the directory this port writes to
 *     instead (XDG data dir by default), and main.c hands it to win32hle as an
 *     overlay so the game's own writes land there without touching its code.
 *
 *   - Windows resolves paths without regard to case; Linux, macOS and Android
 *     do not. win32hle already matches guest path components without case, but
 *     this host's own file opens (the EXE/DLL it maps, the INI the menu edits)
 *     would still fail on a copy installed as "daytona.exe". daytona_path_ci()
 *     is the same rule for the host side.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

#include "paths.h"
#include "platform.h"

#define PATH_MAX_LOCAL 1024

static char s_save_dir[PATH_MAX_LOCAL];
static int s_save_ready;

static int mkdir_p(const char *path)
{
    char tmp[PATH_MAX_LOCAL];
    size_t len = strlen(path);
    if (len == 0 || len >= sizeof tmp)
        return -1;
    memcpy(tmp, path, len + 1);
    for (size_t i = 1; i < len; ++i) {
        if (tmp[i] != '/')
            continue;
        tmp[i] = 0;
        if (mkdir(tmp, 0755) != 0 && errno != EEXIST)
            return -1;
        tmp[i] = '/';
    }
    if (mkdir(tmp, 0755) != 0 && errno != EEXIST)
        return -1;
    return 0;
}

/* The directory the game's save block, its rewritten DAYTONA.INI and this
 * host's settings go to.
 *
 *   DAYTONA_SAVE_DIR          exact directory, made if missing. "." keeps
 *                             everything beside the game (portable install).
 *   platform save root        Android external files / iOS Documents (mobile).
 *   $XDG_DATA_HOME            per the spec, when it is an absolute path.
 *   ~/.local/share            otherwise.
 *   the game directory        last resort: no HOME, no XDG.
 *
 * A relative XDG_DATA_HOME is ignored, as the specification asks. The result is
 * absolute and exists by the time this returns (unless nothing is writable at
 * all, in which case the game's directory is returned and the save fails the
 * way it did in 1996). */
const char *daytona_save_dir(void)
{
    if (s_save_ready)
        return s_save_dir;

    const char *env = getenv("DAYTONA_SAVE_DIR");
    const char *plat = daytona_platform_save_root();
    const char *home = getenv("HOME");
    const char *xdg = getenv("XDG_DATA_HOME");
    char buf[PATH_MAX_LOCAL];

    if (env && *env) {
        snprintf(buf, sizeof buf, "%s", env);
    } else if (plat && *plat) {
        snprintf(buf, sizeof buf, "%s/daytona_recomp", plat);
    } else if (xdg && xdg[0] == '/') {
        snprintf(buf, sizeof buf, "%s/daytona_recomp", xdg);
    } else if (home && *home) {
        snprintf(buf, sizeof buf, "%s/.local/share/daytona_recomp", home);
    } else {
        snprintf(buf, sizeof buf, "%s", daytona_game_dir());
        mkdir_p(buf);
        snprintf(s_save_dir, sizeof s_save_dir, "%s", buf);
        s_save_ready = 1;
        return s_save_dir;
    }

    mkdir_p(buf);

    /* An absolute path is what the overlay code and its realpath() want. The
     * directory exists by now, so this succeeds unless the tree is unwritable,
     * in which case the unresolved string is still better than nothing.
     * realpath(buf, NULL) lets libc allocate the buffer: Android's fortify
     * headers reject a fixed-size buffer smaller than its PATH_MAX. */
    char *real = realpath(buf, NULL);
    if (real) {
        snprintf(s_save_dir, sizeof s_save_dir, "%s", real);
        free(real);
    } else {
        char cwd[PATH_MAX_LOCAL];
        if (buf[0] != '/' && getcwd(cwd, sizeof cwd)) {
            size_t cl = strlen(cwd), bl = strlen(buf);
            if (cl + 1 + bl < sizeof s_save_dir) {
                memcpy(s_save_dir, cwd, cl);
                s_save_dir[cl] = '/';
                memcpy(s_save_dir + cl + 1, buf, bl + 1);
            } else {
                snprintf(s_save_dir, sizeof s_save_dir, "%s", buf);
            }
        } else {
            snprintf(s_save_dir, sizeof s_save_dir, "%s", buf);
        }
        fprintf(stderr, "[save] cannot use %s (%s): writes will fail\n",
                s_save_dir, strerror(errno));
    }
    s_save_ready = 1;
    return s_save_dir;
}

const char *daytona_game_dir(void)
{
    const char *d = getenv("DAYTONA_GAME_DIR");   /* main.c exports it */
    return d && *d ? d : ".";
}

int daytona_path_ci(const char *dir, const char *name, char *out, size_t n)
{
    char cand[PATH_MAX_LOCAL];

    /* As spelled first: the common case, and it keeps a directory holding both
     * "Readme.txt" and "README.TXT" predictable. */
    snprintf(cand, sizeof cand, "%s/%s", dir, name);
    if (access(cand, F_OK) == 0) {
        snprintf(out, n, "%s", cand);
        return 1;
    }

    DIR *d = opendir(dir);
    if (!d)
        return 0;
    struct dirent *e;
    int found = 0;
    while (!found && (e = readdir(d))) {
        if (strcasecmp(e->d_name, name))
            continue;
        snprintf(cand, sizeof cand, "%s/%s", dir, e->d_name);
        if (access(cand, F_OK) == 0) {
            snprintf(out, n, "%s", cand);
            found = 1;
        }
    }
    closedir(d);
    return found;
}
