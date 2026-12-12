-- i18n/platform/mac.lua: macOS-only Cocoa IME UTF-8 bridge (Objective-C runtime via LuaJIT FFI).
-- Loaded only when i18n_utils.IS_MAC.
-- Prefer SimpleGraphic OnChar UTF-8 fix (docs/IME_ENGINE.md); this Cocoa swizzle is a fallback
-- when a macOS GLFW build still drops non-ASCII before the char callback.
--
local M = {}

local pendingImeChars, imeHookInstalled, onCharHooked = {}, false, false

local imeRect = { x = 0, y = 0, w = 0, h = 0, valid = false }
local rectHookInstalled = false

function M.setImeCursorRect(x, y, w, h)
    imeRect.x, imeRect.y, imeRect.w, imeRect.h, imeRect.valid = x, y, w, h, true
end

local function installImeRectBridge(objc, ffi, cls, logFn)
    if rectHookInstalled then return end
    local selFirstRect = objc.sel_registerName("firstRectForCharacterRange:actualRange:")
    local mRect = objc.class_getInstanceMethod(cls, selFirstRect)
    if mRect == nil then return end
    local origRectImp = objc.method_getImplementation(mRect)
    if origRectImp == nil then return end

    pcall(ffi.cdef, [[
        typedef struct { double x; double y; } NSPoint;
        typedef struct { double width; double height; } NSSize;
        typedef struct { NSPoint origin; NSSize size; } NSRect;
        typedef struct { unsigned long location; unsigned long length; } NSRange;
    ]])

    local rectFnType = ffi.typeof("NSRect (*)(objc_id, objc_sel, NSRange, NSRange*)")
    local uOrigRect = ffi.new("union { objc_imp imp; NSRect (*fn)(objc_id, objc_sel, NSRange, NSRange*); }")
    uOrigRect.imp = origRectImp
    local origRectFn = uOrigRect.fn

    local selWin = objc.sel_registerName("window")
    local selFrame = objc.sel_registerName("frame")
    local selConvertRect = objc.sel_registerName("convertRectToScreen:")
    local uWinMsg = ffi.new([[union {
        objc_imp raw;
        objc_id (*getWin)(objc_id, objc_sel);
        NSRect (*getRect)(objc_id, objc_sel);
        NSRect (*convRect)(objc_id, objc_sel, NSRect);
    }]])
    uWinMsg.raw = objc.objc_msgSend

    local rectCb = ffi.cast(rectFnType, function(self, cmd, range, actualRange)
        if not imeRect.valid then
            return origRectFn(self, cmd, range, actualRange)
        end
        local win = uWinMsg.getWin(self, selWin)
        if win == nil then
            return origRectFn(self, cmd, range, actualRange)
        end
        local viewFrame = uWinMsg.getRect(self, selFrame)
        local screenW, screenH = 0, 0
        if type(GetScreenSize) == "function" then
            screenW, screenH = GetScreenSize()
        end
        local scaleX = (screenW > 0 and viewFrame.size.width > 0) and (viewFrame.size.width / screenW) or 1.0
        local scaleY = (screenH > 0 and viewFrame.size.height > 0) and (viewFrame.size.height / screenH) or 1.0

        local localRect = ffi.new("NSRect")
        localRect.origin.x = imeRect.x * scaleX
        localRect.origin.y = viewFrame.size.height - (imeRect.y + imeRect.h) * scaleY
        localRect.size.width = math.max(1, imeRect.w * scaleX)
        localRect.size.height = math.max(1, imeRect.h * scaleY)
        return uWinMsg.convRect(win, selConvertRect, localRect)
    end)

    local uSetRect = ffi.new("union { objc_imp imp; NSRect (*fn)(objc_id, objc_sel, NSRange, NSRange*); }")
    uSetRect.fn = rectCb
    objc.method_setImplementation(mRect, uSetRect.imp)
    _G._pobMacImeRectCb, rectHookInstalled = rectCb, true
    if logFn then logFn("Installed macOS Cocoa IME candidate positioning bridge") end
end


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
    pcall(installImeRectBridge, objc, ffi, cls, logFn)
end


function M.resolveUserDir(game)
    local macEnv = os.getenv("POB_MAC_USER_DIR")
    if macEnv and macEnv ~= "" then return macEnv end
    local home = os.getenv("HOME")
    if home and home ~= "" then
        local appDir = (game == "poe2") and "PathOfBuildingMacPoE2" or "PathOfBuildingMac"
        return home .. "/Library/Application Support/" .. appDir
    end
    return nil
end

function M.sampleProcessStats()
    local okFfi, ffi = pcall(require, "ffi")
    if not okFfi or not ffi then return "N/A" end
    if not _G._pobRusageCdef then
        _G._pobRusageCdef = true
        pcall(ffi.cdef, [[
            typedef struct { long tv_sec; int tv_usec; } pob_timeval;
            typedef struct {
                pob_timeval ru_utime; pob_timeval ru_stime;
                long ru_maxrss; long ru_ixrss; long ru_idrss; long ru_isrss;
                long ru_minflt; long ru_majflt; long ru_nswap; long ru_inblock;
                long ru_oublock; long ru_msgsnd; long ru_msgrcv; long ru_nsignals;
                long ru_nvcsw; long ru_nivcsw;
            } pob_rusage;
            int getrusage(int who, pob_rusage *usage);
            int gettimeofday(pob_timeval *tv, void *tz);
        ]])
    end
    local ru, tv = ffi.new("pob_rusage"), ffi.new("pob_timeval")
    if ffi.C.getrusage(0, ru) ~= 0 or ffi.C.gettimeofday(tv, nil) ~= 0 then return "N/A" end
    local cpuNow = tonumber(ru.ru_utime.tv_sec) + tonumber(ru.ru_utime.tv_usec) * 1e-6
                 + tonumber(ru.ru_stime.tv_sec) + tonumber(ru.ru_stime.tv_usec) * 1e-6
    local wallNow = tonumber(tv.tv_sec) + tonumber(tv.tv_usec) * 1e-6
    local rssMB = tonumber(ru.ru_maxrss) / 1048576
    local prev = _G._pobPerfSnap
    local res = (prev and (wallNow - prev.wall) > 0.05)
        and string.format("%.1f%% (PeakRSS: %.1f MB)", ((cpuNow - prev.cpu) / (wallNow - prev.wall)) * 100, rssMB)
        or string.format("baseline set (PeakRSS: %.1f MB)", rssMB)
    _G._pobPerfSnap = { cpu = cpuNow, wall = wallNow }
    return res
end

function M.onFrame(logFn)
    if type(M.ensureImeBridge) == "function" then
        M.ensureImeBridge(logFn)
    end
end

return M
