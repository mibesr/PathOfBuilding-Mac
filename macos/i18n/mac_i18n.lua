-- mac_i18n.lua
-- Non-invasive on-demand multi-language (i18n) bridge for Path of Building on macOS.
-- Default language: English (en).
-- Hotkeys:
--   F2 (or Ctrl+L) : Cycle languages (English -> 简体中文 -> 繁體中文 -> 한국어)
--   F3             : Check & update language pack from GitHub Releases

local dkjson = require("dkjson")
local ok_utf8, lua_utf8 = pcall(require, "lua-utf8")
if ok_utf8 and type(lua_utf8) == "table" and type(_G.utf8) ~= "table" then
    _G.utf8 = lua_utf8
end

local function log(msg)
    if type(ConPrintf) == "function" then
        ConPrintf("[PoB-i18n] %s", tostring(msg))
    end
end

local LOCALES = {
    { id = "en",     name = "English" },
    { id = "zh-rCN", name = "简体中文" },
    { id = "zh-rTW", name = "繁體中文" },
    { id = "ko-KR",  name = "한국어" },
}

local function getLocaleLabel(locId)
    for _, item in ipairs(LOCALES) do
        if item.id == locId then return item.name end
    end
    return tostring(locId)
end

local function detectGame()
    local env = os.getenv("POB_GAME")
    if env == "poe1" or env == "poe2" then return env end
    local userDir = os.getenv("POB_MAC_USER_DIR") or ""
    if userDir:find("PoE2", 1, true) then return "poe2" end
    local f = io.open("manifest.xml", "r")
    if f then
        local xml = f:read("*a")
        f:close()
        local ver = xml:match('<Version[^>]*number="([^"]+)"')
        if ver and ver:match("^0%.") then return "poe2" end
    end
    return "poe1"
end

local GAME = detectGame()
local USER_DIR = os.getenv("POB_MAC_USER_DIR") or "."
local I18N_DIR = USER_DIR .. "/pob-i18n"
local DATA_DIR = I18N_DIR .. "/Data"
local PREFS_FILE = I18N_DIR .. "/prefs.json"

local function ensureDir(path)
    if type(MakeDir) ~= "function" then return end
    local acc = path:sub(1, 1) == "/" and "/" or ""
    for seg in path:gmatch("([^/]+)") do
        acc = (acc == "/" or acc == "") and (acc .. seg) or (acc .. "/" .. seg)
        MakeDir(acc)
    end
end

ensureDir(I18N_DIR)
ensureDir(DATA_DIR)

-- Default to English ("en") unless user previously selected another language or set POB_LOCALE
local prefs = {
    locale = os.getenv("POB_LOCALE") or "en",
    last_active_locale = "zh-rCN",
    data_tag = ""
}
do
    local f = io.open(PREFS_FILE, "r")
    if f then
        local ok, decoded = pcall(dkjson.decode, f:read("*a"))
        f:close()
        if ok and type(decoded) == "table" then
            for k, v in pairs(decoded) do prefs[k] = v end
        end
    end
    if os.getenv("POB_LOCALE") then
        prefs.locale = os.getenv("POB_LOCALE")
    end
end

local function isEnabled()
    return prefs.locale ~= "en" and prefs.locale ~= "off" and prefs.locale ~= ""
end

local function savePrefs()
    local f = io.open(PREFS_FILE, "w")
    if f then
        f:write(dkjson.encode(prefs, { indent = true }))
        f:close()
    end
end

local dictMerged = {}
local dictBySource = {}
local patternList = {}
local reverseMap = {}
local activeSource = nil
local slashContext = "item"
local keepEnglishGlobal = {}
local keepEnglishScope = {}
local drawOverrideMap = {}
local dictLoadedCount = 0
local isDownloadingPack = false

local function showNoticePopup(title, msg)
    log(title .. ": " .. msg:gsub("\n", " "))
    if type(SetWindowTitle) == "function" then
        SetWindowTitle("Path of Building - " .. title)
    end
    if type(main) == "table" and type(main.OpenMessagePopup) == "function" then
        -- Close any existing popup first so messages stay crisp
        if type(main.ClosePopup) == "function" then
            pcall(main.ClosePopup, main)
        end
        pcall(main.OpenMessagePopup, main, title, msg)
    end
end

local function updateWindowBadge()
    if type(SetWindowTitle) == "function" then
        local base = GAME == "poe2" and "Path of Building - PoE2" or "Path of Building"
        if isEnabled() then
            SetWindowTitle(string.format("%s [%s]", base, getLocaleLabel(prefs.locale)))
        else
            SetWindowTitle(base)
        end
    end
end

local function hasLocaleData(locId)
    if locId == "en" or locId == "off" or locId == "" then return true end
    local f = io.open(DATA_DIR .. "/" .. GAME .. "/" .. locId .. "/meta.json", "r")
    if f then
        f:close()
        return true
    end
    return false
end

local function stripColors(text)
    if type(text) ~= "string" then return "", "" end
    local leading = text:match("^(%^x%x%x%x%x%x%x)") or text:match("^(%^%d)") or ""
    local stripped = text:gsub("%^x%x%x%x%x%x%x", ""):gsub("%^%d", "")
    return stripped, leading
end

local function compileTemplate(enKey, trVal)
    if not (enKey:find("{%d+}") or enKey:find("#", 1, true)) then
        return nil
    end
    local slots = {}
    local pat = enKey:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
    pat = pat:gsub("{(%d+)}", function(idx)
        slots[#slots + 1] = tonumber(idx)
        return "([%+%-]?%d+%.?%d*)"
    end)
    if #slots == 0 then
        local seq = 0
        pat = pat:gsub("#", function()
            slots[#slots + 1] = seq
            seq = seq + 1
            return "([%+%-]?%d+%.?%d*)"
        end)
    end
    return { pat = "^" .. pat .. "$", tmpl = trVal, slots = slots }
end

local function matchPattern(text, list)
    for i = 1, #list do
        local item = list[i]
        local caps = { text:match(item.pat) }
        if #caps > 0 and caps[1] ~= nil then
            local byIdx = {}
            for s = 1, #item.slots do
                byIdx[item.slots[s]] = caps[s] or ""
            end
            local res = item.tmpl:gsub("{(%d+)}", function(idx)
                return byIdx[tonumber(idx)] or ""
            end)
            if res == item.tmpl and item.tmpl:find("#", 1, true) then
                local k = 0
                res = item.tmpl:gsub("#", function()
                    k = k + 1
                    return caps[k] or ""
                end)
            end
            return res
        end
    end
    return nil
end

local function readJsonFile(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local raw = f:read("*a")
    f:close()
    if raw:sub(1, 3) == "\239\187\191" then raw = raw:sub(4) end
    local ok, data = pcall(dkjson.decode, raw)
    return ok and type(data) == "table" and data or nil
end

local function loadDictionaries()
    dictMerged = {}
    dictBySource = {}
    patternList = {}
    reverseMap = {}
    dictLoadedCount = 0

    if not isEnabled() then
        updateWindowBadge()
        return true
    end

    local locale = prefs.locale
    local baseDir = DATA_DIR .. "/" .. GAME .. "/" .. locale
    local meta = readJsonFile(baseDir .. "/meta.json")
    if not meta then
        log("Dictionary meta.json missing for " .. locale)
        return false
    end

    local blacklist = {}
    for _, w in ipairs(meta.glossary_blacklist or {}) do
        blacklist[w] = true
    end

    local loadOrder = meta.load_order or {
        "tags.json", "ui.json", "stats.json", "items.json",
        "gems.json", "passives.json", "uniques.json", "monsters.json"
    }

    for _, fileName in ipairs(loadOrder) do
        local srcName = fileName:gsub("%.json$", "")
        local srcBucket = { exact = {}, patterns = {} }
        dictBySource[srcName] = srcBucket

        local doc = readJsonFile(baseDir .. "/" .. fileName)
        local entries = doc and doc.entries
        if type(entries) == "table" then
            for k, v in pairs(entries) do
                local val = type(v) == "string" and v or (type(v) == "table" and (v["翻譯"] or v.translation or v.zh))
                if type(k) == "string" and type(val) == "string" and k ~= "" and val ~= "" and not blacklist[k] then
                    dictMerged[k] = val
                    srcBucket.exact[k] = val
                    if not reverseMap[val] then
                        reverseMap[val] = k
                    end
                    local compiled = compileTemplate(k, val)
                    if compiled then
                        patternList[#patternList + 1] = compiled
                        srcBucket.patterns[#srcBucket.patterns + 1] = compiled
                    end
                    dictLoadedCount = dictLoadedCount + 1
                end
            end
        end
    end

    updateWindowBadge()
    log(string.format("Loaded %d entries for %s (%s)", dictLoadedCount, GAME, locale))
    return dictLoadedCount > 0
end

local function extractZip(zipPath, destDir)
    local okExec = os.execute(string.format('unzip -oq %q -d %q', zipPath, destDir))
    if okExec == 0 or okExec == true then return true end
    local okLzip, lzip = pcall(require, "lzip")
    if okLzip and lzip and type(lzip.open) == "function" then
        local z = lzip.open(zipPath)
        if z then
            for i = 1, #z do
                local name = z:get_name(i)
                if name:sub(-1) == "/" then
                    ensureDir(destDir .. "/" .. name)
                else
                    local outPath = destDir .. "/" .. name
                    ensureDir(outPath:match("^(.+)/[^/]+$") or destDir)
                    local f = z:open(i)
                    if f then
                        local content = f:read("*a")
                        f:close()
                        local out = io.open(outPath, "wb")
                        if out then out:write(content) out:close() end
                    end
                end
            end
            z:close()
            return true
        end
    end
    return false
end

local function downloadAndSwitchLocale(targetLocale, silentIfUpToDate)
    if isDownloadingPack then
        showNoticePopup("Language Pack", "Language pack download is already in progress, please wait...")
        return
    end
    if type(launch) ~= "table" or type(launch.DownloadPage) ~= "function" then
        log("DownloadPage unavailable; cannot fetch language pack.")
        return
    end

    local tag = "data-28"
    local zipName = "PobTools-DataV2-28.zip"
    local zipUrl = "https://github.com" .. tag .. "/" .. zipName
    local label = getLocaleLabel(targetLocale)

    if tag == prefs.data_tag and hasLocaleData(targetLocale) then
        if not silentIfUpToDate then
            prefs.locale = targetLocale
            prefs.last_active_locale = targetLocale
            savePrefs()
            loadDictionaries()
            showNoticePopup("Language Switched",
                string.format("Switched language to ^7%s (%s)^7.\n\nPress ^7F2^7 anytime to cycle languages.",
                    label, targetLocale))
        end
        return
    end

    isDownloadingPack = true
    if not silentIfUpToDate then
        showNoticePopup("Downloading Language Pack",
            string.format("Downloading language pack ^7%s^7 for ^7%s (%s)^7...\n\nPlease wait a few seconds.",
                zipName, label, targetLocale))
    end

    launch:DownloadPage(zipUrl, function(dlRes, dlErr)
        isDownloadingPack = false
        if dlErr or type(dlRes) ~= "table" or type(dlRes.body) ~= "string" or #dlRes.body < 1024 then
            showNoticePopup("Download Failed",
                "Failed to download " .. zipName .. ":\n" .. tostring(dlErr or "Incomplete file"))
            return
        end

        local tmpZip = I18N_DIR .. "/" .. zipName
        local zf = io.open(tmpZip, "wb")
        if not zf then
            showNoticePopup("Install Failed", "Unable to write temporary file: " .. tmpZip)
            return
        end
        zf:write(dlRes.body)
        zf:close()

        if extractZip(tmpZip, I18N_DIR) then
            os.remove(tmpZip)
            prefs.data_tag = tag
            prefs.locale = targetLocale
            prefs.last_active_locale = targetLocale
            savePrefs()
            loadDictionaries()
            showNoticePopup("Language Pack Ready",
                string.format("Installed ^7%s^7 and switched to ^7%s (%s)^7.\n\nPress ^7F2^7 anytime to switch languages.",
                    tag, label, targetLocale))
        else
            showNoticePopup("Extract Failed", "Failed to extract " .. zipName)
        end
    end)
end

local function lookupRaw(english)
    if not isEnabled() or type(english) ~= "string" or english == "" then return nil end
    if keepEnglishGlobal[english] or keepEnglishScope[english] then return nil end
    if drawOverrideMap[english] then return drawOverrideMap[english] end

    if activeSource and dictBySource[activeSource] then
        local sb = dictBySource[activeSource]
        if sb.exact[english] then return sb.exact[english] end
        local pHit = matchPattern(english, sb.patterns)
        if pHit then return pHit end
    end

    if dictMerged[english] then return dictMerged[english] end

    local patHit = matchPattern(english, patternList)
    if patHit then return patHit end

    if english:find(" / ", 1, true) then
        local parts, any = {}, false
        for seg in (english .. " / "):gmatch("(.-) / ") do
            local z = lookupRaw(seg)
            if z then any = true end
            parts[#parts + 1] = z or seg
        end
        if any then return table.concat(parts, " / ") end
    end

    return nil
end

local function lookupDisplay(text)
    if not isEnabled() or type(text) ~= "string" or text == "" then return nil end
    if keepEnglishGlobal[text] or keepEnglishScope[text] then return nil end
    if drawOverrideMap[text] then return drawOverrideMap[text] end

    local stripped, leading = stripColors(text)
    if stripped == "" then return nil end
    local hit = lookupRaw(stripped)
    if not hit or hit == stripped then return nil end
    if leading ~= "" and not hit:find("^", 1, true) then
        return leading .. hit
    end
    return hit
end

function PobToolsTranslate(en) return lookupRaw(en) end
function PobToolsTranslateDisplay(text) return lookupDisplay(text) end
function PobToolsItemTitle(title) return type(title) == "string" and lookupRaw(title) or nil end
function PobToolsReverse(tr) return type(tr) == "string" and reverseMap[tr] or nil end

function PobToolsReverseText(text)
    if type(text) ~= "string" or text == "" then return text end
    local out, changed = {}, false
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        local stripped = stripColors(line)
        local en = reverseMap[stripped]
        if en then
            out[#out + 1] = en
            changed = true
        else
            out[#out + 1] = line
        end
    end
    return changed and table.concat(out, "\n") or text
end

function PobToolsSetLocale(loc)
    local prev = prefs.locale
    if loc == "en" or loc == "off" then
        prefs.locale = "en"
        savePrefs()
        loadDictionaries()
        return prev
    end

    if hasLocaleData(loc) then
        prefs.locale = loc
        prefs.last_active_locale = loc
        savePrefs()
        loadDictionaries()
        downloadAndSwitchLocale(loc, true)
    else
        downloadAndSwitchLocale(loc, false)
    end
    return prev
end

function PobToolsGetLocale()
    return prefs.locale
end

function PobToolsCycleLocale()
    local nextIdx = 1
    for i, item in ipairs(LOCALES) do
        if item.id == prefs.locale then
            nextIdx = (i % #LOCALES) + 1
            break
        end
    end
    local chosen = LOCALES[nextIdx]
    PobToolsSetLocale(chosen.id)
    log(string.format("Requested language switch to %s (%s)", chosen.name, chosen.id))
    return chosen.id, chosen.name
end

function PobToolsSetTranslate(enabled)
    local prev = isEnabled()
    if enabled then
        if not isEnabled() then
            PobToolsSetLocale(prefs.last_active_locale or "zh-rCN")
        end
    else
        if isEnabled() then
            prefs.last_active_locale = prefs.locale
        end
        PobToolsSetLocale("en")
    end
    return prev
end

function PobToolsGetTranslate() return isEnabled() end
function PobToolsGame() return GAME end

function PobToolsSetSource(name)
    local prev = activeSource
    activeSource = (type(name) == "string" and name ~= "") and name or nil
    return prev
end

function PobToolsSetSlashContext(ctx)
    local prev = slashContext
    slashContext = (type(ctx) == "string" and ctx ~= "") and ctx or "item"
    return prev
end

function PobToolsKeepEnglish(s)
    if type(s) == "string" and s ~= "" then keepEnglishGlobal[s] = true end
end

function PobToolsSetKeepEnglishScope(list)
    keepEnglishScope = {}
    if type(list) == "table" then
        for _, s in ipairs(list) do
            if type(s) == "string" and s ~= "" then keepEnglishScope[s] = true end
        end
    end
end

function PobToolsSetDrawOverride(map)
    drawOverrideMap = type(map) == "table" and map or {}
end

function PobToolsLogError(feature, msg)
    log("[" .. tostring(feature) .. "] " .. tostring(msg))
end

PoeCharmTranslate = PobToolsTranslate
PoeCharmReverse = PobToolsReverse
PoeCharmReverseText = PobToolsReverseText
PoeCharmSetTranslate = PobToolsSetTranslate

do
    local origDrawString = DrawString
    DrawString = function(left, top, align, height, font, text, ...)
        if isEnabled() and type(text) == "string" and text ~= "" then
            local tr = lookupDisplay(text)
            if tr then text = tr end
        end
        return origDrawString(left, top, align, height, font, text, ...)
    end

    local origDrawStringWidth = DrawStringWidth
    DrawStringWidth = function(height, font, text, ...)
        if isEnabled() and type(text) == "string" and text ~= "" then
            local tr = lookupDisplay(text)
            if tr then text = tr end
        end
        return origDrawStringWidth(height, font, text, ...)
    end

    if type(DrawStringCursorIndex) == "function" then
        local origCursorIdx = DrawStringCursorIndex
        DrawStringCursorIndex = function(height, font, text, cx, cy, ...)
            if isEnabled() and type(text) == "string" and text ~= "" then
                local tr = lookupDisplay(text)
                if tr then text = tr end
            end
            return origCursorIdx(height, font, text, cx, cy, ...)
        end
    end

    if type(Paste) == "function" then
        local origPaste = Paste
        Paste = function(...)
            local raw = origPaste(...)
            if isEnabled() and type(raw) == "string" and raw:find("[\128-\255]") then
                return PobToolsReverseText(raw)
            end
            return raw
        end
    end
end

do
    if type(SetCallback) == "function" then
        local origSetCallback = SetCallback
        SetCallback = function(name, func, ...)
            if name == "OnKeyDown" and type(func) == "function" then
                local origHandler = func
                func = function(key, doubleClick, ...)
                    local isCtrlOrCmd = type(IsKeyDown) == "function" and (IsKeyDown("CTRL") or IsKeyDown("CMD"))
                    if key == "F2" or ((key == "l" or key == "L") and isCtrlOrCmd) then
                        PobToolsCycleLocale()
                        return
                    elseif key == "F3" then
                        if isEnabled() then
                            downloadAndSwitchLocale(prefs.locale, false)
                        else
                            showNoticePopup("Language Pack", "Currently in English mode. Press F2 to switch and download a language pack.")
                        end
                        return
                    end
                    return origHandler(key, doubleClick, ...)
                end
            end
            return origSetCallback(name, func, ...)
        end
    end
end

if isEnabled() then
    loadDictionaries()
end

local M = {}

function M.onAfterLaunch()
    local chunk, err = loadfile("i18n/poecharm_inject.lua")
    if chunk then
        local ok, runErr = pcall(chunk)
        if not ok then log("poecharm_inject.lua runtime error: " .. tostring(runErr)) end
    else
        log("poecharm_inject.lua not loaded: " .. tostring(err))
    end

    if type(launch) == "table" and type(launch.OnInit) == "function" then
        local origOnInit = launch.OnInit
        launch.OnInit = function(self, ...)
            origOnInit(self, ...)
            updateWindowBadge()
            if isEnabled() then
                downloadAndSwitchLocale(prefs.locale, hasLocaleData(prefs.locale))
            end
        end
    end
end

return M
