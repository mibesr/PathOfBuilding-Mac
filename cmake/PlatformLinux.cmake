macro(pob_platform_pre_project)
endmacro()

function(pob_platform_prepare_engine)
    set(POB_BIN_DEST "." CACHE STRING "" FORCE)
    set(POB_RES_DEST "." CACHE STRING "" FORCE)
endfunction()

function(pob_platform_configure_target)
    # SimpleGraphic's CMake also adds PathOfBuilding from its own linux/launcher.c
    # when building on Linux. Prefer our wrapper launcher (defaults to entry.lua).
    set(_launcher "${CMAKE_CURRENT_SOURCE_DIR}/linux/launcher.c")
    if (TARGET PathOfBuilding)
        message(STATUS "Using wrapper linux/launcher.c (entry.lua default) for PathOfBuilding")
        set_property(TARGET PathOfBuilding PROPERTY SOURCES "${_launcher}")
        target_link_libraries(PathOfBuilding PRIVATE ${CMAKE_DL_LIBS})
    else()
        add_executable(PathOfBuilding "${_launcher}")
        target_link_libraries(PathOfBuilding PRIVATE ${CMAKE_DL_LIBS})
        install(TARGETS PathOfBuilding RUNTIME DESTINATION "${POB_BIN_DEST}")
    endif()
endfunction()

function(pob_platform_install_lua_extras)
    # entry.lua is installed by top-level CMakeLists when POB_ENABLE_I18N is on.
endfunction()

function(pob_platform_transform_manifest in_out_var)
    set(_m "${${in_out_var}}")
    string(REGEX REPLACE "[^\n]*runtime=\"win32\"[^\n]*\n" "" _m "${_m}")
    string(REGEX REPLACE "<Version (number=\"[^\"]*\") />" "<Version \\1 branch=\"master\" platform=\"linux\" />" _m "${_m}")
    set(${in_out_var} "${_m}" PARENT_SCOPE)
endfunction()

function(pob_platform_post_install_i18n)
    # i18n is loaded via root entry.lua (installed by top-level CMakeLists).
endfunction()
