#!/usr/bin/env bash
# =============================================================================
# build_ios.sh - build the iOS port (arm64 app + unsigned sideload .ipa)
# =============================================================================
# Needs macOS + Xcode (xcrun, iphoneos SDK). Builds on the static SDL stack
# from tools/build_sdl_ios.sh, then:
#
#   build-ios/Release-iphoneos/daytona_recomp.app   unsigned, no game data
#   dist/Daytona-ios-unsigned.ipa                  Payload/daytona_recomp.app
#
# Usage:
#   tools/build_ios.sh [--pcrecomp DIR] [--sdl-dir DIR] [--build-dir DIR]
#                      [--dist-dir DIR] [--jobs N] [--skip-sdl] [--clean]
#
# Environment:
#   PCRECOMP            pcrecomp checkout (or pass --pcrecomp)
#   DAYTONA_SDL2_DIR    prebuilt SDL prefix (default build/ios-deps/prefix)
#   DAYTONA_IOS_DEPS    SDL working dir for build_sdl_ios.sh (default build/ios-deps)
#   IOS_MIN             deployment target (default 13.0)
#   DAYTONA_IOS_BUILD   build dir (default build-ios)
#   DAYTONA_IOS_DIST    output dir for the ipa (default dist)
#   DAYTONA_VERSION     CFBundleShortVersionString (default: project version)
#
# The .app carries no game data. The player copies DAYTONA.EXE, RES_USA.DLL
# and the data files into Documents/ through the Files app or Finder sharing
# (first launch shows the native import guide; see docs/BUILD-MOBILE.md).
# =============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)

PCRECOMP="${PCRECOMP:-}"
SDL_DIR="${DAYTONA_SDL2_DIR:-$ROOT/build/ios-deps/prefix}"
BUILD="${DAYTONA_IOS_BUILD:-$ROOT/build-ios}"
DIST="${DAYTONA_IOS_DIST:-$ROOT/dist}"
IOS_MIN="${IOS_MIN:-13.0}"
JOBS=2
SKIP_SDL=0
CLEAN=0
VERSION="${DAYTONA_VERSION:-}"

while [ $# -gt 0 ]; do
    case "$1" in
        --pcrecomp)   PCRECOMP="$2"; shift 2 ;;
        --sdl-dir)    SDL_DIR="$2"; shift 2 ;;
        --build-dir)  BUILD="$2"; shift 2 ;;
        --dist-dir)   DIST="$2"; shift 2 ;;
        --jobs|-j)    JOBS="$2"; shift 2 ;;
        -j[0-9]*)     JOBS="${1#-j}"; shift ;;
        --skip-sdl)   SKIP_SDL=1; shift ;;
        --clean)      CLEAN=1; shift ;;
        -h|--help)    sed -n '2,26p' "$0"; exit 0 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done

[ "$(uname -s)" = Darwin ] || { echo "ERROR: iOS builds need macOS + Xcode" >&2; exit 1; }
command -v xcrun >/dev/null || { echo "ERROR: xcrun not found (Xcode)" >&2; exit 1; }
xcrun --sdk iphoneos --show-sdk-path >/dev/null || {
    echo "ERROR: the iphoneos SDK is not installed (Xcode preferences -> Components)" >&2; exit 1; }
command -v cmake >/dev/null || { echo "ERROR: cmake not in PATH" >&2; exit 1; }
[ -n "$PCRECOMP" ] || {
    echo "ERROR: set PCRECOMP (or pass --pcrecomp) to the pcrecomp checkout" >&2; exit 1; }
[ -f "$PCRECOMP/cmake/pcrecomp_gen.cmake" ] || {
    echo "ERROR: no pcrecomp checkout at $PCRECOMP" >&2; exit 1; }
[ -f "$ROOT/src/recomp/gen/recomp_funcs.h" ] || {
    echo "ERROR: src/recomp/gen is empty: run tools/setup.py first (Python 3.10+)" >&2; exit 1; }

if [ "$CLEAN" = 1 ]; then rm -rf "$BUILD"; fi

if [ "$SKIP_SDL" = 0 ] && [ ! -f "$SDL_DIR/lib/libSDL2.a" ]; then
    echo "== SDL stack for iOS (static, arm64) -> $SDL_DIR"
    bash "$ROOT/tools/build_sdl_ios.sh" --prefix "$SDL_DIR" -j"$JOBS"
fi
[ -f "$SDL_DIR/lib/libSDL2.a" ] || {
    echo "ERROR: no iOS SDL2 in $SDL_DIR (run tools/build_sdl_ios.sh, or drop --skip-sdl)" >&2
    exit 1; }
[ -f "$SDL_DIR/lib/libSDL2_ttf.a" ] || {
    echo "ERROR: $SDL_DIR/lib/libSDL2_ttf.a missing (run tools/build_sdl_ios.sh --force)" >&2; exit 1; }

CFG=(
    -S "$ROOT" -B "$BUILD" -G Xcode
    -DCMAKE_SYSTEM_NAME=iOS
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$IOS_MIN"
    -DCMAKE_OSX_ARCHITECTURES=arm64
    -DPCRECOMP="$PCRECOMP"
    -DDAYTONA_SDL2_DIR="$SDL_DIR"
)
if [ -n "$VERSION" ]; then
    CFG+=(-DDAYTONA_VERSION="$VERSION")
fi

echo "== configure (Xcode, iOS arm64, min $IOS_MIN)"
cmake "${CFG[@]}"

echo "== build (unsigned)"
cmake --build "$BUILD" --config Release -- \
    -sdk iphoneos -destination 'generic/platform=iOS' \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO

APP=$(find "$BUILD" -maxdepth 3 -name 'daytona_recomp.app' -type d | head -n 1)
[ -n "$APP" ] || { echo "ERROR: no daytona_recomp.app under $BUILD" >&2; exit 1; }
echo "app: $APP"
ls -ld "$APP"

mkdir -p "$DIST"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/Payload"
cp -R "$APP" "$STAGE/Payload/"
IPA="$DIST/Daytona-ios-unsigned.ipa"
rm -f "$IPA"
( cd "$STAGE" && zip -qry "$IPA" Payload )
unzip -l "$IPA" | head -n 12
echo "IPA: $IPA"
echo "Install via TrollStore / AltStore / Sideloadly, then copy the game files"
echo "into Documents (see docs/BUILD-MOBILE.md)."
