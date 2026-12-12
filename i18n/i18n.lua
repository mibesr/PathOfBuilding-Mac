-- i18n.lua: Non-invasive multi-language localization bridge for Path of Building (cross-platform).
--
-- Architecture & Lifecycle:
--   1. Loaded early by entry.lua (via mac_entry.lua on macOS, or Win/Linux launchers) BEFORE
--      Modules/Common.lua or Main.lua initialize.
--      Do NOT assume PoB globals (StripEscapes, MakeDir, main, new) exist at top-level load time.
--   2. Implements PobTools-zh v2 dictionary contracts (meta.json, *_by_id.json, stats_by_id.json, ggpk_groups.json).
--   3. Provides interactive language selector popup (F2 / Ctrl+L / Cmd+L) + bottom-left status button,
--      unified updates via bottom-left native button, and live CPU/memory/cache profiler (F4).
--   4. Runs pack downloads in a background LaunchSubScript worker, slices dictionary parsing across frames,
--      and incrementally pre-warms passive tree translations to prevent search stalls.
--   5. Platform glue under i18n/platform/ (mac.lua: Cocoa IME UTF-8 bridge; win/linux later).
local dkjson = require("dkjson")
local platform = require("i18n/platform/init")
local utils = require("i18n/i18n_utils")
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
        dl       = "Downloading Language Pack (v%s)...",
        wait     = "Please wait...",
        extract  = "Extracting language pack...",
        updating = "Updating i18n...",
        dlShort  = "i18n %d%%",
        loading  = "Loading (%d/%d)...",
        busy     = "A language pack task is already in progress.",
        failed   = "Download failed: %s",
        toastOk  = "Language Pack Updated\nLoaded data-%d dictionaries.",
        toastErr = "Language Pack Update Failed\nCheck console log for details.",
        cancel   = "Cancel",
    },
    ["zh-rCN"] = {
        title    = "Language / 语言设置",
        packTitle= "语言包更新",
        select   = "选择显示语言 (F2)",
        checking = "正在检查语言包更新...",
        dl       = "正在下载语言包 (v%s)...",
        wait     = "请稍候...",
        extract  = "正在解压语言包...",
        updating = "语言包更新中...",
        dlShort  = "下载语言包 %d%%",
        loading  = "正在加载词典 (%d/%d)...",
        busy     = "语言包正在下载或更新中，请稍候...",
        failed   = "下载失败：%s",
        toastOk  = "语言包已更新\n已加载 data-%d 词典。",
        toastErr = "语言包更新失败\n请查看控制台日志了解详情。",
        cancel   = "取消",
    },
    ["zh-rTW"] = {
        title    = "Language / 语言设置",
        packTitle= "語言包更新",
        select   = "選擇顯示語言 (F2)",
        checking = "正在檢查語言包更新...",
        dl       = "正在下載語言包 (v%s)...",
        wait     = "請稍候...",
        extract  = "正在解壓語言包...",
        updating = "語言包更新中...",
        dlShort  = "下載語言包 %d%%",
        loading  = "正在載入詞典 (%d/%d)...",
        busy     = "語言包正在下載或更新中，請稍候...",
        failed   = "下載失敗：%s",
        toastOk  = "語言包已更新\n已載入 data-%d 詞典。",
        toastErr = "語言包更新失敗\n請查看控制台日誌了解詳情。",
        cancel   = "取消",
    },
    ["ko-KR"] = {
        title    = "Language / 语言设置",
        packTitle= "언어 팩 업데이트",
        select   = "표시 언어 선택 (F2)",
        checking = "언어 팩 업데이트 확인 중...",
        dl       = "언어 팩 다운로드 중 (v%s)...",
        wait     = "잠시만 기다려 주세요...",
        extract  = "언어 팩 압축 해제 중...",
        updating = "언어 팩 업데이트 중...",
        dlShort  = "언어 팩 %d%%",
        loading  = "사전 불러오는 중 (%d/%d)...",
        busy     = "언어 팩 다운로드가 이미 진행 중입니다.",
        failed   = "다운로드 실패: %s",
        toastOk  = "언어 팩 업데이트 완료\ndata-%d 사전을 불러왔습니다.",
        toastErr = "언어 팩 업데이트 실패\n콘솔 로그에서 자세한 내용을 확인하세요.",
        cancel   = "취소",
    },
}

local function uiStr(locId, key)
    local tbl = UI_STRINGS[locId] or UI_STRINGS["en"]
    return tbl[key] or UI_STRINGS["en"][key] or ""
end

local GAME = utils.detectGame()
local USER_DIR = utils.resolveUserDir(GAME)
local I18N_DIR = USER_DIR .. "/pob-i18n"
local DATA_DIR = I18N_DIR .. "/Data"
local PREFS_FILE = I18N_DIR .. "/prefs.json"

utils.ensureDir(I18N_DIR)
utils.ensureDir(DATA_DIR)

local prefs = { locale = os.getenv("POB_LOCALE") or "en", last_active_locale = "zh-rCN", data_num = 0, debug_native_update = false }
do
    local decoded = utils.readJsonFile(PREFS_FILE)
    if decoded then for k, v in pairs(decoded) do prefs[k] = v end end
    if os.getenv("POB_LOCALE") then prefs.locale = os.getenv("POB_LOCALE") end
    if os.getenv("POB_DEBUG_NATIVE_UPDATE") == "1" then prefs.debug_native_update = true end
end

local function isNativeUpdateDebugEnabled()
    return prefs.debug_native_update == true or os.getenv("POB_DEBUG_NATIVE_UPDATE") == "1"
end

local function isEnabled() return prefs.locale ~= "en" and prefs.locale ~= "off" and prefs.locale ~= "" end

local function savePrefs() utils.writeJsonFile(PREFS_FILE, prefs) end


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

local stripColors, normSpace = utils.stripColors, utils.normSpace
local compileTemplate, getBucketKey, tryMatchList = utils.compileTemplate, utils.getBucketKey, utils.tryMatchList
local extractJsonVal, readJsonFile = utils.extractJsonVal, utils.readJsonFile

-- Core translation tables & multi-tier lookup caches (cleared atomically in resetAllTables):
--   dictMerged / dictMergedLower : exact and case-insensitive English -> Localized lookup
--   patternBuckets               : first-character indexed regex templates for numeric stats
--   reverseMap                   : Localized -> English reverse lookup (used on clipboard Paste)
--   lookupCache / displayCache   : hot-path memoization for stripped vs. color-prefixed strings
--   missCache                    : negative cache (capped at 20,000 entries) to skip repeated misses
local dictMerged, dictMergedLower, dictBySource, patternList, patternBuckets, reverseMap = {}, {}, {}, {}, {}, {}
local idDicts, idTemplates, statByIdMap, ggpkGroups, idLookupCache = {}, {}, {}, {}, {}
local lookupCache, displayCache, missCache, lookupCount, displayCount, missCount, dictLoadedCount = {}, {}, {}, 0, 0, 0, 0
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
    lookupCache, displayCache, missCache, lookupCount, displayCount, missCount, dictLoadedCount = {}, {}, {}, 0, 0, 0, 0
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
    if tk ~= k then addOne(tk, val) end
    local nc = tk:match("^(.+):$")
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
        collectgarbage("step", 400)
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
local pendingPackUpdate = nil
local nativeUpdateMode = nil
local i18nStagingActive = false

local function queryLatestPackRelease(onResult)
    if type(launch) ~= "table" or type(launch.DownloadPage) ~= "function" then
        if onResult then onResult(DEFAULT_DATA_NUM, nil) end
        return
    end
    local apiUrl = PROTO .. "://api." .. HOST .. "/repos/" .. PACK_REPO .. "/releases"
    log("Checking language pack releases API: " .. apiUrl)
    launch:DownloadPage(apiUrl, function(response, errMsg)
        local latestNum, latestUrl, latestDate, latestNotes = DEFAULT_DATA_NUM, nil, "", ""
        if not errMsg and type(response) == "table" and type(response.body) == "string" then
            local ok, releases = pcall(dkjson.decode, response.body)
            if ok and type(releases) == "table" then
                local maxFound = 0
                for _, rel in ipairs(releases) do
                    local num = type(rel.tag_name) == "string" and tonumber(rel.tag_name:match("^data%-(%d+)$"))
                    if num and num > maxFound then
                        maxFound = num
                        latestDate = type(rel.published_at) == "string" and rel.published_at:sub(1, 10) or ""
                        latestNotes = type(rel.body) == "string" and rel.body or ""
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
        local localNum = tonumber(prefs.data_num) or 0
        if isEnabled() and (latestNum > localNum or not hasLocaleData(prefs.locale)) then
            local prevStaged = (pendingPackUpdate and pendingPackUpdate.num == latestNum) and pendingPackUpdate.stagedZip or nil
            pendingPackUpdate = { num = latestNum, url = latestUrl, date = latestDate, notes = latestNotes, stagedZip = prevStaged }
            log(string.format("Language pack update available: data-%d (local: data-%d)", latestNum, localNum))
        else
            pendingPackUpdate = nil
        end
        if onResult then onResult(latestNum, latestUrl) end
    end, { header = "User-Agent: PathOfBuilding-" .. tostring(utils.OS_NAME) })
end

local function predownloadStagedPack(pkg, onDone)
    if not pkg or i18nStagingActive or isDownloadingPack then if onDone then onDone(false) end return end
    local zipName = "PobTools-DataV2-" .. tostring(pkg.num) .. ".zip"
    local zipPath = I18N_DIR .. "/" .. zipName
    local fCheck = io.open(zipPath, "rb")
    if fCheck then
        local sz = fCheck:seek("end") or 0
        fCheck:close()
        if sz > 1024 then pkg.stagedZip = zipPath; if onDone then onDone(true) end return end
    end
    local zipUrl = (type(pkg.url) == "string" and pkg.url ~= "") and pkg.url or (PROTO .. "://" .. HOST .. "/" .. PACK_REPO .. "/releases/download/data-" .. tostring(pkg.num) .. "/" .. zipName)
    local userAgent = "PathOfBuilding-" .. tostring(utils.OS_NAME)
    local dlScript = [[
        local url, zipPath, proto, proxy, noSSL, userAgent = ...
        local curl = require("lcurl.safe")
        local easy, f = curl.easy(), io.open(zipPath, "wb")
        if not f then return false, "Open failed" end
        easy:setopt_url(url) easy:setopt(curl.OPT_USERAGENT, userAgent) easy:setopt(curl.OPT_FOLLOWLOCATION, 1) easy:setopt(curl.OPT_NOPROGRESS, 0)
        if proto then easy:setopt(curl.OPT_IPRESOLVE, proto) end
        if proxy then easy:setopt(curl.OPT_PROXY, proxy) end
        if noSSL then easy:setopt(curl.OPT_SSL_VERIFYPEER, 0) easy:setopt(curl.OPT_SSL_VERIFYHOST, 0) end
        local lp = -1
        easy:setopt_progressfunction(function(a, b, c)
            local tot, now = (type(a) == "number" and a or b), (type(a) == "number" and b or c)
            if tot and tot > 0 and now and now > 0 then
                local pct = math.min(100, math.floor((now / tot) * 100))
                if pct ~= lp then lp = pct PobToolsStageProgress(pct) end
            end
            return true
        end)
        easy:setopt_writefunction(function(d) f:write(d) return true end)
        local _, err = easy:perform()
        local code = easy:getinfo(curl.INFO_RESPONSE_CODE)
        easy:close() f:close()
        if err then os.remove(zipPath) return false, err:msg()
        elseif code ~= 200 then os.remove(zipPath) return false, "HTTP " .. tostring(code) end
        return true
    ]]
    i18nStagingActive, isDownloadingPack, launch.updateCheckRunning, launch.updateProgress = true, true, true, "i18n 0%"
    _G.PobToolsStageProgress = function(pct) launch.updateProgress = string.format(uiStr(prefs.locale, "dlShort"), pct) end
    local id = LaunchSubScript(dlScript, "", "ConPrintf,PobToolsStageProgress", zipUrl, zipPath, launch.connectionProtocol, launch.proxyURL, launch.noSSL or false, userAgent)
    if id and type(launch.RegisterSubScript) == "function" then
        launch:RegisterSubScript(id, function(ok, err)
            _G.PobToolsStageProgress, i18nStagingActive, isDownloadingPack, launch.updateCheckRunning = nil, false, false, false
            if ok then pkg.stagedZip = zipPath; log("Pre-downloaded language pack: " .. zipPath)
            else log("Language pack pre-download warning: " .. tostring(err)) end
            if onDone then onDone(ok) end
        end)
    else
        _G.PobToolsStageProgress, i18nStagingActive, isDownloadingPack, launch.updateCheckRunning = nil, false, false, false
        if onDone then onDone(false) end
    end
end

local function applyStagedPack(pkg, onComplete)
    local zipPath = pkg and pkg.stagedZip
    log(string.format("applyStagedPack called: num=%s zip=%s", tostring(pkg and pkg.num), tostring(zipPath)))
    if not zipPath then
        log("applyStagedPack aborted: stagedZip is nil")
        if onComplete then onComplete(false) end
        return
    end
    local utilsModPath = (package.searchpath and package.searchpath("i18n/i18n_utils", package.path)) or "i18n/i18n_utils.lua"
    log("applyStagedPack using utilsModPath=" .. tostring(utilsModPath) .. " destDir=" .. tostring(I18N_DIR))

    local extractScript = [[
        local zipPath, destDir, utilsModPath = ...
        ConPrintf("[PoB-i18n:worker] Start extracting %s -> %s", tostring(zipPath), tostring(destDir))
        local f = io.open(zipPath, "rb")
        if not f then
            ConPrintf("[PoB-i18n:worker] ERROR: cannot open zip file %s", tostring(zipPath))
            return false, "Cannot open staged zip"
        end
        local sz = f:seek("end") or 0
        f:close()
        ConPrintf("[PoB-i18n:worker] Zip file size: %d bytes", sz)

        local chunk, loadErr = loadfile(utilsModPath)
        if not chunk then
            chunk, loadErr = loadfile("i18n/i18n_utils.lua")
        end
        if not chunk then
            ConPrintf("[PoB-i18n:worker] ERROR: loadfile failed: %s", tostring(loadErr))
            return false, "Cannot load i18n_utils.lua: " .. tostring(loadErr)
        end
        local okMod, utilsMod = pcall(chunk)
        if not okMod or type(utilsMod) ~= "table" then
            ConPrintf("[PoB-i18n:worker] ERROR: execute i18n_utils failed: %s", tostring(utilsMod))
            return false, "Init i18n_utils failed: " .. tostring(utilsMod)
        end
        ConPrintf("[PoB-i18n:worker] Calling extractZip...")
        local okCall, okExtract, extractErr = pcall(utilsMod.extractZip, zipPath, destDir)
        if not okCall then
            ConPrintf("[PoB-i18n:worker] ERROR: extractZip threw exception: %s", tostring(okExtract))
            return false, "extractZip exception: " .. tostring(okExtract)
        end
        ConPrintf("[PoB-i18n:worker] extractZip finished: ok=%s err=%s", tostring(okExtract), tostring(extractErr))
        local rmOk, rmErr = os.remove(zipPath)
        ConPrintf("[PoB-i18n:worker] Removed staged zip: ok=%s err=%s", tostring(rmOk), tostring(rmErr))
        return okExtract, extractErr
    ]]

    isDownloadingPack = true
    launch.updateAvailable = nil
    launch.updateCheckRunning = true
    launch.updateProgress = uiStr(prefs.locale, "updating")

    local finished = false
    local function finish(ok, err)
        if finished then return end
        finished = true
        isDownloadingPack = false
        launch.updateCheckRunning = false
        pendingPackUpdate = nil
        if ok then
            prefs.data_num, prefs.last_active_locale = tonumber(pkg.num) or prefs.data_num, prefs.locale
            savePrefs()
            log(string.format("Applied staged language pack data-%d successfully", prefs.data_num))
        else
            log("Failed to extract staged pack: " .. tostring(err))
        end
        if onComplete then onComplete(ok) end
    end

    local id = LaunchSubScript(extractScript, "NewFileSearch,MakeDir", "ConPrintf", zipPath, I18N_DIR, utilsModPath)
    log("applyStagedPack spawned subscript id=" .. tostring(id))
    if id and type(launch.RegisterSubScript) == "function" then
        launch:RegisterSubScript(id, function(ok, err)
            finish(ok, err)
        end)
    else
        finish(false, "LaunchSubScript returned nil")
    end
end

-- Download and extract a language pack archive in a background worker subscript with live progress callbacks.
local function downloadAndExtractInBg(url, zipPath, destDir, onProgress, onStage, onComplete)
    local userAgent = "PathOfBuilding-" .. tostring(utils.OS_NAME)
    local utilsModPath = package.searchpath and package.searchpath("i18n/i18n_utils", package.path) or nil
    local script = [[
        local url, zipPath, destDir, proto, proxy, noSSL, userAgent, utilsModPath = ...
        local curl = require("lcurl.safe")
        local easy, f = curl.easy(), io.open(zipPath, "wb")
        if not f then return false, "Open failed" end
        easy:setopt_url(url)
        easy:setopt(curl.OPT_USERAGENT, userAgent)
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
        local chunk = utilsModPath and loadfile(utilsModPath)
        local utilsMod = chunk and chunk() or require("i18n/i18n_utils")
        local okExtract, extractErr = utilsMod.extractZip(zipPath, destDir)
        os.remove(zipPath)
        return okExtract, extractErr or "Failed to extract zip"
    ]]
    _G.PobToolsDownloadProgress = function(now, tot)
        if not onProgress then return end
        if tot and tot > 0 then
            local pct = math.min(100, math.floor((now / tot) * 100))
            onProgress(string.format("%d%% (%.1f / %.1f MB)", pct, now / 1048576, tot / 1048576), pct)
        else onProgress(string.format("%.1f MB", now / 1048576), nil) end
    end
    _G.PobToolsDownloadStage = function() if onStage then onStage() end end
    local id = LaunchSubScript(script, "", "ConPrintf,MakeDir,PobToolsDownloadProgress,PobToolsDownloadStage", url, zipPath, destDir, launch.connectionProtocol, launch.proxyURL, launch.noSSL or false, userAgent, utilsModPath)
    if id and type(launch.RegisterSubScript) == "function" then
        launch:RegisterSubScript(id, function(ok, e) _G.PobToolsDownloadProgress, _G.PobToolsDownloadStage = nil, nil if onComplete then onComplete(ok, e) end end)
    elseif onComplete then
        _G.PobToolsDownloadProgress, _G.PobToolsDownloadStage = nil, nil
        onComplete(false, "LaunchSubScript unavailable")
    end
end

-- Resolve release zip URL, skip download if local prefs.data_num >= remote tag,
-- or stream download + extract in a worker subscript followed by frame-sliced dictionary loading.
local function installZipFromUrl(num, targetLocale, silentIfUpToDate, inPlace, resolvedZipUrl, onComplete)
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
        if onComplete then onComplete(true) end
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
                local rawErr = string.format(uiStr(targetLocale, "failed"), tostring(dlErr or "Unknown error"))
                if type(main) == "table" and type(main.WrapString) == "function" then
                    rawErr = table.concat(main:WrapString(rawErr, 16, 310), "\n^7")
                end
                local errText = "^7" .. rawErr .. "^7"
                if activeProgressPopup then
                    updateNoticePopupMsg(errText)
                    activeProgressPopup = nil
                else
                    showNoticePopup(packTitle, errText)
                end
            end
            if onComplete then onComplete(false) end
            return
        end
        pendingPackUpdate = nil
        prefs.data_num, prefs.locale, prefs.last_active_locale = n, targetLocale, targetLocale
        savePrefs()
        if onComplete then
            if activeProgressPopup and type(main) == "table" and type(main.ClosePopup) == "function" then pcall(main.ClosePopup, main) end
            activeProgressPopup = nil
            onComplete(true)
            return
        end
        loadDictionariesAsync(function(_, idx, total)
            if not silentIfUpToDate then updateNoticePopupMsg("^7" .. string.format(uiStr(targetLocale, "loading"), idx, total) .. "^7") end
        end, function()
            if activeProgressPopup and type(main) == "table" and type(main.ClosePopup) == "function" then pcall(main.ClosePopup, main) end
            activeProgressPopup = nil
        end)
    end)
end

local function downloadAndSwitchLocale(targetLocale, silentIfUpToDate, inPlace, onComplete)
    local packTitle = uiStr(targetLocale, "packTitle")
    if isDownloadingPack then
        if not silentIfUpToDate then showNoticePopup(packTitle, "^7" .. uiStr(targetLocale, "busy") .. "^7") end
        return
    end
    if type(launch) ~= "table" or type(launch.DownloadPage) ~= "function" then return end
    isDownloadingPack = true
    if not silentIfUpToDate then
        local chkMsg = "^7" .. uiStr(targetLocale, "checking") .. "^7"
        if inPlace then updateNoticePopupMsg(chkMsg) else showNoticePopup(packTitle, chkMsg, true) end
    end
    queryLatestPackRelease(function(latestNum, latestUrl)
        installZipFromUrl(latestNum, targetLocale, silentIfUpToDate, inPlace, latestUrl, onComplete)
    end)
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
    local leadWs, trimmed = english:match("^(%s*)(.-)%s*$")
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
    if not hit then
        local kPart, vPart = english:match("^([^:%c]+):%s+(.+)$")
        if kPart and #kPart <= 40 then
            local trK = lookupRaw(kPart)
            local trV = lookupRaw(vPart)
            if trK or trV then
                hit = (trK or kPart) .. ": " .. (trV or vPart)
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
        if hit then
            if lookupCount > 15000 then lookupCache, lookupCount = {}, 0 end
            lookupCache[english] = hit; lookupCount = lookupCount + 1
        elseif english:find("[A-Za-z]") then
            if missCount > 20000 then missCache, missCount = {}, 0 end
            missCache[english] = true
            missCount = missCount + 1
        end
    end
    return (hit and leadWs ~= "") and (leadWs .. hit) or hit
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
    if not activeSource and not asyncLoadTask then
        if displayCount > 15000 then displayCache, displayCount = {}, 0 end
        displayCache[text] = res or false; displayCount = displayCount + 1
    end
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


local function stepAsyncLoad()
    platform.onFrame(log)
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

-- Handle localization hotkeys: F2/Ctrl+L (selector), F4 (CPU/memory/cache diagnostics).
local function handleI18nHotkey(key)
    local mod = utils.isPrimaryModDown()
    if key == "F2" or ((key == "l" or key == "L") and mod) then PobToolsCycleLocale(); return true end
    if key == "F4" then
        local cpuStr = utils.sampleProcessStats()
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
    return false
end

collectgarbage("setpause", 110)
collectgarbage("setstepmul", 400)
log(string.format("Init | game=%s locale=%s data_num=%s dir=%s", GAME, prefs.locale, tostring(prefs.data_num), I18N_DIR))
if isEnabled() then loadDictionaries() end

local M = {}

local function appendPackNotesToChangeList(changeList, pkg)
    if type(changeList) ~= "table" or not pkg then return end
    if #changeList > 0 then table.insert(changeList, { height = 14 }) end
    local datePart = (pkg.date and pkg.date ~= "") and (" (" .. pkg.date .. ")") or ""
    table.insert(changeList, { height = 20, "^x50E050Language Pack data-" .. tostring(pkg.num) .. datePart .. "^7" })
    local rawNotes = (pkg.notes and pkg.notes ~= "") and pkg.notes or "Updated localization dictionaries."
    for rawLine in (rawNotes .. "\n"):gmatch("([^\r\n]*)\r?\n") do
        local clean = rawLine:gsub("^#+%s*", ""):gsub("%*%*(.-)%*%*", "%1"):gsub("`", "")
        if clean == "" then
            table.insert(changeList, { height = 8 })
        elseif type(main) == "table" and type(main.WrapString) == "function" then
            for _, wrapped in ipairs(main:WrapString(clean, 14, 730)) do
                table.insert(changeList, { height = 14, "^7" .. wrapped })
            end
        else
            table.insert(changeList, { height = 14, "^7" .. clean })
        end
    end
end

local function syncSequentialUpdatePipeline()
    if type(launch) ~= "table" then return end
    if launch.updateCheckRunning and not i18nStagingActive then return end
    if launch.updateAvailable == "normal" or launch.updateAvailable == "basic" then
        if not (pendingPackUpdate and pendingPackUpdate.stagedZip and nativeUpdateMode == nil and launch.updateAvailable == "normal") then
            nativeUpdateMode = launch.updateAvailable
        end
    end
    if pendingPackUpdate and isEnabled() then
        if not pendingPackUpdate.stagedZip then
            if not i18nStagingActive and not isDownloadingPack then
                if launch.updateAvailable == "normal" or launch.updateAvailable == "basic" then launch.updateAvailable = nil end
                predownloadStagedPack(pendingPackUpdate, function(ok)
                    if ok and pendingPackUpdate and pendingPackUpdate.stagedZip then
                        launch.updateAvailable = nativeUpdateMode or "normal"
                    elseif nativeUpdateMode then
                        launch.updateAvailable = nativeUpdateMode
                    end
                end)
            end
        elseif launch.updateAvailable == "none" or launch.updateAvailable == nil then
            launch.updateAvailable = nativeUpdateMode or "normal"
        end
    end
end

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
            stepAsyncLoad()
            ensureNativeLangButton()
            syncSequentialUpdatePipeline()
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
            if type(launch.CheckForUpdate) == "function" and not launch._i18nCheckHooked then
                launch._i18nCheckHooked = true
                local origCheckForUpdate = launch.CheckForUpdate
                launch.CheckForUpdate = function(s, ...)
                    nativeUpdateMode = nil
                    if isEnabled() then queryLatestPackRelease(nil) end
                    return origCheckForUpdate(s, ...)
                end
                log("Hooked launch.CheckForUpdate for sequential i18n pack updates")
            end
            if type(main) == "table" and type(main.SetManifestBranch) == "function" and not main._i18nBranchHooked then
                main._i18nBranchHooked = true
                local origSetBranch = main.SetManifestBranch
                main.SetManifestBranch = function(m, branchName, ...)
                    if launch.versionBranch == branchName then return end
                    return origSetBranch(m, branchName, ...)
                end
            end
            if type(main) == "table" and type(main.OpenUpdatePopup) == "function" and not main._i18nPopupHooked then
                main._i18nPopupHooked = true
                local origOpenUpdatePopup = main.OpenUpdatePopup
                main.OpenUpdatePopup = function(m, ...)
                    origOpenUpdatePopup(m, ...)
                    if pendingPackUpdate and isEnabled() and type(m.popups) == "table" and m.popups[1] then
                        local cl = m.popups[1].controls and m.popups[1].controls.changeLog
                        if cl and type(cl.list) == "table" then appendPackNotesToChangeList(cl.list, pendingPackUpdate) end
                    end
                end
                log("Hooked main.OpenUpdatePopup to merge language pack release notes")
            end
            if type(launch.OnSubError) == "function" and not launch._i18nSubErrHooked then
                launch._i18nSubErrHooked = true
                local origOnSubError = launch.OnSubError
                launch.OnSubError = function(s, id, errMsg, ...)
                    local sub = s.subScripts and s.subScripts[id]
                    if sub and sub.type == "CUSTOM" then
                        log(string.format("SubScript #%s error: %s", tostring(id), tostring(errMsg)))
                        local cb = sub.callback
                        s.subScripts[id] = nil
                        if cb then cb(false, errMsg) end
                        return
                    end
                    return origOnSubError(s, id, errMsg, ...)
                end
                log("Hooked launch.OnSubError for worker diagnostics")
            end
            if type(launch.ApplyUpdate) == "function" and not launch._i18nApplyHooked then
                launch._i18nApplyHooked = true
                local origApplyUpdate = launch.ApplyUpdate
                launch.ApplyUpdate = function(s, mode, ...)
                    if pendingPackUpdate and pendingPackUpdate.stagedZip and isEnabled() then
                        local pkg, coreMode, args = pendingPackUpdate, nativeUpdateMode, { ... }
                        nativeUpdateMode = nil
                        applyStagedPack(pkg, function(ok)
                            if coreMode then
                                origApplyUpdate(s, coreMode, unpack(args))
                            else
                                s.updateAvailable = nil
                                if type(main) == "table" then
                                    main.updateAvailableShown = nil
                                    if type(main.toastMessages) == "table" then
                                        table.insert(main.toastMessages, ok
                                            and string.format(uiStr(prefs.locale, "toastOk"), prefs.data_num)
                                            or uiStr(prefs.locale, "toastErr"))
                                    end
                                end
                                if ok then loadDictionariesAsync(nil, nil) end
                            end
                        end)
                        return
                    end
                    local coreMode = nativeUpdateMode or mode
                    nativeUpdateMode = nil
                    if coreMode == "basic" and type(GetRuntimePath) == "function" then
                        local fUpd = io.open(GetRuntimePath() .. "/Update.exe", "rb")
                        if fUpd then fUpd:close() else coreMode = "normal" end
                    end
                    return origApplyUpdate(s, coreMode, ...)
                end
                log("Hooked launch.ApplyUpdate for sequential pack + core updates")
            end
            local chunk, err = loadfile("i18n/poecharm_inject.lua")
            if chunk then
                local ok, runErr = pcall(chunk)
                if not ok then log("poecharm_inject.lua runtime error: " .. tostring(runErr)) end
            else log("poecharm_inject.lua not loaded: " .. tostring(err)) end
            if isEnabled() then
                if hasLocaleData(prefs.locale) then queryLatestPackRelease(nil)
                else downloadAndSwitchLocale(prefs.locale, false) end
            end
        end
    end
end

return M
