#ifndef DAYTONA_INPUT_BRIDGE_H
#define DAYTONA_INPUT_BRIDGE_H

/* The ten remappable actions in DAYTONA.INI [Input] (order matches the key
 * table), plus ENTER: the fixed VK_RETURN the game reads directly for its
 * start/confirm prompts even though it is not one of the ten bindings. */
enum {
    DAYTONA_ACT_LEFT = 0, DAYTONA_ACT_RIGHT, DAYTONA_ACT_UP, DAYTONA_ACT_DOWN,
    DAYTONA_ACT_ACCEL, DAYTONA_ACT_BREAK,
    DAYTONA_ACT_V1, DAYTONA_ACT_V2, DAYTONA_ACT_V3, DAYTONA_ACT_V4,
    DAYTONA_ACT_ENTER,
    DAYTONA_ACT_COUNT
};

/* Independent sources; an action is down when ANY source holds it. */
enum {
    DAYTONA_SRC_GAMEPAD = 0, DAYTONA_SRC_TOUCH, DAYTONA_SRC_SCRIPT,
    DAYTONA_SRC_COUNT
};

/* Read DAYTONA.INI [Input] through win32hle's overlay-aware path/profile API
 * and wire daytona_input_poll() as hle_screen_poll_hook. Call after
 * hle_set_overlay() so a player's edited key map in the save directory wins. */
void daytona_input_bridge_init(void);

/* Set or release one source's action; takes effect on the next poll. */
void daytona_input_set(int source, int action, int down);
void daytona_input_clear(int source);

/* Which virtual key an action is bound to (0 if invalid/unbound). */
int  daytona_input_action_vk(int action);

/* Change an action's VK at runtime (menu key rebinding), so gamepad/touch/script
 * sources keep driving the action at its new VK. Committed VKs are reconciled on
 * the next poll, releasing the old one if no held action still wants it. */
void daytona_input_set_action_vk(int action, int vk);
int  daytona_input_action_down(int action);

/* Register a source poller (gamepad, touch) called by daytona_input_poll()
 * before it merges the sources. Returns 0 when the table is full. */
int  daytona_input_register_poll(void (*fn)(void));

/* Registered as hle_screen_poll_hook: poll sources, merge them and commit
 * synthetic VKs to hle_input_key_state(). Physical keys are never cleared. */
void daytona_input_poll(void);

#endif
