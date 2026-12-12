-- i18n/platform/init.lua: Unified cross-platform OS abstraction facade.
local M = {}

M.OS_NAME  = (type(jit) == "table" and jit.os) or (package.config:sub(1, 1) == "\\" and "Windows" or "Unknown")
M.IS_WIN   = (M.OS_NAME == "Windows")
M.IS_MAC   = (M.OS_NAME == "OSX")
M.IS_LINUX = (M.OS_NAME == "Linux")

local impl = nil
if M.IS_MAC then
    local ok, mod = pcall(require, "i18n/platform/mac")
    if ok and type(mod) == "table" then impl = mod end
elseif M.IS_WIN then
    local ok, mod = pcall(require, "i18n/platform/win")
    if ok and type(mod) == "table" then impl = mod end
elseif M.IS_LINUX then
    local ok, mod = pcall(require, "i18n/platform/linux")
    if ok and type(mod) == "table" then impl = mod end
end

function M.resolveUserDir(game)
    local envDir = os.getenv("POB_USER_DIR")
    if envDir and envDir ~= "" then return envDir end
    if impl and type(impl.resolveUserDir) == "function" then
        local dir = impl.resolveUserDir(game)
        if dir and dir ~= "" then return dir end
    end
    return "."
end

function M.makeDir(dir)
    if impl and type(impl.makeDir) == "function" then
        impl.makeDir(dir)
    end
    if type(MakeDir) == "function" then
        MakeDir(dir)
    end
end

function M.writeBinaryFile(path, bytes)
    if impl and type(impl.writeBinaryFile) == "function" then
        return impl.writeBinaryFile(path, bytes)
    end
    local f = io.open(path, "wb")
    if not f then return false end
    f:write(bytes)
    f:close()
    return true
end

function M.sampleProcessStats()
    if impl and type(impl.sampleProcessStats) == "function" then
        return impl.sampleProcessStats()
    end
    return "N/A"
end

function M.onFrame(logFn)
    if impl and type(impl.onFrame) == "function" then
        impl.onFrame(logFn)
    end
end

function M.setImeCursorRect(x, y, w, h)
    if type(SetImeCursorRect) == "function" then
        SetImeCursorRect(x, y, w, h)
        return
    end
    if impl and type(impl.setImeCursorRect) == "function" then
        impl.setImeCursorRect(x, y, w, h)
    end
end

return M
