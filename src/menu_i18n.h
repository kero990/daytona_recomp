#ifndef DAYTONA_MENU_I18N_H
#define DAYTONA_MENU_I18N_H

#include <stddef.h>

/* Translate a game_menu.c item label into Simplified Chinese for the native
 * mobile drawer.  The English labels themselves (and their INI keys / internal
 * scaling values) are never modified; callers fall back to the original label
 * when this returns 0.
 *
 * Returns 1 if a translation was written to out, 0 if out received a copy of
 * label unchanged (still always NUL-terminated). */
int daytona_menu_label_zh(const char *label, char *out, size_t n);

/* Same for key-capture prompt labels ("Press a key for Left (Esc cancels)"). */
int daytona_menu_prompt_zh(const char *label, char *out, size_t n);

#endif /* DAYTONA_MENU_I18N_H */
