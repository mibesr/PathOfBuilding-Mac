macro(pob_platform_pre_project)
endmacro()

function(pob_platform_prepare_engine)
    set(POB_BIN_DEST "." CACHE STRING "" FORCE)
    set(POB_RES_DEST "." CACHE STRING "" FORCE)
endfunction()

function(pob_platform_configure_target)
endfunction()

function(pob_platform_install_lua_extras)
endfunction()

function(pob_platform_transform_manifest in_out_var)
    set(_m "${${in_out_var}}")
    string(REGEX REPLACE "[^\n]*runtime=\"win32\"[^\n]*\n" "" _m "${_m}")
    string(REGEX REPLACE "<Version (number=\"[^\"]*\") />" "<Version \\1 branch=\"master\" platform=\"linux\" />" _m "${_m}")
    set(${in_out_var} "${_m}" PARENT_SCOPE)
endfunction()

function(pob_platform_post_install_i18n)
    install(CODE "
        set(_launch_lua \"\${CMAKE_INSTALL_PREFIX}/${POB_RES_DEST}/src/Launch.lua\")
        if (EXISTS \"\${_launch_lua}\")
            file(READ \"\${_launch_lua}\" _ltxt)
            string(FIND \"\${_ltxt}\" \"i18n/i18n\" _has_hook)
            if (_has_hook EQUAL -1)
                file(WRITE \"\${_launch_lua}\" \"pcall(function() require('i18n/i18n').onAfterLaunch() end)\\n\${_ltxt}\")
            endif()
        endif()
    ")
endfunction()
