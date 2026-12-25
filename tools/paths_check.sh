#!/usr/bin/env bash
# Two promises this port makes about the file system, checked headlessly.
#
#   1. The player's files go to a data directory, not into the install
#      (src/paths.c: $DAYTONA_SAVE_DIR, else $XDG_DATA_HOME/daytona_recomp, else
#      ~/.local/share/daytona_recomp). A save left in the install by an earlier
#      run - or by the Windows release - is still read, and the install itself
#      is never written to.
#
#   2. File names are matched without regard to case, as they are on Windows.
#      A tree whose every name is lower case ("daytona.exe", "table.bin") boots,
#      maps both images and loads its assets, because win32hle resolves guest
#      path components without case and src/paths.c does the same for the two
#      files the host opens itself.
#
# Usage: tools/paths_check.sh [game-directory]
#        game directory defaults to $DAYTONA_GAME_DIR, then ./game
#
# Environment: BUILD_DIR, WORK_DIR (default /tmp/daytona_paths_check), SECS (8).
# Exit: 0 both held, 1 something regressed, 2 the check could not run.

set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-$ROOT/build}"
BIN="$BUILD_DIR/daytona_recomp"
GAME_DIR="${1:-${DAYTONA_GAME_DIR:-$ROOT/game}}"
WORK="${WORK_DIR:-/tmp/daytona_paths_check}"
SECS="${SECS:-8}"

# shellcheck source=tools/lib.sh
. "$ROOT/tools/lib.sh"

[ -x "$BIN" ] || { echo "paths_check: no $BIN (build first)" >&2; exit 2; }
[ -n "$(find_file "$GAME_DIR" DAYTONA.EXE)" ] || {
    echo "paths_check: no DAYTONA.EXE in $GAME_DIR (pass a game directory)" >&2
    exit 2
}

fails=0
note() { printf '%s\n' "$*"; }
ok()   { printf '  ok    %s\n' "$*"; }
bad()  { printf '  FAIL  %s\n' "$*"; fails=$((fails + 1)); }

# The second check only means anything on a case-sensitive file system, and the
# default working directory has to be one: /mnt/... under WSL is not.
mkdir -p "$WORK" || { echo "paths_check: cannot use $WORK" >&2; exit 2; }
: > "$WORK/.probe.Foo"
if [ -e "$WORK/.probe.foo" ]; then
    note "paths_check: $WORK is case-insensitive; set WORK_DIR to a real Linux"
    note "             directory (e.g. /tmp) to check the case matching"
    rm -f "$WORK/.probe.Foo"
    exit 2
fi
rm -f "$WORK/.probe.Foo"

rm -rf "$WORK/install" "$WORK/lower" "$WORK/data" "$WORK/lower_save"
mkdir -p "$WORK/install" "$WORK/lower"

note "== 1. the player's files =="
cp -r "$GAME_DIR"/. "$WORK/install"/ || { echo "cannot copy the game" >&2; exit 2; }
INSTALL="$WORK/install"
# A fresh player: no save, no settings, so the boot below has to create them.
rm -f "$INSTALL/DAYTONA.DAT" "$INSTALL/daytona_recomp.ini"
for f in "$INSTALL"/DAYTONA._0*; do [ -e "$f" ] && rm -f "$f"; done

DATA="$WORK/data"
boot() { # boot <log> [env assignments...]
    local log="$1"
    shift
    ( cd "$BUILD_DIR" && exec env -u DAYTONA_SAVE_DIR HLE_FILETRACE=1 "$@" \
        timeout -k 2 "$SECS" ./daytona_recomp "$INSTALL" ) > "$log" 2>&1
}

boot "$WORK/boot1.log" XDG_DATA_HOME="$DATA"

SAVE="$DATA/daytona_recomp"
if grep -qxF "[save] $SAVE" "$WORK/boot1.log"; then
    ok "save directory announced: $SAVE"
else
    bad "$SAVE was not announced (see $WORK/boot1.log)"
fi
[ -d "$SAVE" ] && ok "created under \$XDG_DATA_HOME" || bad "$SAVE does not exist"

# A player with no save: the game writes a new one, and it must not land beside
# DAYTONA.EXE.
if [ -f "$SAVE/DAYTONA.DAT" ]; then
    ok "new save written to the data directory ($(stat -c %s "$SAVE/DAYTONA.DAT") bytes)"
else
    bad "no DAYTONA.DAT in $SAVE after a boot without one"
fi
if [ -z "$(find_file "$INSTALL" DAYTONA.DAT)" ]; then
    ok "nothing written beside DAYTONA.EXE"
else
    bad "the game wrote DAYTONA.DAT into the install"
fi

# Second boot: the save is now read back from the data directory, by path.
boot "$WORK/boot2.log" XDG_DATA_HOME="$DATA"
if grep -qF "CreateFileA \"DAYTONA.DAT\" -> $SAVE/DAYTONA.DAT ok" "$WORK/boot2.log"; then
    ok "save read back from the data directory"
else
    bad "the second boot did not open $SAVE/DAYTONA.DAT (see $WORK/boot2.log)"
fi
if grep -q "Can't Open File DAYTONA.DAT" "$WORK/boot2.log"; then
    bad "the game still reports no save on the second boot"
else
    ok "the game accepted the save it wrote there"
fi

note "== 2. names are matched without case =="
cp -r "$GAME_DIR"/. "$WORK/lower"/ || { echo "cannot copy the game" >&2; exit 2; }
# Depth first, so a directory is renamed only after everything inside it.
( cd "$WORK/lower" && find . -depth -mindepth 1 | while IFS= read -r p; do
    d=$(dirname "$p"); b=$(basename "$p"); nb=$(printf '%s' "$b" | tr 'A-Z' 'a-z')
    [ "$b" = "$nb" ] || mv "$p" "$d/$nb"
done ) || { echo "cannot lower-case $WORK/lower" >&2; exit 2; }

INSTALL="$WORK/lower"
LOWER_SAVE="$WORK/lower_save"
boot "$WORK/boot3.log" DAYTONA_SAVE_DIR="$LOWER_SAVE"

if grep -q "mapped at 0x00400000" "$WORK/boot3.log" && grep -qi "booted" "$WORK/boot3.log"; then
    ok "daytona.exe and res_usa.dll found and mapped"
else
    bad "a lower-case install did not boot (see $WORK/boot3.log)"
fi

opens=$(grep -c '^\[file\]' "$WORK/boot3.log" || true)
if [ "$opens" -ge 20 ]; then
    ok "$opens asset opens"
else
    bad "only $opens asset opens: assets are not being resolved"
fi

# The save is absent on this run, so its open failing is expected; anything else
# failing means a name that only matched by case.
other=$(grep '^\[file\]' "$WORK/boot3.log" | grep -v ' ok$' | grep -vc 'DAYTONA.DAT' || true)
if [ "$other" -eq 0 ]; then
    ok "every other name matched case-insensitively"
else
    bad "$other asset open(s) failed on a lower-case install:"
    grep '^\[file\]' "$WORK/boot3.log" | grep -v ' ok$' | grep -v 'DAYTONA.DAT' | head -5 | sed 's/^/        /'
fi
if grep -q 'CreateFileA "TABLE.BIN" -> .*table\.bin ok' "$WORK/boot3.log"; then
    ok "TABLE.BIN resolved to table.bin"
fi

note ""
if [ "$fails" -eq 0 ]; then
    note "paths_check: all checks held (logs in $WORK)"
    exit 0
fi
note "paths_check: $fails check(s) failed (logs in $WORK)"
exit 1
