/*
 * The Alt menu (see game_menu.c): the original Win32 menu bar's functions,
 * plus the settings this build owns, in one popup over the picture.
 */
#ifndef DAYTONA_GAME_MENU_H
#define DAYTONA_GAME_MENU_H

/* Call after the window is open. Installs the Alt/F10 key hook, loads the
 * saved settings and applies them. */
void daytona_menu_install(void);

#endif
