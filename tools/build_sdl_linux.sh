#!/usr/bin/env bash
# =============================================================================
# build_sdl_linux.sh - build SDL2 + freetype + SDL2_ttf from source on Debian 10
# =============================================================================
# Run INSIDE a debian:10 container (gcc 8.3 / glibc 2.28). The resulting shared
# libraries therefore require no glibc newer than 2.28 and carry the full
# SDL 2.30 GameController / virtual-joystick surface that buster's SDL 2.0.9
# lacks (SDL_JoystickAttachVirtual, SDL_SetWindowMouseRect, ...).
#
# Usage:
#   tools/build_sdl_linux.sh [--prefix DIR] [--work DIR] [--jobs N] [--force]
#
# Produces:
#   <prefix>/include/SDL2/..., <prefix>/lib/libSDL2.so, libSDL2_ttf.so
#   (freetype is linked statically into libSDL2_ttf.so)
#
# Environment:
#   DAYTONA_GH_MIRROR   optional GitHub release proxy prefix (default: direct)
# =============================================================================
set -euo pipefail

SDL2_VER=2.30.11
SDL2_TTF_VER=2.22.0
FREETYPE_TAG=VER-2-13-3

PREFIX=/opt/daytona-sdl
WORK=/opt/daytona-sdl-build
JOBS=2
FORCE=0
MIRROR="${DAYTONA_GH_MIRROR-}"

while [ $# -gt 0 ]; do
    case "$1" in
        --prefix)  PREFIX="$2"; shift 2 ;;
        --work)    WORK="$2"; shift 2 ;;
        --jobs|-j) JOBS="$2"; shift 2 ;;
        -j[0-9]*)  JOBS="${1#-j}"; shift ;;
        --force)   FORCE=1; shift ;;
        -h|--help) sed -n '2,21p' "$0"; exit 0 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done

SRC="$WORK/src"
BUILD="$WORK/build"
mkdir -p "$SRC" "$BUILD" "$PREFIX"

fetch() {   # fetch <github-path> <output-file>
    local rel="$1" out="$2" url
    [ -s "$out" ] && return 0
    if [ -n "$MIRROR" ]; then
        url="${MIRROR}https://github.com/${rel}"
        echo "== download (mirror) $url"
        if curl -fL --retry 3 -o "$out.part" "$url"; then mv "$out.part" "$out"; return 0; fi
        rm -f "$out.part"
        echo "   mirror failed, trying github directly"
    fi
    url="https://github.com/${rel}"
    echo "== download $url"
    curl -fL --retry 3 -o "$out.part" "$url"
    mv "$out.part" "$out"
}

# --- 1. sources --------------------------------------------------------------
fetch "libsdl-org/SDL/releases/download/release-${SDL2_VER}/SDL2-${SDL2_VER}.tar.gz" \
      "$SRC/SDL2-${SDL2_VER}.tar.gz"
fetch "libsdl-org/SDL_ttf/releases/download/release-${SDL2_TTF_VER}/SDL2_ttf-${SDL2_TTF_VER}.tar.gz" \
      "$SRC/SDL2_ttf-${SDL2_TTF_VER}.tar.gz"
fetch "freetype/freetype/archive/refs/tags/${FREETYPE_TAG}.tar.gz" \
      "$SRC/freetype-${FREETYPE_TAG}.tar.gz"

[ -d "$SRC/SDL2-${SDL2_VER}" ]         || tar -xzf "$SRC/SDL2-${SDL2_VER}.tar.gz" -C "$SRC"
[ -d "$SRC/SDL2_ttf-${SDL2_TTF_VER}" ] || tar -xzf "$SRC/SDL2_ttf-${SDL2_TTF_VER}.tar.gz" -C "$SRC"
[ -d "$SRC/freetype-${FREETYPE_TAG}" ] || tar -xzf "$SRC/freetype-${FREETYPE_TAG}.tar.gz" -C "$SRC"

# --- 2. freetype (static, minimal) -------------------------------------------
if [ "$FORCE" = 1 ] || [ ! -f "$PREFIX/lib/libfreetype.a" ]; then
    echo "== freetype ${FREETYPE_TAG}"
    rm -rf "$BUILD/ft"
    cmake -S "$SRC/freetype-${FREETYPE_TAG}" -B "$BUILD/ft" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX="$PREFIX" \
        -DCMAKE_INSTALL_LIBDIR=lib \
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
        -DBUILD_SHARED_LIBS=OFF \
        -DFT_DISABLE_HARFBUZZ=ON -DFT_DISABLE_BZIP2=ON \
        -DFT_DISABLE_PNG=ON -DFT_DISABLE_BROTLI=ON \
        -DFT_DISABLE_ZLIB=ON
    cmake --build "$BUILD/ft" -j"$JOBS"
    cmake --install "$BUILD/ft"
fi

# --- 3. SDL2 (shared) --------------------------------------------------------
if [ "$FORCE" = 1 ] || [ ! -f "$PREFIX/lib/libSDL2.so" ]; then
    echo "== SDL2 ${SDL2_VER}"
    rm -rf "$BUILD/sdl2"
    cmake -S "$SRC/SDL2-${SDL2_VER}" -B "$BUILD/sdl2" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX="$PREFIX" \
        -DCMAKE_INSTALL_LIBDIR=lib \
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
        -DSDL_SHARED=ON -DSDL_STATIC=OFF \
        -DSDL_TEST=OFF -DSDL_TESTS=OFF \
        -DSDL2_DISABLE_SDL2MAIN=OFF
    cmake --build "$BUILD/sdl2" -j"$JOBS"
    cmake --install "$BUILD/sdl2"
fi

# --- 4. SDL2_ttf (shared; freetype statically linked in) ---------------------
if [ "$FORCE" = 1 ] || [ ! -f "$PREFIX/lib/libSDL2_ttf.so" ]; then
    echo "== SDL2_ttf ${SDL2_TTF_VER}"
    rm -rf "$BUILD/ttf"
    cmake -S "$SRC/SDL2_ttf-${SDL2_TTF_VER}" -B "$BUILD/ttf" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX="$PREFIX" \
        -DCMAKE_INSTALL_LIBDIR=lib \
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
        -DSDL2TTF_VENDORED=OFF -DSDL2TTF_SAMPLES=OFF -DSDL2TTF_HARFBUZZ=OFF \
        -DSDL2_LIBRARY="$PREFIX/lib/libSDL2.so" \
        -DSDL2_INCLUDE_DIR="$PREFIX/include/SDL2" \
        -DFREETYPE_LIBRARY="$PREFIX/lib/libfreetype.a" \
        -DFREETYPE_INCLUDE_DIRS="$PREFIX/include/freetype2"
    cmake --build "$BUILD/ttf" -j"$JOBS"
    cmake --install "$BUILD/ttf"
fi

echo
echo "SDL stack ready in $PREFIX"
ls -l "$PREFIX/lib" | grep -E 'libSDL2|libfreetype' || true
