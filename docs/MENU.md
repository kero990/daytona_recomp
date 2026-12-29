# The settings menu

Tap **Alt** (or press **F10**) and a menu opens over the picture.

That is not a new idea: the 1996 build runs fullscreen and shows its Win32 menu
bar only while Alt is held, which is why the original settings are so hard to
reach today. The bar itself is still in `RES_USA.DLL` and still parsed by the
runtime, but it is 12-pixel text on a 640x480 assumption, and the game holds the
pointer inside its own rectangle, so it is close to unusable.

`src/game_menu.c` replaces it with one popup, in the style the runtime already
draws for its other hosts: mouse or arrow keys, Enter to choose, Esc to close,
submenus beside their row, a tick on what is on.

## What each row does

| Row | Effect | Where the work happens |
| --- | --- | --- |
| Fullscreen | window / fullscreen, as F11 | runtime (`hle_screen_fullscreen`) |
| Scaling: sharp / smooth / crt / nearest / integer | how the 640x480 picture is scaled | runtime (`hle_screen_scale`) |
| Bars: black / blurred | what fills the sides of a 4:3 picture on a wider window | runtime (`hle_screen_bars`) |
| Window Size (640x480 / 1280x960 / 1920x1440 / Fit to desktop) | the SDL window's size; 1x/2x/3x presets also pick `integer` scaling. Not shown on mobile | runtime (`hle_screen_window_size`) |
| Clip Size (Normal / Wide / Vast) | how much of the screen the 3D window uses | game (`WM_COMMAND` 462/463/464) |
| Background (High / Low / None) | background detail | game (452/454/457) |
| Sprites (High / Mid / Low) | sprite detail | game (458/459/460) |
| Motion (Fast / Smooth) | 30 fps vs interpolated motion | game (465/466) |
| Background Display | draw the track scenery | game (467) |
| See-Through | see-through scenery | game (468) |
| Effects Volume | DirectSound master gain | runtime (`hle_dsound_set_master`) |
| Music Volume | CD stream gain | `src/mci.c` (`daytona_mci_set_gain`) |
| Control Device (Keyboard / PC Pad / PC Handle) | which device the game polls | game (111/113/123) |
| Unlock All Cars | the hidden cars | writes `DAYTONA.INI`, see below |
| Restart Race | restart, as Alt+R | game (`WM_COMMAND` 101) |
| Exit | quit, as Alt+F4 | game (103) |

The game's own rows are not reimplementations. They post the same `WM_COMMAND`
ids the original menu sent to the main window (`hle_main_window()`: the visible,
non-dialog top-level window — **not** `hle_focus_window()`, which can point at a
hidden startup `#32770` dialog), so the game applies them exactly as it did in 1996.

Their tick marks reflect the state the game loaded from `DAYTONA.INI` at startup
(`0x439E80`) and its current in-game settings. The game rewrites `DAYTONA.INI` only
at shutdown (`0x437E50`, called from the exit path), so re-reading the file each
time the popup opens would show stale values after an in-game change. Instead
`open_menu()` reads the guest globals that the INI loader and the game's own
`WM_COMMAND` handler (`0x438DD0`) both update:

| Menu row | Guest state read on open | Encoding |
| --- | --- | --- |
| Clip Size | `dword [0x48AC30]` (`[Screen] ClipLevel`) | 0 / 1 / 2 = Normal / Wide / Vast |
| Control Device | `word [0x48ABB0]` (`[Input] Device`) | 8 (`KEYBOARD`) / 4 (`PC_ANALOG`) / 0x20 (`PC_HANDLE`); anything else leaves all three unticked |

Note that after startup the guest may override `Device` itself: at `0x4383C4`–`0x438417`
it tests `Device` against the available-device mask at `0x48ABB4` and falls back to
`KEYBOARD` (8) if, say, `PC_HANDLE` was requested in `DAYTONA.INI` with no handle
device attached. Syncing from `0x48ABB0` means the menu shows the device the game is
actually polling, not the unattainable request left in the file.
| Background | `dword [0x48AC28]` | 3 = High, 1 = Low, 0 = None (values `452/454/457` pass to `0x43AB20`) |
| Sprites | `dword [0x48AC2C]` | 0 / 1 / 2 = High / Mid / Low (set by `0x43AC70`) |
| Motion | `dword [0x481D80]` | 2 = Fast (465), 3 = Smooth (466) (set by `0x41A5A0`) |
| Background Display | `dword [0x48ABD4]` | ticked when 0: command 467 flips it and passes `val != 1` to the check helper `0x437F20` |
| See-Through | `dword [0x48AC08]` | ticked when non-zero: command 468 flips it and passes the new value as the check flag |
| Unlock All Cars | `DAYTONA.INI` `[Config] Command` | `UMAUMA` present (`0x48AC04` holds 3 in that case) |

Before the guest starts (`daytona_menu_install()` runs before `recomp_host_run()`),
`ClipLevel` and `Device` are seeded straight from `DAYTONA.INI` through
`hle_ini_get_int` / `hle_ini_get_string` (overlay-aware and NUL-padding-safe).
Fullscreen, Scaling and Bars read back the live host values from
`hle_screen_settings()`, so F11 and F12 changes are reflected too.

`Window Size` is stored in `daytona_recomp.ini` (`window_size=0..3`, default `1`
= 1280x960) and applied at install and on selection. `hle_screen_window_size()`
leaves SDL fullscreen first, sizes via `SDL_SetWindowSize` (works without a window
manager), clamps to the desktop size so edges stay on screen, and for "Fit to
desktop" (`w<=0`) uses the desktop size. The guest's 640x480 mode is never changed.

## Alt without breaking Alt+R

Alt is still a game key: the release restarts on Alt+R and closes on Alt+F4.
The hook (in `game_menu.c`) therefore distinguishes a **tap** from a chord - Alt
down, nothing else, Alt up opens the menu; anything pressed while Alt is held
marks it as a chord and the menu stays shut. The game sees every Alt event, as
before.

F10 opens the menu outright, which is also the runtime's own convention.

## Gamepad and touch

The same popup opens from a controller (Start or Back, see `src/gamepad.c`) and
from the touch overlay's MENU button on iOS (`daytona_ios_ui.m` ->
`src/touch_pad.c` -> F10). The overlay's Android layout has no dedicated MENU
button (that spot is the TouchPad layout editor's gear); a controller's
Start/Back or a keyboard still opens the menu there. Layouts and the input
bridge are described in [`BUILD-MOBILE.md`](BUILD-MOBILE.md).

## The hidden cars

Daytona USA on the PC unlocks its hidden cars from a command typed on the pad
the game was shipped for - the Sega 3D Control Pad. There is no such pad today,
so the menu writes what that pad would have left behind.

The code path, from the disassembly of the pinned release:

* `0x43A3F0` reads `[Config] Command` out of `DAYTONA.INI` and compares it with
  three recorded command strings. A match stores 1, 2 or 3 in `0x48AC04`
  (`LRCYS`, `ABXZS`, `UMAUMA` respectively).
* `0x44A400`, run when a race starts, turns that number into the car
  availability bytes: case 1 → `0x11D5A7A |= 7`, case 2 → `0x11D5A88 |= 7`,
  case 3 → `0x11D5A88 |= 8|7`.
* The same two bytes are what the front end tests before offering extra cars
  (`0x414E21`), and what a save file carries (`0x45CA92` writes them into the
  save buffer, `0x45C65C` reads them back). That is why the pad cheat survived a
  power cycle in 1996: it was written into the save.

So `Unlock All Cars` writes

```ini
[Config]
Command=UMAUMA
```

into the player's own `DAYTONA.INI` - the widest of the three commands - and
sets `0x48AC04` in memory so the running session behaves as if the game had
just read it. Clearing the tick removes the key again.

It is deliberately the game's own door: no code is patched, nothing is bypassed,
and a save file the game writes afterwards carries the unlock like a save from
1996 would.

`tools/menu_unlock_check.sh` drives this end to end on a copy of the game
directory (it never touches the player's install): Alt, thirteen downs, Enter,
then it prints `[Config]` and takes a screenshot of the tick.

## Where the settings live

* The game's own rows end up in `DAYTONA.INI`, because the game writes them.
* The host's own (fullscreen, scaling, bars, volumes, unlock) go to
  `daytona_recomp.ini`, because the game rewrites `DAYTONA.INI` from its own
  state and would drop them.

Neither sits beside `DAYTONA.EXE` any more. The 1996 code writes a bare
`DAYTONA.DAT` and `.\DAYTONA.INI` and lets Windows resolve them against the
current directory - the install directory - which assumes a writable,
single-user install. `src/paths.c` names a data directory instead
(`$DAYTONA_SAVE_DIR`, else `$XDG_DATA_HOME/daytona_recomp`, else
`~/.local/share/daytona_recomp`), and `main.c` hands it to win32hle as an
overlay: writes under the game directory land there, reads fall back to the
game's copy, so a save made in 1996 is still found and the install stays
untouched.

The menu edits `DAYTONA.INI` through the same runtime calls the game uses
(`hle_host_path` / `hle_host_path_for_write`), so it always edits the file the
game will read - including when the file is spelled `daytona.ini` on a
case-sensitive file system.

The rewrite keeps the rest of the file. This release's own INI opens with 431
NUL bytes (a preallocated record), and a plain C-string walk reads that first
NUL as end of file, rebuilds the file from nothing and loses `[Input]` and
`[Screen]`; `ini_set_command` walks by length for exactly that reason, and
`tools/menu_unlock_check.sh` asserts both sections survive.

## What is not here yet

* A real window-size / resolution picker: the game offers `F4` (change display
  mode) and "Change Disp Size" through its own dialogs, and those still open as
  1996 dialogs. See `docs/ROADMAP.md`.
* Saving the game's own rows back into the menu's ticks at startup: the menu
  starts from the game's defaults rather than from `DAYTONA.INI`.
* Remapping. The original has "Key Assign" / "Button Assign" dialogs; they are
  win32 dialogs driven by `[Input]` in `DAYTONA.INI`, and a modern key binder is
  a separate piece of work.
