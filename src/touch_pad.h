#ifndef DAYTONA_TOUCH_PAD_H
#define DAYTONA_TOUCH_PAD_H

/* Bit i of `bits` is DAYTONA_ACT_* (LEFT, RIGHT, UP, DOWN, ACCEL, BREAK,
 * V1, V2, V3, V4), matching TouchPad.java on Android. Call with 0 to release
 * all touch actions (e.g. on pause or when a controller takes over). */
void daytona_touch_set_bits(int bits);
int  daytona_touch_get_bits(void);

/* Register the touch source's poller. On iOS this also attaches the UIKit
 * overlay to SDL's window once it exists. Call after
 * daytona_input_bridge_init(). */
void daytona_touch_pad_init(void);

/* Queue a host-menu tap (the same F10 the gamepad's Start/Back sends) for
 * the next input poll; the overlay's MENU button uses it. */
void daytona_touch_request_menu(void);

#endif
