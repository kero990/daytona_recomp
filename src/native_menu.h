#ifndef DAYTONA_NATIVE_MENU_H
#define DAYTONA_NATIVE_MENU_H

/* Native mobile drawer backend for hle_screen_menu (Android/iOS).
 *
 * The C side keeps only the open flag and the current callback; navigation
 * stacks inside sub-menus live entirely in the native UI, which receives the
 * whole hle_menu_item_t tree as JSON:
 *   [ {"sep":1}, {"label":"...", "l":"中文", "h":"F11", "id":1000, "c":1,
 *                 "sub":[ ... ]}, ... ]
 *
 * Events from native UI threads are pushed into an SPSC ring and consumed on
 * the game loop thread via daytona_input_register_poll():
 *   - daytona_native_menu_post_choose(id): a leaf row was tapped.  Mirrors the
 *     desktop menu_choose(): mark closed, then call chosen(id) on the game
 *     thread (which may re-open the menu, e.g. key-capture prompt or refresh).
 *   - daytona_native_menu_notify_closed(): drawer dismissed by the user
 *     (back key / backdrop / close button).  Clears the open flag without
 *     invoking chosen(), just like clicking outside the desktop menu.
 */

void daytona_native_menu_install(void);
void daytona_native_menu_post_choose(int id);
void daytona_native_menu_notify_closed(void);

/* Implemented per platform: Android in native_menu.c (JNI), iOS in
 * daytona_ios_menu.m, and stubbed in the desktop unit test. */
void daytona_native_menu_show_ui(const char *json);
void daytona_native_menu_hide_ui(void);

#endif /* DAYTONA_NATIVE_MENU_H */
