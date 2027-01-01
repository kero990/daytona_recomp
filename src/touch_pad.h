#ifndef DAYTONA_TOUCH_PAD_H
#define DAYTONA_TOUCH_PAD_H

/* Bit i of `bits` is DAYTONA_ACT_* (LEFT, RIGHT, UP, DOWN, ACCEL, BREAK,
 * V1, V2, V3, V4, ENTER), matching TouchPad.java on Android. Call with 0 to
 * release all touch actions (e.g. on pause or when a controller takes over). */
void daytona_touch_set_bits(int bits);
int  daytona_touch_get_bits(void);

/* Register the touch source's poller. On iOS this also attaches the UIKit
 * overlay to SDL's window once it exists. Call after
 * daytona_input_bridge_init(). */
void daytona_touch_pad_init(void);

/* Queue a host-menu tap (the same F10 the gamepad's Back/long Start sends) for
 * the next input poll; the overlay's MENU button uses it. */
void daytona_touch_request_menu(void);

/* On-screen controls visibility mode (settings menu: Touch Controls). */
enum {
    DAYTONA_TOUCH_AUTO = 0,   /* show until a controller is used */
    DAYTONA_TOUCH_ON   = 1,   /* always show */
    DAYTONA_TOUCH_OFF  = 2    /* never show */
};

/* Steering control shape (settings menu: Touch Steering). The game only takes
 * digital left/right from the keyboard bridge, so both shapes produce the
 * same LEFT/RIGHT actions; D-Pad is the default and drops the old 8-way knob.
 * DAYTONA_TOUCH_STEER_STICK keeps the 8-way knob (which also emits UP/DOWN). */
enum {
    DAYTONA_TOUCH_STEER_DPAD  = 0,
    DAYTONA_TOUCH_STEER_STICK = 1
};

/* Read the platform's persisted mode (AUTO when unknown). */
int  daytona_touch_mode_query(void);
/* Cached mode last set by daytona_touch_set_mode(). */
int  daytona_touch_get_mode(void);
/* Push the mode to the platform UI and persist it there. */
void daytona_touch_set_mode(int mode);
/* Steering shape: same query/set contract as the mode above (D-Pad default). */
int  daytona_touch_steer_query(void);
int  daytona_touch_get_steer(void);
void daytona_touch_set_steer(int steer);
/* A controller was used: in AUTO the touch controls step aside. */
void daytona_touch_controller_used(void);
/* Open the Android on-screen layout editor (no-op elsewhere). */
void daytona_touch_open_editor(void);

#endif
