# Performance

How the frame rate is controlled, what has been optimised, how to measure on a
real machine, and where the remaining time goes.

## Frame pacing

`vendor/win32hle/screen.c` paces `present(flip=1)` to `k` display refreshes per
game frame, adapting `k` from an EMA of the guest's wall-clock frame time:

| Guest frame time | `k` (at 60 Hz) | Flips/second |
| --- | --- | --- |
| <= 16.6 ms | 1 | 60 |
| <= 33.3 ms | 2 | 30 |
| <= 50.0 ms | 3 | 20 |

`HLE_MAX_FPS` (default `60`) caps the maximum rate; `HLE_PACE_K` (optional,
1..N) pins `k` directly and disables the adaptation — useful to check whether
a slow frame rate comes from `pace()` or from the guest itself.

## Build options (CMake, all ON by default on supported targets)

* `DAYTONA_LOCAL_REGS`: runs `tools/local_regs.py` at configure time on a copy
  of the lift into `<build>/gen_local` (Python 3 required; `tools/build_linux_glibc228.sh`
  installs `python3` in Debian 10, CI runners already have it; if Python 3 is
  missing CMake warns and falls back to the untransformed lift). Adds
  `RECOMP_LOCAL_REGS`, `RECOMP_X87_LOCAL`, `RECOMP_X87_RING` so guest registers
  and the x87 stack top live in host registers instead of globals.
* `DAYTONA_FAST_MEMORY`: force-includes `src/recomp/fast_mem.h` and compiles
  the generated C at `-O2 -fno-strict-aliasing` (pcrecomp's default is `-O0`
  with `volatile` `MEM*` macros). `MEM*` become non-volatile `may_alias`
  `aligned(1)` accesses so `-O2` can keep registers in host registers.
* `DAYTONA_FAST_DISPATCH` (GCC/Clang): enables pcrecomp's opt-in switches
  `RECOMP_RESOLVE_CACHE=8192` and `RECOMP_ICALL_SITE_CACHE` (caches resolved
  indirect call/jump targets — valid because win32hle executes lifted code one
  thread at a time under the machine lock and sets `recomp_is_import`) and
  `RECOMP_NO_ICALL_TRACE` (drops 4 global stores per indirect transfer; set
  `DAYTONA_FAST_DISPATCH=OFF` if you need the crash-report trace ring).
* `DAYTONA_PROFILE` (OFF by default; requires `DAYTONA_LOCAL_REGS`): adds
  `src/recomp/prof.c`, which logs per-guest-function inclusive/self CPU time
  every 50 frames when run with `DAYTONA_PROFILE=1` (report boundary: function
  `0x00457F20`). Probe overhead itself perturbs frame timing; use it to find
  *relative* guest hotspots, not to measure peak FPS.

With these, the x86_64 Linux binary shrinks from ~22.7 MB (`-O0`, global
registers) to ~11.4 MB. `-fno-strict-aliasing` is kept on purpose: guest memory
is type-punned everywhere, and strict-aliasing assumptions are unsafe.

## Runtime diagnostics (all opt-in environment variables)

| Variable | Output |
| --- | --- |
| `HLE_PRESENTTRACE=1` | Every 5 s: frames shown/s, flips, longest gap, `k`, late frames |
| `HLE_WAITTRACE=1` | With `HLE_PRESENTTRACE`, per-frame averages in `present()` (`pre`, `pace`, `render`, `sleep`) |
| `HLE_PACETRACE=1` | Guest frame time EMA and chosen `k` |
| `HLE_CPUPROBE=1` | Per flip: thread CPU (`CLOCK_THREAD_CPUTIME_ID`) vs wall ms inside `present()` vs outside it |
| `HLE_MSGSTATS=1` | `PeekMessageA` calls/s and returned-message mix (to spot message-pump floods) |
| `HLE_PACE_K=N` | Pin pacing factor `k=N` (e.g. `1` to measure uncapped guest flips) |

Desktop runs without a visible window unless `DAYTONA_INTERACTIVE=1` (or the
packaged `run-daytona.sh`, which sets it for you). Example:

```sh
DAYTONA_INTERACTIVE=1 HLE_PRESENTTRACE=1 HLE_CPUPROBE=1 \
    ./run-daytona.sh /path/to/daytona_usa
```

## SDL event pump and udev (landed)

* `hle_screen_pump()` and `hle_present_pump()` drain SDL's event queue with
  `SDL_PeepEvents` instead of `SDL_PollEvent`, and `hle_screen_pump()` throttles
  `SDL_PumpEvents` to 125 Hz. `SDL_PollEvent` pumps SDL on *every* call, and
  guest `PeekMessage` loops can call the pump hundreds of times per frame.
* On Linux (excluding Android) `SDL_JOYSTICK_DISABLE_UDEV` is set to `"1"` with
  normal priority (user environment overrides) before SDL's gamecontroller
  init. On hosts without a running udev daemon (WSL, containers, minimal arm64
  boards) SDL's udev backend was re-opening `libudev.so.1` and its netlink
  monitor on every pump. Measured on the main thread: without the hint, ~648
  `openat`/`socket`/`mprotect`/`mmap`/`munmap` calls each per 4 seconds (125 Hz);
  with the hint, **zero**. SDL's non-udev backend still enumerates `/dev/input/event*`
  gamepads; set `SDL_JOYSTICK_DISABLE_UDEV=0` if your setup needs udev hotplug.

## Honest benchmark notes (WSL1 vs real hardware)

On the development box (WSL **1**, Xvfb or `SDL_VIDEODRIVER=dummy`, dummy audio,
unattended attract/intro scene) the port flips at **20.0 flips/s** both with the
original `-O0` build and with the optimised build. Two findings explain that:

1. Forcing `HLE_PACE_K=1` (so `pace()` does not sleep at all) still gives
   **20.0 flips/s**: in this scene the guest's own loop self-paces to ~50 ms per
   frame (calling the `timeGetTime` helper at `0x00415150` ~6,100 times per frame).
   So `k=3` is `pace()` *tracking* the guest, not holding it back, in this scene.
2. WSL1 thread CPU-time accounting (`/proc` ticks and `CLOCK_THREAD_CPUTIME_ID`)
   proved inconsistent across identical runs, and random compiler segfaults seen
   during experiments were traced to **faulty host RAM** (clean files on disk
   produced garbage bytes inside compiler buffers). On a native ext4 build
   directory the `-O2` build compiles cleanly and runs without crashes.

Therefore the real target is the user's **Linux arm64 hardware** (previously
~15 fps). Measure on the board itself with `HLE_PRESENTTRACE=1 HLE_CPUPROBE=1`
and `HLE_PACE_K=1` to see whether the board is guest-CPU-bound (in which case
`k=1` changes nothing and `outside present` CPU per frame is high) or
pacing/timer-bound.

## Race ITAIL storm at `0x43E020` (fixed)

A `linux-arm64` field log showed `ITAIL: unresolved VA 0x0043EBDB / 0x0043EC7D /
0x0043EDC1 / 0x0043ED1F from 0x0043E020` flooding stderr with ~46 ms CPU outside
present per frame. Root cause: `0x43E020` tail-jumps through a 4-entry jump table
inline in `.text` at `0x43EBCB`; the four switch cases write vertex coordinates
and end in `ret`, have no direct `call`ers, and were never lifted. Their absence
corrupted HUD/quad vertex records (giant `P` icon covering the minimap) and cost
an stderr `fprintf` on every dispatch miss.

Fix: clean C handlers in `src/vm_handlers.c` registered through
`hle_set_manual_lookup` → `recomp_lookup_manual` (checked before the generated
dispatch table). No lift archive or `lift.lock.json` change is needed, so CI's
WebDAV `gen.tar.gz` works unchanged. In a WSL 95 s scripted race this reduced
unresolved `ITAIL` count from **3452 to 0** and removed the giant HUD icon.

## Next levers (from guest profiling)

Guest `DAYTONA_PROFILE` run (50 frames per window) pointed at:

* `0x00460638` — MSVC CRT `__ftol` (double → int64 with x87 control-word
  rounding-mode changes and `fistp`): called **~12,312 times per frame**.
  Each call currently runs full prologue/epilogue, guest-stack `MEM16` writes,
  flag bookkeeping and a `fp_st0_to_i64` call. A native host implementation of
  this exact helper (convert `_st[0]` per `_fpu_cw` rounding mode, pop the x87
  stack, return `eax`/`edx`, touch nothing else) is the cleanest single target.
* `0x00415150` — tiny wrapper around `RECOMP_ICALL(MEM32(0x11D856C))`
  (`timeGetTime` import) + `fild` + `fmul` constant, called **~6,118 times per
  frame** from `0x0041B270`. Resolving the IAT target once (or HLE-ing the
  helper directly) removes 6k indirect dispatches per frame.
* `0x0043A780` — caller chain root (~24 ms/frame inclusive in profiler run).
