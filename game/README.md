# Put your own copy of the game here

This directory is where the port expects the player's own files. It is ignored by
git and nothing in it is ever shipped.

Copy the contents of your Daytona USA (SEGA PC, 1996) installation here — not
just the executables, the data files next to them too, because the game opens
them relative to its working directory:

```
game/
  DAYTONA.EXE      the game            (729,600 bytes, US retail)
  RES_USA.DLL      resources           (140,800 bytes)
  DAYTONA.INI      key bindings        (the port reads your key map from it)
  DAYTONA.DAT      a save, if you have one (optional; see below)
  00000000.FNT …   fonts, cars, tracks, …
```

This directory is only ever read. The game's own save (`DAYTONA.DAT`,
`DAYTONA._01`–`._03`) and the `DAYTONA.INI` it rewrites go to your data
directory (`~/.local/share/daytona_recomp` by default, `DAYTONA_SAVE_DIR` to
override), so the install can be read-only and shared between users. A
`DAYTONA.DAT` left here — from the Windows release or an earlier run — is still
read; the first save after that lands in the data directory. `README.md` in the
repository root has the details.

Then, from the repository root:

```sh
python3 tools/setup.py            # checks the files against config/fingerprints.json, then lifts
cmake -S . -B build
cmake --build build -j
./build/daytona_recomp
```

`tools/setup.py --check-only` prints what it found and what it expected without
touching anything. If your copy is a different release the check fails on
purpose: the lift turns the EXE's machine code into C, so a different build
produces different code, and this project only knows the US retail one.

Music is not in this directory: the original is Red Book CD audio. See
`docs/AUDIO.md` for pointing the port at WAV rips of your own disc.
