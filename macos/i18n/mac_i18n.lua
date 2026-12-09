-- mac_i18n.lua: Non-invasive multi-language localization bridge for Path of Building on macOS.
--
-- Architecture & Lifecycle:
--   1. Loaded early by mac_entry.lua BEFORE Modules/Common.lua or Main.lua initialize.
--      Do NOT assume PoB globals (StripEscapes, MakeDir, main, new) exist at top-level load time.
--   2. Implements PobTools-zh v2 dictionary contracts (meta.json, *_by_id.json, stats_by_id.json, ggpk_groups.json).
--   3. Provides interactive language selector popup (F2 / Ctrl+L / Cmd+L) + bottom-left status button,
--      on-demand pack updater (F3), and live CPU/memory/cache profiler (F4).
--   4. Runs pack downloads in a background LaunchSubScript worker, slices dictionary parsing across frames,
--      and incrementally pre-warms passive tree translations to prevent search stalls.
--   5. Bridges Cocoa GLFWContentView insertText:replacementRange: via LuaJIT FFI for CJK/Hangul IME input.
local dkjson = require("dkjson")
local ok_utf8, lua_utf8 = pcall(require, "lua-utf8")
if ok_utf8 and type(lua_utf8) == "table" and type(_G.utf8) ~= "table" then _G.utf8 = lua_utf8 end

local function log(msg)
    if type(ConPrintf) == "function" then ConPrintf("[PoB-i18n] %s", tostring(msg)) end
end

local LOCALES = {
    { id = "en",     name = "English" },
    { id = "zh-rCN", name = "简体中文" },
    { id = "zh-rTW", name = "繁體中文" },
    { id = "ko-KR",  name = "한국어" },
}


local UI_STRINGS = {
    ["en"] = {
        title    = "Language / 语言设置",
        packTitle= "Language Pack",
        select   = "Select Display Language (F2)",
        checking = "Checking for updates...",
        upToDate = "Already up to date (v%s).",
        dl       = "Downloading Language Pack (v%s)...",
        wait     = "Please wait...",
        extract  = "Extracting language pack...",
        loading  = "Loading (%d/%d)...",
        busy     = "A language pack task is already in progress.",
        enMode   = "Currently in English mode. Press F2 to select a language.",
        failed   = "Download failed: %s",
        cancel   = "Cancel",
    },
    ["zh-rCN"] = {
        title    = "Language / 语言设置",
        packTitle= "语言包更新",
        select   = "选择显示语言 (F2)",
        checking = "正在检查语言包更新...",
        upToDate = "当前已是最新版本 (v%s)",
        dl       = "正在下载语言包 (v%s)...",
        wait     = "请稍候...",
        extract  = "正在解压语言包...",
        loading  = "正在加载词典 (%d/%d)...",
        busy     = "语言包正在下载或更新中，请稍候...",
        enMode   = "当前为英文模式，请先按 F2 选择要切换的语言。",
        failed   = "下载失败：%s",
        cancel   = "取消",
    },
    ["zh-rTW"] = {
        title    = "Language / 语言设置",
        packTitle= "語言包更新",
        select   = "選擇顯示語言 (F2)",
        checking = "正在檢查語言包更新...",
        upToDate = "目前已是最新版本 (v%s)",
        dl       = "正在下載語言包 (v%s)...",
        wait     = "請稍候...",
        extract  = "正在解壓語言包...",
        loading  = "正在載入詞典 (%d/%d)...",
        busy     = "語言包正在下載或更新中，請稍候...",
        enMode   = "目前為英文模式，請先按 F2 選擇要切換的語言。",
        failed   = "下載失敗：%s",
        cancel   = "取消",
    },
    ["ko-KR"] = {
        title    = "Language / 语言设置",
        packTitle= "언어 팩 업데이트",
        select   = "표시 언어 선택 (F2)",
        checking = "언어 팩 업데이트 확인 중...",
        upToDate = "이미 최신 버전입니다 (v%s).",
        dl       = "언어 팩 다운로드 중 (v%s)...",
        wait     = "잠시만 기다려 주세요...",
        extract  = "언어 팩 압축 해제 중...",
        loading  = "사전 불러오는 중 (%d/%d)...",
        busy     = "언어 팩 다운로드가 이미 진행 중입니다.",
        enMode   = "현재 영어 모드입니다. F2를 눌러 언어를 선택하세요.",
        failed   = "다운로드 실패: %s",
        cancel   = "취소",
    },
}

local function uiStr(locId, key)
    local tbl = UI_STRINGS[locId] or UI_STRINGS["en"]
    return tbl[key] or UI_STRINGS["en"][key] or ""
end

-- Detect whether the running bundle targets PoE1 or PoE2 from env vars, user dir, or manifest.xml.
local function detectGame()
    local env = os.getenv("POB_GAME")
    if env == "poe1" or env == "poe2" then return env end
    if (os.getenv("POB_MAC_USER_DIR") or ""):find("PoE2", 1, true) then return "poe2" end
    local f = io.open("manifest.xml", "r")
    if f then
        local ver = f:read("*a"):match('<Version[^>]*number="([^"]+)"')
        f:close()
        if ver and ver:match("^0%.") then return "poe2" end
    end
    return "poe1"
end

local GAME = detectGame()
local USER_DIR = os.getenv("POB_MAC_USER_DIR") or "."
local I18N_DIR = USER_DIR .. "/pob-i18n"
local DATA_DIR = I18N_DIR .. "/Data"
local PREFS_FILE = I18N_DIR .. "/prefs.json"

-- Note: Called before Modules/Common.lua loads, so we recursively build parent segments via raw MakeDir.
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

local prefs = { locale = os.getenv("POB_LOCALE") or "en", last_active_locale = "zh-rCN", data_num = 0 }
do
    local f = io.open(PREFS_FILE, "r")
    if f then
        local ok, decoded = pcall(dkjson.decode, f:read("*a"))
        f:close()
        if ok and type(decoded) == "table" then for k, v in pairs(decoded) do prefs[k] = v end end
    end
    if os.getenv("POB_LOCALE") then prefs.locale = os.getenv("POB_LOCALE") end
end

local function isEnabled() return prefs.locale ~= "en" and prefs.locale ~= "off" and prefs.locale ~= "" end

local function savePrefs()
    local f = io.open(PREFS_FILE, "w")
    if f then f:write(dkjson.encode(prefs, { indent = true })) f:close() end
end


local function hasLocaleData(locId)
    if locId == "en" or locId == "off" or locId == "" then return true end
    local f = io.open(DATA_DIR .. "/" .. GAME .. "/" .. locId .. "/meta.json", "r")
    if f then f:close() return true end
    return false
end

-- Tracks the topmost modal popup when displaying live download/loading progress so we can
-- mutate its label in-place without closing and recreating the dialog every frame.
local activeProgressPopup = nil

local function updateNoticePopupMsg(msg)
    if activeProgressPopup and type(main) == "table" and type(main.popups) == "table" and main.popups[1] == activeProgressPopup then
        local ctrls = activeProgressPopup.controls
        if type(ctrls) == "table" then
            local targetCtrl = ctrls.msg or ctrls[1]
            if type(targetCtrl) == "table" and type(targetCtrl.label) == "string" then
                targetCtrl.label = msg
                return
            end
        end
    end
    activeProgressPopup = nil
end

local function showNoticePopup(title, msg, trackProgress)
    log(title .. ": " .. msg:gsub("\n", " "))
    activeProgressPopup = nil
    if type(main) == "table" and type(main.OpenMessagePopup) == "function" then
        if type(main.ClosePopup) == "function" then pcall(main.ClosePopup, main) end
        pcall(main.OpenMessagePopup, main, title, msg)
        if trackProgress and type(main.popups) == "table" then activeProgressPopup = main.popups[1] end
    end
end

local function stripColors(text)
    if type(text) ~= "string" then return "", "" end
    local leading = text:match("^(%^x%x%x%x%x%x%x)") or text:match("^(%^%d)") or ""
    return (text:gsub("%^x%x%x%x%x%x%x", ""):gsub("%^%d", "")), leading
end

local function normSpace(str) return (str:match("^%s*(.-)%s*$") or str):gsub("%s+", " ") end

-- Compile a numeric placeholder template ("{0}" or "#") into a Lua pattern with capture slot mapping.
local function compileTemplate(enKey, trVal)
    if not (enKey:find("{%d+}") or enKey:find("#", 1, true)) then return nil end
    local slots = {}
    local pat = enKey:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"):gsub("{(%d+)}", function(idx)
        slots[#slots + 1] = tonumber(idx)
        return "([%+%-]?%d+%.?%d*)"
    end)
    if #slots == 0 then
        local seq = 0
        pat = pat:gsub("#", function() slots[#slots + 1] = seq seq = seq + 1 return "([%+%-]?%d+%.?%d*)" end)
    end
    return { pat = "^" .. pat .. "$", lowerPat = "^" .. pat:lower() .. "$", tmpl = trVal, slots = slots }
end

-- Partition regex templates by uppercase first ASCII character ('A'-'Z', or '#' for digits/symbols)
-- to avoid scanning thousands of patterns sequentially on every uncached string lookup.
local function getBucketKey(str)
    local b = (str:match("^%s*(.-)%s*$") or str):byte(1)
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
        if (#caps == 0 or caps[1] == nil) and item.lowerPat then caps = { lowerText:match(item.lowerPat) } end
        if #caps > 0 and caps[1] ~= nil then
            local byIdx = {}
            for s = 1, #item.slots do byIdx[item.slots[s]] = caps[s] or "" end
            local res = item.tmpl:gsub("{(%d+)}", function(idx) return byIdx[tonumber(idx)] or "" end)
            if res == item.tmpl and item.tmpl:find("#", 1, true) then
                local k = 0
                res = item.tmpl:gsub("#", function() k = k + 1 return caps[k] or "" end)
            end
            return res
        end
    end
    return nil
end

local function extractJsonVal(v)
    return type(v) == "string" and v or (type(v) == "table" and (v["翻譯"] or v.translation or v.zh) or nil)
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

-- Core translation tables & multi-tier lookup caches (cleared atomically in resetAllTables):
--   dictMerged / dictMergedLower : exact and case-insensitive English -> Localized lookup
--   patternBuckets               : first-character indexed regex templates for numeric stats
--   reverseMap                   : Localized -> English reverse lookup (used on clipboard Paste)
--   lookupCache / displayCache   : hot-path memoization for stripped vs. color-prefixed strings
--   missCache                    : negative cache (capped at 20,000 entries) to skip repeated misses
local dictMerged, dictMergedLower, dictBySource, patternList, patternBuckets, reverseMap = {}, {}, {}, {}, {}, {}
local idDicts, idTemplates, statByIdMap, ggpkGroups, idLookupCache = {}, {}, {}, {}, {}
local lookupCache, displayCache, missCache, missCount, dictLoadedCount = {}, {}, {}, 0, 0
local activeSource, slashContext = nil, "item"
local keepEnglishGlobal, keepEnglishScope, drawOverrideMap = {}, {}, {}

local ID_FILE_MAP = {
    ["passives_by_id.json"] = "passives", ["affixes_by_id.json"] = "affixes",
    ["gems_desc_by_id.json"] = "gems_desc", ["mod_stats_by_id.json"] = "mod_stats",
    ["passive_stats_by_id.json"] = "passive_stats", ["gem_names_by_id.json"] = "gem_names",
    ["ascendancy_by_id.json"] = "ascendancy",
}

local function resetAllTables()
    dictMerged, dictMergedLower, dictBySource, patternList, patternBuckets, reverseMap = {}, {}, {}, {}, {}, {}
    idDicts, idTemplates, statByIdMap, ggpkGroups, idLookupCache = {}, {}, {}, {}, {}
    lookupCache, displayCache, missCache, missCount, dictLoadedCount = {}, {}, {}, 0, 0
end

-- Index an English->Localized pair along with trimmed, colon-stripped, color-stripped, and bullet-stripped variants.
local function registerEntry(k, val, srcBucket)
    local function addOne(ek, ev)
        if not ek or ek == "" or not ev or ev == "" then return end
        dictMerged[ek], srcBucket.exact[ek] = ev, ev
        local low = ek:lower()
        if low ~= ek then dictMergedLower[low] = ev end
        if #ev <= 180 and not reverseMap[ev] then reverseMap[ev] = ek end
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
    local noBulletK = (tk or k):match("^\226\128\162%s*(.+)$") or (tk or k):match("^%-%s+(.+)$")
    if noBulletK then addOne(noBulletK, (val:gsub("^%s*\226\128\162%s*", ""):gsub("^%s*%-%s+", ""))) end
end

local function ingestDictionaryFile(baseDir, fileName, blacklist)
    if ID_FILE_MAP[fileName] or fileName == "stats_by_id.json" or fileName == "ggpk_groups.json" or fileName == "affixes.json" then return end
    local srcName = fileName:gsub("%.json$", "")
    local srcBucket = { exact = {}, patterns = {} }
    dictBySource[srcName] = srcBucket
    local doc = readJsonFile(baseDir .. "/" .. fileName)
    local entries = doc and doc.entries
    if type(entries) == "table" then
        for k, v in pairs(entries) do
            local val = extractJsonVal(v)
            if type(k) == "string" and type(val) == "string" and k ~= "" and val ~= "" and not blacklist[k] then
                registerEntry(k, val, srcBucket)
                dictLoadedCount = dictLoadedCount + 1
            end
        end
    end
    collectgarbage("step", 250)
end

-- Load ID-keyed dictionaries, stat-ID templates, multi-line GGPK groups, and supplementary source tables.
local function loadAuxiliaryTables(baseDir, meta)
    local seen, candidates, inLoadOrder = {}, {}, {}
    for _, f in ipairs(meta.load_order or {}) do candidates[#candidates + 1] = f; inLoadOrder[f] = true end
    for _, f in ipairs(meta.source_dicts or {}) do candidates[#candidates + 1] = f end
    for _, f in ipairs({
        "passives_by_id.json", "affixes_by_id.json", "gems_desc_by_id.json",
        "mod_stats_by_id.json", "passive_stats_by_id.json", "gem_names_by_id.json",
        "ascendancy_by_id.json", "stats_by_id.json", "ggpk_groups.json",
        "affixes.json", "anoint.json", "legion.json", "tattoo.json", "title_words.json",
        "pob_manual.json", "ui_tooltips.json", "unique_flavour.json",
        "gem_names.json", "gem_names_nonactive.json", "gem_names_support.json", "stat_wrappers.json"
    }) do candidates[#candidates + 1] = f end

    for _, fileName in ipairs(candidates) do
        if not seen[fileName] then
            seen[fileName] = true
            local doc = readJsonFile(baseDir .. "/" .. fileName)
            local entries = doc and doc.entries
            local idSrc = ID_FILE_MAP[fileName]
            if idSrc and type(entries) == "table" then
                local bucket = {}
                for k, v in pairs(entries) do
                    local val = extractJsonVal(v)
                    if type(k) == "string" and type(val) == "string" and val ~= "" then bucket[k] = val end
                end
                idDicts[idSrc] = bucket
                if type(doc.templates) == "table" then
                    local tmplMap = {}
                    for k, v in pairs(doc.templates) do
                        if type(k) == "string" and type(v) == "string" then tmplMap[k] = normSpace(v) end
                    end
                    idTemplates[idSrc] = tmplMap
                end
            elseif fileName == "stats_by_id.json" and type(entries) == "table" then
                for k, v in pairs(entries) do
                    local statId = k:match("^([^|]+)|")
                    local val = extractJsonVal(v)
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
            elseif fileName == "ggpk_groups.json" and type(doc) == "table" then
                local groups = doc.groups or doc.entries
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
            elseif not inLoadOrder[fileName] and type(entries) == "table" then
                local srcBucket = { exact = {}, patterns = {} }
                dictBySource[fileName:gsub("%.json$", "")] = srcBucket
                for k, v in pairs(entries) do
                    local val = extractJsonVal(v)
                    if type(k) == "string" and type(val) == "string" and k ~= "" and val ~= "" then
                        srcBucket.exact[k] = val
                        local c = compileTemplate(k, val)
                        if c then srcBucket.patterns[#srcBucket.patterns + 1] = c end
                    end
                end
            end
        end
    end
    collectgarbage("collect")
end

local asyncLoadTask = nil

local lookupRaw
local treeWarmupTask = nil
local warmedLocale = nil

local function startPassiveTreeWarmup()
    treeWarmupTask = nil
    warmedLocale = nil
end

local function findTreeNodes()
    if type(main) ~= "table" then return nil end
    local specNodes = main.build and main.build.spec and main.build.spec.tree and main.build.spec.tree.nodes
    if type(specNodes) == "table" and next(specNodes) ~= nil then return specNodes end
    if type(main.tree) == "table" then
        local verTree = main.latestTreeVersion and main.tree[main.latestTreeVersion]
        if type(verTree) == "table" and type(verTree.nodes) == "table" and next(verTree.nodes) ~= nil then return verTree.nodes end
        for _, t in pairs(main.tree) do
            if type(t) == "table" and type(t.nodes) == "table" and next(t.nodes) ~= nil then return t.nodes end
        end
    end
    return nil
end

local function tryInitTreeWarmup()
    if treeWarmupTask or not isEnabled() or warmedLocale == prefs.locale then return end
    local nodes = findTreeNodes()
    if not nodes then return end
    local list = {}
    for _, node in pairs(nodes) do
        if type(node) == "table" then list[#list + 1] = node end
    end
    if #list > 0 then
        treeWarmupTask = { list = list, idx = 1, locale = prefs.locale }
        log("Started passive tree warmup for " .. tostring(#list) .. " nodes...")
    end
end

-- Incrementally pre-warm passive tree node names and stat lines across frames to prevent search stalls.
local function stepPassiveTreeWarmup()
    if not isEnabled() then treeWarmupTask = nil return end
    if not treeWarmupTask then tryInitTreeWarmup() end
    if not treeWarmupTask then return end
    local t = treeWarmupTask
    local limit = math.min(#t.list, t.idx + 39)
    for i = t.idx, limit do
        local node = t.list[i]
        if node.dn then PobToolsTranslateId("passives", node.id, node.dn) end
        if type(node.sd) == "table" then
            for _, line in ipairs(node.sd) do
                if type(line) == "string" and line ~= "" then lookupRaw(line) end
            end
        end
    end
    if limit >= #t.list then
        warmedLocale = t.locale
        treeWarmupTask = nil
        log("Passive tree translation cache warmed up (" .. tostring(#t.list) .. " nodes)")
    else
        t.idx = limit + 1
    end
end

local function prepareLoadContext()
    resetAllTables()
    asyncLoadTask = nil
    if not isEnabled() then return nil end
    local baseDir = DATA_DIR .. "/" .. GAME .. "/" .. prefs.locale
    local meta = readJsonFile(baseDir .. "/meta.json")
    if not meta then log("Dictionary meta.json missing for " .. prefs.locale) return nil end
    local blacklist = {}
    for _, w in ipairs(meta.glossary_blacklist or {}) do blacklist[w] = true end
    local loadOrder = meta.load_order or { "tags.json", "ui.json", "stats.json", "items.json", "gems.json", "passives.json", "uniques.json", "monsters.json" }
    return baseDir, meta, blacklist, loadOrder
end

local function loadDictionaries()
    local baseDir, meta, blacklist, loadOrder = prepareLoadContext()
    if not baseDir then return not isEnabled() end
    for _, fileName in ipairs(loadOrder) do ingestDictionaryFile(baseDir, fileName, blacklist) end
    loadAuxiliaryTables(baseDir, meta)
    log(string.format("Loaded %d entries for %s (%s)", dictLoadedCount, GAME, prefs.locale))
    startPassiveTreeWarmup()
    return dictLoadedCount > 0
end

local function loadDictionariesAsync(onProgress, onDone)
    local baseDir, meta, blacklist, loadOrder = prepareLoadContext()
    if not baseDir then if onDone then onDone() end return end
    asyncLoadTask = { baseDir = baseDir, meta = meta, blacklist = blacklist, loadOrder = loadOrder, idx = 1, onProgress = onProgress, onDone = onDone }
end

local PROTO, HOST, PACK_REPO, DEFAULT_DATA_NUM = "https", "github.com", "Hsiung-Shao/PobTools-zh", 28
local isDownloadingPack = false

-- Download and extract a language pack archive in a background worker subscript with live progress callbacks.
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
        PobToolsDownloadStage()
        local okExec = os.execute(string.format('unzip -oq %q -d %q', zipPath, destDir))
        os.remove(zipPath)
        return (okExec == 0 or okExec == true), "Failed to extract zip"
    ]]
    _G.PobToolsDownloadProgress = function(now, tot)
        if not onProgress then return end
        if tot and tot > 0 then
            local pct = math.min(100, math.floor((now / tot) * 100))
            onProgress(string.format("%d%% (%.1f / %.1f MB)", pct, now / 1048576, tot / 1048576), pct)
        else onProgress(string.format("%.1f MB", now / 1048576), nil) end
    end
    _G.PobToolsDownloadStage = function() if onStage then onStage() end end
    local id = LaunchSubScript(script, "", "ConPrintf,PobToolsDownloadProgress,PobToolsDownloadStage", url, zipPath, destDir, launch.connectionProtocol, launch.proxyURL, launch.noSSL or false)
    if id and type(launch.RegisterSubScript) == "function" then
        launch:RegisterSubScript(id, function(ok, e) _G.PobToolsDownloadProgress, _G.PobToolsDownloadStage = nil, nil if onComplete then onComplete(ok, e) end end)
    elseif onComplete then
        _G.PobToolsDownloadProgress, _G.PobToolsDownloadStage = nil, nil
        onComplete(false, "LaunchSubScript unavailable")
    end
end

-- Resolve release zip URL, skip download if local prefs.data_num >= remote tag,
-- or stream download + extract in a worker subscript followed by frame-sliced dictionary loading.
local function installZipFromUrl(num, targetLocale, silentIfUpToDate, inPlace, resolvedZipUrl)
    local n = tonumber(num) or DEFAULT_DATA_NUM
    local tag = "data-" .. tostring(n)
    local zipName = "PobTools-DataV2-" .. tostring(n) .. ".zip"
    local zipUrl = (type(resolvedZipUrl) == "string" and resolvedZipUrl ~= "")
        and resolvedZipUrl
        or (PROTO .. "://" .. HOST .. "/" .. PACK_REPO .. "/releases/download/" .. tag .. "/" .. zipName)
    local localNum = tonumber(prefs.data_num) or 0
    local packTitle = uiStr(targetLocale, "packTitle")

    if localNum >= n and hasLocaleData(targetLocale) then
        isDownloadingPack = false
        log(string.format("Language pack %s for %s is already up to date", tag, targetLocale))
        if not silentIfUpToDate then
            prefs.locale, prefs.last_active_locale = targetLocale, targetLocale
            savePrefs()
            loadDictionaries()
            local okMsg = "^7" .. string.format(uiStr(targetLocale, "upToDate"), tostring(n)) .. "^7"
            if activeProgressPopup then
                updateNoticePopupMsg(okMsg)
                activeProgressPopup = nil
            else
                showNoticePopup(packTitle, okMsg)
            end
        end
        return
    end

    log(string.format("Downloading pack: %s (%s)", tag, zipUrl))
    if not silentIfUpToDate then
        local dlMsg = "^7" .. string.format(uiStr(targetLocale, "dl"), tostring(n)) .. "^7"
        if inPlace or activeProgressPopup then
            updateNoticePopupMsg(dlMsg)
        else
            showNoticePopup(packTitle, dlMsg .. "\n\n^7" .. uiStr(targetLocale, "wait") .. "^7", true)
        end
    end
    local tmpZip = I18N_DIR .. "/" .. zipName
    downloadAndExtractInBg(zipUrl, tmpZip, I18N_DIR, function(txt, pct)
        if silentIfUpToDate then return end
        updateNoticePopupMsg("^7" .. txt .. "^7")
    end, function()
        if not silentIfUpToDate then updateNoticePopupMsg("^7" .. uiStr(targetLocale, "extract") .. "^7") end
    end, function(ok, dlErr)
        isDownloadingPack = false
        if not ok then
            if not silentIfUpToDate then
                local errText = "^7" .. string.format(uiStr(targetLocale, "failed"), tostring(dlErr or "Unknown error")) .. "^7"
                if activeProgressPopup then
                    updateNoticePopupMsg(errText)
                    activeProgressPopup = nil
                else
                    showNoticePopup(packTitle, errText)
                end
            end
            return
        end
        prefs.data_num, prefs.locale, prefs.last_active_locale = n, targetLocale, targetLocale
        savePrefs()
        loadDictionariesAsync(function(_, idx, total)
            if not silentIfUpToDate then updateNoticePopupMsg("^7" .. string.format(uiStr(targetLocale, "loading"), idx, total) .. "^7") end
        end, function()
            if activeProgressPopup and type(main) == "table" and type(main.ClosePopup) == "function" then pcall(main.ClosePopup, main) end
            activeProgressPopup = nil
        end)
    end)
end

local function downloadAndSwitchLocale(targetLocale, silentIfUpToDate, inPlace)
    local packTitle = uiStr(targetLocale, "packTitle")
    if isDownloadingPack then
        if not silentIfUpToDate then showNoticePopup(packTitle, "^7" .. uiStr(targetLocale, "busy") .. "^7") end
        return
    end
    if type(launch) ~= "table" or type(launch.DownloadPage) ~= "function" then return end
    isDownloadingPack = true
    local apiUrl = PROTO .. "://api." .. HOST .. "/repos/" .. PACK_REPO .. "/releases"
    log("Checking language pack releases API: " .. apiUrl)
    if not silentIfUpToDate then
        local chkMsg = "^7" .. uiStr(targetLocale, "checking") .. "^7"
        if inPlace then updateNoticePopupMsg(chkMsg) else showNoticePopup(packTitle, chkMsg, true) end
    end
    launch:DownloadPage(apiUrl, function(response, errMsg)
        local latestNum, latestUrl = DEFAULT_DATA_NUM, nil
        if not errMsg and type(response) == "table" and type(response.body) == "string" then
            local ok, releases = pcall(dkjson.decode, response.body)
            if ok and type(releases) == "table" then
                local maxFound = 0
                for _, rel in ipairs(releases) do
                    local num = type(rel.tag_name) == "string" and tonumber(rel.tag_name:match("^data%-(%d+)$"))
                    if num and num > maxFound then
                        maxFound = num
                        if type(rel.assets) == "table" then
                            for _, asset in ipairs(rel.assets) do
                                if type(asset.browser_download_url) == "string" and asset.browser_download_url:match("%.zip$") then
                                    latestUrl = asset.browser_download_url
                                    break
                                end
                            end
                        end
                    end
                end
                if maxFound > 0 then latestNum = maxFound end
            end
        elseif errMsg then
            log("Releases API warning (falling back to default tag): " .. tostring(errMsg))
        end
        installZipFromUrl(latestNum, targetLocale, silentIfUpToDate, inPlace, latestUrl)
    end, { header = "User-Agent: PathOfBuilding-Mac" })
end

local function matchPattern(text, list, useBuckets)
    if text:find("[^\1-\127]") or not text:find("[A-Za-z]") then return nil end
    local lowerText = text:lower()
    if not useBuckets then return tryMatchList(text, lowerText, list) end
    local bk = getBucketKey(text)
    local hit = tryMatchList(text, lowerText, patternBuckets[bk])
    if not hit and bk ~= "#" then hit = tryMatchList(text, lowerText, patternBuckets["#"]) end
    return hit
end

local function translateCompositeStatLine(english)
    local mainPart, unsupPart = english:match("^(.-)(%s*%([Nn][Oo][Tt]%s+[Ss][Uu][Pp][Pp][Oo][Rr][Tt][Ee][Dd]%s+[Ii][Nn]%s+[Pp][Oo][Bb]%s+[Yy][Ee][Tt]%))$")
    if mainPart and mainPart ~= "" then
        local trMain = lookupRaw(mainPart)
        if trMain and trMain ~= mainPart then return trMain .. unsupPart end
    end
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
                return perPt and (out .. " " .. perPt:gsub("per point", "每点")) or out
            end
        end
    end
    return nil
end

-- Core English -> Localized translation pipeline (returns nil when untranslated):
--   1. Honor keepEnglishGlobal / keepEnglishScope / drawOverrideMap exclusions
--   2. Check hot lookupCache & negative missCache (bypassed while asyncLoadTask is mid-load)
--   3. Query source-scoped bucket (if PobToolsSetSource is active), then global exact/lowercase/regex/composite
--   4. Fallback: bracketed "[...]" inner text, multiline "\n" segments, and " / " compound rows
lookupRaw = function(english)
    if not isEnabled() or type(english) ~= "string" or english == "" or keepEnglishGlobal[english] or keepEnglishScope[english] then return nil end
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
    local hit = dictMerged[english] or dictMergedLower[english:lower()] or matchPattern(english, patternList, true) or translateCompositeStatLine(english)
    if not hit and #english > 2 and english:sub(1, 1) == "[" and english:sub(-1) == "]" then
        local inner = english:sub(2, -2)
        if not inner:find("[%[%]%|]") and (inner:find("[a-z]") or not inner:find("[A-Za-z]")) and not keepEnglishGlobal[inner] then
            local innerZh = lookupRaw(inner)
            if innerZh and innerZh ~= inner then hit = "[" .. innerZh .. "]" end
        end
    end
    if not hit and english:find("\n", 1, true) then
        local lines, any = {}, false
        for ln in (english .. "\n"):gmatch("([^\n]*)\n") do
            local z = (ln ~= "") and lookupRaw(ln) or nil
            if z then any = true end
            lines[#lines + 1] = z or ln
        end
        if any then hit = table.concat(lines, "\n") end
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
        if hit then
            lookupCache[english] = hit
        elseif english:find("[A-Za-z]") then
            if missCount > 20000 then missCache, missCount = {}, 0 end
            missCache[english] = true
            missCount = missCount + 1
        end
    end
    return hit
end

local function lookupDisplay(text)
    if not isEnabled() or type(text) ~= "string" or text == "" then return nil end
    if not activeSource and not asyncLoadTask then
        local cached = displayCache[text]
        if cached ~= nil then return cached or nil end
    end
    if keepEnglishGlobal[text] or keepEnglishScope[text] then return nil end
    if drawOverrideMap[text] then return drawOverrideMap[text] end
    local stripped, leading = stripColors(text)
    if stripped == "" then return nil end
    local hit = lookupRaw(stripped)
    local res = (hit and hit ~= stripped) and ((leading ~= "" and not hit:find("^", 1, true)) and (leading .. hit) or hit) or nil
    if not activeSource and not asyncLoadTask then displayCache[text] = res or false end
    return res
end

-- Public PobTools-zh contract APIs consumed by poecharm_inject.lua
function PobToolsTranslateId(source, id, en)
    if not isEnabled() then return nil end
    local idStr = id ~= nil and tostring(id) or nil
    local cKey = idStr and (tostring(source) .. ":" .. idStr .. ":" .. tostring(en or "")) or nil
    if cKey and idLookupCache[cKey] ~= nil then return idLookupCache[cKey] or nil end
    if type(source) == "string" and source ~= "" and idStr and idStr ~= "" then
        local hit = idDicts[source] and idDicts[source][idStr]
        if hit and hit ~= "" then
            local tmpls = idTemplates[source]
            if not tmpls or en == nil or (type(en) == "string" and tmpls[idStr] == normSpace(en)) then
                if cKey then idLookupCache[cKey] = hit end
                return hit
            end
        end
    end
    if type(en) == "string" and en ~= "" then
        local prev = activeSource; activeSource = (type(source) == "string" and source ~= "") and source or nil
        local fallback = lookupRaw(en); activeSource = prev
        if cKey and not asyncLoadTask then idLookupCache[cKey] = fallback or false end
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
            for _, item in ipairs(statByIdMap[statId] or {}) do
                if item.exact == stripped then return leading ~= "" and (leading .. item.zh) or item.zh end
                if item.compiled then
                    local res = tryMatchList(stripped, stripped:lower(), { item.compiled })
                    if res and res ~= stripped then return leading ~= "" and (leading .. res) or res end
                end
            end
        end
    end
    local prevCtx = slashContext; if type(ctx) == "string" and ctx ~= "" then slashContext = ctx end
    local zh = lookupRaw(stripped); slashContext = prevCtx
    return (zh and zh ~= stripped) and (leading ~= "" and (leading .. zh) or zh) or nil
end

function PobToolsTranslateStatRow(row, ctx, ids)
    if not isEnabled() or type(row) ~= "string" or row == "" or type(ids) ~= "string" or ids == "" then return nil end
    local body, affixTag = row:match("^(.-)%s*(%([Pp]refix%)|%([Ss]uffix%))$")
    local parts, any = {}, false
    for seg in ((body or row) .. " / "):gmatch("(.-) / ") do
        if seg ~= "" then
            local zh = PobToolsTranslateStat(seg, ctx, ids)
            if not zh or zh == seg then return nil end
            any, parts[#parts + 1] = true, zh
        end
    end
    if not any then return nil end
    local out = table.concat(parts, " / ")
    return affixTag and (out .. " " .. (lookupRaw(affixTag) or affixTag)) or out
end

function PobToolsTranslateLines(lines, ctx)
    if not isEnabled() or type(lines) ~= "table" or #lines < 2 then return nil end
    local out, matched, i, n = {}, false, 1, #lines
    while i <= n do
        local cands = ggpkGroups[type(lines[i]) == "string" and lines[i] or ""]
        local hitGroup = nil
        for _, g in ipairs(cands or {}) do
            local glen = #g.en
            if i + glen - 1 <= n and (not g.ctx or not ctx or g.ctx == ctx) then
                local ok = true
                for j = 1, glen do if lines[i + j - 1] ~= g.en[j] then ok = false break end end
                if ok and (not hitGroup or glen > #hitGroup.en) then hitGroup = g end
            end
        end
        if hitGroup then
            matched = true
            for j = 1, #hitGroup.en do out[i + j - 1] = hitGroup.zh[j] or "" end
            i = i + #hitGroup.en
        else i = i + 1 end
    end
    return matched and out or nil
end

function PobToolsTranslate(en) return lookupRaw(en) end
function PobToolsTranslateDisplay(text) return lookupDisplay(text) end
function PobToolsItemTitle(title) return type(title) == "string" and lookupRaw(title) or nil end
function PobToolsReverse(tr) return type(tr) == "string" and reverseMap[tr] or nil end
function PobToolsGetLocale() return prefs.locale end
function PobToolsGetTranslate() return isEnabled() end
function PobToolsGame() return GAME end
function PobToolsSetSource(name) local p = activeSource; activeSource = (type(name) == "string" and name ~= "") and name or nil; return p end
function PobToolsSetSlashContext(ctx) local p = slashContext; slashContext = (type(ctx) == "string" and ctx ~= "") and ctx or "item"; return p end
function PobToolsKeepEnglish(s) if type(s) == "string" and s ~= "" then keepEnglishGlobal[s] = true end end
function PobToolsSetDrawOverride(map) drawOverrideMap = type(map) == "table" and map or {} end
function PobToolsLogError(feature, msg) log("[" .. tostring(feature) .. "] " .. tostring(msg)) end

function PobToolsSetKeepEnglishScope(list)
    keepEnglishScope = {}
    if type(list) == "table" then for _, s in ipairs(list) do if type(s) == "string" and s ~= "" then keepEnglishScope[s] = true end end end
end

function PobToolsReverseText(text)
    if type(text) ~= "string" or text == "" then return text end
    local out, changed = {}, false
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        local en = reverseMap[stripColors(line)]
        if en then out[#out + 1], changed = en, true else out[#out + 1] = line end
    end
    return changed and table.concat(out, "\n") or text
end

-- Switch active display locale. When `inPlace` is true, progress updates reuse the open selector popup.
function PobToolsSetLocale(loc, inPlace)
    local prev = prefs.locale
    if loc == "en" or loc == "off" then
        prefs.locale = "en"; savePrefs(); loadDictionaries()
        if type(main) == "table" and type(main.ClosePopup) == "function" then pcall(main.ClosePopup, main) end
        activeProgressPopup = nil
        return prev
    end
    if hasLocaleData(loc) then
        local tStart = os.clock()
        prefs.locale, prefs.last_active_locale = loc, loc; savePrefs()
        local initMsg = "^7" .. string.format(uiStr(loc, "loading"), 0, 8) .. "^7"
        if inPlace then updateNoticePopupMsg(initMsg) else showNoticePopup(uiStr(loc, "packTitle"), initMsg, true) end
        loadDictionariesAsync(
            function(_, idx, total) updateNoticePopupMsg("^7" .. string.format(uiStr(loc, "loading"), idx, total) .. "^7") end,
            function()
                if activeProgressPopup and type(main) == "table" and type(main.ClosePopup) == "function" then pcall(main.ClosePopup, main) end
                activeProgressPopup = nil
                log(string.format("Switched to %s in %.1f ms", loc, (os.clock() - tStart) * 1000))
            end
        )
    else
        downloadAndSwitchLocale(loc, false, inPlace)
    end
    return prev
end

local function openLocaleSelectorPopup()
    if type(main) ~= "table" or type(main.OpenPopup) ~= "function" or type(new) ~= "function" then
        local nextIdx = 1
        for i, item in ipairs(LOCALES) do if item.id == prefs.locale then nextIdx = (i % #LOCALES) + 1 break end end
        PobToolsSetLocale(LOCALES[nextIdx].id)
        return
    end
    if type(main.ClosePopup) == "function" then pcall(main.ClosePopup, main) end
    local curLoc = prefs.locale
    local controls = {
        msg = new("LabelControl"):LabelControl(nil, { 0, 26, 0, 16 }, "^7" .. uiStr(curLoc, "select")),
    }
    for i, item in ipairs(LOCALES) do
        local isCur = (item.id == curLoc)
        local btnLabel = isCur and ("^2✓ " .. item.name .. "^7") or item.name
        controls["lang_" .. i] = new("ButtonControl"):ButtonControl(nil, { 0, 24 + i * 32, 220, 24 }, btnLabel, function()
            if item.id == prefs.locale or item.id == "en" then
                main:ClosePopup()
                if item.id ~= prefs.locale then PobToolsSetLocale(item.id) end
                return
            end
            for j = 1, #LOCALES do controls["lang_" .. j].enabled = false end
            activeProgressPopup = type(main.popups) == "table" and main.popups[1] or nil
            PobToolsSetLocale(item.id, true)
        end)
    end
    controls.cancel = new("ButtonControl"):ButtonControl(nil, { 0, 32 + (#LOCALES + 1) * 32, 100, 22 }, uiStr(curLoc, "cancel"), function()
        activeProgressPopup = nil
        main:ClosePopup()
    end)
    main:OpenPopup(280, 72 + (#LOCALES + 1) * 32, uiStr(curLoc, "title"), controls, "cancel")
end

function PobToolsCycleLocale()
    openLocaleSelectorPopup()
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


local pendingImeChars, imeHookInstalled, onCharHooked = {}, false, false

-- Swizzle GLFWContentView's Objective-C method `insertText:replacementRange:` via LuaJIT FFI:
-- GLFW drops non-ASCII characters committed by macOS CJK/Hangul IMEs and passes '?' to OnChar.
-- We intercept the NSString/NSAttributedString UTF-8 bytes here, queue multibyte characters into
-- `pendingImeChars`, and substitute them back inside `launch.OnChar` whenever key == '?'.
local function installMacImeUtf8Bridge()
    if not onCharHooked and type(launch) == "table" and type(launch.OnChar) == "function" then
        local origOnChar = launch.OnChar
        launch.OnChar = function(self, key, ...)
            if key == "?" and #pendingImeChars > 0 then key = table.remove(pendingImeChars, 1) end
            return origOnChar(self, key, ...)
        end
        onCharHooked = true
        log("Hooked launch.OnChar successfully")
    end
    if imeHookInstalled or type(jit) ~= "table" then return end
    local ok, ffi = pcall(require, "ffi")
    if not ok or not ffi or ffi.os ~= "OSX" then return end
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
    log("Installed macOS Cocoa IME UTF-8 bridge")
end

local function stepAsyncLoad()
    if not imeHookInstalled or not onCharHooked then installMacImeUtf8Bridge() end
    if not asyncLoadTask then stepPassiveTreeWarmup() return end
    local t = asyncLoadTask
    if t.idx > #t.loadOrder then
        asyncLoadTask = nil
        if t.meta then loadAuxiliaryTables(t.baseDir, t.meta) end
        log(string.format("Loaded %d entries for %s (%s)", dictLoadedCount, GAME, prefs.locale))
        startPassiveTreeWarmup()
        if t.onDone then t.onDone() end
        return
    end
    local fileName = t.loadOrder[t.idx]
    if t.onProgress then t.onProgress(fileName, t.idx, #t.loadOrder) end
    ingestDictionaryFile(t.baseDir, fileName, t.blacklist)
    t.idx = t.idx + 1
end

-- Intercept SimpleGraphic text measurement and rendering primitives.
-- Fast-path check `text:byte(1) < 128` skips already-localized UTF-8 strings (whose leading byte >= 0x80)
-- with zero table allocations per call, preserving high frame rates in dense passive tree / item views.
do
    local function wrapDrawArg6(fn)
        return type(fn) == "function" and function(a, b, c, d, e, text, ...)
            if isEnabled() and type(text) == "string" and #text > 0 and text:byte(1) < 128 then text = lookupDisplay(text) or text end
            return fn(a, b, c, d, e, text, ...)
        end or fn
    end
    local function wrapDrawArg3(fn)
        return type(fn) == "function" and function(a, b, text, ...)
            if isEnabled() and type(text) == "string" and #text > 0 and text:byte(1) < 128 then text = lookupDisplay(text) or text end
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
            return (isEnabled() and type(raw) == "string" and raw:find("[\128-\255]")) and PobToolsReverseText(raw) or raw
        end
    end
end

local LOCALE_SHORT = {
    ["en"]     = "⊕ EN",
    ["zh-rCN"] = "⊕ 简",
    ["zh-rTW"] = "⊕ 繁",
    ["ko-KR"]  = "⊕ 한",
}

-- Lazily attach a native PoB ButtonControl into main.controls once Main.lua initializes,
-- anchored 116px to the right of the bottom-left `about` button (clear of the version label).
local function ensureNativeLangButton()
    if type(main) ~= "table" or type(main.controls) ~= "table" or type(new) ~= "function" then return end
    if main.controls.i18nLangBtn then return end
    local anchorCtrl = main.controls.about or main.controls.options
    if not anchorCtrl then return end
    local btn = new("ButtonControl"):ButtonControl({ "LEFT", anchorCtrl, "RIGHT" }, { 116, 0, 44, 20 }, function()
        return LOCALE_SHORT[prefs.locale] or LOCALE_SHORT["en"]
    end, function()
        PobToolsCycleLocale()
    end)
    btn.tooltipText = "Language / 语言设置 (F2)"
    main.controls.i18nLangBtn = btn
end

-- Handle localization hotkeys: F2/Ctrl+L (selector), F3 (update check), F4 (CPU/memory/cache diagnostics).
local function handleI18nHotkey(key)
    local mod = type(IsKeyDown) == "function" and (IsKeyDown("CTRL") or (pcall(IsKeyDown, "LMETA") and IsKeyDown("LMETA")) or (pcall(IsKeyDown, "RMETA") and IsKeyDown("RMETA")))
    if key == "F2" or ((key == "l" or key == "L") and mod) then PobToolsCycleLocale(); return true end
    if key == "F4" then
        local cpuStr = "N/A"
        local okFfi, ffi = pcall(require, "ffi")
        if okFfi and ffi then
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
            if ffi.C.getrusage(0, ru) == 0 and ffi.C.gettimeofday(tv, nil) == 0 then
                local cpuNow = tonumber(ru.ru_utime.tv_sec) + tonumber(ru.ru_utime.tv_usec) * 1e-6
                             + tonumber(ru.ru_stime.tv_sec) + tonumber(ru.ru_stime.tv_usec) * 1e-6
                local wallNow = tonumber(tv.tv_sec) + tonumber(tv.tv_usec) * 1e-6
                local rssMB = tonumber(ru.ru_maxrss) / 1048576
                local prev = _G._pobPerfSnap
                if prev and (wallNow - prev.wall) > 0.05 then
                    local pct = ((cpuNow - prev.cpu) / (wallNow - prev.wall)) * 100
                    cpuStr = string.format("%.1f%% (PeakRSS: %.1f MB)", pct, rssMB)
                else
                    cpuStr = string.format("baseline set (PeakRSS: %.1f MB)", rssMB)
                end
                _G._pobPerfSnap = { cpu = cpuNow, wall = wallNow }
            end
        end
        local memMB = collectgarbage("count") / 1024
        local dCnt, lCnt, idCnt = 0, 0, 0
        for _ in pairs(displayCache) do dCnt = dCnt + 1 end
        for _ in pairs(lookupCache) do lCnt = lCnt + 1 end
        for _ in pairs(idLookupCache) do idCnt = idCnt + 1 end
        local t0 = os.clock()
        for _ = 1, 1000 do
            lookupDisplay("^7+50 to maximum Life")
            lookupDisplay("Passive Tree")
        end
        local dtMs = (os.clock() - t0) * 1000
        log(string.format("Perf Stats | CPU: %s | LuaMem: %.2f MB | displayCache: %d | lookupCache: %d | idCache: %d | missCache: %d | 2000 lookups: %.3f ms", cpuStr, memMB, dCnt, lCnt, idCnt, missCount, dtMs))
        return true
    end
    if key == "F3" then
        if isEnabled() then downloadAndSwitchLocale(prefs.locale, false)
        else showNoticePopup(uiStr("en", "packTitle"), "^7" .. uiStr("en", "enMode") .. "^7") end
        return true
    end
    return false
end

collectgarbage("setpause", 125)
collectgarbage("setstepmul", 300)
log(string.format("Init | game=%s locale=%s data_num=%s dir=%s", GAME, prefs.locale, tostring(prefs.data_num), I18N_DIR))
if isEnabled() then loadDictionaries() end

local M = {}

function M.onAfterLaunch()
    if type(launch) ~= "table" then return end
    if type(launch.OnFrame) == "function" then
        local origOnFrame = launch.OnFrame
        launch.OnFrame = function(self, ...)
            stepAsyncLoad()
            ensureNativeLangButton()
            return origOnFrame(self, ...)
        end
    end
    if type(launch.OnKeyDown) == "function" then
        local origOnKeyDown = launch.OnKeyDown
        launch.OnKeyDown = function(self, key, doubleClick, ...)
            if handleI18nHotkey(key) then return end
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
            else log("poecharm_inject.lua not loaded: " .. tostring(err)) end
            if isEnabled() then downloadAndSwitchLocale(prefs.locale, hasLocaleData(prefs.locale)) end
        end
    end
end

return M
