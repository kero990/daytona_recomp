#ifndef DAYTONA_GAMEPAD_H
#define DAYTONA_GAMEPAD_H

/* SDL GameController -> DAYTONA.INI [Input] actions, following re3-recomp's
 * re3_pad.c polling design. Registers with daytona_input_register_poll() so
 * the bridge merges pad, touch and script sources into one set of VKs. */
void daytona_gamepad_init(void);

#endif
