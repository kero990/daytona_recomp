/*
 * Unlifted switch cases of DAYTONA.EXE's quad-vertex builder at 0x0043E020.
 *
 * This module keeps its C locals in global slots 0x484A58..0x484AAC. The helper
 * at 0x0043E020 builds a 24-byte vertex record at 0x48C194 (header words plus 8
 * 16-bit coordinates), advances the coordinate cursor at 0x484A68 past the
 * header, and tail-jumps through a 4-entry switch table inline in .text at
 * 0x0043EBCB via `jmp eax` (0x0043EBC9). The four case bodies sit right after
 * that table (0x0043EBDB..0x0043EE62) and end in `ret`. Because no direct `call`
 * names them, the lifter's find_functions() never emitted them, and
 * RECOMP_ITAIL's miss path skipped them silently (plus one fprintf per miss).
 *
 * The four cases write 8 low-16-bit words from slots 0x484A6C..0x484A88 into the
 * record in different cyclic rotations. Skipping them submitted vertices with
 * stale/uninitialized coordinates: in-game this produced giant HUD sprites
 * (e.g. a map-sized "P" badge covering the minimap), distorted trackside quads,
 * ~3,450 ITAIL stderr prints per 95 s run, and heavy CPU per frame. The records
 * are converted and submitted by the polygon emitter at 0x00454FD0. The black
 * course-layout outline below the CONDITION label is a separate, intentional
 * HUD element (verified against reference screenshots).
 *
 * These are clean C equivalents of those four handlers. They operate directly
 * on the global guest registers/flags (which RECOMP_ITAIL's macro refreshes
 * before tail-calling and reloads after a non-musttail return), so they behave
 * identically under both RECOMP_LOCAL_REGS and global-register builds, without
 * depending on compile-time generated-code defines.
 */
#include "win32hle.h"
#include "recomp/fast_mem.h"

static void vm_push_eight(uint32_t va, unsigned first_idx)
{
    uint32_t _cf = g_flag_cf, _flag_a = g_flag_a, _flag_b = g_flag_b;
    uint32_t _flag_k = g_flag_k;

    g_cur_func = va;

    /* Push 8 low-halves of the eight dwords 0x484A6C..0x484A88 (indices 0..7),
     * starting at first_idx and stepping down modulo 8. First word stores at
     * the current VM stack pointer, then pointer -= 2 before each later store. */
    for (unsigned k = 0; k < 8; k++) {
        unsigned idx = (first_idx - k) & 7u;
        g_eax = MEM32(0x484A6Cu + 4u * idx);
        if (k != 0) {
            uint32_t sa = MEM32(0x484A68);
            _flag_a = sa;
            _flag_b = 2u;
            _cf = (uint32_t)CMP_B(sa, 2u);
            MEM32(0x484A68) = sa - 2u;
            _flag_k = FK_CMP;
        }
        g_ebx = MEM32(0x484A68);
        MEM16(g_ebx) = (uint16_t)(LO16(g_eax));
    }

    g_flag_k = _flag_k;
    g_flag_a = _flag_a;
    g_flag_b = _flag_b;
    g_flag_cf = _cf;

    /* `ret`: drop the return slot on the guest C stack. */
    g_esp = g_esp + 4;
}

static void vm_op_43EBDB(void) { vm_push_eight(0x0043EBDBu, 7); }
static void vm_op_43EC7D(void) { vm_push_eight(0x0043EC7Du, 5); }
static void vm_op_43ED1F(void) { vm_push_eight(0x0043ED1Fu, 3); }
static void vm_op_43EDC1(void) { vm_push_eight(0x0043EDC1u, 1); }

static recomp_func_t vm_lookup(uint32_t va)
{
    switch (va) {
    case 0x0043EBDBu: return vm_op_43EBDB;
    case 0x0043EC7Du: return vm_op_43EC7D;
    case 0x0043ED1Fu: return vm_op_43ED1F;
    case 0x0043EDC1u: return vm_op_43EDC1;
    default:          return NULL;
    }
}

void daytona_vm_handlers_init(void)
{
    hle_set_manual_lookup(vm_lookup);
}
