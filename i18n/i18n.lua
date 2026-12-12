-- i18n.lua: Lightweight cross-platform localization facade for Path of Building.
-- Delegates dictionary lookup to i18n/translator.lua, updates to i18n/updater.lua,
-- UI & hotkeys to i18n/ui.lua, and OS-specific glue to i18n/platform/.
local platform   = require("i18n/platform/init")
local utils      = require("i18n/i18n_utils")
local translator = require("i18n/translator")
local updater    = require("i18n/updater")
local ui         = require("i18n/ui")

local ok_utf8, lua_utf8 = pcall(require, "lua-utf8")
if ok_utf8 and type(lua_utf8) == "table" and type(_G.utf8) ~= "table" then _G.utf8 = lua_utf8 end

local function log(msg)
    if type(ConPrintf) == "function" then ConPrintf("[PoB-i18n] %s", tostring(msg)) end
end

local GAME = utils.detectGame()
local USER_DIR = utils.resolveUserDir(GAME)
local I18N_DIR = USER_DIR .. "/pob-i18n"
local DATA_DIR = I18N_DIR .. "/Data"
local PREFS_FILE = I18N_DIR .. "/prefs.json"

utils.ensureDir(I18N_DIR)
utils.ensureDir(DATA_DIR)

local prefs = {
    locale = os.getenv("POB_LOCALE") or "en",
    last_active_locale = "zh-rCN",
    data_num = 0,
    debug_native_update = false,
}
do
    local decoded = utils.readJsonFile(PREFS_FILE)
    if decoded then for k, v in pairs(decoded) do prefs[k] = v end end
    if os.getenv("POB_LOCALE") then prefs.locale = os.getenv("POB_LOCALE") end
    if os.getenv("POB_DEBUG_NATIVE_UPDATE") == "1" then prefs.debug_native_update = true end
end

local function isNativeUpdateDebugEnabled()
    return prefs.debug_native_update == true or os.getenv("POB_DEBUG_NATIVE_UPDATE") == "1"
end

local function isEnabled()
    return prefs.locale ~= "en" and prefs.locale ~= "off" and prefs.locale ~= ""
end

local function savePrefs()
    utils.writeJsonFile(PREFS_FILE, prefs)
end

local function hasLocaleData(locId)
    if locId == "en" or locId == "off" or locId == "" then return true end
    local f = io.open(DATA_DIR .. "/" .. GAME .. "/" .. locId .. "/meta.json", "r")
    if f then f:close() return true end
    return false
end

local ctx = {
    GAME = GAME,
    USER_DIR = USER_DIR,
    I18N_DIR = I18N_DIR,
    DATA_DIR = DATA_DIR,
    prefs = prefs,
    log = log,
    isEnabled = isEnabled,
    savePrefs = savePrefs,
    hasLocaleData = hasLocaleData,
    translator = translator,
    updater = updater,
    ui = ui,
}

translator.init(ctx)
updater.init(ctx)
ui.init(ctx)

-- Public PobTools-zh contract APIs consumed by poecharm_inject.lua
function PobToolsTranslateId(source, id, en) return translator.translateId(source, id, en) end
function PobToolsTranslateStat(line, c, ids) return translator.translateStat(line, c, ids) end
function PobToolsTranslateStatRow(row, c, ids) return translator.translateStatRow(row, c, ids) end
function PobToolsTranslateLines(lines, c) return translator.translateLines(lines, c) end
function PobToolsTranslate(en) return translator.lookupRaw(en) end
function PobToolsTranslateDisplay(text) return translator.lookupDisplay(text) end
function PobToolsItemTitle(title) return type(title) == "string" and translator.lookupRaw(title) or nil end
function PobToolsReverse(tr) return translator.reverse(tr) end
function PobToolsReverseText(text) return translator.reverseText(text) end
function PobToolsGetLocale() return prefs.locale end
function PobToolsGetTranslate() return isEnabled() end
function PobToolsGame() return GAME end
function PobToolsSetSource(name) return translator.setSource(name) end
function PobToolsSetSlashContext(c) return translator.setSlashContext(c) end
function PobToolsKeepEnglish(s) translator.keepEnglish(s) end
function PobToolsSetKeepEnglishScope(list) translator.setKeepEnglishScope(list) end
function PobToolsSetDrawOverride(map) translator.setDrawOverride(map) end
function PobToolsSetImeCursorRect(x, y, w, h) platform.setImeCursorRect(x, y, w, h) end
function PobToolsLogError(feature, msg) log("[" .. tostring(feature) .. "] " .. tostring(msg)) end

function PobToolsSetLocale(loc, inPlace)
    local prev = prefs.locale
    if loc == "en" or loc == "off" then
        prefs.locale = "en"; savePrefs(); translator.loadSync()
        ui.closeActiveProgressPopup()
        return prev
    end
    if hasLocaleData(loc) then
        local tStart = os.clock()
        prefs.locale, prefs.last_active_locale = loc, loc; savePrefs()
        local initMsg = "^7" .. string.format(ui.str(loc, "loading"), 0, 8) .. "^7"
        if inPlace then ui.updateNoticePopupMsg(initMsg) else ui.showNoticePopup(ui.str(loc, "packTitle"), initMsg, true) end
        translator.loadAsync(
            function(_, idx, total) ui.updateNoticePopupMsg("^7" .. string.format(ui.str(loc, "loading"), idx, total) .. "^7") end,
            function()
                ui.closeActiveProgressPopup()
                log(string.format("Switched to %s in %.1f ms", loc, (os.clock() - tStart) * 1000))
            end
        )
    else
        updater.downloadAndSwitchLocale(loc, false, inPlace)
    end
    return prev
end

function PobToolsCycleLocale()
    ui.openLocaleSelectorPopup(function(locId, inPlace)
        PobToolsSetLocale(locId, inPlace)
    end)
    return prefs.locale
end

function PobToolsSetTranslate(enabled)
    local prev = isEnabled()
    if enabled and not prev then
        PobToolsSetLocale(prefs.last_active_locale or "zh-rCN")
    elseif not enabled and prev then
        prefs.last_active_locale = prefs.locale
        PobToolsSetLocale("en")
    end
    return prev
end

-- Intercept SimpleGraphic text measurement/rendering & Paste primitives
do
    local function wrapDrawArg6(fn)
        return type(fn) == "function" and function(a, b, c, d, e, text, ...)
            if isEnabled() and type(text) == "string" and #text > 0 and text:byte(1) < 128 then
                text = translator.lookupDisplay(text) or text
            end
            return fn(a, b, c, d, e, text, ...)
        end or fn
    end
    local function wrapDrawArg3(fn)
        return type(fn) == "function" and function(a, b, text, ...)
            if isEnabled() and type(text) == "string" and #text > 0 and text:byte(1) < 128 then
                text = translator.lookupDisplay(text) or text
            end
            return fn(a, b, text, ...)
        end or fn
    end
    DrawString = wrapDrawArg6(DrawString)
    DrawStringWidth = wrapDrawArg3(DrawStringWidth)
    DrawStringCursorIndex = wrapDrawArg3(DrawStringCursorIndex)

    if type(Paste) == "function" then
        local origPaste = Paste
        Paste = function(...)
            local raw = origPaste(...)
            return (isEnabled() and type(raw) == "string" and raw:find("[\128-\255]")) and translator.reverseText(raw) or raw
        end
    end
end

collectgarbage("setpause", 110)
collectgarbage("setstepmul", 400)
log(string.format("Init | game=%s locale=%s data_num=%s dir=%s", GAME, prefs.locale, tostring(prefs.data_num), I18N_DIR))
if isEnabled() then translator.loadSync() end

local M = {}

function M.onAfterLaunch()
    if type(launch) ~= "table" then return end
    if type(_G.SpawnProcess) == "function" and not _G._i18nSpawnHooked then
        _G._i18nSpawnHooked = true
        local origSpawnProcess = _G.SpawnProcess
        _G.SpawnProcess = function(cmd, args, ...)
            if type(cmd) == "string" and cmd:match("[/\\]Update$") then
                local fCheck = io.open(cmd .. ".exe", "rb") or io.open(cmd, "rb")
                if not fCheck then
                    log("Intercepted missing Update executable: " .. cmd .. "; restarting directly")
                    if type(Restart) == "function" then Restart() end
                    return
                end
                fCheck:close()
            end
            return origSpawnProcess(cmd, args, ...)
        end
    end
    if type(_G.LaunchSubScript) == "function" and not _G._i18nSubScriptHooked then
        _G._i18nSubScriptHooked = true
        local origLaunchSubScript = _G.LaunchSubScript
        _G.LaunchSubScript = function(scriptText, funcList, subList, ...)
            if type(scriptText) == "string" and scriptText:find("UpdateCheck", 1, true) then
                if isNativeUpdateDebugEnabled() then
                    log("[Debug] Native UpdateCheck enabled via debug_native_update")
                else
                    log("Native UpdateCheck bypassed (unified cross-platform mode; set POB_DEBUG_NATIVE_UPDATE=1 to debug)")
                    scriptText = 'return "none"'
                end
            end
            return origLaunchSubScript(scriptText, funcList, subList, ...)
        end
    end
    if type(launch.OnFrame) == "function" then
        local origOnFrame = launch.OnFrame
        launch.OnFrame = function(self, ...)
            platform.onFrame(log)
            translator.stepAsyncLoad()
            ui.ensureNativeLangButton(PobToolsCycleLocale)
            updater.syncPipeline()
            return origOnFrame(self, ...)
        end
    end
    if type(launch.OnKeyDown) == "function" then
        local origOnKeyDown = launch.OnKeyDown
        launch.OnKeyDown = function(self, key, doubleClick, ...)
            if ui.handleHotkey(key, PobToolsCycleLocale, translator) then return end
            return origOnKeyDown(self, key, doubleClick, ...)
        end
        log("Hooked launch.OnKeyDown successfully")
    end
    if type(launch.OnInit) == "function" then
        local origOnInit = launch.OnInit
        launch.OnInit = function(self, ...)
            origOnInit(self, ...)
            updater.installHooks()
            local chunk, err = loadfile("i18n/poecharm_inject.lua")
            if chunk then
                local ok, runErr = pcall(chunk)
                if not ok then log("poecharm_inject.lua runtime error: " .. tostring(runErr)) end
            else log("poecharm_inject.lua not loaded: " .. tostring(err)) end
            if isEnabled() then
                if hasLocaleData(prefs.locale) then updater.queryLatestRelease(nil)
                else updater.downloadAndSwitchLocale(prefs.locale, false) end
            end
        end
    end
end

return M
