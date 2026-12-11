-- i18n_utils.lua: Cross-platform utility helpers for Path of Building localization.
-- Pure stateless helpers for OS/game detection, directory/JSON I/O, color stripping,
-- numeric template compilation, and cross-platform process resource profiling (F4).
local dkjson = require("dkjson")

local M = {}

local UTF8_BOM    = "\xEF\xBB\xBF"             -- UTF-8 Byte Order Mark

M.OS_NAME  = (type(jit) == "table" and jit.os) or (package.config:sub(1, 1) == "\\" and "Windows" or "Unknown")
M.IS_WIN   = (M.OS_NAME == "Windows")
M.IS_MAC   = (M.OS_NAME == "OSX")
M.IS_LINUX = (M.OS_NAME == "Linux")

-- Detect whether the running bundle targets PoE1 or PoE2 from env vars, platform paths, or manifest.xml.
function M.detectGame()
    local env = os.getenv("POB_GAME")
    if env == "poe1" or env == "poe2" then return env end

    local userDir = os.getenv("POB_USER_DIR")
    if userDir and userDir:find("PoE2", 1, true) then return "poe2" end

    if M.IS_MAC then
        local macUserDir = os.getenv("POB_MAC_USER_DIR")
        if macUserDir and macUserDir:find("PoE2", 1, true) then return "poe2" end
    elseif M.IS_WIN then
        local appData = os.getenv("APPDATA")
        if appData and appData:find("PoE2", 1, true) then return "poe2" end
    elseif M.IS_LINUX then
        local xdg = os.getenv("XDG_DATA_HOME")
        if xdg and xdg:find("PoE2", 1, true) then return "poe2" end
    end

    local f = io.open("manifest.xml", "r")
    if f then
        local ver = f:read("*a"):match('<Version[^>]*number="([^"]+)"')
        f:close()
        if ver and ver:match("^0%.") then return "poe2" end
    end
    return "poe1"
end

-- Resolve platform-appropriate user data directory for PoE1 or PoE2.
function M.resolveUserDir(game)
    local envDir = os.getenv("POB_USER_DIR")
    if envDir and envDir ~= "" then return envDir end

    if M.IS_MAC then
        local macEnv = os.getenv("POB_MAC_USER_DIR")
        if macEnv and macEnv ~= "" then return macEnv end
        local home = os.getenv("HOME")
        if home and home ~= "" then
            local appDir = (game == "poe2") and "PathOfBuildingMacPoE2" or "PathOfBuildingMac"
            return home .. "/Library/Application Support/" .. appDir
        end
    elseif M.IS_WIN then
        local appData = os.getenv("APPDATA")
        if appData and appData ~= "" then
            local appDir = (game == "poe2") and "Path of Building - PoE2" or "Path of Building"
            return appData:gsub("\\", "/") .. "/" .. appDir
        end
    elseif M.IS_LINUX then
        local xdg = os.getenv("XDG_DATA_HOME")
        if not xdg or xdg == "" then
            local home = os.getenv("HOME")
            xdg = (home and home ~= "") and (home .. "/.local/share") or nil
        end
        if xdg then
            local appDir = (game == "poe2") and "Path of Building - PoE2" or "Path of Building"
            return xdg .. "/" .. appDir
        end
    end
    return "."
end

-- Recursively create parent directory segments via raw MakeDir (safe before Common.lua loads).
function M.ensureDir(path)
    if type(MakeDir) ~= "function" or type(path) ~= "string" or path == "" then return end
    path = path:gsub("\\", "/")
    local acc, rest = "", path

    if M.IS_WIN then
        local drive, tail = path:match("^([A-Za-z]:)(.*)$")
        if drive then acc, rest = drive, tail end
    elseif M.IS_MAC or M.IS_LINUX then
        if path:sub(1, 1) == "/" then acc, rest = "/", path:sub(2) end
    end

    for seg in rest:gmatch("([^/]+)") do
        acc = (acc == "" or acc == "/") and (acc .. seg) or (acc .. "/" .. seg)
        MakeDir(acc)
    end
end

-- Check platform-appropriate primary shortcut modifier (Cmd/Ctrl on macOS; Ctrl on Windows/Linux).
function M.isPrimaryModDown()
    if type(IsKeyDown) ~= "function" then return false end
    if M.IS_MAC then
        return (pcall(IsKeyDown, "LMETA") and IsKeyDown("LMETA"))
            or (pcall(IsKeyDown, "RMETA") and IsKeyDown("RMETA"))
            or IsKeyDown("CTRL")
    elseif M.IS_WIN or M.IS_LINUX then
        return IsKeyDown("CTRL")
    end
    return false
end

function M.stripColors(text)
    if type(text) ~= "string" then return "", "" end
    local leading = text:match("^(%^x%x%x%x%x%x%x)") or text:match("^(%^%d)") or ""
    return (text:gsub("%^x%x%x%x%x%x%x", ""):gsub("%^%d", "")), leading
end

function M.normSpace(str)
    return str:match("^%s*(.-)%s*$"):gsub("%s+", " ")
end

-- Partition regex templates by uppercase first ASCII character ('A'-'Z', or '#' for digits/symbols).
function M.getBucketKey(str)
    local b = str:match("^%s*(.-)%s*$"):byte(1)
    if not b then return "#" end
    if b >= 65 and b <= 90 then return string.char(b) end
    if b >= 97 and b <= 122 then return string.char(b - 32) end
    return "#"
end

-- Compile a numeric placeholder template ("{0}" or "#") into a Lua pattern with capture slot mapping.
function M.compileTemplate(enKey, trVal)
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

function M.tryMatchList(text, lowerText, list)
    if not list then return nil end
    for i = 1, #list do
        local item = list[i]
        local caps = { text:match(item.pat) }
        if caps[1] == nil and item.lowerPat then caps = { lowerText:match(item.lowerPat) } end
        if caps[1] ~= nil then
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

function M.extractJsonVal(v)
    return type(v) == "string" and v or (type(v) == "table" and (v.translation or v.zh) or nil)
end

function M.readJsonFile(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local raw = f:read("*a")
    f:close()
    if raw:sub(1, 3) == UTF8_BOM then raw = raw:sub(4) end
    local ok, data = pcall(dkjson.decode, raw)
    return ok and type(data) == "table" and data or nil
end

-- Sample process CPU utilization and peak RSS (all platforms).
-- Windows uses GetProcessTimes + GetProcessMemoryInfo; macOS/Linux use getrusage.
function M.sampleProcessStats()
    if M.IS_WIN then
        return M.sampleWindowsProcessStats()
    end
    return M.samplePosixProcessStats()
end

function M.sampleWindowsProcessStats()
    if not M.IS_WIN then return "N/A" end
    local okFfi, ffi = pcall(require, "ffi")
    if not okFfi or not ffi then return "N/A" end
    if not _G._pobWinPerfCdef then
        _G._pobWinPerfCdef = true
        pcall(ffi.cdef, [[
            typedef void* HANDLE;
            typedef unsigned long DWORD;
            typedef int BOOL;
            typedef struct {
                DWORD dwLowDateTime;
                DWORD dwHighDateTime;
            } FILETIME;
            typedef struct {
                DWORD cb;
                DWORD PageFaultCount;
                size_t PeakWorkingSetSize;
                size_t WorkingSetSize;
                size_t QuotaPeakPagedPoolUsage;
                size_t QuotaPagedPoolUsage;
                size_t QuotaPeakNonPagedPoolUsage;
                size_t QuotaNonPagedPoolUsage;
                size_t PagefileUsage;
                size_t PeakPagefileUsage;
            } PROCESS_MEMORY_COUNTERS;
            HANDLE GetCurrentProcess(void);
            BOOL GetProcessTimes(HANDLE hProcess, FILETIME* creation, FILETIME* exit, FILETIME* kernel, FILETIME* user);
            void GetSystemTimeAsFileTime(FILETIME* time);
        ]])
        -- GetProcessMemoryInfo lives in psapi.dll on older Windows; kernel32 re-exports on newer.
        local okPs, psapi = pcall(ffi.load, "psapi")
        if okPs and psapi then
            pcall(ffi.cdef, [[
                BOOL GetProcessMemoryInfo(HANDLE Process, PROCESS_MEMORY_COUNTERS* ppsmemCounters, DWORD cb);
            ]])
            _G._pobGetProcessMemoryInfo = psapi.GetProcessMemoryInfo
        else
            local k32 = ffi.load("kernel32")
            pcall(ffi.cdef, [[
                BOOL K32GetProcessMemoryInfo(HANDLE Process, PROCESS_MEMORY_COUNTERS* ppsmemCounters, DWORD cb);
            ]])
            _G._pobGetProcessMemoryInfo = k32.K32GetProcessMemoryInfo
        end
        _G._pobKernel32 = ffi.load("kernel32")
    end
    local k32 = _G._pobKernel32
    local getMem = _G._pobGetProcessMemoryInfo
    if not k32 or not getMem then return "N/A" end

    local function filetimeToSec(ft)
        local hi = tonumber(ft.dwHighDateTime)
        local lo = tonumber(ft.dwLowDateTime)
        -- 100ns intervals
        local v = hi * 4294967296.0 + lo
        return v * 1e-7
    end

    local h = k32.GetCurrentProcess()
    local creation, exitT, kernel, user = ffi.new("FILETIME"), ffi.new("FILETIME"), ffi.new("FILETIME"), ffi.new("FILETIME")
    if k32.GetProcessTimes(h, creation, exitT, kernel, user) == 0 then return "N/A" end
    local cpuNow = filetimeToSec(kernel) + filetimeToSec(user)

    local nowFt = ffi.new("FILETIME")
    k32.GetSystemTimeAsFileTime(nowFt)
    local wallNow = filetimeToSec(nowFt)

    local pmc = ffi.new("PROCESS_MEMORY_COUNTERS")
    pmc.cb = ffi.sizeof(pmc)
    local rssMB = 0
    if getMem(h, pmc, pmc.cb) ~= 0 then
        rssMB = tonumber(pmc.WorkingSetSize) / (1024 * 1024)
    end

    local prev = _G._pobPerfSnap
    local res
    if prev and (wallNow - prev.wall) > 0.05 then
        local pct = ((cpuNow - prev.cpu) / (wallNow - prev.wall)) * 100
        res = string.format("%.1f%% (RSS: %.1f MB)", pct, rssMB)
    else
        res = string.format("baseline set (RSS: %.1f MB)", rssMB)
    end
    _G._pobPerfSnap = { cpu = cpuNow, wall = wallNow }
    return res
end

-- Sample process CPU utilization and peak RSS on POSIX platforms (macOS / Linux).
function M.samplePosixProcessStats()
    if not (M.IS_MAC or M.IS_LINUX) then return "N/A" end
    local okFfi, ffi = pcall(require, "ffi")
    if not okFfi or not ffi then return "N/A" end
    if not _G._pobRusageCdef then
        _G._pobRusageCdef = true
        local usecType = M.IS_LINUX and "long" or "int"
        pcall(ffi.cdef, string.format([[
            typedef struct { long tv_sec; %s tv_usec; } pob_timeval;
            typedef struct {
                pob_timeval ru_utime; pob_timeval ru_stime;
                long ru_maxrss; long ru_ixrss; long ru_idrss; long ru_isrss;
                long ru_minflt; long ru_majflt; long ru_nswap; long ru_inblock;
                long ru_oublock; long ru_msgsnd; long ru_msgrcv; long ru_nsignals;
                long ru_nvcsw; long ru_nivcsw;
            } pob_rusage;
            int getrusage(int who, pob_rusage *usage);
            int gettimeofday(pob_timeval *tv, void *tz);
        ]], usecType))
    end
    local ru, tv = ffi.new("pob_rusage"), ffi.new("pob_timeval")
    if ffi.C.getrusage(0, ru) ~= 0 or ffi.C.gettimeofday(tv, nil) ~= 0 then return "N/A" end
    local cpuNow = tonumber(ru.ru_utime.tv_sec) + tonumber(ru.ru_utime.tv_usec) * 1e-6
                 + tonumber(ru.ru_stime.tv_sec) + tonumber(ru.ru_stime.tv_usec) * 1e-6
    local wallNow = tonumber(tv.tv_sec) + tonumber(tv.tv_usec) * 1e-6
    local rssMB = 0
    if M.IS_MAC then
        rssMB = tonumber(ru.ru_maxrss) / 1048576
    elseif M.IS_LINUX then
        rssMB = tonumber(ru.ru_maxrss) / 1024
    end
    local prev = _G._pobPerfSnap
    local res
    if prev and (wallNow - prev.wall) > 0.05 then
        local pct = ((cpuNow - prev.cpu) / (wallNow - prev.wall)) * 100
        res = string.format("%.1f%% (PeakRSS: %.1f MB)", pct, rssMB)
    else
        res = string.format("baseline set (PeakRSS: %.1f MB)", rssMB)
    end
    _G._pobPerfSnap = { cpu = cpuNow, wall = wallNow }
    return res
end

-- Extract a .zip archive into destDir using PoB's bundled cross-platform lzip module.
function M.extractZip(zipPath, destDir)
    local okLzip, lzip = pcall(require, "lzip")
    if not (okLzip and type(lzip) == "table" and type(lzip.open) == "function") then
        return false, "lzip module unavailable"
    end
    local zf = lzip.open(zipPath)
    if not zf then return false, "Failed to open zip archive" end

    local madeDirs = {}
    local function ensureOutDir(dir)
        if madeDirs[dir] then return end
        M.ensureDir(dir)
        madeDirs[dir] = true
    end

    for idx = 1, zf:get_num_entries() do
        local name = zf:get_name(idx)
        if name and not name:find("%.%.") then
            local fullOut = destDir .. "/" .. name
            if name:sub(-1) == "/" then
                ensureOutDir(fullOut:sub(1, -2))
            else
                local parent = fullOut:match("^(.+)/[^/]+$")
                if parent then ensureOutDir(parent) end
                local data = zf:read(idx)
                local outF = data and io.open(fullOut, "wb")
                if outF then outF:write(data); outF:close() end
            end
        end
    end
    zf:close()
    return true
end

function M.writeJsonFile(path, tbl)
    local f = io.open(path, "w")
    if not f then return false end
    f:write(dkjson.encode(tbl, { indent = true }))
    f:close()
    return true
end

return M
