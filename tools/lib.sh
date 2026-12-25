#!/usr/bin/env bash
# Shared by the check scripts (sourced, not run).
#
# The 1996 release lives on case-insensitive file systems, so a game directory
# holding "daytona.exe" or "Daytona.Dat" is a normal install, not a broken one.
# Every check below asks for a file the way the game does and accepts any case;
# the binary itself does the same (src/paths.c).

# find_file <dir> <name> - echo the path when dir holds name in any case.
find_file() {
    local dir="$1" name="$2" hit
    [ -d "$dir" ] || return 0
    if [ -f "$dir/$name" ]; then
        printf '%s\n' "$dir/$name"
        return 0
    fi
    hit="$(ls -1 "$dir" 2>/dev/null | grep -ixF -- "$name" | head -1)"
    [ -n "$hit" ] && printf '%s\n' "$dir/$hit"
    return 0
}
