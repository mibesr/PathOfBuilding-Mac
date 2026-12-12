-- i18n/updater.lua: Sequential language pack updater integrated with PoB's bottom-left update button.
local dkjson = require("dkjson")
local utils = require("i18n/i18n_utils")

local PROTO, HOST, PACK_REPO, DEFAULT_DATA_NUM = "https", "github.com", "Hsiung-Shao/PobTools-zh", 28

local M = {}

local ctx = nil
local isDownloadingPack = false
local pendingPackUpdate = nil
local nativeUpdateMode = nil
local i18nStagingActive = false

function M.init(context) ctx = context end

function M.queryLatestRelease(onResult)
    if type(launch) ~= "table" or type(launch.DownloadPage) ~= "function" then
        if onResult then onResult(DEFAULT_DATA_NUM, nil) end
        return
    end
    local apiUrl = PROTO .. "://api." .. HOST .. "/repos/" .. PACK_REPO .. "/releases"
    ctx.log("Checking language pack releases API: " .. apiUrl)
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
            ctx.log("Releases API warning (falling back to default tag): " .. tostring(errMsg))
        end
        local localNum = tonumber(ctx.prefs.data_num) or 0
        if ctx.isEnabled() and (latestNum > localNum or not ctx.hasLocaleData(ctx.prefs.locale)) then
            local prevStaged = (pendingPackUpdate and pendingPackUpdate.num == latestNum) and pendingPackUpdate.stagedZip or nil
            pendingPackUpdate = { num = latestNum, url = latestUrl, date = latestDate, notes = latestNotes, stagedZip = prevStaged }
            ctx.log(string.format("Language pack update available: data-%d (local: data-%d)", latestNum, localNum))
        else
            pendingPackUpdate = nil
        end
        if onResult then onResult(latestNum, latestUrl) end
    end, { header = "User-Agent: PathOfBuilding-" .. tostring(utils.OS_NAME) })
end

local function predownloadStagedPack(pkg, onDone)
    if not pkg or i18nStagingActive or isDownloadingPack then if onDone then onDone(false) end return end
    local zipName = "PobTools-DataV2-" .. tostring(pkg.num) .. ".zip"
    local zipPath = ctx.I18N_DIR .. "/" .. zipName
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
    i18nStagingActive, isDownloadingPack, launch.updateCheckRunning = true, true, true
    launch.updateProgress = string.format(ctx.ui.str(ctx.prefs.locale, "dlShort"), 0)
    _G.PobToolsStageProgress = function(pct) launch.updateProgress = string.format(ctx.ui.str(ctx.prefs.locale, "dlShort"), pct) end
    local id = LaunchSubScript(dlScript, "", "ConPrintf,PobToolsStageProgress", zipUrl, zipPath, launch.connectionProtocol, launch.proxyURL, launch.noSSL or false, userAgent)
    if id and type(launch.RegisterSubScript) == "function" then
        launch:RegisterSubScript(id, function(ok, err)
            _G.PobToolsStageProgress, i18nStagingActive, isDownloadingPack, launch.updateCheckRunning = nil, false, false, false
            if ok then pkg.stagedZip = zipPath; ctx.log("Pre-downloaded language pack: " .. zipPath)
            else ctx.log("Language pack pre-download warning: " .. tostring(err)) end
            if onDone then onDone(ok) end
        end)
    else
        _G.PobToolsStageProgress, i18nStagingActive, isDownloadingPack, launch.updateCheckRunning = nil, false, false, false
        if onDone then onDone(false) end
    end
end

local function applyStagedPack(pkg, onComplete)
    local zipPath = pkg and pkg.stagedZip
    if not zipPath then if onComplete then onComplete(false) end return end
    local utilsModPath = (package.searchpath and package.searchpath("i18n/i18n_utils", package.path)) or "i18n/i18n_utils.lua"

    local extractScript = [[
        local zipPath, destDir, utilsModPath = ...
        local chunk = loadfile(utilsModPath) or loadfile("i18n/i18n_utils.lua")
        if not chunk then return false, "Cannot load i18n_utils.lua" end
        local utilsMod = chunk()
        local okExtract, extractErr = utilsMod.extractZip(zipPath, destDir)
        if okExtract then os.remove(zipPath) end
        return okExtract, extractErr
    ]]

    isDownloadingPack = true
    launch.updateAvailable = nil
    launch.updateCheckRunning = true
    launch.updateProgress = ctx.ui.str(ctx.prefs.locale, "updating")

    local finished = false
    local function finish(ok, err)
        if finished then return end
        finished = true
        isDownloadingPack = false
        launch.updateCheckRunning = false
        pendingPackUpdate = nil
        if ok then
            ctx.prefs.data_num, ctx.prefs.last_active_locale = tonumber(pkg.num) or ctx.prefs.data_num, ctx.prefs.locale
            ctx.savePrefs()
            ctx.log(string.format("Applied staged language pack data-%d successfully", ctx.prefs.data_num))
        else
            ctx.log("Failed to extract staged pack: " .. tostring(err))
        end
        if onComplete then onComplete(ok) end
    end

    local id = LaunchSubScript(extractScript, "NewFileSearch,MakeDir", "ConPrintf", zipPath, ctx.I18N_DIR, utilsModPath)
    if id and type(launch.RegisterSubScript) == "function" then
        launch:RegisterSubScript(id, function(ok, err) finish(ok, err) end)
    else
        finish(false, "LaunchSubScript returned nil")
    end
end

local function downloadAndExtractInBg(url, zipPath, destDir, onProgress, onStage, onComplete)
    local userAgent = "PathOfBuilding-" .. tostring(utils.OS_NAME)
    local utilsModPath = package.searchpath and package.searchpath("i18n/i18n_utils", package.path) or nil
    local script = [[
        local url, zipPath, destDir, proto, proxy, noSSL, userAgent, utilsModPath = ...
        local curl = require("lcurl.safe")
        local easy, f = curl.easy(), io.open(zipPath, "wb")
        if not f then return false, "Open failed" end
        easy:setopt_url(url) easy:setopt(curl.OPT_USERAGENT, userAgent) easy:setopt(curl.OPT_FOLLOWLOCATION, 1) easy:setopt(curl.OPT_NOPROGRESS, 0)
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

local function installZipFromUrl(num, targetLocale, silentIfUpToDate, inPlace, resolvedZipUrl, onComplete)
    local n = tonumber(num) or DEFAULT_DATA_NUM
    local tag = "data-" .. tostring(n)
    local zipName = "PobTools-DataV2-" .. tostring(n) .. ".zip"
    local zipUrl = (type(resolvedZipUrl) == "string" and resolvedZipUrl ~= "")
        and resolvedZipUrl
        or (PROTO .. "://" .. HOST .. "/" .. PACK_REPO .. "/releases/download/" .. tag .. "/" .. zipName)
    local localNum = tonumber(ctx.prefs.data_num) or 0
    local packTitle = ctx.ui.str(targetLocale, "packTitle")

    if localNum >= n and ctx.hasLocaleData(targetLocale) then
        isDownloadingPack = false
        if not silentIfUpToDate then
            ctx.prefs.locale, ctx.prefs.last_active_locale = targetLocale, targetLocale
            ctx.savePrefs()
            ctx.translator.loadSync()
            ctx.ui.closeActiveProgressPopup()
        end
        if onComplete then onComplete(true) end
        return
    end

    ctx.log(string.format("Downloading pack: %s (%s)", tag, zipUrl))
    if not silentIfUpToDate then
        local dlMsg = "^7" .. string.format(ctx.ui.str(targetLocale, "dl"), tostring(n)) .. "^7"
        if inPlace or ctx.ui.hasActiveProgressPopup() then
            ctx.ui.updateNoticePopupMsg(dlMsg)
        else
            ctx.ui.showNoticePopup(packTitle, dlMsg .. "\n\n^7" .. ctx.ui.str(targetLocale, "wait") .. "^7", true)
        end
    end
    local tmpZip = ctx.I18N_DIR .. "/" .. zipName
    downloadAndExtractInBg(zipUrl, tmpZip, ctx.I18N_DIR, function(txt)
        if not silentIfUpToDate then ctx.ui.updateNoticePopupMsg("^7" .. txt .. "^7") end
    end, function()
        if not silentIfUpToDate then ctx.ui.updateNoticePopupMsg("^7" .. ctx.ui.str(targetLocale, "extract") .. "^7") end
    end, function(ok, dlErr)
        isDownloadingPack = false
        if not ok then
            if not silentIfUpToDate then
                local rawErr = string.format(ctx.ui.str(targetLocale, "failed"), tostring(dlErr or "Unknown error"))
                if type(main) == "table" and type(main.WrapString) == "function" then
                    rawErr = table.concat(main:WrapString(rawErr, 16, 310), "\n^7")
                end
                local errText = "^7" .. rawErr .. "^7"
                if ctx.ui.hasActiveProgressPopup() then
                    ctx.ui.updateNoticePopupMsg(errText)
                    ctx.ui.clearActiveProgressPopup()
                else
                    ctx.ui.showNoticePopup(packTitle, errText)
                end
            end
            if onComplete then onComplete(false) end
            return
        end
        pendingPackUpdate = nil
        ctx.prefs.data_num, ctx.prefs.locale, ctx.prefs.last_active_locale = n, targetLocale, targetLocale
        ctx.savePrefs()
        if onComplete then
            ctx.ui.closeActiveProgressPopup()
            onComplete(true)
            return
        end
        ctx.translator.loadAsync(function(_, idx, total)
            if not silentIfUpToDate then ctx.ui.updateNoticePopupMsg("^7" .. string.format(ctx.ui.str(targetLocale, "loading"), idx, total) .. "^7") end
        end, function()
            ctx.ui.closeActiveProgressPopup()
        end)
    end)
end

function M.downloadAndSwitchLocale(targetLocale, silentIfUpToDate, inPlace, onComplete)
    local packTitle = ctx.ui.str(targetLocale, "packTitle")
    if isDownloadingPack then
        if not silentIfUpToDate then ctx.ui.showNoticePopup(packTitle, "^7" .. ctx.ui.str(targetLocale, "busy") .. "^7") end
        return
    end
    if type(launch) ~= "table" or type(launch.DownloadPage) ~= "function" then return end
    isDownloadingPack = true
    if not silentIfUpToDate then
        local chkMsg = "^7" .. ctx.ui.str(targetLocale, "checking") .. "^7"
        if inPlace then ctx.ui.updateNoticePopupMsg(chkMsg) else ctx.ui.showNoticePopup(packTitle, chkMsg, true) end
    end
    M.queryLatestRelease(function(latestNum, latestUrl)
        installZipFromUrl(latestNum, targetLocale, silentIfUpToDate, inPlace, latestUrl, onComplete)
    end)
end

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

function M.syncPipeline()
    if type(launch) ~= "table" then return end
    if launch.updateCheckRunning and not i18nStagingActive then return end
    if launch.updateAvailable == "normal" or launch.updateAvailable == "basic" then
        if not (pendingPackUpdate and pendingPackUpdate.stagedZip and nativeUpdateMode == nil and launch.updateAvailable == "normal") then
            nativeUpdateMode = launch.updateAvailable
        end
    end
    if pendingPackUpdate and ctx.isEnabled() then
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

function M.installHooks()
    if type(launch.CheckForUpdate) == "function" and not launch._i18nCheckHooked then
        launch._i18nCheckHooked = true
        local origCheckForUpdate = launch.CheckForUpdate
        launch.CheckForUpdate = function(s, ...)
            nativeUpdateMode = nil
            if ctx.isEnabled() then M.queryLatestRelease(nil) end
            return origCheckForUpdate(s, ...)
        end
        ctx.log("Hooked launch.CheckForUpdate for sequential i18n pack updates")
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
            if pendingPackUpdate and ctx.isEnabled() and type(m.popups) == "table" and m.popups[1] then
                local cl = m.popups[1].controls and m.popups[1].controls.changeLog
                if cl and type(cl.list) == "table" then appendPackNotesToChangeList(cl.list, pendingPackUpdate) end
            end
        end
        ctx.log("Hooked main.OpenUpdatePopup to merge language pack release notes")
    end
    if type(launch.OnSubError) == "function" and not launch._i18nSubErrHooked then
        launch._i18nSubErrHooked = true
        local origOnSubError = launch.OnSubError
        launch.OnSubError = function(s, id, errMsg, ...)
            local sub = s.subScripts and s.subScripts[id]
            if sub and sub.type == "CUSTOM" then
                ctx.log(string.format("SubScript #%s error: %s", tostring(id), tostring(errMsg)))
                local cb = sub.callback
                s.subScripts[id] = nil
                if cb then cb(false, errMsg) end
                return
            end
            return origOnSubError(s, id, errMsg, ...)
        end
        ctx.log("Hooked launch.OnSubError for worker diagnostics")
    end
    if type(launch.ApplyUpdate) == "function" and not launch._i18nApplyHooked then
        launch._i18nApplyHooked = true
        local origApplyUpdate = launch.ApplyUpdate
        launch.ApplyUpdate = function(s, mode, ...)
            if pendingPackUpdate and pendingPackUpdate.stagedZip and ctx.isEnabled() then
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
                                    and string.format(ctx.ui.str(ctx.prefs.locale, "toastOk"), ctx.prefs.data_num)
                                    or ctx.ui.str(ctx.prefs.locale, "toastErr"))
                            end
                        end
                        if ok then ctx.translator.loadAsync(nil, nil) end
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
        ctx.log("Hooked launch.ApplyUpdate for sequential pack + core updates")
    end
end

return M
