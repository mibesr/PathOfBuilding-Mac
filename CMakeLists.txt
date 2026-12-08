cmake_minimum_required(VERSION 3.15)

# ----- vcpkg toolchain (must come before project()) -----
# The SimpleGraphic submodule vendors vcpkg. Our overlay triplet
# (arm64-osx-pob) lives in this wrapper's own vcpkg-triplets/ directory
# and controls wrapper-specific release policy: ANGLE is forced shared so
# GLFW can dlopen libEGL.dylib, and VCPKG_OSX_DEPLOYMENT_TARGET is pinned
# to 11.0 to match the wrapper's CMAKE_OSX_DEPLOYMENT_TARGET. We auto-wire
# the toolchain here so `cmake -B build` Just Works without the user
# having to pass -DCMAKE_TOOLCHAIN_FILE.
# ----- Bidirectional macOS Architecture & vcpkg Triplet Resolution -----
# Defaults to arm64-osx-pob. If either x64-osx-pob or CMAKE_OSX_ARCHITECTURES=x86_64
# is specified, automatically aligns the other variable to prevent cross-compile mismatches.
if (APPLE)
    list(APPEND VCPKG_OVERLAY_TRIPLETS
        "${CMAKE_CURRENT_SOURCE_DIR}/vcpkg-triplets")
    set(VCPKG_OVERLAY_TRIPLETS "${VCPKG_OVERLAY_TRIPLETS}" CACHE STRING "")

    if(NOT DEFINED VCPKG_TARGET_TRIPLET)
        set(_default_triplet "arm64-osx-pob")
        if(CMAKE_OSX_ARCHITECTURES STREQUAL "x86_64")
            set(_default_triplet "x64-osx-pob")
        endif()
        set(VCPKG_TARGET_TRIPLET "${_default_triplet}" CACHE STRING "")
    endif()

    set(VCPKG_HOST_TRIPLET "${VCPKG_TARGET_TRIPLET}" CACHE STRING "")

    if(NOT DEFINED CMAKE_OSX_ARCHITECTURES)
        set(_default_arch "arm64")
        if(VCPKG_TARGET_TRIPLET MATCHES "^x64-")
            set(_default_arch "x86_64")
        endif()
        set(CMAKE_OSX_ARCHITECTURES "${_default_arch}" CACHE STRING "")
    endif()
endif()

if (NOT DEFINED CMAKE_TOOLCHAIN_FILE)
    set(CMAKE_TOOLCHAIN_FILE
        "${CMAKE_CURRENT_SOURCE_DIR}/SimpleGraphic/vcpkg/scripts/buildsystems/vcpkg.cmake"
        CACHE FILEPATH "")
endif()

# vcpkg manifest (vcpkg.json + vcpkg-configuration.json) lives inside the
# SimpleGraphic submodule. Point vcpkg's manifest discovery at that directory
# so it picks up the engine's dependency list.
if (NOT DEFINED VCPKG_MANIFEST_DIR)
    set(VCPKG_MANIFEST_DIR
        "${CMAKE_CURRENT_SOURCE_DIR}/SimpleGraphic"
        CACHE PATH "")
endif()

# Minimum macOS version the shipped binary will load on. 11.0 (Big Sur) is
# the first macOS to support Apple Silicon, and this wrapper is arm64-only,
# so lower targets are meaningless. Must be set before the first project()
# call because CMake reads it during Apple toolchain detection. Overridable
# via -DCMAKE_OSX_DEPLOYMENT_TARGET at configure time.
if (NOT DEFINED CACHE{CMAKE_OSX_DEPLOYMENT_TARGET})
    set(CMAKE_OSX_DEPLOYMENT_TARGET "11.0" CACHE STRING
        "Minimum macOS version the .app bundle runs on")
endif()

# ----- Architecture-Specific ANGLE Backend Selection -----
# Use Metal on arm64 (Apple Silicon). On x86_64 (Intel Macs), omit the "metal"
# feature so ANGLE compiles with its native desktop OpenGL (CGL) backend, ensuring
# compatibility with older Intel GPUs (MTLGPUFamilyMac1) and OCLP systems.
set(_sg_vcpkg_json "${CMAKE_CURRENT_SOURCE_DIR}/SimpleGraphic/vcpkg.json")
if(EXISTS "${_sg_vcpkg_json}")
    file(READ "${_sg_vcpkg_json}" _vcpkg_json_txt)
    if(VCPKG_TARGET_TRIPLET MATCHES "^x64-")
        string(REPLACE "\"features\": [\"metal\"]" "\"features\": []" _vcpkg_json_txt "${_vcpkg_json_txt}")
    else()
        string(REPLACE "\"features\": []" "\"features\": [\"metal\"]" _vcpkg_json_txt "${_vcpkg_json_txt}")
    endif()
    file(WRITE "${_sg_vcpkg_json}" "${_vcpkg_json_txt}")
endif()

project(PathOfBuilding-Mac C CXX)

# launcher.cpp leans on <filesystem> and <optional>.
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

if (NOT APPLE)
    message(FATAL_ERROR
        "PathOfBuilding-Mac is the macOS distribution wrapper for PoB. "
        "To build SimpleGraphic on Linux/Windows, build the SimpleGraphic "
        "submodule directly, not this top-level project.")
endif()

# ----- Bundle configuration -----
# These variables control which PoB variant is built. Defaults produce the
# PoE1 "Path of Building.app". Override via -D flags on the cmake invocation
# to build the PoE2 variant from the same CMakeLists:
#
#   cmake -B build-poe2 \
#       -DPOB_LUA_TREE=PathOfBuilding-PoE2 \
#       -DPOB_BUNDLE_VERSION=0.15.0 \
#       -DPOB_BUNDLE_NAME="Path of Building - PoE2" \
#       -DPOB_BUNDLE_ID=ch.spidy.PathOfBuildingMacPoE2 \
#       -DPOB_APP_SUPPORT_DIR=PathOfBuildingMacPoE2
set(POB_BUNDLE_NAME "Path of Building"
    CACHE STRING "Display name and .app filename for the bundle")
set(POB_BUNDLE_ID "ch.spidy.PathOfBuildingMac"
    CACHE STRING "CFBundleIdentifier for the bundle")
set(POB_APP_SUPPORT_DIR "PathOfBuildingMac"
    CACHE STRING "Subdirectory name under ~/Library/Application Support")
set(POB_LUA_TREE "${CMAKE_CURRENT_SOURCE_DIR}/PathOfBuilding"
    CACHE PATH "Path to the PathOfBuilding Lua tree to bundle")

set(POB_BIN_DEST "${POB_BUNDLE_NAME}.app/Contents/MacOS"
    CACHE STRING "Where SimpleGraphic dylibs land inside the bundle" FORCE)
set(POB_RES_DEST "${POB_BUNDLE_NAME}.app/Contents/Resources"
    CACHE STRING "Where bundled resources land inside the bundle" FORCE)

# ----- Build the engine -----
# SimpleGraphic produces libSimpleGraphic.dylib + lcurl/lzip/lua-utf8/socket
# helper modules. Its install rules use POB_BIN_DEST (set above) so everything
# lands in Contents/MacOS.
# ----- Idempotent SimpleGraphic Patches for macOS -----
# (1) ImGui: Enable OpenGL ES 3.0 and link against ANGLE's libGLESv2 on Darwin
#     instead of linking Apple's deprecated system OpenGL.framework.
# (2) DPI & Cursor Scaling: Compute dpiScale and cursor coordinates from the actual
#     framebuffer-to-window ratio (fbSize / size) to support both 2x Retina Metal
#     surfaces and 1x CGL OpenGL surfaces seamlessly.
file(READ "${CMAKE_CURRENT_SOURCE_DIR}/SimpleGraphic/CMakeLists.txt" _sg_cmake)
string(REPLACE
    "if (CMAKE_SYSTEM_NAME MATCHES \"Linux\")\n    # On Linux:"
    "if (CMAKE_SYSTEM_NAME MATCHES \"Linux|Darwin\")\n    # On Linux/macOS:"
    _sg_cmake "${_sg_cmake}")
string(REPLACE
    "if (CMAKE_SYSTEM_NAME MATCHES \"Linux\")\n    target_link_libraries(imgui PUBLIC glfw GLESv2)"
    "if (CMAKE_SYSTEM_NAME MATCHES \"Linux|Darwin\")\n    target_link_libraries(imgui PUBLIC glfw unofficial::angle::libGLESv2)"
    _sg_cmake "${_sg_cmake}")
file(WRITE "${CMAKE_CURRENT_SOURCE_DIR}/SimpleGraphic/CMakeLists.txt" "${_sg_cmake}")

file(READ "${CMAKE_CURRENT_SOURCE_DIR}/SimpleGraphic/engine/system/win/sys_video.cpp" _sg_vid)
if(NOT _sg_vid MATCHES "vid\.fbSize\[0\] / \(double\)vid\.size\[0\]")
    string(REPLACE
        "xpos *= vid.dpiScale;\n\typos *= vid.dpiScale;"
        "if (vid.size[0] > 0 && vid.size[1] > 0) {\n\t\txpos *= (double)vid.fbSize[0] / (double)vid.size[0];\n\t\typos *= (double)vid.fbSize[1] / (double)vid.size[1];\n\t}"
        _sg_vid "${_sg_vid}")
    string(REPLACE
        "if (!ignoreDpiScale) {\n\t\tglfwGetWindowContentScale(wnd, &sys->video->vid.dpiScale, nullptr);\n\t}"
        "if (!ignoreDpiScale && vid.size[0] > 0) {\n\t\tvid.dpiScale = (float)vid.fbSize[0] / (float)vid.size[0];\n\t}"
        _sg_vid "${_sg_vid}")
    string(REPLACE
        "if (!video->ignoreDpiScale) {\n\t\t\t\tvideo->vid.dpiScale = xScale;\n\t\t\t}"
        "if (!video->ignoreDpiScale && video->vid.size[0] > 0) {\n\t\t\t\tvideo->vid.dpiScale = (float)video->vid.fbSize[0] / (float)video->vid.size[0];\n\t\t\t}"
        _sg_vid "${_sg_vid}")
    string(REPLACE
        "vid.fbSize[0] = width;\n\t\tvid.fbSize[1] = height;"
        "vid.fbSize[0] = width;\n\t\tvid.fbSize[1] = height;\n\t\tif (!ignoreDpiScale && vid.size[0] > 0) vid.dpiScale = (float)vid.fbSize[0] / (float)vid.size[0];"
        _sg_vid "${_sg_vid}")
    string(REPLACE
        "if (!!(cur.flags & VID_MAXIMIZE)) {\n\t\t\tglfwMaximizeWindow(wnd);\n\t\t}\n\t\tglfwShowWindow(wnd);"
        "if (!!(cur.flags & VID_MAXIMIZE)) {\n\t\t\tglfwMaximizeWindow(wnd);\n\t\t}\n\t\tglfwPollEvents();\n\t\tglfwShowWindow(wnd);"
        _sg_vid "${_sg_vid}")
    file(WRITE "${CMAKE_CURRENT_SOURCE_DIR}/SimpleGraphic/engine/system/win/sys_video.cpp" "${_sg_vid}")
endif()


# (3) macOS CoreText CJK/Hangul Glyph Fallback: Dynamically rasterize non-ASCII
#     Unicode codepoints via CoreText so SimpleGraphic renders CJK/Hangul cleanly
#     instead of [U+XXXX] tofu boxes.
file(READ "${CMAKE_CURRENT_SOURCE_DIR}/SimpleGraphic/engine/render/r_font.cpp" _sg_font)
if(NOT _sg_font MATCHES "mac_coretext_font.h")
    string(REPLACE
        "#include \"r_local.h\""
        "#include \"r_local.h\"\n#ifdef __APPLE__\n#include \"${CMAKE_CURRENT_SOURCE_DIR}/macos/mac_coretext_font.h\"\n#endif"
        _sg_font "${_sg_font}")
    string(REPLACE
        "\t\telse if (ch >= (unsigned)fh->numGlyph) {\n\t\t\tauto tofu = BuildTofuString(ch);"
        "\t\telse if (ch >= (unsigned)fh->numGlyph) {\n#ifdef __APPLE__\n\t\t\tif (auto* mg = MacCoreTextGlyphCache::Instance().GetGlyph(renderer, height, ch)) {\n\t\t\t\twidth += mg->advance;\n\t\t\t\twidth = std::ceil(width);\n\t\t\t\t++idx;\n\t\t\t\tcontinue;\n\t\t\t}\n#endif\n\t\t\tauto tofu = BuildTofuString(ch);"
        _sg_font "${_sg_font}")
    string(REPLACE
        "\t\telse if (*I >= (unsigned)fh->numGlyph) {\n\t\t\tauto tofu = BuildTofuString(*I);"
        "\t\telse if (*I >= (unsigned)fh->numGlyph) {\n#ifdef __APPLE__\n\t\t\tif (auto* mg = MacCoreTextGlyphCache::Instance().GetGlyph(renderer, height, *I)) {\n\t\t\t\tx += mg->advance;\n\t\t\t\tx = std::ceil(x);\n\t\t\t\tif (curX <= x) {\n\t\t\t\t\treturn std::distance(str.begin(), I);\n\t\t\t\t}\n\t\t\t\t++I;\n\t\t\t\tcontinue;\n\t\t\t}\n#endif\n\t\t\tauto tofu = BuildTofuString(*I);"
        _sg_font "${_sg_font}")
    string(REPLACE
        "\t\t// Draw unprintable characters as tofu placeholders\n\t\tauto ch = tail[0];\n\t\tif (ch >= (unsigned)fh->numGlyph) {\n\t\t\tauto tofu = BuildTofuString(ch);"
        "\t\t// Draw unprintable characters via macOS CoreText or tofu placeholders\n\t\tauto ch = tail[0];\n\t\tif (ch >= (unsigned)fh->numGlyph) {\n#ifdef __APPLE__\n\t\t\tif (auto* mg = MacCoreTextGlyphCache::Instance().GetGlyph(renderer, height, ch)) {\n\t\t\t\tif (curTex != mg->tex) {\n\t\t\t\t\tcurTex = mg->tex;\n\t\t\t\t\trenderer->curLayer->Bind(mg->tex);\n\t\t\t\t}\n\t\t\t\tif (x + mg->width >= 0 && x < renderer->VirtualScreenWidth()) {\n\t\t\t\t\trenderer->curLayer->Quad(\n\t\t\t\t\t\t0.0f, 0.0f, x, y,\n\t\t\t\t\t\t1.0f, 0.0f, x + mg->width, y,\n\t\t\t\t\t\t1.0f, 1.0f, x + mg->width, y + mg->height,\n\t\t\t\t\t\t0.0f, 1.0f, x, y + mg->height\n\t\t\t\t\t);\n\t\t\t\t}\n\t\t\t\tx += mg->advance;\n\t\t\t\tx = std::ceil(x);\n\t\t\t\ttail = tail.substr(1);\n\t\t\t\tcontinue;\n\t\t\t}\n#endif\n\t\t\tauto tofu = BuildTofuString(ch);"
        _sg_font "${_sg_font}")
    file(WRITE "${CMAKE_CURRENT_SOURCE_DIR}/SimpleGraphic/engine/render/r_font.cpp" "${_sg_font}")
endif()


# (4) Fix r_tex_c in-memory image constructor member shadowing in r_texture.cpp
file(READ "${CMAKE_CURRENT_SOURCE_DIR}/SimpleGraphic/engine/render/r_texture.cpp" _sg_tex)
string(REPLACE
    "r_tex_c::r_tex_c(r_ITexManager* manager, std::unique_ptr<image_c> img, int flags)\n{\n\tInit(manager, {}, flags);\n\n\t// Direct upload\n\timg = BuildMipSet(std::move(img));"
    "r_tex_c::r_tex_c(r_ITexManager* manager, std::unique_ptr<image_c> inImg, int flags)\n{\n\tInit(manager, {}, flags);\n\n\t// Direct upload\n\tthis->img = BuildMipSet(std::move(inImg));"
    _sg_tex "${_sg_tex}")
file(WRITE "${CMAKE_CURRENT_SOURCE_DIR}/SimpleGraphic/engine/render/r_texture.cpp" "${_sg_tex}")

add_subdirectory(SimpleGraphic)

# ----- Bundle target -----
# ----- Single-Source Bundle Version Resolution & Submodule Sync -----
# Auto-detects POB_BUNDLE_VERSION from ${POB_LUA_TREE}/manifest.xml when omitted.
# If explicitly passed and out of sync with the submodule, automatically checks out
# the matching release tag so Info.plist, Lua scripts, and manifest.xml stay aligned.
function(_read_pob_manifest_version out_var)
    set(_ver "")
    if(EXISTS "${POB_LUA_TREE}/manifest.xml")
        file(READ "${POB_LUA_TREE}/manifest.xml" _ver_manifest)
        if(_ver_manifest MATCHES "<Version[^>]*number=\"([^\"]+)\"")
            set(_ver "${CMAKE_MATCH_1}")
        endif()
    endif()
    set(${out_var} "${_ver}" PARENT_SCOPE)
endfunction()

_read_pob_manifest_version(_manifest_pob_version)

if(NOT DEFINED POB_BUNDLE_VERSION OR POB_BUNDLE_VERSION STREQUAL "")
    if(NOT _manifest_pob_version STREQUAL "")
        set(POB_BUNDLE_VERSION "${_manifest_pob_version}"
            CACHE STRING "PoB version — auto-detected from manifest.xml" FORCE)
    else()
        set(POB_BUNDLE_VERSION "0.0.0"
            CACHE STRING "PoB version — fallback default" FORCE)
    endif()
elseif(NOT _manifest_pob_version STREQUAL "" AND NOT POB_BUNDLE_VERSION STREQUAL _manifest_pob_version)
    message(STATUS "POB_BUNDLE_VERSION (${POB_BUNDLE_VERSION}) differs from manifest.xml (${_manifest_pob_version}), syncing submodule ${POB_LUA_TREE}...")
    find_package(Git QUIET)
    if(GIT_FOUND AND EXISTS "${POB_LUA_TREE}/.git")
        execute_process(
            COMMAND "${GIT_EXECUTABLE}" -C "${POB_LUA_TREE}" fetch --depth=1 --tags --prune
            RESULT_VARIABLE _git_fetch_res
            OUTPUT_QUIET ERROR_QUIET
        )
        execute_process(
            COMMAND "${GIT_EXECUTABLE}" -C "${POB_LUA_TREE}" checkout "v${POB_BUNDLE_VERSION}"
            RESULT_VARIABLE _git_co_res
            OUTPUT_QUIET ERROR_QUIET
        )
        if(NOT _git_co_res EQUAL 0)
            execute_process(
                COMMAND "${GIT_EXECUTABLE}" -C "${POB_LUA_TREE}" checkout "${POB_BUNDLE_VERSION}"
                RESULT_VARIABLE _git_co_res
            )
        endif()
        if(_git_co_res EQUAL 0)
            _read_pob_manifest_version(_manifest_pob_version)
            message(STATUS "Synced submodule ${POB_LUA_TREE} to version ${_manifest_pob_version}")
        else()
            message(WARNING "Failed to checkout tag v${POB_BUNDLE_VERSION} or ${POB_BUNDLE_VERSION} in ${POB_LUA_TREE}")
        endif()
    endif()
endif()
message(STATUS "Bundling ${POB_BUNDLE_NAME} version ${POB_BUNDLE_VERSION}")

set(POB_MAC_VERSION "dev"
    CACHE STRING "Wrapper release tag (mac-vX.Y.Z) — drives the in-app update notifier; \"dev\" disables it")

set(POB_APPICON "${CMAKE_CURRENT_SOURCE_DIR}/macos/AppIcon.icns")
set_source_files_properties(${POB_APPICON} PROPERTIES
    MACOSX_PACKAGE_LOCATION "Resources")

add_executable(PathOfBuilding MACOSX_BUNDLE
    macos/launcher.cpp
    ${POB_APPICON}
)
target_link_libraries(PathOfBuilding PRIVATE ${CMAKE_DL_LIBS})

target_compile_definitions(PathOfBuilding PRIVATE
    POB_BUNDLE_VERSION_STRING="${POB_BUNDLE_VERSION}"
    POB_MAC_VERSION_STRING="${POB_MAC_VERSION}"
    POB_APP_SUPPORT_DIR="${POB_APP_SUPPORT_DIR}"
)

set_target_properties(PathOfBuilding PROPERTIES
    OUTPUT_NAME "${POB_BUNDLE_NAME}"
    MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/macos/Info.plist.in"
    MACOSX_BUNDLE_BUNDLE_NAME "${POB_BUNDLE_NAME}"
    MACOSX_BUNDLE_GUI_IDENTIFIER "${POB_BUNDLE_ID}"
    MACOSX_BUNDLE_BUNDLE_VERSION "${POB_BUNDLE_VERSION}"
    MACOSX_BUNDLE_SHORT_VERSION_STRING "${POB_BUNDLE_VERSION}"
    MACOSX_BUNDLE_ICON_FILE "AppIcon"
)

install(TARGETS PathOfBuilding
    BUNDLE DESTINATION "."
    RUNTIME DESTINATION "${POB_BIN_DEST}"
)

# The upstream vcpkg angle port produces dylibs named liblibEGL_angle.dylib
# and liblibGLESv2_angle.dylib (double "lib" prefix + "_angle" suffix). Our
# launcher and GLFW dlopen by the standard names (libEGL / libGLESv2), so we
# rename, fix install names, and patch cross-references after install.
install(CODE "
    set(_bd \"\${CMAKE_INSTALL_PREFIX}/${POB_BIN_DEST}\")
    if (EXISTS \"\${_bd}/liblibEGL_angle.dylib\")
        file(RENAME \"\${_bd}/liblibEGL_angle.dylib\" \"\${_bd}/libEGL.dylib\")
        execute_process(COMMAND install_name_tool -id @rpath/libEGL.dylib \"\${_bd}/libEGL.dylib\")
    endif()
    if (EXISTS \"\${_bd}/liblibGLESv2_angle.dylib\")
        file(RENAME \"\${_bd}/liblibGLESv2_angle.dylib\" \"\${_bd}/libGLESv2.dylib\")
        execute_process(COMMAND install_name_tool -id @rpath/libGLESv2.dylib \"\${_bd}/libGLESv2.dylib\")
    endif()
    file(GLOB _dylibs \"\${_bd}/*.dylib\")
    foreach(_d IN LISTS _dylibs)
        execute_process(COMMAND install_name_tool -change @rpath/liblibEGL_angle.dylib @rpath/libEGL.dylib \"\${_d}\" ERROR_QUIET)
        execute_process(COMMAND install_name_tool -change @rpath/liblibGLESv2_angle.dylib @rpath/libGLESv2.dylib \"\${_d}\" ERROR_QUIET)
    endforeach()
")

# ----- CA bundle for libcurl TLS validation -----
# Ship Mozilla's CA bundle (the standard cacert.pem from curl.se) so libcurl
# can validate HTTPS certs without depending on Homebrew or the user's system
# state. Cached in the build dir; refresh by deleting the file before
# configuring.
set(POB_CACERT "${CMAKE_BINARY_DIR}/cacert.pem")
if (NOT EXISTS "${POB_CACERT}")
    file(DOWNLOAD https://curl.se/ca/cacert.pem "${POB_CACERT}"
        TLS_VERIFY ON
        STATUS _cacert_dl_status
        SHOW_PROGRESS)
    list(GET _cacert_dl_status 0 _cacert_dl_code)
    if (NOT _cacert_dl_code EQUAL 0)
        message(FATAL_ERROR "Failed to download cacert.pem: ${_cacert_dl_status}")
    endif()
endif()
install(FILES "${POB_CACERT}" DESTINATION "${POB_RES_DEST}")

# ----- Bundle the PoB Lua tree -----
if (EXISTS "${POB_LUA_TREE}/src/Launch.lua")
    install(DIRECTORY "${POB_LUA_TREE}/src"
        DESTINATION "${POB_RES_DEST}"
        PATTERN ".git*" EXCLUDE
        PATTERN "Update" EXCLUDE
    )
    install(DIRECTORY "${POB_LUA_TREE}/runtime/lua"
        DESTINATION "${POB_RES_DEST}"
    )
    # Seed the same runtime Lua modules into src/lua as well. The macOS
    # manifest filter (mac_entry.lua) re-keys upstream's runtime/lua entries
    # to a pseudo part whose files live under the updater-writable src/lua/,
    # so that's where the manifest expects them on disk. Without this seed,
    # the first update check after a fresh install or bundle refresh flags
    # every runtime Lua file as missing ("doesn't exist, will be
    # re-downloaded") and presents a same-version update with an empty
    # changelog. The Resources/lua copy above stays as the read-only
    # LUA_PATH fallback.
    install(DIRECTORY "${POB_LUA_TREE}/runtime/lua"
        DESTINATION "${POB_RES_DEST}/src"
    )
    install(DIRECTORY "${POB_LUA_TREE}/runtime/SimpleGraphic"
        DESTINATION "${POB_RES_DEST}"
        PATTERN "*.cfg" EXCLUDE
    )

    # Top-level PoB data files (changelog/help/LICENSE) live at the repo
    # root in the git tree but PoB's installed-mode Lua code reads them
    # relative to scriptPath (= src/) — see Modules/Main.lua where
    # `launch.devMode and "../changelog.txt" or "changelog.txt"` picks the
    # dev-vs-installed path. The Windows installer moves these files into
    # src/ as a packaging step; we mirror that here. Without this, PoB's
    # in-app updater reports "Update available" on first launch because
    # UpdateCheck.lua sees them as missing and triggers a download.
    install(FILES
        "${POB_LUA_TREE}/changelog.txt"
        "${POB_LUA_TREE}/help.txt"
        "${POB_LUA_TREE}/LICENSE.md"
        DESTINATION "${POB_RES_DEST}/src"
    )
    # Bootstrap entry that overlays src/mac_entry.lua on top of the upstream
    # Lua tree. The launcher uses this as the bundle entry script instead of
    # Launch.lua so we can install the in-app updater's manifest filter
    # before any upstream Lua code runs. The file is not in any manifest
    # (local or remote), so the updater never tracks or overwrites it.
    install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/macos/mac_entry.lua"
        DESTINATION "${POB_RES_DEST}/src"
    )

    # Generate a stripped manifest.xml from upstream's at configure time.
    # PoB's in-app updater needs this file to:
    #   (1) know what version is installed (drives the changelog popup),
    #   (2) know which files to track locally (drives the diff against the
    #       remote manifest).
    # We strip Windows-only entries (runtime="win32") so the updater never
    # tries to download DLLs/exe, and we add branch + platform attributes
    # to <Version> so Launch.lua doesn't engage dev mode (which would
    # disable updates entirely). The mac_entry.lua filter strips the same
    # things at runtime; doing it at install time too just makes the
    # initial state correct without needing the in-app updater to apply a
    # round-trip first.
    if (EXISTS "${POB_LUA_TREE}/manifest.xml")
        file(READ "${POB_LUA_TREE}/manifest.xml" _pob_manifest)
        string(REGEX REPLACE "[^\n]*runtime=\"win32\"[^\n]*\n" ""
            _pob_manifest "${_pob_manifest}")
        string(REGEX REPLACE
            "<Version (number=\"[^\"]*\") />"
            "<Version \\1 branch=\"master\" platform=\"macos\" />"
            _pob_manifest "${_pob_manifest}")
        file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/manifest.xml" "${_pob_manifest}")
        # Re-run configure when upstream's manifest changes (e.g. after a
        # PathOfBuilding submodule bump) so the generated copy stays in sync.
        set_property(DIRECTORY APPEND PROPERTY
            CMAKE_CONFIGURE_DEPENDS "${POB_LUA_TREE}/manifest.xml")
        install(FILES "${CMAKE_CURRENT_BINARY_DIR}/manifest.xml"
            DESTINATION "${POB_RES_DEST}/src"
        )
    endif()
else()
    message(WARNING
        "POB_LUA_TREE='${POB_LUA_TREE}' has no src/Launch.lua. "
        "The .app will be built without an embedded Lua tree. Did you "
        "forget 'git submodule update --init --recursive'?")
endif()

# ----- Optional Non-Invasive Multi-Language (i18n) Support -----
# Bundles macos/i18n/mac_i18n.lua + lightweight Lua injection scripts (~80 KB)
# from Hsiung-Shao/PobTools-zh and replaces bundled Latin-only fonts with a
# macOS system CJK+Hangul font so zh-rCN, zh-rTW, and ko-KR render cleanly.
option(POB_ENABLE_I18N "Bundle multi-language (zh-rCN / zh-rTW / ko-KR) support" ON)
if (POB_ENABLE_I18N)
    install(DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/macos/i18n"
        DESTINATION "${POB_RES_DEST}/src"
    )
endif()
