/*
 * Linux host for the Daytona USA static recompilation.
 *
 * Usage: daytona_recomp <game-directory>
 *
 * The game directory is mapped as guest C:. Both PE images are mapped at
 * their original VAs, their IATs are bound to win32hle shims, and the lifted
 * CRT entry is called as guest code. No Wine and no emulator are involved.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "win32hle.h"
#include "pe_loader.h"
#include "host.h"
#include "import_bridge.h"
#include "image_layout.h"
#include "mci.h"
#include "game_menu.h"
#include "gamepad.h"
#include "input_bridge.h"
#include "paths.h"
#include "platform.h"
#include "touch_pad.h"
#include "vm_handlers.h"

#if defined(__ANDROID__) || defined(DAYTONA_IOS)
/* Android: SDLActivity loads libmain.so and dlsym()s "SDL_main". iOS: SDL
 * provides main() (UIKit's run loop) and calls SDL_main. The header renames
 * main() for those two platforms only; desktop entry points are unchanged. */
#include <SDL2/SDL_main.h>
#define DAYTONA_MOBILE 1
# define DAYTONA_WANT_WINDOW 1
#else
#include "remote_input.h"
#include "frame_capture.h"
# define DAYTONA_WANT_WINDOW (getenv("DAYTONA_INTERACTIVE") != NULL)
#endif

static pe_image g_dll;

/* CMake bakes in -DDAYTONA_ORIGINAL_DIR as this, so a binary configured against
 * a copy of the game runs with no arguments. */
#ifndef DAYTONA_DEFAULT_GAME_DIR
#define DAYTONA_DEFAULT_GAME_DIR ""
#endif

/* src/crash_report.c: signal handler that prints the guest registers and a
 * symbolized host backtrace, so headless crashes leave something to read. */
extern void daytona_install_crash_reporter(void);

int main(int argc, char **argv)
{
    char game_root[1024];
    char exe_path[1024];
    char dll_path[1024];
    char guest_dll[1024];
    const char *game_arg;

    daytona_platform_log_init();

    /* A game directory is not something this project ships: the player
     * supplies DAYTONA.EXE and RES_USA.DLL from their own copy. On desktop it
     * comes from the command line, DAYTONA_GAME_DIR, the build-time directory,
     * or ./game. On mobile the platform shell locates the imported copy. */
    game_arg = argc >= 2 && argv && argv[1] ? argv[1] : getenv("DAYTONA_GAME_DIR");
#ifdef DAYTONA_MOBILE
    if (!game_arg || !*game_arg)
        game_arg = daytona_platform_game_dir();
#else
    if ((!game_arg || !*game_arg) && *DAYTONA_DEFAULT_GAME_DIR)
        game_arg = DAYTONA_DEFAULT_GAME_DIR;
#endif
    if (!game_arg || !*game_arg) {
        fprintf(stderr,
                "usage: %s <game-directory>\n"
                "       or set DAYTONA_GAME_DIR, or put the files in ./game\n"
                "The directory must hold DAYTONA.EXE and RES_USA.DLL from the\n"
                "original Windows release; they are not part of this project.\n",
                argv[0] ? argv[0] : "daytona_recomp");
        return 64;
    }

    /* One absolute path from here on: everything below chdir()s into it, and a
     * relative argument would then resolve against the wrong directory (the
     * pe loader would look for game/DAYTONA.EXE inside game/). realpath() also
     * settles a symlinked install, so the overlay's base and the cwd are the
     * same tree. */
    {
        char *root = realpath(game_arg, NULL);
        if (!root) {
            fprintf(stderr, "daytona: no such game directory: %s\n", game_arg);
            return 64;
        }
        if (strlen(root) >= sizeof game_root) {
            fprintf(stderr, "daytona: game path too long\n");
            free(root);
            return 64;
        }
        snprintf(game_root, sizeof game_root, "%s", root);
        free(root);
    }

    daytona_install_crash_reporter();

    hle_set_drive('C', game_root);
    chdir(game_root); /* the game opens assets relative to ".\" */
    /* mci.c looks for a virtual CD under $DAYTONA_CD_DIR, or <game>/cdda. */
    setenv("DAYTONA_GAME_DIR", game_root, 1);

    /* The two files are matched without regard to case, as they would be on
     * Windows: a copy installed as "daytona.exe" from a case-insensitive
     * medium is a working install, not a broken one. */
    if (!daytona_path_ci(game_root, "DAYTONA.EXE", exe_path, sizeof exe_path) ||
        !daytona_path_ci(game_root, "RES_USA.DLL", dll_path, sizeof dll_path)) {
        fprintf(stderr,
                "daytona: %s must hold DAYTONA.EXE and RES_USA.DLL from the\n"
                "         original Windows release; they are not part of this\n"
                "         project. File names are matched without regard to case.\n",
                game_root);
        return 64;
    }

    /* The save block the game writes, and the DAYTONA.INI it rewrites, belong
     * to the player rather than to the install: win32hle sends every write
     * under the game directory to the data directory, and reads look there
     * first and fall back to the game's copy - so a save left in the install by
     * an earlier run (or by the Windows release) is still found, and the first
     * write from here on lands in the player's own directory. The game itself
     * is untouched: it still opens "DAYTONA.DAT" and "./DAYTONA.INI". */
    {
        const char *save = daytona_save_dir();
        hle_set_overlay(game_root, save);
        fprintf(stderr, "[save] %s\n", save);
    }

    /* Read the player's [Input] key map (overlay-aware) and let gamepad/touch
     * sources inject the same VKs through hle_input_key_state(). */
    daytona_input_bridge_init();
    daytona_gamepad_init();
    daytona_touch_pad_init();

    recomp_host_init();
    daytona_register_missing_shims();

    if (recomp_host_boot_permissive(exe_path)) {
        fprintf(stderr, "daytona: could not map DAYTONA.EXE\n");
        return 2;
    }

    /* Repoint the imports that need title-specific behaviour. The slot VAs come
     * from the pinned release's IAT; tools/gen_import_bridge.py lists them per
     * build (config/import_bridge.json, generated locally). */
    {
        static const struct {
            uint32_t iat_va;
            const char *original;
            const char *override;
        } patches[] = {
            { 0x011D84A0u, "MessageBoxA",   "daytona_MessageBoxA" },
            { 0x011D83ECu, "GetDriveTypeA", "daytona_GetDriveTypeA" },
            { 0x011D83E8u, "_lopen",        "daytona__lopen" },
            { 0x011D83F0u, "_lclose",       "daytona__lclose" },
            { 0x011D8444u, "CreateFileA",   "daytona_CreateFileA" },
        };
        for (size_t i = 0; i < sizeof patches / sizeof patches[0]; ++i) {
            uint32_t orig = hle_resolve(patches[i].original);
            uint32_t repl = hle_resolve(patches[i].override);
            if (orig && repl) {
                daytona_set_original(patches[i].original, orig);
                MEM32(patches[i].iat_va) = repl;
                fprintf(stderr, "[host] patched %s -> %s\n",
                        patches[i].original, patches[i].override);
            }
        }
    }

    if (recomp_pe_map(dll_path, &g_dll) != 0) {
        fprintf(stderr, "daytona: could not map RES_USA.DLL\n");
        return 3;
    }    hle_guest_path(dll_path, guest_dll, sizeof guest_dll);
    hle_module_add(guest_dll, g_dll.base, g_dll.resource_rva, g_dll.resource_size, 0);
    fprintf(stderr, "[host] %s mapped at 0x%08X, %d unresolved imports\n",
            guest_dll, g_dll.base, recomp_pe_bind(&g_dll, hle_resolve_or_stub));

    daytona_mci_startup();

    /* The original mixes up to 64 DirectSound buffers with no headroom, so a
     * busy moment (a crash, several cars passing) clips. That is what the
     * hardware did too, so 1.0 stays the default; DAYTONA_MASTER_GAIN lets a
     * listener trade level for headroom. */
    {
        const char *gain = getenv("DAYTONA_MASTER_GAIN");
        if (gain && *gain)
            hle_dsound_set_master(strtof(gain, NULL));
    }

#ifndef DAYTONA_MOBILE
    daytona_frame_capture_start();
#endif

    /* Human-in-the-loop mode: open an SDL window and pump real keyboard/mouse
     * events into win32hle. Headless desktop smoke runs leave this unset;
     * mobile builds always open the window. */
    if (DAYTONA_WANT_WINDOW) {
        if (hle_screen_open("Daytona USA - recomp", 0, 0) != 0) {
            fprintf(stderr, "daytona: could not open interactive display\n");
            return 4;
        }
        /* Xvfb has no usable XFixes pointer barrier; keep the pointer absolute. */
        hle_screen_confine(0);
        /* A tap of Alt or F10 opens the settings menu over the picture. */
        daytona_menu_install();
    }
    /* Unconditional: the VM opcode handlers are needed even in headless runs. */
    daytona_vm_handlers_init();

#ifndef DAYTONA_MOBILE
    /* Browser-driven testing: accepts key events over a localhost socket and
     * feeds them through hle_input_key(), the same path the scripted input
     * tests use. XTEST cannot drive this port, so this replaces VNC. */
    daytona_remote_input_start();
#endif

    int rc = (int)recomp_host_run();

#ifndef DAYTONA_MOBILE
    daytona_remote_input_stop();
    daytona_frame_capture_stop();
#endif
    return rc;
}
