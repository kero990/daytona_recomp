#ifndef DAYTONA_PATHS_H
#define DAYTONA_PATHS_H

#include <stddef.h>

/* The game directory: $DAYTONA_GAME_DIR, which main.c sets from its argument.
 * It is absolute by the time anything else asks for it. */
const char *daytona_game_dir(void);

/* Where the player's own files go: the save block the game writes, the
 * DAYTONA.INI it rewrites, and this host's settings. Absolute, created on first
 * call, never NULL. See src/paths.c for the search order. */
const char *daytona_save_dir(void);

/* dir/name as Windows would find it: exact case first, then any case. Returns
 * 1 and the resolved path when something is there, 0 when not. name is a single
 * path component (that is all this port needs). */
int daytona_path_ci(const char *dir, const char *name, char *out, size_t n);

#endif
