#ifndef DAYTONA_PLATFORM_H
#define DAYTONA_PLATFORM_H

/* The little that differs between launch environments.
 *
 * Desktop: the player passes the game directory (or sets DAYTONA_GAME_DIR),
 * and the save directory follows XDG / HOME. Both return NULL on desktop so
 * main.c and paths.c keep their existing behaviour.
 *
 * Android: the game is imported into <external files>/game (or <internal>/game)
 * by the platform shell, and saves go to <external files>/daytona_recomp.
 * iOS: the game is copied into Documents/ via the Files app, and saves go to
 * Documents/daytona_recomp.
 */

/* Directory holding the player's imported DAYTONA.EXE, or NULL if the host
 * should use its own argument / environment / default. */
const char *daytona_platform_game_dir(void);

/* Platform default for the save directory's parent, or NULL to fall back to
 * DAYTONA_SAVE_DIR / XDG / HOME. */
const char *daytona_platform_save_root(void);

/* Android: forward stdout/stderr to logcat. No-op elsewhere. */
void daytona_platform_log_init(void);

#endif
