macro(pob_platform_pre_project)
    if(NOT DEFINED VCPKG_TARGET_TRIPLET)
        set(VCPKG_TARGET_TRIPLET "x64-windows" CACHE STRING "")
    endif()
endmacro()

function(pob_platform_prepare_engine)
    set(POB_BIN_DEST "." CACHE STRING "" FORCE)
    set(POB_RES_DEST "." CACHE STRING "" FORCE)
endfunction()

function(pob_platform_configure_target)
    set(_win_rc "${CMAKE_CURRENT_SOURCE_DIR}/SimpleGraphic/SimpleGraphic.rc")
    if(EXISTS "${_win_rc}")
        add_executable(PathOfBuilding WIN32 windows/launcher.cpp "${_win_rc}")
    else()
        add_executable(PathOfBuilding WIN32 windows/launcher.cpp)
    endif()
    target_link_libraries(PathOfBuilding PRIVATE shell32 user32)
    install(TARGETS PathOfBuilding RUNTIME DESTINATION "${POB_BIN_DEST}")
endfunction()

function(pob_platform_install_lua_extras)
endfunction()

function(pob_platform_transform_manifest in_out_var)
    set(_m "${${in_out_var}}")
    string(REGEX REPLACE "<Version (number=\"[^\"]*\") />" "<Version \\1 branch=\"master\" platform=\"win32\" />" _m "${_m}")
    set(${in_out_var} "${_m}" PARENT_SCOPE)
endfunction()

function(pob_platform_post_install_i18n)
    # i18n is loaded via root entry.lua (installed by top-level CMakeLists).
    # Do not prepend hooks into upstream Launch.lua — that ran before launch
    # existed and is superseded by entry.lua's load-then-onAfterLaunch order.
endfunction()
