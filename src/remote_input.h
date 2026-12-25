#ifndef DAYTONA_REMOTE_INPUT_H
#define DAYTONA_REMOTE_INPUT_H

/* Line-protocol keyboard bridge used by interactive browser sessions.
 * Start after the game is up; both calls are no-ops unless DAYTONA_INPUT_PORT
 * names a port. */
void daytona_remote_input_start(void);
void daytona_remote_input_stop(void);

#endif
