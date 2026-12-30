/*
 * Platform-specific file locations and diagnostics.
 *
 * Mobile packages ship no copyrighted game data. The player imports a legal
 * copy once:
 *   Android: the shell's SAF importer copies it to <external files>/game
 *            (or the user pushes it there); this file finds it and the save
 *            directory beside it.
 *   iOS:     the user copies it to Documents/ (Files app / Finder sharing).
 *
 * The directory is checked with daytona_path_ci so a copy made on a
 * case-insensitive filesystem still works on Linux/Android/iOS.
 */
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "paths.h"
#include "platform.h"

#if defined(__ANDROID__) || defined(DAYTONA_IOS)

static char s_platform_game[1400];
static char s_platform_save[1400];

/* Does `dir` (or one immediate child of it, when users pick the parent
 * folder) contain both files the port needs to boot? */
static int find_game_in(const char *root, char *out, size_t outsz)
{
    char dir[1400], exe[1400], dll[1400];
    DIR *d;
    struct dirent *e;

    if (!root || !*root)
        return 0;
    if (snprintf(dir, sizeof dir, "%s", root) >= (int)sizeof dir)
        return 0;
    if (daytona_path_ci(dir, "DAYTONA.EXE", exe, sizeof exe) &&
        daytona_path_ci(dir, "RES_USA.DLL", dll, sizeof dll)) {
        snprintf(out, outsz, "%s", dir);
        return 1;
    }
    d = opendir(dir);
    if (!d)
        return 0;
    while ((e = readdir(d))) {
        if (e->d_name[0] == '.')
            continue;
        if (snprintf(dir, sizeof dir, "%s/%s", root, e->d_name) >= (int)sizeof dir)
            continue;
        if (daytona_path_ci(dir, "DAYTONA.EXE", exe, sizeof exe) &&
            daytona_path_ci(dir, "RES_USA.DLL", dll, sizeof dll)) {
            closedir(d);
            snprintf(out, outsz, "%s", dir);
            return 1;
        }
    }
    closedir(d);
    return 0;
}

/* The two EXEs plus COURSE0.BIN are required to boot.  DAYTONA.INI and
 * DAYTONA.DAT are written by the game itself on first run (verified without
 * either file), so they are NOT required from the player's import. */
static const char *incomplete_game_data(const char *dir)
{
    char p[1400];
    if (!dir || !*dir)
        return "找不到游戏目录";
    if (!daytona_path_ci(dir, "DAYTONA.EXE", p, sizeof p) ||
        !daytona_path_ci(dir, "RES_USA.DLL", p, sizeof p))
        return "缺少 DAYTONA.EXE 或 RES_USA.DLL";
    if (!daytona_path_ci(dir, "COURSE0.BIN", p, sizeof p))
        return "缺少赛道数据文件 COURSE0.BIN";
    return NULL;
}

/* Find a complete installation directly in root or one child folder. */
static int find_complete_game(const char *root, char *out, size_t outsz, const char **why)
{
    char candidate[1400];
    if (root && *root) {
        if (find_game_in(root, candidate, sizeof candidate)) {
            const char *bad = incomplete_game_data(candidate);
            if (!bad) {
                snprintf(out, outsz, "%s", candidate);
                return 1;
            }
            if (why) *why = bad;
        } else if (why) {
            *why = NULL;
        }
    }
    return 0;
}

#endif

#if defined(__ANDROID__)

#include <SDL2/SDL.h>
#include <jni.h>
#include <android/log.h>
#include <pthread.h>

/* Android's stdout/stderr go nowhere useful by default. Pipe them into
 * logcat so the same fprintf diagnostics works as on the desktop. */
static int g_log_pipe[2] = { -1, -1 };

static void *log_reader(void *arg)
{
    char buf[1024];
    ssize_t n;
    (void)arg;
    while ((n = read(g_log_pipe[0], buf, sizeof buf - 1)) > 0) {
        char *p, *nl;
        buf[n] = 0;
        while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r'))
            buf[--n] = 0;
        p = buf;
        while ((nl = strchr(p, '\n'))) {
            *nl = 0;
            __android_log_print(ANDROID_LOG_INFO, "daytona_recomp", "%s", p);
            p = nl + 1;
        }
        if (*p)
            __android_log_print(ANDROID_LOG_INFO, "daytona_recomp", "%s", p);
    }
    return NULL;
}

/* --- first-run game import (SDLActivity.java / GameImporter.java) --------- */
enum { GI_IDLE = 0, GI_RUNNING = 1, GI_DONE = 2, GI_FAILED = 3, GI_CANCELLED = 4 };

static int gi_request(JNIEnv *env, jobject activity, const char *reason)
{
    jclass cls = (*env)->GetObjectClass(env, activity);
    jmethodID mid;
    jstring jreason = NULL;
    if (!cls)
        return -1;
    mid = (*env)->GetStaticMethodID(env, cls, "requestGameImport", "(Ljava/lang/String;)V");
    if (!mid) {
        (*env)->ExceptionClear(env);
        mid = (*env)->GetStaticMethodID(env, cls, "requestGameImport", "()V");
        if (mid)
            (*env)->CallStaticVoidMethod(env, cls, mid);
        (*env)->DeleteLocalRef(env, cls);
        return mid ? 0 : -1;
    }
    if (reason && *reason)
        jreason = (*env)->NewStringUTF(env, reason);
    (*env)->CallStaticVoidMethod(env, cls, mid, jreason);
    if (jreason)
        (*env)->DeleteLocalRef(env, jreason);
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        (*env)->DeleteLocalRef(env, cls);
        return -1;
    }
    (*env)->DeleteLocalRef(env, cls);
    return 0;
}

/* Wait on the SDL thread (never the UI thread) for the SAF folder picker and
 * its background copy to finish, up to 30 minutes. */
static int gi_wait(JNIEnv *env, jobject activity, int timeout_ms)
{
    jclass cls = (*env)->GetObjectClass(env, activity);
    jmethodID mid;
    int waited = 0, st = GI_IDLE;
    if (!cls)
        return GI_FAILED;
    mid = (*env)->GetStaticMethodID(env, cls, "gameImportState", "()I");
    if (!mid) {
        (*env)->ExceptionClear(env);
        (*env)->DeleteLocalRef(env, cls);
        return GI_FAILED;
    }
    while (waited < timeout_ms) {
        st = (int)(*env)->CallStaticIntMethod(env, cls, mid);
        if ((*env)->ExceptionCheck(env)) {
            (*env)->ExceptionClear(env);
            st = GI_FAILED;
            break;
        }
        if (st == GI_DONE || st == GI_FAILED || st == GI_CANCELLED)
            break;
        usleep(100000);
        waited += 100;
    }
    (*env)->DeleteLocalRef(env, cls);
    return st;
}

void daytona_platform_log_init(void)
{
    pthread_t th;
    if (g_log_pipe[0] >= 0)
        return;
    if (pipe(g_log_pipe) != 0)
        return;
    dup2(g_log_pipe[1], 1);
    dup2(g_log_pipe[1], 2);
    close(g_log_pipe[1]);
    g_log_pipe[1] = -1;
    if (pthread_create(&th, NULL, log_reader, NULL) == 0)
        pthread_detach(th);
}

static int find_installed_game(const char *ext, const char *intl, const char **why)
{
    char dir[1400];
    if (ext && snprintf(dir, sizeof dir, "%s/game", ext) < (int)sizeof dir &&
        find_complete_game(dir, s_platform_game, sizeof s_platform_game, why))
        return 1;
    if (intl && snprintf(dir, sizeof dir, "%s/game", intl) < (int)sizeof dir &&
        find_complete_game(dir, s_platform_game, sizeof s_platform_game, why))
        return 1;
    return 0;
}

const char *daytona_platform_game_dir(void)
{
    const char *ext = SDL_AndroidGetExternalStoragePath();
    const char *intl = SDL_AndroidGetInternalStoragePath();
    const char *why = NULL;

    if (find_installed_game(ext, intl, &why))
        return s_platform_game;

    /* Missing or incomplete: open the import dialog and keep offering retry
     * until a complete copy lands or the player explicitly exits. */
    for (;;) {
        JNIEnv *env = (JNIEnv *)SDL_AndroidGetJNIEnv();
        jobject activity = (jobject)SDL_AndroidGetActivity();
        int st;
        if (!env || !activity) {
            fprintf(stderr, "[platform] no JNI env / activity for game import\n");
            return NULL;
        }
        if (!why)
            why = "未找到完整游戏文件（需要 DAYTONA.EXE、RES_USA.DLL 和 COURSE0.BIN）";
        __android_log_print(ANDROID_LOG_INFO, "daytona_recomp",
                            "requesting game import: %s (ext=%s)", why, ext ? ext : "(null)");
        if (gi_request(env, activity, why) != 0) {
            fprintf(stderr, "[platform] cannot start the import dialog\n");
            return NULL;
        }
        st = gi_wait(env, activity, 30 * 60 * 1000);
        if (st == GI_CANCELLED || st == GI_IDLE)
            return NULL;
        why = "上次导入未通过完整性检查，请确认文件齐全后重试";
        if (st == GI_DONE) {
            if (find_installed_game(ext, intl, &why))
                return s_platform_game;
            if (!why)
                why = "导入完成但未找到完整游戏目录，请重试";
        }
        fprintf(stderr, "[platform] game import not ready (state %d): %s\n", st, why);
        /* let the dialog re-open with the failure reason */
        usleep(200000);
    }
}

const char *daytona_platform_save_root(void)
{
    const char *ext = SDL_AndroidGetExternalStoragePath();
    const char *intl = SDL_AndroidGetInternalStoragePath();
    if (ext && *ext) {
        snprintf(s_platform_save, sizeof s_platform_save, "%s", ext);
        return s_platform_save;
    }
    if (intl && *intl) {
        snprintf(s_platform_save, sizeof s_platform_save, "%s", intl);
        return s_platform_save;
    }
    return NULL;
}

#elif defined(DAYTONA_IOS)

/* platform/ios/daytona_ios_ui.m (Objective-C, compiled into the app bundle). */
void daytona_ios_log_init(void);
int  daytona_ios_show_import_guide(const char *documents_path, const char *reason);

void daytona_platform_log_init(void) { daytona_ios_log_init(); }

const char *daytona_platform_game_dir(void)
{
    const char *home = getenv("HOME");
    char docs[1400];

    if (!home || !*home ||
        snprintf(docs, sizeof docs, "%s/Documents", home) >= (int)sizeof docs) {
        fprintf(stderr, "[platform] cannot locate the Documents directory\n");
        return NULL;
    }

    /* Imported by the user through the Files app or Finder sharing:
     * Documents/, Documents/game/ or Documents/<one subfolder>/. When nothing
     * usable is there, show the native UIKit guide and re-check on retry. */
    for (;;) {
        const char *why = "未找到完整游戏文件（需要 DAYTONA.EXE、RES_USA.DLL 和 COURSE0.BIN）";
        if (find_complete_game(docs, s_platform_game, sizeof s_platform_game, &why)) {
            fprintf(stderr, "[platform] game files: %s\n", s_platform_game);
            return s_platform_game;
        }
        if (!why)
            why = "未找到完整游戏文件（需要 DAYTONA.EXE、RES_USA.DLL 和 COURSE0.BIN）";
        fprintf(stderr, "[platform] %s (%s)\n", why, docs);
        fflush(stderr);
        if (!daytona_ios_show_import_guide(docs, why))
            return NULL;
    }
}

const char *daytona_platform_save_root(void)
{
    const char *home = getenv("HOME");
    if (home && *home) {
        snprintf(s_platform_save, sizeof s_platform_save, "%s/Documents", home);
        return s_platform_save;
    }
    return NULL;
}

#else

void daytona_platform_log_init(void) {}
const char *daytona_platform_game_dir(void) { return NULL; }
const char *daytona_platform_save_root(void) { return NULL; }

#endif
