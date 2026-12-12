-- i18n/translator.lua: Dictionary ingestion, zero-recursion single-pass tokenizer, and cache management.
local utils = require("i18n/i18n_utils")

local stripColors, normSpace = utils.stripColors, utils.normSpace
local compileTemplate, getBucketKey, tryMatchList = utils.compileTemplate, utils.getBucketKey, utils.tryMatchList
local extractJsonVal, readJsonFile = utils.extractJsonVal, utils.readJsonFile

local M = {}

local ctx = nil
local dictMerged, dictMergedLower, dictBySource, patternList, patternBuckets, reverseMap = {}, {}, {}, {}, {}, {}
local idDicts, idTemplates, statByIdMap, ggpkGroups, idLookupCache = {}, {}, {}, {}, {}
local lookupCache, displayCache, missCache, lookupCount, displayCount, missCount, dictLoadedCount = {}, {}, {}, 0, 0, 0, 0
local activeSource, slashContext = nil, "item"
local keepEnglishGlobal, keepEnglishScope, drawOverrideMap = {}, {}, {}
local asyncLoadTask = nil
local treeWarmupTask = nil
local warmedLocale = nil

local ID_FILE_MAP = {
    ["passives_by_id.json"] = "passives", ["affixes_by_id.json"] = "affixes",
    ["gems_desc_by_id.json"] = "gems_desc", ["mod_stats_by_id.json"] = "mod_stats",
    ["passive_stats_by_id.json"] = "passive_stats", ["gem_names_by_id.json"] = "gem_names",
    ["ascendancy_by_id.json"] = "ascendancy",
}

function M.init(context) ctx = context end
function M.setSource(name) local p = activeSource; activeSource = (type(name) == "string" and name ~= "") and name or nil; return p end
function M.setSlashContext(c) local p = slashContext; slashContext = (type(c) == "string" and c ~= "") and c or "item"; return p end
function M.keepEnglish(s) if type(s) == "string" and s ~= "" then keepEnglishGlobal[s] = true end end
function M.setDrawOverride(map) drawOverrideMap = type(map) == "table" and map or {} end

function M.setKeepEnglishScope(list)
    keepEnglishScope = {}
    if type(list) == "table" then
        for _, s in ipairs(list) do
            if type(s) == "string" and s ~= "" then keepEnglishScope[s] = true end
        end
    end
end

function M.getCacheStats()
    local dCnt, lCnt, idCnt = 0, 0, 0
    for _ in pairs(displayCache) do dCnt = dCnt + 1 end
    for _ in pairs(lookupCache) do lCnt = lCnt + 1 end
    for _ in pairs(idLookupCache) do idCnt = idCnt + 1 end
    return { displayCount = dCnt, lookupCount = lCnt, idCount = idCnt, missCount = missCount }
end

local function resetAllTables()
    dictMerged, dictMergedLower, dictBySource, patternList, patternBuckets, reverseMap = {}, {}, {}, {}, {}, {}
    idDicts, idTemplates, statByIdMap, ggpkGroups, idLookupCache = {}, {}, {}, {}, {}
    lookupCache, displayCache, missCache, lookupCount, displayCount, missCount, dictLoadedCount = {}, {}, {}, 0, 0, 0, 0
end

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
    -- Load bundled & user-level custom JSON overrides (never overwritten by Data/ pack updates)
    local customBucket = dictBySource["custom"] or { exact = {}, patterns = {} }
    dictBySource["custom"] = customBucket
    local customPaths = {
        "i18n/custom/" .. ctx.prefs.locale .. ".json",
        "i18n/custom/" .. ctx.GAME .. "/" .. ctx.prefs.locale .. ".json",
        ctx.I18N_DIR .. "/custom/" .. ctx.prefs.locale .. ".json",
        ctx.I18N_DIR .. "/custom/" .. ctx.GAME .. "/" .. ctx.prefs.locale .. ".json",
    }
    for _, cPath in ipairs(customPaths) do
        local doc = readJsonFile(cPath)
        local entries = doc and doc.entries
        if type(entries) == "table" then
            for k, v in pairs(entries) do
                local val = extractJsonVal(v)
                if type(k) == "string" and type(val) == "string" and k ~= "" and val ~= "" then
                    registerEntry(k, val, customBucket)
                    dictLoadedCount = dictLoadedCount + 1
                end
            end
        end
    end
    collectgarbage("collect")
end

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
    if treeWarmupTask or not ctx.isEnabled() or warmedLocale == ctx.prefs.locale then return end
    local nodes = findTreeNodes()
    if not nodes then return end
    local list = {}
    for _, node in pairs(nodes) do
        if type(node) == "table" then list[#list + 1] = node end
    end
    if #list > 0 then
        treeWarmupTask = { list = list, idx = 1, locale = ctx.prefs.locale }
        ctx.log("Started passive tree warmup for " .. tostring(#list) .. " nodes...")
    end
end

function M.stepWarmup()
    if not ctx.isEnabled() then treeWarmupTask = nil return end
    if not treeWarmupTask then tryInitTreeWarmup() end
    if not treeWarmupTask then return end
    local t = treeWarmupTask
    local limit = math.min(#t.list, t.idx + 39)
    for i = t.idx, limit do
        local node = t.list[i]
        if node.dn then M.translateId("passives", node.id, node.dn) end
        if type(node.sd) == "table" then
            for _, line in ipairs(node.sd) do
                if type(line) == "string" and line ~= "" then M.lookupRaw(line) end
            end
        end
    end
    if limit >= #t.list then
        warmedLocale = t.locale
        treeWarmupTask = nil
        ctx.log("Passive tree translation cache warmed up (" .. tostring(#t.list) .. " nodes)")
    else
        t.idx = limit + 1
    end
end

local function prepareLoadContext()
    resetAllTables()
    asyncLoadTask = nil
    if not ctx.isEnabled() then return nil end
    local baseDir = ctx.DATA_DIR .. "/" .. ctx.GAME .. "/" .. ctx.prefs.locale
    local meta = readJsonFile(baseDir .. "/meta.json")
    if not meta then ctx.log("Dictionary meta.json missing for " .. ctx.prefs.locale) return nil end
    local blacklist = {}
    for _, w in ipairs(meta.glossary_blacklist or {}) do blacklist[w] = true end
    local loadOrder = meta.load_order or { "tags.json", "ui.json", "stats.json", "items.json", "gems.json", "passives.json", "uniques.json", "monsters.json" }
    return baseDir, meta, blacklist, loadOrder
end

function M.loadSync()
    local baseDir, meta, blacklist, loadOrder = prepareLoadContext()
    if not baseDir then return not ctx.isEnabled() end
    for _, fileName in ipairs(loadOrder) do ingestDictionaryFile(baseDir, fileName, blacklist) end
    loadAuxiliaryTables(baseDir, meta)
    ctx.log(string.format("Loaded %d entries for %s (%s)", dictLoadedCount, ctx.GAME, ctx.prefs.locale))
    startPassiveTreeWarmup()
    return dictLoadedCount > 0
end

function M.loadAsync(onProgress, onDone)
    local baseDir, meta, blacklist, loadOrder = prepareLoadContext()
    if not baseDir then if onDone then onDone() end return end
    asyncLoadTask = { baseDir = baseDir, meta = meta, blacklist = blacklist, loadOrder = loadOrder, idx = 1, onProgress = onProgress, onDone = onDone }
end

function M.stepAsyncLoad()
    if not asyncLoadTask then M.stepWarmup() return end
    local t = asyncLoadTask
    if t.idx > #t.loadOrder then
        asyncLoadTask = nil
        if t.meta then loadAuxiliaryTables(t.baseDir, t.meta) end
        ctx.log(string.format("Loaded %d entries for %s (%s)", dictLoadedCount, ctx.GAME, ctx.prefs.locale))
        startPassiveTreeWarmup()
        if t.onDone then t.onDone() end
        return
    end
    local fileName = t.loadOrder[t.idx]
    if t.onProgress then t.onProgress(fileName, t.idx, #t.loadOrder) end
    ingestDictionaryFile(t.baseDir, fileName, t.blacklist)
    t.idx = t.idx + 1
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

local function translateAtom(str)
    if not str or str == "" then return nil end
    if keepEnglishGlobal[str] or keepEnglishScope[str] then return nil end
    if drawOverrideMap[str] then return drawOverrideMap[str] end

    if activeSource and dictBySource[activeSource] then
        local sb = dictBySource[activeSource]
        if sb.exact[str] then return sb.exact[str] end
        local pHit = matchPattern(str, sb.patterns, false)
        if pHit then return pHit end
    end

    local hit = dictMerged[str] or dictMergedLower[str:lower()] or matchPattern(str, patternList, true)
    if hit then return hit end

    local numPrefix, rest = str:match("^([%+%-]?%d+[%d%.%,%%]*%s+)(.+)$")
    if numPrefix and rest then
        local body, perPt = rest:match("^(.-)%s*(%[.-per point%])$")
        local target = body or rest
        local statName, pctSuffix = target:match("^(.-)%s*(%([%+%-]?%d+[%d%.%,%%]*%))$")
        statName = statName or target
        if statName ~= "" and statName:find("[A-Za-z]") then
            local trStat = dictMerged[statName] or dictMergedLower[statName:lower()] or matchPattern(statName, patternList, true)
            if trStat and trStat ~= statName then
                local out = numPrefix .. trStat .. (pctSuffix and (" " .. pctSuffix) or "")
                return perPt and (out .. " " .. perPt:gsub("per point", "每点")) or out
            end
        end
    end
    return nil
end

local function translateSegment(english)
    local hit = translateAtom(english)
    if hit then return hit end

    local mainPart, unsupPart = english:match("^(.-)(%s*%([Nn][Oo][Tt]%s+[Ss][Uu][Pp][Pp][Oo][Rr][Tt][Ee][Dd]%s+[Ii][Nn]%s+[Pp][Oo][Bb]%s+[Yy][Ee][Tt]%))$")
    if mainPart and mainPart ~= "" then
        local trMain = translateAtom(mainPart)
        if trMain and trMain ~= mainPart then return trMain .. unsupPart end
    end

    local gemName, lvlQual = english:match("^(.-)( %d+/%d+)$")
    if gemName and gemName ~= "" and lvlQual then
        local trGem = translateAtom(gemName)
        if trGem and trGem ~= gemName then return trGem .. lvlQual end
    end

    local hdrPrefix, hdrNum, hdrColon = english:match("^([A-Za-z ]+) #(%d+)(:?)$")
    if hdrPrefix and hdrNum then
        local trHdr = translateAtom(hdrPrefix .. " #%d" .. hdrColon)
            or translateAtom(hdrPrefix .. " #1" .. hdrColon)
            or translateAtom(hdrPrefix)
        if trHdr then
            if trHdr:find("%%d", 1, true) then
                return trHdr:gsub("%%d", hdrNum)
            elseif trHdr:find("#1", 1, true) then
                return trHdr:gsub("#1", "#" .. hdrNum)
            else
                return trHdr .. " #" .. hdrNum .. hdrColon
            end
        end
    end

    if english:sub(-1) == ")" then
        local base, suffix = english:match("^(.-)( %([A-Za-z ]+%))$")
        if base and base ~= "" and suffix then
            local trBase = translateAtom(base)
            if not trBase and base:find(", ", 1, true) then
                local parts, any, idx = {}, false, 1
                for seg in (base .. ", "):gmatch("(.-), ") do
                    local z = translateAtom(seg)
                    if z and z ~= seg then any = true end
                    parts[idx] = z or seg
                    idx = idx + 1
                end
                if any then trBase = table.concat(parts, ", ") end
            end
            local sufTrim = suffix:sub(2)
            local STATUS_FALLBACK = { ["(Active)"] = "(已激活)", ["(Forced Active)"] = "(强制激活)", ["(Disabled)"] = "(已禁用)", ["(FullDPS)"] = "(FullDPS)" }
            local trSuf = translateAtom(suffix) or translateAtom(sufTrim) or STATUS_FALLBACK[sufTrim]
            if trBase or trSuf then
                local finalSuf = trSuf and (trSuf:sub(1, 1) == " " and trSuf or (" " .. trSuf)) or suffix
                return (trBase or base) .. finalSuf
            end
        end
    end

    local qPre, qInner, qPost = english:match("^(.-)'([^']+)'(.*)$")
    if qInner and qInner ~= "" and (qPre ~= "" or qPost ~= "") then
        local trInner = translateAtom(qInner)
        if not trInner and qInner:find(", ", 1, true) then
            local parts, any, idx = {}, false, 1
            for seg in (qInner .. ", "):gmatch("(.-), ") do
                local z = translateAtom(seg)
                if z and z ~= seg then any = true end
                parts[idx] = z or seg
                idx = idx + 1
            end
            if any then trInner = table.concat(parts, ", ") end
        end
        trInner = trInner or qInner
        local tmplKey = qPre .. "'{0}'" .. qPost
        local trTmpl = translateAtom(tmplKey) or translateAtom(qPre .. "'%s'" .. qPost)
        if trTmpl then
            return (trTmpl:gsub("{0}", trInner):gsub("%%s", trInner))
        elseif trInner ~= qInner then
            return qPre .. "'" .. trInner .. "'" .. qPost
        end
    end

    if #english > 2 and english:sub(1, 1) == "[" and english:sub(-1) == "]" then
        local inner = english:sub(2, -2)
        if not inner:find("[%[%]%|]") and (inner:find("[a-z]") or not inner:find("[A-Za-z]")) then
            local innerZh = translateAtom(inner)
            if innerZh and innerZh ~= inner then return "[" .. innerZh .. "]" end
        end
    end

    if english:find("\n", 1, true) then
        local lines, any, idx = {}, false, 1
        for ln in (english .. "\n"):gmatch("([^\n]*)\n") do
            local z = (ln ~= "") and translateAtom(ln) or nil
            if z and z ~= ln then any = true end
            lines[idx] = z or ln
            idx = idx + 1
        end
        if any then return table.concat(lines, "\n") end
    end

    local kPart, vPart = english:match("^([^:%c]+):%s+(.+)$")
    if kPart and #kPart <= 40 then
        local trK = translateAtom(kPart)
        local trV = translateAtom(vPart)
        if trK or trV then
            return (trK or kPart) .. ": " .. (trV or vPart)
        end
    end

    if english:find(" / ", 1, true) then
        local parts, any, idx = {}, false, 1
        for seg in (english .. " / "):gmatch("(.-) / ") do
            local z = translateAtom(seg)
            if z and z ~= seg then any = true end
            parts[idx] = z or seg
            idx = idx + 1
        end
        if any then return table.concat(parts, " / ") end
    end

    if english:find(", ", 1, true) then
        local parts, any, idx = {}, false, 1
        for seg in (english .. ", "):gmatch("(.-), ") do
            local z = translateAtom(seg)
            if z and z ~= seg then any = true end
            parts[idx] = z or seg
            idx = idx + 1
        end
        if any then return table.concat(parts, ", ") end
    end

    return nil
end

function M.lookupRaw(english)
    if not ctx.isEnabled() or type(english) ~= "string" or english == "" or keepEnglishGlobal[english] or keepEnglishScope[english] then return nil end
    if drawOverrideMap[english] then return drawOverrideMap[english] end
    local leadWs, trimmed = english:match("^(%s*)(.-)%s*$")
    if trimmed == "" then return nil end
    if not activeSource and not asyncLoadTask then
        if lookupCache[trimmed] then return lookupCache[trimmed] end
        if missCache[trimmed] then return nil end
    end

    local hit = translateSegment(trimmed)

    if not activeSource and not asyncLoadTask then
        if hit then
            if lookupCount > 15000 then lookupCache, lookupCount = {}, 0 end
            lookupCache[trimmed] = hit; lookupCount = lookupCount + 1
        elseif trimmed:find("[A-Za-z]") then
            if missCount > 20000 then missCache, missCount = {}, 0 end
            missCache[trimmed] = true; missCount = missCount + 1
        end
    end
    return (hit and leadWs ~= "") and (leadWs .. hit) or hit
end

function M.lookupDisplay(text)
    if not ctx.isEnabled() or type(text) ~= "string" or text == "" then return nil end
    if not activeSource and not asyncLoadTask then
        local cached = displayCache[text]
        if cached ~= nil then return cached or nil end
    end
    if keepEnglishGlobal[text] or keepEnglishScope[text] then return nil end
    if drawOverrideMap[text] then return drawOverrideMap[text] end

    local stripped, leading = stripColors(text)
    if stripped == "" then return nil end

    local hit = M.lookupRaw(stripped)
    if not hit and text:find("%^", 2, true) then
        local out, any, idx, i, n = {}, false, 1, 1, #text
        while i <= n do
            local cEnd = text:match("^%^x%x%x%x%x%x%x()", i) or text:match("^%^%d()", i)
            if cEnd and cEnd > i then
                out[idx] = text:sub(i, cEnd - 1)
                idx, i = idx + 1, cEnd
            else
                local nextC = text:find("%^", i + 1, true) or (n + 1)
                local seg = text:sub(i, nextC - 1)
                local z = nil
                if seg ~= "" then
                    local leadWs, trimmed, trailWs = seg:match("^(%s*)(.-)(%s*)$")
                    if trimmed ~= "" then
                        local tz = translateSegment(trimmed)
                        if tz and tz ~= trimmed then z = leadWs .. tz .. trailWs end
                    end
                end
                if z and z ~= seg then any = true end
                out[idx] = z or seg
                idx, i = idx + 1, nextC
            end
        end
        if any then hit = table.concat(out) end
    end

    local res = (hit and hit ~= stripped and hit ~= text)
        and ((leading ~= "" and not hit:find("^", 1, true)) and (leading .. hit) or hit)
        or nil
    if not activeSource and not asyncLoadTask then
        if displayCount > 15000 then displayCache, displayCount = {}, 0 end
        displayCache[text] = res or false; displayCount = displayCount + 1
    end
    return res
end

function M.translateId(source, id, en)
    if not ctx.isEnabled() then return nil end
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
        local fallback = M.lookupRaw(en); activeSource = prev
        if cKey and not asyncLoadTask then idLookupCache[cKey] = fallback or false end
        return fallback
    end
    return nil
end

function M.translateStat(line, c, ids)
    if not ctx.isEnabled() or type(line) ~= "string" or line == "" then return nil end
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
    local prevCtx = slashContext; if type(c) == "string" and c ~= "" then slashContext = c end
    local zh = M.lookupRaw(stripped); slashContext = prevCtx
    return (zh and zh ~= stripped) and (leading ~= "" and (leading .. zh) or zh) or nil
end

function M.translateStatRow(row, c, ids)
    if not ctx.isEnabled() or type(row) ~= "string" or row == "" or type(ids) == "string" or ids == "" then return nil end
    local body, affixTag = row:match("^(.-)%s*(%([Pp]refix%)|%([Ss]uffix%))$")
    local parts, any = {}, false
    for seg in ((body or row) .. " / "):gmatch("(.-) / ") do
        if seg ~= "" then
            local zh = M.translateStat(seg, c, ids)
            if not zh or zh == seg then return nil end
            any, parts[#parts + 1] = true, zh
        end
    end
    if not any then return nil end
    local out = table.concat(parts, " / ")
    return affixTag and (out .. " " .. (M.lookupRaw(affixTag) or affixTag)) or out
end

function M.translateLines(lines, c)
    if not ctx.isEnabled() or type(lines) ~= "table" or #lines < 2 then return nil end
    local out, matched, i, n = {}, false, 1, #lines
    while i <= n do
        local cands = ggpkGroups[type(lines[i]) == "string" and lines[i] or ""]
        local hitGroup = nil
        for _, g in ipairs(cands or {}) do
            local glen = #g.en
            if i + glen - 1 <= n and (not g.ctx or not c or g.ctx == c) then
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

function M.reverse(tr) return type(tr) == "string" and reverseMap[tr] or nil end

function M.reverseText(text)
    if type(text) ~= "string" or text == "" then return text end
    local out, changed = {}, false
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        local en = reverseMap[stripColors(line)]
        if en then out[#out + 1], changed = en, true else out[#out + 1] = line end
    end
    return changed and table.concat(out, "\n") or text
end

return M
