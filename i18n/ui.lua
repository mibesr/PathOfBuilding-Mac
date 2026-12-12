-- i18n/ui.lua: Localization UI strings, language selector popup, native button, and hotkeys.
local utils = require("i18n/i18n_utils")

local M = {}

M.LOCALES = {
    { id = "en",     name = "English" },
    { id = "zh-rCN", name = "简体中文" },
    { id = "zh-rTW", name = "繁體中文" },
    { id = "ko-KR",  name = "한국어" },
}

local LOCALE_SHORT = {
    ["en"]     = "⊕ EN",
    ["zh-rCN"] = "⊕ 简",
    ["zh-rTW"] = "⊕ 繁",
    ["ko-KR"]  = "⊕ 한",
}

local UI_STRINGS = {
    ["en"] = {
        title     = "Language / 语言设置",
        packTitle = "Language Pack",
        select    = "Select Display Language (F2)",
        checking  = "Checking for updates...",
        dl        = "Downloading Language Pack (v%s)...",
        wait      = "Please wait...",
        extract   = "Extracting language pack...",
        updating  = "Updating i18n...",
        dlShort   = "i18n %d%%",
        loading   = "Loading (%d/%d)...",
        busy      = "A language pack task is already in progress.",
        failed    = "Download failed: %s",
        toastOk   = "Language Pack Updated\nLoaded data-%d dictionaries.",
        toastErr  = "Language Pack Update Failed\nCheck console log for details.",
        cancel    = "Cancel",
    },
    ["zh-rCN"] = {
        title     = "Language / 语言设置",
        packTitle = "语言包更新",
        select    = "选择显示语言 (F2)",
        checking  = "正在检查语言包更新...",
        dl        = "正在下载语言包 (v%s)...",
        wait      = "请稍候...",
        extract   = "正在解压语言包...",
        updating  = "语言包更新中...",
        dlShort   = "下载语言包 %d%%",
        loading   = "正在加载词典 (%d/%d)...",
        busy      = "语言包正在下载或更新中，请稍候...",
        failed    = "下载失败：%s",
        toastOk   = "语言包已更新\n已加载 data-%d 词典。",
        toastErr  = "语言包更新失败\n请查看控制台日志了解详情。",
        cancel    = "取消",
    },
    ["zh-rTW"] = {
        title     = "Language / 语言设置",
        packTitle = "語言包更新",
        select    = "選擇顯示語言 (F2)",
        checking  = "正在檢查語言包更新...",
        dl        = "正在下載語言包 (v%s)...",
        wait      = "請稍候...",
        extract   = "正在解壓語言包...",
        updating  = "語言包更新中...",
        dlShort   = "下載語言包 %d%%",
        loading   = "正在載入詞典 (%d/%d)...",
        busy      = "語言包正在下載或更新中，請稍候...",
        failed    = "下載失敗：%s",
        toastOk   = "語言包已更新\n已載入 data-%d 詞典。",
        toastErr  = "語言包更新失敗\n請查看控制台日誌了解詳情。",
        cancel    = "取消",
    },
    ["ko-KR"] = {
        title     = "Language / 语言设置",
        packTitle = "언어 팩 업데이트",
        select    = "표시 언어 선택 (F2)",
        checking  = "언어 팩 업데이트 확인 중...",
        dl        = "언어 팩 다운로드 중 (v%s)...",
        wait      = "잠시만 기다려 주세요...",
        extract   = "언어 팩 압축 해제 중...",
        updating  = "언어 팩 업데이트 중...",
        dlShort   = "언어 팩 %d%%",
        loading   = "사전 불러오는 중 (%d/%d)...",
        busy      = "언어 팩 다운로드가 이미 진행 중입니다.",
        failed    = "다운로드 실패: %s",
        toastOk   = "언어 팩 업데이트 완료\ndata-%d 사전을 불러왔습니다.",
        toastErr  = "언어 팩 업데이트 실패\n콘솔 로그에서 자세한 내용을 확인하세요.",
        cancel    = "취소",
    },
}

local ctx = nil
local activeProgressPopup = nil

function M.init(context)
    ctx = context
end

function M.str(locId, key)
    local tbl = UI_STRINGS[locId] or UI_STRINGS["en"]
    return tbl[key] or UI_STRINGS["en"][key] or ""
end

function M.hasActiveProgressPopup()
    return activeProgressPopup ~= nil
end

function M.clearActiveProgressPopup()
    activeProgressPopup = nil
end

function M.closeActiveProgressPopup()
    if activeProgressPopup and type(main) == "table" and type(main.ClosePopup) == "function" then
        pcall(main.ClosePopup, main)
    end
    activeProgressPopup = nil
end

function M.updateNoticePopupMsg(msg)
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

function M.showNoticePopup(title, msg, trackProgress)
    if ctx and ctx.log then ctx.log(title .. ": " .. msg:gsub("\n", " ")) end
    activeProgressPopup = nil
    if type(main) == "table" and type(main.OpenMessagePopup) == "function" then
        if type(main.ClosePopup) == "function" then pcall(main.ClosePopup, main) end
        pcall(main.OpenMessagePopup, main, title, msg)
        if trackProgress and type(main.popups) == "table" then activeProgressPopup = main.popups[1] end
    end
end

function M.openLocaleSelectorPopup(onSelectLocale)
    local prefs = ctx.prefs
    if type(main) ~= "table" or type(main.OpenPopup) ~= "function" or type(new) ~= "function" then
        local nextIdx = 1
        for i, item in ipairs(M.LOCALES) do
            if item.id == prefs.locale then nextIdx = (i % #M.LOCALES) + 1 break end
        end
        onSelectLocale(M.LOCALES[nextIdx].id, false)
        return
    end
    if type(main.ClosePopup) == "function" then pcall(main.ClosePopup, main) end
    local curLoc = prefs.locale
    local controls = {
        msg = new("LabelControl"):LabelControl(nil, { 0, 26, 0, 16 }, "^7" .. M.str(curLoc, "select")),
    }
    for i, item in ipairs(M.LOCALES) do
        local isCur = (item.id == curLoc)
        local btnLabel = isCur and ("^2✓ " .. item.name .. "^7") or item.name
        controls["lang_" .. i] = new("ButtonControl"):ButtonControl(nil, { 0, 24 + i * 32, 220, 24 }, btnLabel, function()
            if item.id == prefs.locale or item.id == "en" then
                main:ClosePopup()
                if item.id ~= prefs.locale then onSelectLocale(item.id, false) end
                return
            end
            for j = 1, #M.LOCALES do controls["lang_" .. j].enabled = false end
            activeProgressPopup = type(main.popups) == "table" and main.popups[1] or nil
            onSelectLocale(item.id, true)
        end)
    end
    controls.cancel = new("ButtonControl"):ButtonControl(nil, { 0, 32 + (#M.LOCALES + 1) * 32, 100, 22 }, M.str(curLoc, "cancel"), function()
        activeProgressPopup = nil
        main:ClosePopup()
    end)
    main:OpenPopup(280, 72 + (#M.LOCALES + 1) * 32, M.str(curLoc, "title"), controls, "cancel")
end

function M.ensureNativeLangButton(onCycle)
    if type(main) ~= "table" or type(main.controls) ~= "table" or type(new) ~= "function" then return end
    if main.controls.i18nLangBtn then return end
    local anchorCtrl = main.controls.about or main.controls.options
    if not anchorCtrl then return end
    local btn = new("ButtonControl"):ButtonControl({ "LEFT", anchorCtrl, "RIGHT" }, { 116, 0, 44, 20 }, function()
        return LOCALE_SHORT[ctx.prefs.locale] or LOCALE_SHORT["en"]
    end, function()
        onCycle()
    end)
    btn.tooltipText = "Language / 语言设置 (F2)"
    main.controls.i18nLangBtn = btn
end

function M.handleHotkey(key, onCycle, translator)
    local mod = utils.isPrimaryModDown()
    if key == "F2" or ((key == "l" or key == "L") and mod) then
        onCycle()
        return true
    end
    if key == "F4" and translator then
        local cpuStr = utils.sampleProcessStats()
        local memMB = collectgarbage("count") / 1024
        local stats = translator.getCacheStats()
        local t0 = os.clock()
        for _ = 1, 1000 do
            translator.lookupDisplay("^7+50 to maximum Life")
            translator.lookupDisplay("Passive Tree")
        end
        local dtMs = (os.clock() - t0) * 1000
        ctx.log(string.format(
            "Perf Stats | CPU: %s | LuaMem: %.2f MB | displayCache: %d | lookupCache: %d | idCache: %d | missCache: %d | 2000 lookups: %.3f ms",
            cpuStr, memMB, stats.displayCount, stats.lookupCount, stats.idCount, stats.missCount, dtMs
        ))
        return true
    end
    return false
end

return M
