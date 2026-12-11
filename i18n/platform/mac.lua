-- i18n/platform/mac.lua: macOS-only Cocoa IME UTF-8 bridge (Objective-C runtime via LuaJIT FFI).
-- Loaded only when i18n_utils.IS_MAC.
-- Prefer SimpleGraphic OnChar UTF-8 fix (docs/IME_ENGINE.md); this Cocoa swizzle is a fallback
-- when a macOS GLFW build still drops non-ASCII before the char callback.
--
local M = {}

local pendingImeChars, imeHookInstalled, onCharHooked = {}, false, false

-- Swizzle GLFWContentView's Objective-C method `insertText:replacementRange:` via LuaJIT FFI:
-- GLFW drops non-ASCII characters committed by macOS CJK/Hangul IMEs and passes '?' to OnChar.
-- We intercept the NSString/NSAttributedString UTF-8 bytes here, queue multibyte characters into
-- `pendingImeChars`, and substitute them back inside `launch.OnChar` whenever key == '?'.
function M.ensureImeBridge(logFn)
    if not onCharHooked and type(launch) == "table" and type(launch.OnChar) == "function" then
        local origOnChar = launch.OnChar
        launch.OnChar = function(self, key, ...)
            if key == "?" and #pendingImeChars > 0 then key = table.remove(pendingImeChars, 1) end
            return origOnChar(self, key, ...)
        end
        onCharHooked = true
        if logFn then logFn("Hooked launch.OnChar successfully") end
    end
    if imeHookInstalled then return end
    local ok, ffi = pcall(require, "ffi")
    if not ok or not ffi then return end
    pcall(ffi.cdef, [[
        typedef void *objc_id; typedef void *objc_sel; typedef void *objc_cls; typedef void *objc_method; typedef void (*objc_imp)(void);
        objc_cls objc_getClass(const char *name); objc_sel sel_registerName(const char *str);
        objc_method class_getInstanceMethod(objc_cls cls, objc_sel name);
        objc_imp method_getImplementation(objc_method m); objc_imp method_setImplementation(objc_method m, objc_imp imp);
        void objc_msgSend(void);
    ]])
    local okObjc, objc = pcall(ffi.load, "objc")
    if not okObjc or not objc then return end
    local cls = objc.objc_getClass("GLFWContentView")
    if cls == nil then return end
    local method = objc.class_getInstanceMethod(cls, objc.sel_registerName("insertText:replacementRange:"))
    if method == nil then return end
    local origImp = objc.method_getImplementation(method)
    if origImp == nil then return end

    local fnType = ffi.typeof("void (*)(objc_id, objc_sel, objc_id, unsigned long, unsigned long)")
    local uOrig = ffi.new("union { objc_imp imp; void (*fn)(objc_id, objc_sel, objc_id, unsigned long, unsigned long); }")
    uOrig.imp = origImp
    local origFn = uOrig.fn
    local selResponds, selString, selUTF8 = objc.sel_registerName("respondsToSelector:"), objc.sel_registerName("string"), objc.sel_registerName("UTF8String")
    local uMsg = ffi.new("union { objc_imp raw; bool (*responds)(objc_id, objc_sel, objc_sel); objc_id (*getId)(objc_id, objc_sel); const char *(*getCStr)(objc_id, objc_sel); }")
    uMsg.raw = objc.objc_msgSend

    local cb = ffi.cast(fnType, function(self, cmd, strObj, loc, len)
        if strObj ~= nil then
            local target = uMsg.responds(strObj, selResponds, selString) and uMsg.getId(strObj, selString) or strObj
            if target ~= nil and uMsg.responds(target, selResponds, selUTF8) then
                local cstr = uMsg.getCStr(target, selUTF8)
                if cstr ~= nil then
                    for ch in ffi.string(cstr):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
                        if ch:byte(1) >= 128 then pendingImeChars[#pendingImeChars + 1] = ch end
                    end
                end
            end
        end
        origFn(self, cmd, strObj, loc, len)
    end)

    local uSet = ffi.new("union { objc_imp imp; void (*fn)(objc_id, objc_sel, objc_id, unsigned long, unsigned long); }")
    uSet.fn = cb
    objc.method_setImplementation(method, uSet.imp)
    _G._pobMacImeInsertCb, imeHookInstalled = cb, true
    if logFn then logFn("Installed macOS Cocoa IME UTF-8 bridge") end
end

return M
