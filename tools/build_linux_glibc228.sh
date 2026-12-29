#!/usr/bin/env bash
# =============================================================================
# build_linux_glibc228.sh - native Linux build on Debian 10 (glibc 2.28)
# =============================================================================
# Run INSIDE a debian:10 container on the target architecture (x86_64 OR
# aarch64; no cross-compilation). Uses gcc 8.3 + a portable upstream CMake
# binary + SDL2 2.30.11 built from source in the same container, so every ELF
# in the resulting tarball requires glibc <= 2.28.
#
# Usage (inside the container):
#   tools/build_linux_glibc228.sh --arch x64   --pcrecomp /pcrecomp \
#       --src /work --out /out --jobs 2
#   tools/build_linux_glibc228.sh --arch arm64 --pcrecomp /pcrecomp \
#       --src /work --out /out --jobs 2
#
#   --based-memory   use the fixed guest-memory base (default: OFF, dynamic base)
#
# Debian 10 apt repositories moved to archive.debian.org, and their Release
# files carry an expired Valid-Until; both are handled below.
# =============================================================================
set -euo pipefail

ARCH=""
SRC=/work
OUT=/out
JOBS=2
BASED_MEMORY=OFF
PCRECOMP="${PCRECOMP:-}"
SDL_PREFIX=/opt/daytona-sdl
SDL_WORK=/opt/daytona-sdl-build

while [ $# -gt 0 ]; do
    case "$1" in
        --arch)       ARCH="$2"; shift 2 ;;
        --pcrecomp)   PCRECOMP="$2"; shift 2 ;;
        --src)        SRC="$2"; shift 2 ;;
        --out)        OUT="$2"; shift 2 ;;
        --sdl-prefix) SDL_PREFIX="$2"; shift 2 ;;
        --jobs|-j)    JOBS="$2"; shift 2 ;;
        -j[0-9]*)     JOBS="${1#-j}"; shift ;;
        --based-memory) BASED_MEMORY=ON; shift ;;
        -h|--help)    sed -n '2,24p' "$0"; exit 0 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done

case "$ARCH" in
    x64|x86_64) ARCH=x64; STAGE_ARCH=x86_64; CM_ARCH=x86_64 ;;
    arm64|aarch64) ARCH=arm64; STAGE_ARCH=aarch64; CM_ARCH=aarch64 ;;
    *) echo "usage: $0 --arch x64|arm64 --pcrecomp DIR ..." >&2; exit 2 ;;
esac

HOST_ARCH=$(uname -m)
case "$ARCH:$HOST_ARCH" in
    x64:x86_64|arm64:aarch64) ;;
    *) echo "ERROR: native build requested for $ARCH but host is $HOST_ARCH." >&2
       echo "       Run inside a matching debian:10 container (no cross-compilation)." >&2
       exit 1 ;;
esac

DEBIAN_VER=$(cat /etc/debian_version 2>/dev/null || echo "?")
case "$DEBIAN_VER" in
    10.*|10) ;;
    *) echo "ERROR: expected Debian 10 (glibc 2.28), found '${DEBIAN_VER}'." >&2
       echo "       Run this script in a debian:10 container." >&2
       exit 1 ;;
esac

[ -n "$PCRECOMP" ] && [ -f "$PCRECOMP/cmake/pcrecomp_gen.cmake" ] || {
    echo "ERROR: --pcrecomp (or \$PCRECOMP) must point at a pcrecomp checkout" >&2
    exit 2
}
[ -f "$SRC/src/recomp/gen/recomp_funcs.h" ] || {
    echo "ERROR: no lifted code in $SRC/src/recomp/gen; run the lift first" >&2
    exit 2
}

echo "== Debian ${DEBIAN_VER}, host ${HOST_ARCH}, jobs ${JOBS}, based-memory ${BASED_MEMORY}"

# --- apt: point buster at archive.debian.org ---------------------------------
rm -f /etc/apt/sources.list.d/*.list 2>/dev/null || true
cat > /etc/apt/sources.list <<'EOF'
deb [trusted=yes] http://archive.debian.org/debian buster main
deb [trusted=yes] http://archive.debian.org/debian-security buster/updates main
EOF
cat > /etc/apt/apt.conf.d/99archive <<'EOF'
Acquire::Check-Valid-Until "false";
Acquire::Check-Date "false";
Acquire::Retries "3";
EOF

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends \
    ca-certificates curl xz-utils build-essential python3 pkg-config patchelf \
    libx11-dev libxext-dev libxrandr-dev libxcursor-dev libxi-dev \
    libxinerama-dev libxfixes-dev libgl1-mesa-dev libasound2-dev \
    libpulse-dev libudev-dev libdbus-1-dev libwayland-dev libxkbcommon-dev

# --- CMake >= 3.20: buster ships 3.13, download a portable upstream build ---
CMV=$(cmake --version 2>/dev/null | head -n 1 || true)
if ! echo "$CMV" | grep -qE 'version (3\.(2[0-9]|[3-9][0-9])|[4-9]\.)'; then
    echo "== installing CMake 3.25.3 (portable Linux ${CM_ARCH} tarball, glibc 2.17)"
    CM_URLS="https://github.com/Kitware/CMake/releases/download/v3.25.3/cmake-3.25.3-linux-${CM_ARCH}.tar.gz
https://cmake.org/files/v3.25/cmake-3.25.3-linux-${CM_ARCH}.tar.gz"
    ok=0
    for url in $CM_URLS; do
        echo "   try $url"
        if curl -fL --retry 3 -o /tmp/cmake.tar.gz "$url"; then ok=1; break; fi
        rm -f /tmp/cmake.tar.gz
    done
    [ "$ok" = 1 ] || { echo "ERROR: could not download CMake" >&2; exit 1; }
    tar -xzf /tmp/cmake.tar.gz -C /opt
    ln -sf "/opt/cmake-3.25.3-linux-${CM_ARCH}/bin/cmake" /usr/local/bin/cmake
    rm -f /tmp/cmake.tar.gz
fi
cmake --version | head -n 1
gcc --version | head -n 1

# --- SDL2 + SDL2_ttf from source (glibc 2.28, full gamepad surface) ----------
"$SRC/tools/build_sdl_linux.sh" --prefix "$SDL_PREFIX" --work "$SDL_WORK" --jobs "$JOBS"

export CMAKE_PREFIX_PATH="$SDL_PREFIX${CMAKE_PREFIX_PATH:+:$CMAKE_PREFIX_PATH}"
export PKG_CONFIG_PATH="$SDL_PREFIX/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"

# --- configure + build -------------------------------------------------------
BUILD="/build-linux-${ARCH}"
rm -rf "$BUILD"
cmake -S "$SRC" -B "$BUILD" \
    -DCMAKE_BUILD_TYPE=Release \
    -DPCRECOMP="$PCRECOMP" \
    -DDAYTONA_BASED_MEMORY="$BASED_MEMORY" \
    -DCMAKE_PREFIX_PATH="$SDL_PREFIX" \
    -DCMAKE_EXE_LINKER_FLAGS="-Wl,-rpath,\$ORIGIN/lib -ldl"
cmake --build "$BUILD" -j"$JOBS"

BIN="$BUILD/daytona_recomp"
[ -x "$BIN" ] || { echo "ERROR: $BIN was not produced" >&2; exit 1; }

# --- verify: ELF machine, glibc symbol ceiling, NEEDED libraries -------------
check_glibc() {
    local elf="$1" maxgl
    maxgl=$(readelf -V "$elf" | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/GLIBC_//' | sort -uV | tail -n 1)
    echo "   $elf: max required glibc symbol version ${maxgl:-none}"
    if [ -n "$maxgl" ] && [ "$(printf '%s\n%s\n' "$maxgl" 2.28 | sort -V | tail -n 1)" != "2.28" ]; then
        echo "ERROR: $elf requires GLIBC_${maxgl}, newer than the 2.28 baseline" >&2
        exit 1
    fi
}

echo "== $BIN"
readelf -h "$BIN" | grep -E "Class:|Machine:|Type:"
readelf -d "$BIN" | grep NEEDED || true
check_glibc "$BIN"
check_glibc "$SDL_PREFIX/lib/libSDL2.so"
check_glibc "$SDL_PREFIX/lib/libSDL2_ttf.so"

# --- package: bundle the self-built SDL stack and its non-glibc deps ---------
TMP=$(mktemp -d)
STAGE="$TMP/daytona-recomp-linux-${STAGE_ARCH}"
STAGE_LIB="$STAGE/lib"
mkdir -p "$STAGE_LIB"
cp "$BIN" "$STAGE/daytona_recomp"
cat > "$STAGE/run-daytona.sh" <<'RUN'
#!/usr/bin/env bash
# Launch daytona_recomp with the bundled SDL stack and a visible window.
# Usage: ./run-daytona.sh [path/to/game-dir]
#        DAYTONA_HEADLESS=1 ./run-daytona.sh [path/to/game-dir]   # no window
HERE="$(cd "$(dirname "$0")" && pwd)"
export LD_LIBRARY_PATH="$HERE/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
if [ "${DAYTONA_HEADLESS:-0}" != "1" ]; then
    export DAYTONA_INTERACTIVE=1
fi
exec "$HERE/daytona_recomp" "$@"
RUN
chmod +x "$STAGE/daytona_recomp" "$STAGE/run-daytona.sh"

SEARCH_DIRS=(
    "$SDL_PREFIX/lib"
    /usr/lib/x86_64-linux-gnu /usr/lib/x86_64-linux-gnu/pulseaudio
    /lib/x86_64-linux-gnu /usr/lib/aarch64-linux-gnu
    /usr/lib/aarch64-linux-gnu/pulseaudio /lib/aarch64-linux-gnu
    /usr/lib /lib
)

copy_deps() {
    local elf="$1" depth="$2" soname d
    [ "$depth" -gt 8 ] && return 0
    local needed
    needed=$(readelf -d "$elf" 2>/dev/null | sed -n 's/.*(NEEDED).*\[\([^]]*\)\].*/\1/p')
    for soname in $needed; do
        case "$soname" in
            libc.so.*|libm.so.*|libdl.so.*|libpthread.so.*|librt.so.*|ld-linux*|linux-vdso*) continue ;;
        esac
        [ -f "$STAGE_LIB/$soname" ] && continue
        for d in "${SEARCH_DIRS[@]}"; do
            if [ -f "$d/$soname" ]; then
                cp -L "$d/$soname" "$STAGE_LIB/$soname"
                echo "   bundled $soname (from $d)"
                check_glibc "$STAGE_LIB/$soname"
                copy_deps "$d/$soname" $((depth + 1))
                break
            fi
        done
    done
}

echo "== collecting runtime dependencies for ${ARCH}"
copy_deps "$STAGE/daytona_recomp" 0

# DT_RPATH (not DT_RUNPATH) so the loader also resolves indirect dependencies
# relative to the bundled lib directory; $ORIGIN is expanded per object.
patchelf --force-rpath --set-rpath '$ORIGIN/lib' "$STAGE/daytona_recomp"
for f in "$STAGE_LIB"/*.so*; do
    [ -f "$f" ] || continue
    patchelf --force-rpath --set-rpath '$ORIGIN' "$f" 2>/dev/null || true
done

echo "== packaged libs: $(ls -1 "$STAGE_LIB" | wc -l)"
readelf -d "$STAGE/daytona_recomp" | grep -E 'NEEDED|RPATH|RUNPATH' || true

mkdir -p "$OUT"
TARBALL="$OUT/daytona-recomp-linux-${STAGE_ARCH}.tar.gz"
tar -czf "$TARBALL" -C "$TMP" "daytona-recomp-linux-${STAGE_ARCH}"
rm -rf "$TMP"
echo "== wrote $TARBALL"
ls -la "$TARBALL"
