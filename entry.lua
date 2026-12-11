-- entry.lua: Cross-platform bootstrap entry for PathOfBuilding-i18n
--
-- Loaded by platform-specific launchers (mac_entry.lua on macOS, windows/launcher
-- on Windows, and future Linux launcher) before upstream Launch.lua. Keeps all
-- non-invasive i18n setup in one place so Win / macOS / Linux share one path.
--
-- Runtime cwd is expected to be the PoB src/ directory (set by SimpleGraphic
-- from the entry script path), so relative dofile("i18n/...") resolves correctly.

-- 1. Pre-bind GetVirtualScreenSize so early startup errors render popups cleanly
--    before Modules/Common.lua loads. Harmless if mac_entry.lua already defined it.
if type(GetVirtualScreenSize) ~= "function" then
    function GetVirtualScreenSize()
        local width, height = GetScreenSize()
        local scale = GetScreenScale and GetScreenScale() or 1.0
        if scale ~= 1.0 then
            width = math.floor(width / scale)
            height = math.floor(height / scale)
        end
        return width, height
    end
end

-- 2. Initialize non-invasive i18n multi-language bridge (zh-rCN / zh-rTW / ko-KR / en)
local _i18n_ok, _i18n_bridge = pcall(dofile, "i18n/i18n.lua")
if not _i18n_ok and type(ConPrintf) == "function" then
    ConPrintf("[PoB-i18n] FAILED to load i18n/i18n.lua: %s", tostring(_i18n_bridge))
end

-- 3. Hand off to upstream Launch.lua
dofile("Launch.lua")

-- 4. Hook post-launch callbacks (OnFrame, OnKeyDown, OnInit, poecharm_inject)
if _i18n_ok and type(_i18n_bridge) == "table" and type(_i18n_bridge.onAfterLaunch) == "function" then
    pcall(_i18n_bridge.onAfterLaunch)
end
