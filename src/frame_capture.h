#ifndef DAYTONA_FRAME_CAPTURE_H
#define DAYTONA_FRAME_CAPTURE_H

/* Optional host-side frame checkpoints. Enabled by DAYTONA_CAPTURE_DIR.
 * Writes P6 PPM files plus a frames.jsonl manifest from the DirectDraw
 * primary surface exposed by win32hle's hle_dd_frame(). */
void daytona_frame_capture_start(void);
void daytona_frame_capture_stop(void);

#endif
