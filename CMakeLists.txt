cmake_minimum_required(VERSION 3.20)
project(daytona_recomp VERSION 0.1.0 LANGUAGES C)

if(IOS)
    # platform/ios/daytona_ios_ui.m (import guide, touch controls, device log)
    # is Objective-C.
    enable_language(OBJC)
endif()

set(CMAKE_C_STANDARD 17)
set(CMAKE_C_STANDARD_REQUIRED ON)

# Shown in the iOS bundle metadata (CI overrides it from the git tag).
set(DAYTONA_VERSION "${PROJECT_VERSION}" CACHE STRING "Port version string")

# ---- Project paths (all overridable from the cmake command line) -------------
set(PCRECOMP "$ENV{PCRECOMP}" CACHE PATH "pcrecomp toolchain checkout")
set(DAYTONA_ORIGINAL_DIR "${CMAKE_CURRENT_SOURCE_DIR}/game" CACHE PATH
    "user-supplied game directory, read only (default: ./game)")

option(DAYTONA_ENABLE_WIN32HLE "Compile the portable win32hle runtime with the lift" ON)
option(DAYTONA_SKIP_LIFT "Configure without the lifted code (host runtime only)" OFF)
option(DAYTONA_FAST_MEMORY "Compile generated lift with non-volatile memory macros and -O2" ON)
option(DAYTONA_LOCAL_REGS "Compile generated lift with local guest registers and a local x87 stack" ON)
option(DAYTONA_PROFILE "Instrument guest function entries for HLE profiling" OFF)
option(DAYTONA_FAST_DISPATCH "Cache indirect call targets and drop the icall trace ring (GCC/Clang)" ON)
set(_DAYTONA_BASED_DEFAULT ON)
if(ANDROID OR IOS)
    # Android arm64 kernels often give an app a 39-bit VA (16 TiB is outside
    # it) and iOS refuses the fixed 16 TiB slot: let the host pick the guest
    # memory base at run time there (same semantics, one reload per access).
    set(_DAYTONA_BASED_DEFAULT OFF)
endif()
option(DAYTONA_BASED_MEMORY "Compile a fixed guest-memory base into ADDR()" ${_DAYTONA_BASED_DEFAULT})
set(DAYTONA_MEM_BASE "0x100000000000ull" CACHE STRING "Guest-memory base used with DAYTONA_BASED_MEMORY")

if(NOT PCRECOMP)
    message(FATAL_ERROR
        "PCRECOMP is not set: point it at a pcrecomp checkout.\n"
        "  cmake -S . -B build -DPCRECOMP=/path/to/pcrecomp   (or export PCRECOMP)")
endif()
if(NOT EXISTS "${PCRECOMP}/cmake/pcrecomp_gen.cmake")
    message(FATAL_ERROR "no pcrecomp checkout at ${PCRECOMP} (cmake/pcrecomp_gen.cmake missing)")
endif()

# ---- Host --------------------------------------------------------------------
# src/main.c maps the two PE images, binds their imports to win32hle shims and
# starts the lifted entry point; the rest of the Win32 surface (DirectDraw,
# DirectSound, DirectInput, the MCI CD player) lives in src/.
# Android's SDLActivity loads libSDL2.so then libmain.so and dlsym()s "SDL_main",
# so the Android target is a shared library named "main"; other platforms get
# a normal executable.
if(ANDROID)
    add_library(daytona_recomp SHARED src/main.c)
    set_target_properties(daytona_recomp PROPERTIES OUTPUT_NAME "main")
else()
    add_executable(daytona_recomp src/main.c)
endif()

target_include_directories(daytona_recomp PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/src"
    "${CMAKE_CURRENT_SOURCE_DIR}/src/recomp"
    "${CMAKE_CURRENT_SOURCE_DIR}/src/recomp/gen"
)

if(DAYTONA_BASED_MEMORY)
    target_compile_definitions(daytona_recomp PRIVATE RECOMP_MEM_BASE=${DAYTONA_MEM_BASE})
endif()
# RECOMP_LOCAL_REGS definitions are added in the GEN_SOURCES block below once
# the lift has actually been transformed (Python 3 is required for the script).
if(DAYTONA_FAST_DISPATCH AND NOT MSVC)
    # pcrecomp's indirect-call resolver and trace ring default to settings that
    # suit multi-threaded DOS hosts. win32hle runs lifted code one thread at a
    # time under the machine lock and sets recomp_is_import, which are exactly
    # the preconditions pcrecomp documents for these three switches.
    target_compile_definitions(daytona_recomp PRIVATE
        RECOMP_NO_ICALL_TRACE RECOMP_RESOLVE_CACHE=8192 RECOMP_ICALL_SITE_CACHE)
endif()
if(DAYTONA_PROFILE AND NOT DAYTONA_LOCAL_REGS)
    message(FATAL_ERROR "DAYTONA_PROFILE requires DAYTONA_LOCAL_REGS=ON")
endif()
if(DAYTONA_PROFILE)
    target_compile_definitions(daytona_recomp PRIVATE DAYTONA_PROFILE)
    target_sources(daytona_recomp PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/recomp/prof.c")
endif()

# Baked-in default for the game directory, so a build configured against one
# copy of the game runs with no arguments at all.
target_compile_definitions(daytona_recomp PRIVATE
    DAYTONA_DEFAULT_GAME_DIR="${DAYTONA_ORIGINAL_DIR}")

# ---- Generated lift ----------------------------------------------------------
file(GLOB GEN_SOURCES CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/src/recomp/gen/*.c")

if(GEN_SOURCES)
    include("${PCRECOMP}/cmake/pcrecomp_gen.cmake")
    set(_gen_dir "${CMAKE_CURRENT_SOURCE_DIR}/src/recomp/gen")
    set(_use_local_regs OFF)
    if(DAYTONA_LOCAL_REGS)
        # Older lifts have register-global prologues; upgrade a copy of the
        # generated C at configure time so private gen.tar.gz deps work as-is.
        find_package(Python3 COMPONENTS Interpreter QUIET)
        if(Python3_Interpreter_FOUND)
            set(_cand "${CMAKE_CURRENT_BINARY_DIR}/gen_local")
            execute_process(
                COMMAND "${Python3_EXECUTABLE}"
                    "${CMAKE_CURRENT_SOURCE_DIR}/tools/local_regs.py"
                    "${CMAKE_CURRENT_SOURCE_DIR}/src/recomp/gen" --out "${_cand}"
                RESULT_VARIABLE _local_regs_rc
                OUTPUT_VARIABLE _local_regs_out
                ERROR_VARIABLE _local_regs_err)
            if(_local_regs_rc EQUAL 0)
                set(_gen_dir "${_cand}")
                set(_use_local_regs ON)
                message(STATUS "local_regs: enabled")
            else()
                message(WARNING "local_regs transform failed, using original lift: ${_local_regs_err}")
            endif()
        else()
            message(WARNING "Python3 not found: building lift without RECOMP_LOCAL_REGS")
        endif()
    endif()
    if(_use_local_regs)
        target_compile_definitions(daytona_recomp PRIVATE
            RECOMP_LOCAL_REGS RECOMP_X87_LOCAL RECOMP_X87_RING)
        target_include_directories(daytona_recomp BEFORE PRIVATE "${_gen_dir}")
    endif()
    # -include pulls in recomp_types.h + the optional fast-memory/profile
    # hooks before the generated source; -O2 overrides pcrecomp_gen.cmake's -O0.
    set(_gen_opts -g1 -include "${CMAKE_CURRENT_SOURCE_DIR}/src/recomp/fast_mem.h")
    if(DAYTONA_FAST_MEMORY)
        list(APPEND _gen_opts -O2 -fno-strict-aliasing)
    endif()
    pcrecomp_gen_sources(daytona_recomp DIR "${_gen_dir}" OPTIONS ${_gen_opts})
elseif(NOT DAYTONA_SKIP_LIFT)
    # The recompiled code is generated from the player's own EXE, so it cannot be
    # in the repository. Say so here rather than failing at link time with a wall
    # of undefined recomp_* symbols.
    message(FATAL_ERROR
        "src/recomp/gen is empty: the game has not been lifted yet.\n"
        "  Put your own copy of the game in ./game (or pass -DDAYTONA_ORIGINAL_DIR=), then run\n"
        "      python3 tools/setup.py --pcrecomp ${PCRECOMP}\n"
        "  and configure again. After that, 'cmake --build . --target setup' re-lifts in place.\n"
        "  -DDAYTONA_SKIP_LIFT=ON configures the host runtime alone.")
else()
    message(STATUS "DAYTONA_SKIP_LIFT=ON: building without the lifted code")
endif()

# ---- win32hle runtime --------------------------------------------------------
# Vendored from pcrecomp's MIT runtime (see vendor/win32hle/LICENSE and NOTICE)
# so the host layer is part of this repository and can evolve for mobile targets
# without depending on the toolchain checkout at build time.
if(DAYTONA_ENABLE_WIN32HLE AND GEN_SOURCES)
    file(GLOB HLE_SOURCES "${CMAKE_CURRENT_SOURCE_DIR}/vendor/win32hle/*.c")
    list(FILTER HLE_SOURCES EXCLUDE REGEX "_selftest\\.c$")

    if(CMAKE_SYSTEM_NAME STREQUAL "iOS" OR DAYTONA_IOS)
        target_compile_definitions(daytona_recomp PRIVATE DAYTONA_IOS)
    endif()
    set(DAYTONA_MOBILE OFF)
    if(ANDROID OR CMAKE_SYSTEM_NAME STREQUAL "iOS" OR DAYTONA_IOS)
        set(DAYTONA_MOBILE ON)
    endif()

    set(HOST_EXTRA_SOURCES
        "${CMAKE_CURRENT_SOURCE_DIR}/src/crash_report.c"
        "${CMAKE_CURRENT_SOURCE_DIR}/src/game_menu.c"
        "${CMAKE_CURRENT_SOURCE_DIR}/src/game_zip.c"
        "${CMAKE_CURRENT_SOURCE_DIR}/src/gamepad.c"
        "${CMAKE_CURRENT_SOURCE_DIR}/src/input_bridge.c"
        "${CMAKE_CURRENT_SOURCE_DIR}/src/menu_i18n.c"
        "${CMAKE_CURRENT_SOURCE_DIR}/src/native_menu.c"
        "${CMAKE_CURRENT_SOURCE_DIR}/src/paths.c"
        "${CMAKE_CURRENT_SOURCE_DIR}/src/platform.c"
        "${CMAKE_CURRENT_SOURCE_DIR}/src/touch_pad.c"
        "${CMAKE_CURRENT_SOURCE_DIR}/src/vm_handlers.c"
    )
    if(NOT DAYTONA_MOBILE)
        # Development-only pieces: a localhost input socket and a frame
        # recorder. Neither belongs in a mobile package.
        list(APPEND HOST_EXTRA_SOURCES
            "${CMAKE_CURRENT_SOURCE_DIR}/src/frame_capture.c"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/remote_input.c")
    endif()

    target_sources(daytona_recomp PRIVATE
        ${HLE_SOURCES}
        "${CMAKE_CURRENT_SOURCE_DIR}/src/imports.c"
        "${CMAKE_CURRENT_SOURCE_DIR}/src/mci.c"
        ${HOST_EXTRA_SOURCES}
    )
    target_include_directories(daytona_recomp PRIVATE
        "${CMAKE_CURRENT_SOURCE_DIR}/vendor/win32hle"
        "${PCRECOMP}/runtime/native32"
        "${PCRECOMP}/runtime/recomp32"
        "${PCRECOMP}/runtime/compat"
    )

    # A prebuilt SDL stack from tools/build_sdl_android.sh, build_sdl_ios.sh or
    # build_sdl_linux.sh. Keeps mobile builds independent of system packages.
    set(DAYTONA_SDL2_DIR "" CACHE PATH "prebuilt SDL2/SDL2_ttf prefix")
    if(DAYTONA_SDL2_DIR)
        list(APPEND CMAKE_PREFIX_PATH "${DAYTONA_SDL2_DIR}")
        set(ENV{PKG_CONFIG_PATH} "${DAYTONA_SDL2_DIR}/lib/pkgconfig:$ENV{PKG_CONFIG_PATH}")
        link_directories("${DAYTONA_SDL2_DIR}/lib")
        # Sources include <SDL2/SDL.h> (and SDL_ttf.h is in the same place), so
        # the prefix's include root must be searched as well as include/SDL2:
        # pkg-config alone only reports the latter.
        target_include_directories(daytona_recomp PRIVATE
            "${DAYTONA_SDL2_DIR}/include" "${DAYTONA_SDL2_DIR}/include/SDL2")
    endif()

    find_package(SDL2 QUIET)
    if(SDL2_FOUND)
        target_link_libraries(daytona_recomp PRIVATE SDL2::SDL2)
    elseif(DAYTONA_SDL2_DIR AND EXISTS "${DAYTONA_SDL2_DIR}/lib/libSDL2.a")
        # iOS static prefix without a usable SDL2 package config.
        target_link_libraries(daytona_recomp PRIVATE "${DAYTONA_SDL2_DIR}/lib/libSDL2.a")
    elseif(DAYTONA_SDL2_DIR AND EXISTS "${DAYTONA_SDL2_DIR}/lib/libSDL2.so")
        target_link_libraries(daytona_recomp PRIVATE "${DAYTONA_SDL2_DIR}/lib/libSDL2.so")
    else()
        message(WARNING "SDL2 not found: win32hle needs it for screen, input and audio at link time.")
    endif()
    if(IOS)
        # SDL2's UIKit main() lives in libSDL2main.a (built by build_sdl_ios.sh)
        # and calls the app's SDL_main (src/main.c). Some SDL2 configs put it
        # in SDL2::SDL2, some only export the separate target/library.
        if(TARGET SDL2::SDL2main)
            target_link_libraries(daytona_recomp PRIVATE SDL2::SDL2main)
        elseif(DAYTONA_SDL2_DIR AND EXISTS "${DAYTONA_SDL2_DIR}/lib/libSDL2main.a")
            target_link_libraries(daytona_recomp PRIVATE "${DAYTONA_SDL2_DIR}/lib/libSDL2main.a")
        else()
            message(WARNING "libSDL2main.a not found: the iOS bundle has no main()")
        endif()
    endif()

    if(IOS AND DAYTONA_SDL2_DIR AND EXISTS "${DAYTONA_SDL2_DIR}/lib/libSDL2_ttf.a")
        # iOS has no system FreeType, so link our static SDL2_ttf + freetype
        # archives directly. SDL2_ttf.pc in the prefix only names -lSDL2_ttf
        # and omits FreeType, which fails at ld time with _FT_* undefined.
        target_include_directories(daytona_recomp PRIVATE
            "${DAYTONA_SDL2_DIR}/include" "${DAYTONA_SDL2_DIR}/include/SDL2"
            "${DAYTONA_SDL2_DIR}/include/freetype2")
        target_link_libraries(daytona_recomp PRIVATE
            "${DAYTONA_SDL2_DIR}/lib/libSDL2_ttf.a" "${DAYTONA_SDL2_DIR}/lib/libfreetype.a")
    else()
        find_package(PkgConfig QUIET)
        if(PkgConfig_FOUND)
            pkg_check_modules(SDL2_TTF QUIET SDL2_ttf)
        endif()
        if(SDL2_TTF_FOUND)
            target_include_directories(daytona_recomp PRIVATE ${SDL2_TTF_INCLUDE_DIRS})
            target_link_directories(daytona_recomp PRIVATE ${SDL2_TTF_LIBRARY_DIRS})
            target_link_libraries(daytona_recomp PRIVATE ${SDL2_TTF_LIBRARIES})
        elseif(DAYTONA_SDL2_DIR AND EXISTS "${DAYTONA_SDL2_DIR}/lib/libSDL2_ttf.a")
            target_include_directories(daytona_recomp PRIVATE
                "${DAYTONA_SDL2_DIR}/include" "${DAYTONA_SDL2_DIR}/include/SDL2")
            target_link_libraries(daytona_recomp PRIVATE
                "${DAYTONA_SDL2_DIR}/lib/libSDL2_ttf.a" "${DAYTONA_SDL2_DIR}/lib/libfreetype.a")
        endif()
    endif()

    find_package(Threads QUIET)
    if(Threads_FOUND)
        target_link_libraries(daytona_recomp PRIVATE Threads::Threads)
    endif()
    if(ANDROID)
        target_link_libraries(daytona_recomp PRIVATE android log)
    endif()
    # game_zip.c (classic ZIP inflate + CRC32) uses zlib on all targets.
    target_link_libraries(daytona_recomp PRIVATE z)
    if(NOT MSVC AND NOT APPLE)
        target_link_libraries(daytona_recomp PRIVATE m)
        # Keep symbols in the dynamic table so crash_report.c can name the
        # lifted function that faulted (e.g. sub_00456F30) instead of an offset.
        # Darwin's linker has no -rdynamic, and mobile packages exclude it.
        if(NOT DAYTONA_MOBILE OR ANDROID)
            target_link_options(daytona_recomp PRIVATE -rdynamic)
        endif()
    endif()
endif()

# ---- iOS: app bundle ---------------------------------------------------------
if(IOS)
    set_target_properties(daytona_recomp PROPERTIES
        MACOSX_BUNDLE TRUE
        MACOSX_BUNDLE_BUNDLE_NAME "Daytona"
        MACOSX_BUNDLE_GUI_IDENTIFIER "com.daytona.recomp"
        MACOSX_BUNDLE_SHORT_VERSION_STRING "${DAYTONA_VERSION}"
        MACOSX_BUNDLE_BUNDLE_VERSION "${DAYTONA_VERSION}"
        MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/platform/ios/Info.plist.in")
    # Native UIKit helpers: import guide, touch controls and stderr ->
    # Documents/daytona.log (platform/ios/daytona_ios_ui.m, ARC).
    set(_daytona_ios_ui "${CMAKE_CURRENT_SOURCE_DIR}/platform/ios/daytona_ios_ui.m")
    set(_daytona_ios_menu "${CMAKE_CURRENT_SOURCE_DIR}/platform/ios/daytona_ios_menu.m")
    target_sources(daytona_recomp PRIVATE "${_daytona_ios_ui}" "${_daytona_ios_menu}")
    set_source_files_properties("${_daytona_ios_ui}" "${_daytona_ios_menu}" PROPERTIES
        COMPILE_FLAGS "-fobjc-arc")
    # App icon: asset catalog compiled by Xcode's actool into Assets.car; the
    # Info.plist selects it with CFBundleIconName=AppIcon.
    set_target_properties(daytona_recomp PROPERTIES
        XCODE_ATTRIBUTE_ASSETCATALOG_COMPILER_APPICON_NAME "AppIcon"
        XCODE_ATTRIBUTE_CLANG_ENABLE_OBJC_ARC "YES"
        XCODE_ATTRIBUTE_PRODUCT_BUNDLE_IDENTIFIER "com.daytona.recomp"
        XCODE_ATTRIBUTE_TARGETED_DEVICE_FAMILY "1,2")
    set(_daytona_ios_assets "${CMAKE_CURRENT_SOURCE_DIR}/platform/ios/Assets.xcassets")
    if(IS_DIRECTORY "${_daytona_ios_assets}")
        target_sources(daytona_recomp PRIVATE "${_daytona_ios_assets}")
        set_source_files_properties("${_daytona_ios_assets}" PROPERTIES
            MACOSX_PACKAGE_LOCATION "Resources")
    else()
        message(WARNING "missing ${_daytona_ios_assets}: the app will have no icon")
    endif()
    # What a static SDL2 app links on iOS. If the Mac build names a missing
    # symbol, add its framework here.
    foreach(_fw UIKit Foundation CoreGraphics QuartzCore CoreFoundation
                CoreAudio AudioToolbox AVFoundation CoreMotion GameController
                Metal OpenGLES Security CoreVideo CoreMedia
                CoreBluetooth CoreHaptics)
        target_link_libraries(daytona_recomp PRIVATE "-framework ${_fw}")
    endforeach()
endif()

# ---- Code generation and metadata targets ------------------------------------
find_package(Python3 COMPONENTS Interpreter QUIET)
if(Python3_FOUND)
    # Verify the player's game files, then lift them. Separate from the build on
    # purpose: it reads the EXE, takes a minute, and only has to happen once (or
    # again when the game directory or the toolchain changes).
    add_custom_target(setup
        COMMAND ${Python3_EXECUTABLE} "${CMAKE_CURRENT_SOURCE_DIR}/tools/setup.py"
            --game-dir "${DAYTONA_ORIGINAL_DIR}"
            --pcrecomp "${PCRECOMP}"
        COMMENT "Verifying the game files and lifting them into src/recomp/gen"
        VERBATIM)

    add_custom_target(import_bridge
        COMMAND ${Python3_EXECUTABLE} "${CMAKE_CURRENT_SOURCE_DIR}/tools/gen_import_bridge.py"
            --pcrecomp "${PCRECOMP}"
            --analysis-dir "${CMAKE_CURRENT_SOURCE_DIR}/analysis"
            --output-dir "${CMAKE_CURRENT_SOURCE_DIR}/config"
        WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
        COMMENT "Regenerating the Win32 import bridge manifest"
    )

    add_custom_target(toolchain_lock
        COMMAND ${Python3_EXECUTABLE} "${CMAKE_CURRENT_SOURCE_DIR}/tools/gen_toolchain_lock.py"
            --pcrecomp "${PCRECOMP}"
            --output "${CMAKE_CURRENT_SOURCE_DIR}/config/toolchain.lock.json"
        WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
        COMMENT "Pinning pcrecomp file hashes"
    )
endif()

add_custom_target(lift_codegen
    COMMAND ${CMAKE_COMMAND} -E echo
        "Lift driver lands in phase 3; run tools/gen_import_bridge.py meanwhile."
    COMMENT "Placeholder for the phase-3 lift driver"
)

# ---- Install -----------------------------------------------------------------
# Only the port is installed: the lifted code is compiled into the binary, and
# the game's own files are the player's to supply (see README).
include(GNUInstallDirs)
if(IOS)
    # A MACOSX_BUNDLE target needs a BUNDLE destination; without it CMake
    # refuses to configure (and the Xcode build never starts).
    install(TARGETS daytona_recomp
        BUNDLE DESTINATION "."
        RUNTIME DESTINATION "${CMAKE_INSTALL_BINDIR}")
else()
    install(TARGETS daytona_recomp RUNTIME DESTINATION "${CMAKE_INSTALL_BINDIR}")
endif()
if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/README.md")
    install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/README.md"
        DESTINATION "${CMAKE_INSTALL_DOCDIR}")
endif()
if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/docs")
    install(DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/docs/"
        DESTINATION "${CMAKE_INSTALL_DOCDIR}/docs")
endif()
