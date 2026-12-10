macro(pob_platform_pre_project)
    list(APPEND VCPKG_OVERLAY_TRIPLETS "${CMAKE_CURRENT_SOURCE_DIR}/vcpkg-triplets")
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
    if(NOT DEFINED CACHE{CMAKE_OSX_DEPLOYMENT_TARGET})
        set(CMAKE_OSX_DEPLOYMENT_TARGET "11.0" CACHE STRING "Minimum macOS version")
    endif()
    set(_luajit_cfg "${CMAKE_CURRENT_SOURCE_DIR}/SimpleGraphic/vcpkg-ports/ports/luajit/2026-07-20_1/configure")
    if(EXISTS "${_luajit_cfg}")
        file(CHMOD "${_luajit_cfg}" PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE GROUP_READ GROUP_EXECUTE WORLD_READ WORLD_EXECUTE)
    endif()
endmacro()

function(pob_platform_prepare_engine)
    set(POB_BIN_DEST "${POB_BUNDLE_NAME}.app/Contents/MacOS" CACHE STRING "" FORCE)
    set(POB_RES_DEST "${POB_BUNDLE_NAME}.app/Contents/Resources" CACHE STRING "" FORCE)
endfunction()

function(pob_platform_configure_target)
    target_include_directories(SimpleGraphic PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/macos")
    set(POB_APPICON "${CMAKE_CURRENT_SOURCE_DIR}/macos/AppIcon.icns")
    set_source_files_properties(${POB_APPICON} PROPERTIES MACOSX_PACKAGE_LOCATION "Resources")
    add_executable(PathOfBuilding MACOSX_BUNDLE macos/launcher.cpp ${POB_APPICON})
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
    install(TARGETS PathOfBuilding BUNDLE DESTINATION "." RUNTIME DESTINATION "${POB_BIN_DEST}")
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
endfunction()

function(pob_platform_install_lua_extras)
    install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/macos/mac_entry.lua" DESTINATION "${POB_RES_DEST}/src")
endfunction()

function(pob_platform_transform_manifest in_out_var)
    set(_m "${${in_out_var}}")
    string(REGEX REPLACE "[^\n]*runtime=\"win32\"[^\n]*\n" "" _m "${_m}")
    string(REGEX REPLACE "<Version (number=\"[^\"]*\") />" "<Version \\1 branch=\"master\" platform=\"macos\" />" _m "${_m}")
    set(${in_out_var} "${_m}" PARENT_SCOPE)
endfunction()

function(pob_platform_post_install_i18n)
endfunction()
