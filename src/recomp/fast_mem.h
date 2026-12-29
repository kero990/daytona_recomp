/*
 * Optional fast guest-memory access macros and profiling hooks for the lift.
 *
 * pcrecomp's recomp_types.h declares MEM8/16/32/64/F/D as volatile accesses.
 * That is the safe default for a lifter shared with DOS/Windows 9x hosts, but
 * on this host it defeats register allocation in the 35 MB of generated code:
 * every guest register/memory read becomes a forced load and every write a
 * forced store, even between two adjacent instructions in one basic block.
 *
 * Force-include this header (-include src/recomp/fast_mem.h) so that
 * recomp_types.h is pulled in once, under its include guard, before the
 * generated source. With DAYTONA_FAST_MEMORY the MEM* macros are replaced by
 * plain accesses. All guest memory still goes through ADDR(), and every
 * RECOMP_CALL is an opaque external call, so the compiler must assume calls
 * may read/write any guest address. Compile with -fno-strict-aliasing to keep
 * 8/16/32-bit views of guest memory consistent.
 *
 * RECOMP_FUNC_EXIT() marks every function exit after tools/local_regs.py has
 * upgraded the lift to RECOMP_LOCAL_REGS; it is a no-op unless DAYTONA_PROFILE
 * is enabled.
 */
#ifndef DAYTONA_FAST_MEM_H
#define DAYTONA_FAST_MEM_H

#define RECOMP_GENERATED_CODE
#include "recomp_types.h"

#ifdef DAYTONA_FAST_MEMORY
#undef MEM8
#undef MEM16
#undef MEM32
#undef MEM64
#undef MEMF
#undef MEMD

/* Guest memory is one byte array viewed at 8/16/32/64-bit and float/double
 * widths. may_alias tells the compiler these views alias each other (and any
 * other pointer into guest memory) while still allowing it to keep the local
 * guest registers / x87 stack in host registers across MEM stores. */
typedef uint8_t  __attribute__((may_alias, aligned(1))) daytona_mem8;
typedef uint16_t __attribute__((may_alias, aligned(1))) daytona_mem16;
typedef uint32_t __attribute__((may_alias, aligned(1))) daytona_mem32;
typedef uint64_t __attribute__((may_alias, aligned(1))) daytona_mem64;
typedef float    __attribute__((may_alias, aligned(1))) daytona_memf;
typedef double   __attribute__((may_alias, aligned(1))) daytona_memd;

#define MEM8(addr)   (*(daytona_mem8  *)ADDR(addr))
#define MEM16(addr)  (*(daytona_mem16 *)ADDR(addr))
#define MEM32(addr)  (*(daytona_mem32 *)ADDR(addr))
#define MEM64(addr)  (*(daytona_mem64 *)ADDR(addr))
#define MEMF(addr)   (*(daytona_memf  *)ADDR(addr))
#define MEMD(addr)   (*(daytona_memd  *)ADDR(addr))
#endif

#ifdef DAYTONA_PROFILE
extern void daytona_profile_enter(uint32_t va);
extern void daytona_profile_exit(void);
#undef RECOMP_ENTER
#define RECOMP_ENTER(va) do { g_cur_func = (va); RECOMP_FLAGS_IN(); daytona_profile_enter(va); } while (0)
#define RECOMP_FUNC_EXIT() daytona_profile_exit()
#else
#define RECOMP_FUNC_EXIT() ((void)0)
#endif

#endif
