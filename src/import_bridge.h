/* Project-local Win32 shims. Hand-maintained: tools/gen_import_bridge.py
 * writes a candidate copy (--header) to diff against when the import set
 * changes, but this header is part of the source, not of the lift. */
#ifndef DAYTONA_IMPORT_BRIDGE_H
#define DAYTONA_IMPORT_BRIDGE_H

#include <stdint.h>

/* Prototypes for the shims win32hle does not register yet.
 * Each is a recomp_func_t: stdcall args are read from g_esp with A32/APTR.
 */

/* Project overrides of already-covered imports. */
void daytona_GetDriveTypeA(void);  /* GetDriveTypeA */
void daytona_MessageBoxA(void);  /* MessageBoxA */
void daytona_set_messagebox_original(uint32_t va);
void daytona__lclose(void);  /* _lclose */
void daytona__lopen(void);  /* _lopen */
void daytona_set_original(const char *name, uint32_t va);

/* Register the project-local shims before binding the guest IATs. */
int daytona_register_missing_shims(void);

#endif /* DAYTONA_IMPORT_BRIDGE_H */
