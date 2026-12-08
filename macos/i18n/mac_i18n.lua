local updateWindowBadge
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
    data_num = 0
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
local dictMergedLower = {}
local dictBySource = {}
local patternList = {}
local patternBuckets = {}
local reverseMap = {}
local lookupCache = {}
local missCache = {}
local cacheSize = 0
local activeSource = nil
local slashContext = "item"
local keepEnglishGlobal = {}
local keepEnglishScope = {}
local drawOverrideMap = {}
local dictLoadedCount = 0
local isDownloadingPack = false
local activeProgressPopup = nil
local function updateNoticePopupMsg(msg)
    if activeProgressPopup and type(main) == "table" and type(main.popups) == "table" and main.popups[1] == activeProgressPopup then
        local ctrls = activeProgressPopup.controls
        if type(ctrls) == "table" then
            if ctrls.msg then ctrls.msg.label = msg return end
            for _, c in pairs(ctrls) do
                if type(c) == "table" and type(c.label) == "string" and (c.label:find("Please wait", 1, true) or c.label:find("%", 1, true) or c.label:find("MB", 1, true) or c.label:find("Extracting", 1, true) or c.label:find("Loading", 1, true)) then
                    c.label = msg return
                end
            end
        end
    end
    activeProgressPopup = nil
end
local function showNoticePopup(title, msg, trackProgress)
    log(title .. ": " .. msg:gsub("\n", " "))
    if type(SetWindowTitle) == "function" then
        SetWindowTitle("Path of Building - " .. title)
    end
    activeProgressPopup = nil
    if type(main) == "table" and type(main.OpenMessagePopup) == "function" then
        -- Close any existing popup first so messages stay crisp
        if type(main.ClosePopup) == "function" then
            pcall(main.ClosePopup, main)
        end
        pcall(main.OpenMessagePopup, main, title, msg)
        if trackProgress and type(main.popups) == "table" then activeProgressPopup = main.popups[1] end
    end
end

updateWindowBadge = function()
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
    return { pat = "^" .. pat .. "$", lowerPat = "^" .. pat:lower() .. "$", tmpl = trVal, slots = slots }
end

local function getBucketKey(str)
    local trimmed = str:match("^%s*(.-)%s*$") or str
    local b = trimmed:byte(1)
    if not b then return "#" end
    if b >= 65 and b <= 90 then return string.char(b) end
    if b >= 97 and b <= 122 then return string.char(b - 32) end
    return "#"
end

local function tryMatchList(text, lowerText, list)
    if not list then return nil end
    for i = 1, #list do
        local item = list[i]
        local caps = { text:match(item.pat) }
        if (#caps == 0 or caps[1] == nil) and item.lowerPat then
            caps = { lowerText:match(item.lowerPat) }
        end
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

local function matchPattern(text, list, useBuckets)
    if text:find("[^\1-\127]") or not text:find("[A-Za-z]") then return nil end
    local lowerText = text:lower()
    if not useBuckets then
        return tryMatchList(text, lowerText, list)
    end
    local bk = getBucketKey(text)
    local hit = tryMatchList(text, lowerText, patternBuckets[bk])
    if not hit and bk ~= "#" then
        hit = tryMatchList(text, lowerText, patternBuckets["#"])
    end
    return hit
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

local function registerEntry(k, val, srcBucket)
    local function addOne(ek, ev)
        if not ek or ek == "" or not ev or ev == "" then return end
        dictMerged[ek] = ev
        local lk = ek:lower()
        dictMergedLower[lk] = ev
        srcBucket.exact[ek] = ev
        if not reverseMap[ev] then reverseMap[ev] = ek end
        local compiled = compileTemplate(ek, ev)
        if compiled then
            patternList[#patternList + 1] = compiled
            srcBucket.patterns[#srcBucket.patterns + 1] = compiled
            local bk = getBucketKey(ek)
            patternBuckets[bk] = patternBuckets[bk] or {}
            patternBuckets[bk][#patternBuckets[bk] + 1] = compiled
        end
    end

    addOne(k, val)
    local tk = k:match("^%s*(.-)%s*$")
    if tk and tk ~= k then addOne(tk, val) end

    local nc = tk and tk:match("^(.+):$")
    if nc then addOne(nc, (val:gsub("[:：]$", ""))) end

    local sc = k:gsub("%^x%x%x%x%x%x%x", ""):gsub("%^%d", "")
    if sc ~= k then addOne(sc, (val:gsub("%^x%x%x%x%x%x%x", ""):gsub("%^%d", ""))) end

    local base = tk or k
    local noBulletK = base:match("^\226\128\162%s*(.+)$") or base:match("^%-%s+(.+)$")
    if noBulletK then
        local noBulletV = val:gsub("^%s*\226\128\162%s*", ""):gsub("^%s*%-%s+", "")
        addOne(noBulletK, noBulletV)
    end
end

local idDicts = {}
local idTemplates = {}
local statByIdMap = {}
local ggpkGroups = {}

local ID_FILE_MAP = {
    ["passives_by_id.json"] = "passives",
    ["affixes_by_id.json"] = "affixes",
    ["gems_desc_by_id.json"] = "gems_desc",
    ["mod_stats_by_id.json"] = "mod_stats",
    ["passive_stats_by_id.json"] = "passive_stats",
    ["gem_names_by_id.json"] = "gem_names",
    ["ascendancy_by_id.json"] = "ascendancy",
}

local function normSpace(str)
    return (str:match("^%s*(.-)%s*$") or str):gsub("%s+", " ")
end

local function loadAuxiliaryTables(baseDir, meta)
    idDicts, idTemplates, statByIdMap, ggpkGroups = {}, {}, {}, {}
    local seen = {}
    local candidates = {}
    for _, f in ipairs(meta.load_order or {}) do candidates[#candidates + 1] = f end
    for _, f in ipairs(meta.source_dicts or {}) do candidates[#candidates + 1] = f end
    for _, f in ipairs({
        "passives_by_id.json", "affixes_by_id.json", "gems_desc_by_id.json",
        "mod_stats_by_id.json", "passive_stats_by_id.json", "gem_names_by_id.json",
        "ascendancy_by_id.json", "stats_by_id.json", "ggpk_groups.json",
        "affixes.json", "anoint.json", "legion.json", "tattoo.json", "title_words.json"
    }) do candidates[#candidates + 1] = f end

    local inLoadOrder = {}
    for _, f in ipairs(meta.load_order or {}) do inLoadOrder[f] = true end

    for _, fileName in ipairs(candidates) do
        if not seen[fileName] then
            seen[fileName] = true
            local idSrc = ID_FILE_MAP[fileName]
            if idSrc then
                local doc = readJsonFile(baseDir .. "/" .. fileName)
                local entries = doc and doc.entries
                if type(entries) == "table" then
                    local bucket = {}
                    for k, v in pairs(entries) do
                        local val = type(v) == "string" and v or (type(v) == "table" and (v["翻譯"] or v.translation or v.zh))
                        if type(k) == "string" and type(val) == "string" and val ~= "" then
                            bucket[k] = val
                        end
                    end
                    idDicts[idSrc] = bucket
                    if type(doc.templates) == "table" then
                        local tmplMap = {}
                        for k, v in pairs(doc.templates) do
                            if type(k) == "string" and type(v) == "string" then
                                tmplMap[k] = normSpace(v)
                            end
                        end
                        idTemplates[idSrc] = tmplMap
                    end
                end
            elseif fileName == "stats_by_id.json" then
                local doc = readJsonFile(baseDir .. "/" .. fileName)
                local entries = doc and doc.entries
                if type(entries) == "table" then
                    for k, v in pairs(entries) do
                        local statId = k:match("^([^|]+)|")
                        local val = type(v) == "string" and v or (type(v) == "table" and (v["翻譯"] or v.translation or v.zh))
                        local enTmpl = type(v) == "table" and (v.en or v.template)
                        if statId and type(val) == "string" and val ~= "" then
                            statByIdMap[statId] = statByIdMap[statId] or {}
                            local entry = { zh = val }
                            if type(enTmpl) == "string" and enTmpl ~= "" then
                                entry.compiled = compileTemplate(enTmpl, val)
                                entry.exact = enTmpl
                            end
                            statByIdMap[statId][#statByIdMap[statId] + 1] = entry
                        end
                    end
                end
            elseif fileName == "ggpk_groups.json" then
                local doc = readJsonFile(baseDir .. "/" .. fileName)
                local groups = doc and (doc.groups or doc.entries)
                if type(groups) == "table" then
                    for _, g in pairs(groups) do
                        if type(g) == "table" and type(g.en) == "table" and #g.en >= 2 and type(g.zh) == "table" then
                            local first = g.en[1]
                            if type(first) == "string" and first ~= "" then
                                ggpkGroups[first] = ggpkGroups[first] or {}
                                ggpkGroups[first][#ggpkGroups[first] + 1] = { en = g.en, zh = g.zh, ctx = g.ctx }
                            end
                        end
                    end
                end
            elseif not inLoadOrder[fileName] then
                -- Source-only dictionary (affixes.json, anoint.json, legion.json, tattoo.json, title_words.json)
                local doc = readJsonFile(baseDir .. "/" .. fileName)
                local entries = doc and doc.entries
                if type(entries) == "table" then
                    local srcName = fileName:gsub("%.json$", "")
                    local srcBucket = { exact = {}, patterns = {} }
                    dictBySource[srcName] = srcBucket
                    for k, v in pairs(entries) do
                        local val = type(v) == "string" and v or (type(v) == "table" and (v["翻譯"] or v.translation or v.zh))
                        if type(k) == "string" and type(val) == "string" and k ~= "" and val ~= "" then
                            srcBucket.exact[k] = val
                            local c = compileTemplate(k, val)
                            if c then srcBucket.patterns[#srcBucket.patterns + 1] = c end
                        end
                    end
                end
            end
        end
    end
end

local function loadDictionaries()
    dictMerged, dictMergedLower, dictBySource, patternList, patternBuckets, reverseMap = {}, {}, {}, {}, {}, {}
    lookupCache, missCache, cacheSize = {}, {}, 0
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
        if not ID_FILE_MAP[fileName] and fileName ~= "stats_by_id.json" and fileName ~= "ggpk_groups.json" and fileName ~= "affixes.json" then
        local srcName = fileName:gsub("%.json$", "")
        local srcBucket = { exact = {}, patterns = {} }
        dictBySource[srcName] = srcBucket

        local doc = readJsonFile(baseDir .. "/" .. fileName)
        local entries = doc and doc.entries
        if type(entries) == "table" then
            for k, v in pairs(entries) do
                local val = type(v) == "string" and v or (type(v) == "table" and (v["翻譯"] or v.translation or v.zh))
                if type(k) == "string" and type(val) == "string" and k ~= "" and val ~= "" and not blacklist[k] then
                    registerEntry(k, val, srcBucket)
                    dictLoadedCount = dictLoadedCount + 1
                end
            end
        end
        end
    end

    loadAuxiliaryTables(baseDir, meta)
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

local PROTO = "https"
local HOST = "github.com"
local PACK_REPO = "Hsiung-Shao/PobTools-zh"
local DEFAULT_DATA_NUM = 28

local function getReleasesApiUrl()
    return PROTO .. "://api." .. HOST .. "/repos/" .. PACK_REPO .. "/releases"
end

local function getReleaseAssetUrl(tag, fileName)
    return PROTO .. "://" .. HOST .. "/" .. PACK_REPO .. "/releases/download/" .. tag .. "/" .. fileName
end

local imeHookInstalled, onCharHooked, installMacImeUtf8Bridge
local asyncLoadTask = nil
local function stepAsyncLoad()
    if not imeHookInstalled or not onCharHooked then installMacImeUtf8Bridge() end
    if not asyncLoadTask then return end
    local t = asyncLoadTask
    if t.idx > #t.loadOrder then
        asyncLoadTask = nil
        if t.meta then loadAuxiliaryTables(t.baseDir, t.meta) end
        updateWindowBadge()
        log(string.format("Loaded %d entries for %s (%s)", dictLoadedCount, GAME, prefs.locale))
        if t.onDone then t.onDone() end
        return
    end
    local fileName = t.loadOrder[t.idx]
    if t.onProgress then t.onProgress(fileName, t.idx, #t.loadOrder) end
    if ID_FILE_MAP[fileName] or fileName == "stats_by_id.json" or fileName == "ggpk_groups.json" or fileName == "affixes.json" then t.idx = t.idx + 1 return end
    local srcName = fileName:gsub("%.json$", "")
    local srcBucket = { exact = {}, patterns = {} }
    dictBySource[srcName] = srcBucket
    local doc = readJsonFile(t.baseDir .. "/" .. fileName)
    local entries = doc and doc.entries
    if type(entries) == "table" then
        for k, v in pairs(entries) do
            local val = type(v) == "string" and v or (type(v) == "table" and (v["翻譯"] or v.translation or v.zh))
            if type(k) == "string" and type(val) == "string" and k ~= "" and val ~= "" and not t.blacklist[k] then
                registerEntry(k, val, srcBucket)
                dictLoadedCount = dictLoadedCount + 1
            end
        end
    end
    t.idx = t.idx + 1
end

local function loadDictionariesAsync(onProgress, onDone)
    dictMerged, dictMergedLower, dictBySource, patternList, patternBuckets, reverseMap, lookupCache, missCache, cacheSize, dictLoadedCount, asyncLoadTask = {}, {}, {}, {}, {}, {}, {}, {}, 0, 0, nil
    if not isEnabled() then updateWindowBadge() if onDone then onDone() end return end
    local baseDir = DATA_DIR .. "/" .. GAME .. "/" .. prefs.locale
    local meta = readJsonFile(baseDir .. "/meta.json")
    if not meta then if onDone then onDone() end return end
    local blacklist = {}
    for _, w in ipairs(meta.glossary_blacklist or {}) do blacklist[w] = true end
    local loadOrder = meta.load_order or { "tags.json", "ui.json", "stats.json", "items.json", "gems.json", "passives.json", "uniques.json", "monsters.json" }
    asyncLoadTask = { baseDir = baseDir, meta = meta, blacklist = blacklist, loadOrder = loadOrder, idx = 1, onProgress = onProgress, onDone = onDone }
end

local function downloadAndExtractInBg(url, zipPath, destDir, onProgress, onStage, onComplete)
    local script = [[
        local url, zipPath, destDir, proto, proxy, noSSL = ...
        local curl = require("lcurl.safe")
        local easy, f = curl.easy(), io.open(zipPath, "wb")
        if not f then return false, "Open failed" end
        easy:setopt_url(url)
        easy:setopt(curl.OPT_USERAGENT, "PathOfBuilding-Mac")
        easy:setopt(curl.OPT_FOLLOWLOCATION, 1)
        easy:setopt(curl.OPT_NOPROGRESS, 0)
        if proto then easy:setopt(curl.OPT_IPRESOLVE, proto) end
        if proxy then easy:setopt(curl.OPT_PROXY, proxy) end
        if noSSL then easy:setopt(curl.OPT_SSL_VERIFYPEER, 0) easy:setopt(curl.OPT_SSL_VERIFYHOST, 0) end
        local lp, lb = -1, 0
        easy:setopt_progressfunction(function(a, b, c)
            local tot, now = (type(a) == "number" and a or b), (type(a) == "number" and b or c)
            if tot and tot > 0 and now and now > 0 then
                local pct = math.min(100, math.floor((now / tot) * 100))
                if pct ~= lp then lp = pct PobToolsDownloadProgress(now, tot) end
            elseif now and now > 0 and (now - lb) >= 262144 then lb = now PobToolsDownloadProgress(now, 0) end
            return true
        end)
        easy:setopt_writefunction(function(d) f:write(d) return true end)
        local _, err = easy:perform()
        local code = easy:getinfo(curl.INFO_RESPONSE_CODE)
        easy:close() f:close()
        if err then os.remove(zipPath) return false, err:msg()
        elseif code ~= 200 then os.remove(zipPath) return false, "HTTP " .. tostring(code) end
        PobToolsDownloadStage("Extracting language pack...")
        local okExec = os.execute(string.format('unzip -oq %q -d %q', zipPath, destDir))
        os.remove(zipPath)
        if okExec == 0 or okExec == true then return true end
        return false, "Failed to extract zip"
    ]]
    _G.PobToolsDownloadProgress = function(now, tot)
        if not onProgress then return end
        if tot and tot > 0 then
            local pct = math.min(100, math.floor((now / tot) * 100))
            onProgress(string.format("%d%% (%.1f / %.1f MB)", pct, now / 1048576, tot / 1048576), pct)
        else onProgress(string.format("%.1f MB", now / 1048576), nil) end
    end
    _G.PobToolsDownloadStage = function(st) if onStage then onStage(st) end end
    local id = type(LaunchSubScript) == "function" and LaunchSubScript(script, "", "ConPrintf,PobToolsDownloadProgress,PobToolsDownloadStage", url, zipPath, destDir, launch.connectionProtocol, launch.proxyURL, launch.noSSL or false)
    if id and type(launch.RegisterSubScript) == "function" then
        launch:RegisterSubScript(id, function(ok, e) _G.PobToolsDownloadProgress = nil _G.PobToolsDownloadStage = nil if onComplete then onComplete(ok, e) end end)
    else
        _G.PobToolsDownloadProgress = nil _G.PobToolsDownloadStage = nil
        launch:DownloadPage(url, function(res, e)
            if e or type(res) ~= "table" or type(res.body) ~= "string" or #res.body < 1024 then if onComplete then onComplete(false, e or "Incomplete") end return end
            local zf = io.open(zipPath, "wb")
            if not zf then if onComplete then onComplete(false, "Write failed") end return end
            zf:write(res.body) zf:close()
            if onStage then onStage("Extracting language pack...") end
            local ok = extractZip(zipPath, destDir) os.remove(zipPath)
            if onComplete then onComplete(ok, ok and nil or "Extract failed") end
        end)
    end
end
-- Download and extract the specified language pack version if newer than local.
local function installZipFromUrl(num, targetLocale, silentIfUpToDate)
    local n = tonumber(num) or DEFAULT_DATA_NUM
    local tag = "data-" .. tostring(n)
    local zipName = "PobTools-DataV2-" .. tostring(n) .. ".zip"
    local zipUrl = getReleaseAssetUrl(tag, zipName)
    local label = getLocaleLabel(targetLocale)
    local localNum = tonumber(prefs.data_num) or 0

    if localNum >= n and hasLocaleData(targetLocale) then
        isDownloadingPack = false
        if not silentIfUpToDate then
            prefs.locale = targetLocale
            prefs.last_active_locale = targetLocale
            savePrefs()
            loadDictionaries()
            showNoticePopup("Language Switched",
                string.format("Switched to ^7%s (%s)^7 (version ^7%s^7 is up to date).\n\nPress ^7F2^7 to switch, ^7F3^7 to check updates.",
                    label, targetLocale, tag))
        end
        return
    end

    if not silentIfUpToDate then
        showNoticePopup("Downloading Language Pack",
            string.format("Downloading ^7%s^7 for ^7%s (%s)^7...\n\nPlease wait a few seconds.",
                zipName, label, targetLocale), true)
    end
    local tmpZip = I18N_DIR .. "/" .. zipName
    downloadAndExtractInBg(zipUrl, tmpZip, I18N_DIR, function(txt, pct)
        if silentIfUpToDate then return end
        if type(SetWindowTitle) == "function" then SetWindowTitle("Path of Building - Downloading (" .. (pct and (pct .. "%") or txt) .. ")") end
        updateNoticePopupMsg("^7" .. txt .. "^7")
    end, function(stageTxt)
        if not silentIfUpToDate then updateNoticePopupMsg("^7" .. stageTxt .. "^7") end
    end, function(ok, dlErr)
        isDownloadingPack = false
        if not ok then
            updateWindowBadge()
            if not silentIfUpToDate then showNoticePopup("Download Failed", "Failed to download " .. zipName .. ":\n" .. tostring(dlErr or "Unknown error")) end
            return
        end
        prefs.data_num = n
        prefs.locale = targetLocale
        prefs.last_active_locale = targetLocale
        savePrefs()
        loadDictionariesAsync(function(fn, idx, total)
            if not silentIfUpToDate then updateNoticePopupMsg(string.format("^7Loading %s (%d/%d)...^7", fn, idx, total)) end
        end, function()
            if not silentIfUpToDate then
                showNoticePopup("Language Pack Ready",
                    string.format("Installed ^7%s^7 and switched to ^7%s (%s)^7.\n\nPress ^7F2^7 to switch languages, ^7F3^7 to check updates.",
                        tag, label, targetLocale))
            end
        end)
    end)
end

-- Query GitHub Releases for the highest `data-<num>` tag and install/update the pack.
local function downloadAndSwitchLocale(targetLocale, silentIfUpToDate)
    if isDownloadingPack then
        showNoticePopup("Language Pack", "Language pack download is already in progress, please wait...")
        return
    end
    if type(launch) ~= "table" or type(launch.DownloadPage) ~= "function" then
        log("DownloadPage unavailable; cannot fetch language pack.")
        return
    end

    isDownloadingPack = true
    local label = getLocaleLabel(targetLocale)
    if not silentIfUpToDate then
        showNoticePopup("Checking Language Pack",
            string.format("Checking latest language pack version for ^7%s (%s)^7...", label, targetLocale))
    end

    launch:DownloadPage(
        getReleasesApiUrl(),
        function(response, errMsg)
            local latestNum = DEFAULT_DATA_NUM
            if not errMsg and type(response) == "table" and type(response.body) == "string" then
                local ok, releases = pcall(dkjson.decode, response.body)
                if ok and type(releases) == "table" then
                    local maxFound = 0
                    for _, rel in ipairs(releases) do
                        local numStr = type(rel.tag_name) == "string" and rel.tag_name:match("^data%-(%d+)$")
                        local num = numStr and tonumber(numStr)
                        if num and num > maxFound then
                            maxFound = num
                        end
                    end
                    if maxFound > 0 then
                        latestNum = maxFound
                    end
                end
            end
            log("Resolved latest language pack number: " .. tostring(latestNum))
            installZipFromUrl(latestNum, targetLocale, silentIfUpToDate)
        end,
        { header = "User-Agent: PathOfBuilding-Mac" }
    )
end

local lookupRaw

local function translateCompositeStatLine(english)
    -- 2. Stat diff comparison line: "+16 Evasion Rating (+228.6%) [+0 (+9.1%) per point]"
    local numPrefix, rest = english:match("^([%+%-]?%d+[%d%.%,%%]*%s+)(.+)$")
    if numPrefix and rest then
        local body, perPt = rest:match("^(.-)%s*(%[.-per point%])$")
        local target = body or rest
        local statName, pctSuffix = target:match("^(.-)%s*(%([%+%-]?%d+[%d%.%,%%]*%))$")
        statName = statName or target
        if statName ~= "" and statName:find("[A-Za-z]") then
            local trStat = dictMerged[statName] or lookupRaw(statName)
            if trStat and trStat ~= statName then
                local out = numPrefix .. trStat .. (pctSuffix and (" " .. pctSuffix) or "")
                if perPt then
                    out = out .. " " .. perPt:gsub("per point", "每点")
                end
                return out
            end
        end
    end
    return nil
end

lookupRaw = function(english)
    if not isEnabled() or type(english) ~= "string" or english == "" then return nil end
    if keepEnglishGlobal[english] or keepEnglishScope[english] then return nil end
    if drawOverrideMap[english] then return drawOverrideMap[english] end

    local trimmed = english:match("^%s*(.-)%s*$") or english
    if trimmed == "" then return nil end
    if not activeSource and not asyncLoadTask then
        if lookupCache[trimmed] then return lookupCache[trimmed] end
        if missCache[trimmed] then return nil end
    end
    english = trimmed

    if activeSource and dictBySource[activeSource] then
        local sb = dictBySource[activeSource]
        if sb.exact[english] then return sb.exact[english] end
        local pHit = matchPattern(english, sb.patterns, false)
        if pHit then return pHit end
    end

    local hit = dictMerged[english] or dictMergedLower[english:lower()]
    if not hit then
        hit = matchPattern(english, patternList, true)
    end
    if not hit then
        hit = translateCompositeStatLine(english)
    end
    -- Unwrap "[Inner]" container while preserving all-caps internal placeholders like "[UNUSED]"
    if not hit and #english > 2 and english:sub(1, 1) == "[" and english:sub(-1) == "]" then
        local inner = english:sub(2, -2)
        if not inner:find("[%[%]%|]") then
            local hasLower = inner:find("[a-z]") ~= nil
            local hasAlpha = inner:find("[A-Za-z]") ~= nil
            if (hasLower or not hasAlpha) and not keepEnglishGlobal[inner] then
                local innerZh = lookupRaw(inner)
                if innerZh and innerZh ~= inner then
                    hit = "[" .. innerZh .. "]"
                end
            end
        end
    end

    if not hit and english:find(" / ", 1, true) then
        local parts, any = {}, false
        for seg in (english .. " / "):gmatch("(.-) / ") do
            local z = lookupRaw(seg)
            if z then any = true end
            parts[#parts + 1] = z or seg
        end
        if any then hit = table.concat(parts, " / ") end
    end

    if not activeSource and not asyncLoadTask then
        if cacheSize > 25000 then
            lookupCache, missCache, cacheSize = {}, {}, 0
        end
        if hit then
            lookupCache[english] = hit
        else
            missCache[english] = true
        end
        cacheSize = cacheSize + 1
    end
    return hit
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

function PobToolsTranslateId(source, id, en)
    if not isEnabled() then return nil end
    local idStr = id ~= nil and tostring(id) or nil
    if type(source) == "string" and source ~= "" and idStr and idStr ~= "" then
        local tbl = idDicts[source]
        local hit = tbl and tbl[idStr]
        if hit and hit ~= "" then
            local tmpls = idTemplates[source]
            if not tmpls or en == nil or (type(en) == "string" and tmpls[idStr] == normSpace(en)) then
                return hit
            end
        end
    end
    if type(en) == "string" and en ~= "" then
        local prev = activeSource
        activeSource = (type(source) == "string" and source ~= "") and source or nil
        local fallback = lookupRaw(en)
        activeSource = prev
        return fallback
    end
    return nil
end

function PobToolsTranslateStat(line, ctx, ids)
    if not isEnabled() or type(line) ~= "string" or line == "" then return nil end
    local stripped, leading = stripColors(line)
    if stripped == "" then return nil end

    if type(ids) == "string" and ids ~= "" then
        for statId in ids:gmatch("%S+") do
            local list = statByIdMap[statId]
            if list then
                for _, item in ipairs(list) do
                    if item.exact == stripped then
                        return leading ~= "" and (leading .. item.zh) or item.zh
                    end
                    if item.compiled then
                        local res = tryMatchList(stripped, stripped:lower(), { item.compiled })
                        if res and res ~= stripped then
                            return leading ~= "" and (leading .. res) or res
                        end
                    end
                end
            end
        end
    end

    local prevCtx = slashContext
    if type(ctx) == "string" and ctx ~= "" then slashContext = ctx end
    local zh = lookupRaw(stripped)
    slashContext = prevCtx
    if zh and zh ~= stripped then
        return leading ~= "" and (leading .. zh) or zh
    end
    return nil
end

function PobToolsTranslateStatRow(row, ctx, ids)
    if not isEnabled() or type(row) ~= "string" or row == "" or type(ids) ~= "string" or ids == "" then
        return nil
    end
    local body, affixTag = row:match("^(.-)%s*(%([Pp]refix%)|%([Ss]uffix%))$")
    body = body or row
    local parts, any = {}, false
    for seg in (body .. " / "):gmatch("(.-) / ") do
        if seg ~= "" then
            local zh = PobToolsTranslateStat(seg, ctx, ids)
            if not zh or zh == seg then return nil end
            any = true
            parts[#parts + 1] = zh
        end
    end
    if not any then return nil end
    local out = table.concat(parts, " / ")
    if affixTag then
        local tagZh = lookupRaw(affixTag) or affixTag
        out = out .. " " .. tagZh
    end
    return out
end

function PobToolsTranslateLines(lines, ctx)
    if not isEnabled() or type(lines) ~= "table" or #lines < 2 then return nil end
    local out, matched = {}, false
    local i, n = 1, #lines
    while i <= n do
        local first = type(lines[i]) == "string" and lines[i] or ""
        local cands = ggpkGroups[first]
        local hitGroup = nil
        if cands then
            for _, g in ipairs(cands) do
                local glen = #g.en
                if i + glen - 1 <= n and (not g.ctx or not ctx or g.ctx == ctx) then
                    local ok = true
                    for j = 1, glen do
                        if lines[i + j - 1] ~= g.en[j] then ok = false break end
                    end
                    if ok and (not hitGroup or glen > #hitGroup.en) then
                        hitGroup = g
                    end
                end
            end
        end
        if hitGroup then
            matched = true
            for j = 1, #hitGroup.en do
                out[i + j - 1] = hitGroup.zh[j] or ""
            end
            i = i + #hitGroup.en
        else
            i = i + 1
        end
    end
    return matched and out or nil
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
        showNoticePopup("Switching Language", string.format("Loading ^7%s (%s)^7...\n\nPlease wait a few seconds.", getLocaleLabel(loc), loc), true)
        loadDictionariesAsync(function(fn, idx, total)
            updateNoticePopupMsg(string.format("^7Loading %s (%d/%d)...^7", fn, idx, total))
        end, function()
            showNoticePopup("Language Switched", string.format("Switched to ^7%s (%s)^7.\n\nPress ^7F2^7 to switch, ^7F3^7 to check updates.", getLocaleLabel(loc), loc))
        end)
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

local pendingImeChars = {}
imeHookInstalled = false
onCharHooked = false

installMacImeUtf8Bridge = function()
    if not onCharHooked and type(launch) == "table" and type(launch.OnChar) == "function" then
        local origOnChar = launch.OnChar
        launch.OnChar = function(self, key, ...)
            if key == "?" and #pendingImeChars > 0 then
                key = table.remove(pendingImeChars, 1)
            end
            return origOnChar(self, key, ...)
        end
        onCharHooked = true
        log("Hooked launch.OnChar successfully")
    end

    if imeHookInstalled or type(jit) ~= "table" then return end
    local ok, ffi = pcall(require, "ffi")
    if not ok or not ffi or ffi.os ~= "OSX" then return end

    pcall(ffi.cdef, [[
        typedef void *objc_id;
        typedef void *objc_sel;
        typedef void *objc_cls;
        typedef void *objc_method;
        typedef void (*objc_imp)(void);

        objc_cls objc_getClass(const char *name);
        objc_sel sel_registerName(const char *str);
        objc_method class_getInstanceMethod(objc_cls cls, objc_sel name);
        objc_imp method_getImplementation(objc_method m);
        objc_imp method_setImplementation(objc_method m, objc_imp imp);
        void objc_msgSend(void);
    ]])

    local cls = ffi.C.objc_getClass("GLFWContentView")
    if cls == nil then return end
    local selInsert = ffi.C.sel_registerName("insertText:replacementRange:")
    local method = ffi.C.class_getInstanceMethod(cls, selInsert)
    if method == nil then return end

    local origImp = ffi.C.method_getImplementation(method)
    if origImp == nil then return end

    -- 16-byte NSRange {location, length} passes in two integer registers on both arm64 and x86_64
    local fnType = ffi.typeof("void (*)(objc_id, objc_sel, objc_id, unsigned long, unsigned long)")
    local uOrig = ffi.new("union { objc_imp imp; void (*fn)(objc_id, objc_sel, objc_id, unsigned long, unsigned long); }")
    uOrig.imp = origImp
    local origFn = uOrig.fn

    local selResponds = ffi.C.sel_registerName("respondsToSelector:")
    local selString = ffi.C.sel_registerName("string")
    local selUTF8 = ffi.C.sel_registerName("UTF8String")

    local uMsg = ffi.new([[union {
        objc_imp raw;
        bool (*responds)(objc_id, objc_sel, objc_sel);
        objc_id (*getId)(objc_id, objc_sel);
        const char *(*getCStr)(objc_id, objc_sel);
    }]])
    uMsg.raw = ffi.C.objc_msgSend

    local cb = ffi.cast(fnType, function(self, cmd, strObj, loc, len)
        if strObj ~= nil then
            local target = strObj
            if uMsg.responds(target, selResponds, selString) then
                target = uMsg.getId(target, selString)
            end
            if target ~= nil and uMsg.responds(target, selResponds, selUTF8) then
                local cstr = uMsg.getCStr(target, selUTF8)
                if cstr ~= nil then
                    local utf8Str = ffi.string(cstr)
                    for ch in utf8Str:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
                        if ch:byte(1) >= 128 then
                            pendingImeChars[#pendingImeChars + 1] = ch
                        end
                    end
                end
            end
        end
        origFn(self, cmd, strObj, loc, len)
    end)

    local uSet = ffi.new("union { objc_imp imp; void (*fn)(objc_id, objc_sel, objc_id, unsigned long, unsigned long); }")
    uSet.fn = cb
    ffi.C.method_setImplementation(method, uSet.imp)
    _G._pobMacImeInsertCb = cb
    imeHookInstalled = true
    log("Installed macOS Cocoa IME UTF-8 bridge")
end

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

local function handleI18nHotkey(key)
    local isCtrlOrCmd = type(IsKeyDown) == "function" and (IsKeyDown("CTRL") or (pcall(IsKeyDown, "LMETA") and IsKeyDown("LMETA")) or (pcall(IsKeyDown, "RMETA") and IsKeyDown("RMETA")))
    if key == "F2" or ((key == "l" or key == "L") and isCtrlOrCmd) then
        PobToolsCycleLocale()
        return true
    elseif key == "F3" then
        if isEnabled() then
            downloadAndSwitchLocale(prefs.locale, false)
        else
            showNoticePopup("Language Pack", "Currently in English mode. Press F2 to switch and download a language pack.")
        end
        return true
    end
    return false
end

if isEnabled() then
    loadDictionaries()
end

local M = {}

function M.onAfterLaunch()
    if type(launch) == "table" then
        if type(launch.OnFrame) == "function" then local origOnFrame = launch.OnFrame launch.OnFrame = function(self, ...) stepAsyncLoad() return origOnFrame(self, ...) end end
        if type(launch.OnKeyDown) == "function" then
            local origOnKeyDown = launch.OnKeyDown
            launch.OnKeyDown = function(self, key, doubleClick, ...)
                if handleI18nHotkey(key) then
                    return
                end
                return origOnKeyDown(self, key, doubleClick, ...)
            end
            log("Hooked launch.OnKeyDown successfully")
        end

        if type(launch.OnInit) == "function" then
            local origOnInit = launch.OnInit
            launch.OnInit = function(self, ...)
                origOnInit(self, ...)

                local chunk, err = loadfile("i18n/poecharm_inject.lua")
                if chunk then
                    local ok, runErr = pcall(chunk)
                    if not ok then log("poecharm_inject.lua runtime error: " .. tostring(runErr)) end
                else
                    log("poecharm_inject.lua not loaded: " .. tostring(err))
                end

                updateWindowBadge()
                if isEnabled() then
                    downloadAndSwitchLocale(prefs.locale, hasLocaleData(prefs.locale))
                end
            end
        end
    end
end

return M
