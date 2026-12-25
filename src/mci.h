/*
 * MCI CD audio device for the Daytona recompilation (see mci.c).
 *
 * The game drives the CD player through mciSendCommandA with a four-argument
 * stdcall frame, so the shim in imports.c stays responsible for RET().
 */
#ifndef DAYTONA_MCI_H
#define DAYTONA_MCI_H

#include <stdint.h>

/* Handle one mciSendCommandA call. Returns the MCI error code for eax. */
uint32_t daytona_mci_send_command_a(uint32_t dev, uint32_t msg, uint32_t flags, uint32_t parms);

/* Scan the virtual CD directory once at startup, so the first MCI_OPEN
 * already knows whether a disc is present. */
void daytona_mci_startup(void);

/* The music bus gain, 0..1, as the settings menu sets it. Applies to the
 * stream playing now and to every track that follows. */
void daytona_mci_set_gain(float gain);

#endif
