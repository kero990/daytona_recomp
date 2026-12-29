# Roadmap

What is planned, in the order it makes sense, with the state of each piece.
Nothing here is promised; it is a list with reasons.

## 0. Performance

The port is CPU-bound in lifted guest code on real hardware (arm64 reported at
~15 flips/s). The `-O2` + local-register/may-alias lift build, indirect-call
resolution caches, the throttled SDL event pump and the Linux udev hint are in;
`docs/PERFORMANCE.md` documents how to measure on the target board and the next
native-replacement targets (`__ftol` at `0x00460638`, `timeGetTime` wrapper at
`0x00415150`).

## 1. Display: real resolution control

Today the picture is 640x480, scaled by the runtime with a filter chosen in the
menu (`sharp`, `smooth`, `crt`, `nearest`, `integer`) and letterboxed with
black or blurred bars. What is missing is a render resolution that is not
640x480.

Two paths, and the second is the one worth doing:

* **More display modes.** `ddraw.c` already enumerates modes from SDL and the
  game asks for 640x480 by name. Offering 800x600 / 1024x768 would make the
  game render its 1996 assets at a larger raster - it looks worse, not better,
  because everything is pre-scaled art and 4-bit textures.
* **Internal resolution + integer scaling.** Keep the game at 640x480 and let
  the presenter scale by an integer factor with nearest-neighbour (already
  possible), which is sharp. This is the honest "looks like the arcade board"
  option and needs nothing from the game.

So the next step is a proper **Window Size** row (640x480, 1280x960, 1920x1440,
"fit to desktop") that changes the SDL window and the integer scale, not the
guest's mode. **(Done:)** `Window Size` sits after `Bars` on desktop builds,
switches the 1x/2x/3x presets to `integer` scaling, persists `window_size` in
`daytona_recomp.ini`, and resizes via `hle_screen_window_size()` in `screen.c`.
The original "Change Disp Size" dialog (`WM_COMMAND` 126) is a 1996 dialog that
only picks 320x200 / 640x400 / 640x480; it stays for authenticity but is not the
way in.

## 2. Mods: loading assets from disk

The game reads its art from `RES_USA.DLL` (bitmaps, menus, the big 115 KB
bitmap at resource 400) and its track data from the files beside the exe. A mod
loader needs, in order:

1. a hook on the file-open path (`CreateFileA` already goes through
   `src/imports.c`), so a `mods/<name>/` directory can shadow a file;
2. a hook on texture upload (`ddraw.c` `Lock`/`Unlock`, and whichever path the
   game uses for its 4-bit textures), so a PNG/TGA can replace a surface;
3. a manifest (`mods/<name>/mod.json`) listing replacements, with a hash of the
   original so a mod cannot silently load into the wrong release.

The constraint to design around: the game's art is 4-bit palettised and its
geometry assumes 640x480. Anything higher resolution has to arrive as a
replacement *texture* at upload time, not as a bigger framebuffer.

A second constraint, introduced by the save redirect: win32hle has one overlay
slot, and `main.c` now uses it to send writes to the player's data directory
(`docs/MENU.md`, `src/paths.c`). A mod loader that also wants to shadow files
has to layer: either the runtime grows a second, read-only search path, or the
mod's directory becomes the overlay and the save redirect moves to an explicit
per-path rule in `CreateFileA`. Do not just call `hle_set_overlay` a second
time - the last call wins.

## 3. HD textures

This is 2 with a texture cache in front: the game asks for surface N, the mod
provides a 4x PNG for it, the renderer scales it. It needs the same upload hook,
plus a decision per surface about filtering (`nearest` for pixel art, `linear`
for photos). It is behind mods because the loader is the hard half.

## 4. Smaller, already-known gaps

| Item | State |
| --- | --- |
| `ITAIL: unresolved VA` near `0x43E020` | **Done.** `0x43E020` tail-jumps via `jmp eax` through a 4-entry inline jump table at `0x43EBCB` to four switch cases at `0x43EBDB` / `0x43EC7D` / `0x43ED1F` / `0x43EDC1` that push 8 `int16` coordinates from `0x484A6C..0x484A88` in cyclic rotations. No direct `call` names them, so the lifter omitted them and `RECOMP_ITAIL` misses skipped vertex data (giant `P`/HUD sprites, ~3,450 stderr lines per 95 s race). Clean C equivalents live in `src/vm_handlers.c` and are registered through `recomp_lookup_manual` (`hle_set_manual_lookup` in `host_lite.c`) without touching WebDAV lift archives or `lift.lock.json`. Race ITAIL count drops to 0. |
| EAX reverb | 3D effects have distance and pan only. `dsound.c` could add a small reverb on the 3D bus. |
| A full 8-lap race | Never run end to end; long-session stability (memory, audio drift) is unmeasured. |
| Menu reflecting saved state | **Done.** `open_menu()` syncs ticks from the guest globals that `DAYTONA.INI` initializes and the game's `WM_COMMAND` handler keeps live (`ClipLevel` at `0x48AC30`, `Device` at `0x48ABB0`, detail levels, toggles), plus host state from `hle_screen_settings()`. Reading the file on open was avoided because the game only writes it at shutdown. |
| Key remapping | **Done** for the ten keyboard bindings (`Key Bindings` after `Unlock All Cars`, with `Reset to Defaults`). Capture runs through `hle_screen_capture_hook` before menu navigation (`hle_scancode_to_vk` = `vk_of`), writes `MEM16(0xC58430 + 2*i)` live and persists via `hle_ini_set_string` (`Input` in overlay `DAYTONA.INI`, untouched by the game's shutdown writer), syncs `daytona_input_set_action_vk` so gamepad/touch follow too. Gamepad button reassignment ("Button Assign") is still not reimplemented. Checked by `tools/menu_keys_check.sh`. |
| Music in the browser session | `tools/run_rc.sh` streams video only; the WSL session has no audio device to capture. |
| Hidden cars, in-game proof | The unlock writes the exact key the game's own code reads (`docs/MENU.md`), and the front end tests the bytes it produces - but the extra cars have not yet been photographed on the car select screen. That is the next thing to confirm. |

## 5. Delivery: CI, releases and on-device verification

What is in place: `.github/workflows/ci.yml` with `deps` (reusable `_deps.yml`: WebDAV
`gen.tar.gz` + `pcrecomp.tar.gz`, verified against `config/lift.lock.json` and
`config/toolchain.lock.json`, cached for the build jobs), `checks` (desktop logic tests
that need no game files), `linux` (x64 / arm64 on native runners in `debian:10`, glibc
2.28), `android` (NDK r27c + Gradle debug APK), `ios` (`macos-latest`, unsigned ipa) and
`release` (manual `v*` tags only; every Release stays a pre-release until the repository
variable `DAYTONA_STABLE_RELEASE=true` is set). The build jobs are reusable workflows
(`_build-linux.yml`, `_build-android.yml`, `_build-ios.yml`) shared with
`.github/workflows/dev-build.yml`, the manual one-platform test build that uploads the
artifact to bashupload.app for quick device testing without cutting a Release.
Configuration and archive layout are in `docs/CI.md`.

What is left:

* Device checks: Android SAF import and the touch layout editor; iOS sideload,
  Files-app import into `Documents/` and touch coordinates.
* Longer runtime regression on a machine that has the game files (full race,
  audio drift, menu state persistence) - CI cannot run the game because it must
  not carry game data.
* Signed distribution (store listings, developer certificates) is not planned;
  the release artifacts stay unsigned / debug.
