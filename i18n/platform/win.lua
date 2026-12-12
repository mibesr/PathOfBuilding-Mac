-- i18n/platform/win.lua: Windows-specific UTF-16 filesystem, path, and profiling helpers.
local M = {}

local function winUtf8ToWide(str)
    local okFfi, ffi = pcall(require, "ffi")
    if not (okFfi and ffi) then return nil end
    if not _G._pobWinWideCdef then
        _G._pobWinWideCdef = true
        pcall(ffi.cdef, [[
            int MultiByteToWideChar(unsigned int CodePage, unsigned long dwFlags, const char* lpMultiByteStr, int cbMultiByte, wchar_t* lpWideCharStr, int cchWideChar);
            int _wmkdir(const wchar_t* dirname);
            void* _wfopen(const wchar_t* filename, const wchar_t* mode);
            size_t fwrite(const void* ptr, size_t size, size_t count, void* stream);
            int fclose(void* stream);
        ]])
    end
    local k32 = ffi.load("kernel32")
    local wlen = k32.MultiByteToWideChar(65001, 0, str, #str, nil, 0)
    if wlen <= 0 then return nil end
    local wbuf = ffi.new("wchar_t[?]", wlen + 1)
    k32.MultiByteToWideChar(65001, 0, str, #str, wbuf, wlen)
    wbuf[wlen] = 0
    return wbuf, ffi
end

function M.resolveUserDir(game)
    local appData = os.getenv("APPDATA")
    if appData and appData ~= "" then
        local appDir = (game == "poe2") and "Path of Building - PoE2" or "Path of Building"
        return appData:gsub("\\", "/") .. "/" .. appDir
    end
    return nil
end

function M.makeDir(dir)
    local wDir, ffi = winUtf8ToWide(dir:gsub("/", "\\"))
    if wDir then ffi.C._wmkdir(wDir) end
end

function M.writeBinaryFile(path, bytes)
    local wPath, ffi = winUtf8ToWide(path:gsub("/", "\\"))
    local wMode = wPath and winUtf8ToWide("wb")
    if wPath and wMode then
        local fp = ffi.C._wfopen(wPath, wMode)
        if fp ~= nil then
            if #bytes > 0 then ffi.C.fwrite(bytes, 1, #bytes, fp) end
            ffi.C.fclose(fp)
            return true
        end
    end
    local f = io.open(path, "wb")
    if not f then return false end
    f:write(bytes)
    f:close()
    return true
end

function M.sampleProcessStats()
    local okFfi, ffi = pcall(require, "ffi")
    if not okFfi or not ffi then return "N/A" end
    if not _G._pobWinPerfCdef then
        _G._pobWinPerfCdef = true
        pcall(ffi.cdef, [[
            typedef void* HANDLE;
            typedef unsigned long DWORD;
            typedef int BOOL;
            typedef struct { DWORD dwLowDateTime; DWORD dwHighDateTime; } FILETIME;
            typedef struct {
                DWORD cb; DWORD PageFaultCount; size_t PeakWorkingSetSize; size_t WorkingSetSize;
                size_t QuotaPeakPagedPoolUsage; size_t QuotaPagedPoolUsage;
                size_t QuotaPeakNonPagedPoolUsage; size_t QuotaNonPagedPoolUsage;
                size_t PagefileUsage; size_t PeakPagefileUsage;
            } PROCESS_MEMORY_COUNTERS;
            HANDLE GetCurrentProcess(void);
            BOOL GetProcessTimes(HANDLE hProcess, FILETIME* creation, FILETIME* exit, FILETIME* kernel, FILETIME* user);
            void GetSystemTimeAsFileTime(FILETIME* time);
        ]])
        local okPs, psapi = pcall(ffi.load, "psapi")
        if okPs and psapi then
            pcall(ffi.cdef, [[ BOOL GetProcessMemoryInfo(HANDLE Process, PROCESS_MEMORY_COUNTERS* ppsmemCounters, DWORD cb); ]])
            _G._pobGetProcessMemoryInfo = psapi.GetProcessMemoryInfo
        else
            local k32 = ffi.load("kernel32")
            pcall(ffi.cdef, [[ BOOL K32GetProcessMemoryInfo(HANDLE Process, PROCESS_MEMORY_COUNTERS* ppsmemCounters, DWORD cb); ]])
            _G._pobGetProcessMemoryInfo = k32.K32GetProcessMemoryInfo
        end
        _G._pobKernel32 = ffi.load("kernel32")
    end
    local k32, getMem = _G._pobKernel32, _G._pobGetProcessMemoryInfo
    if not k32 or not getMem then return "N/A" end

    local function filetimeToSec(ft)
        return (tonumber(ft.dwHighDateTime) * 4294967296.0 + tonumber(ft.dwLowDateTime)) * 1e-7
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
    local rssMB = (getMem(h, pmc, pmc.cb) ~= 0) and (tonumber(pmc.WorkingSetSize) / 1048576) or 0

    local prev = _G._pobPerfSnap
    local res = (prev and (wallNow - prev.wall) > 0.05)
        and string.format("%.1f%% (RSS: %.1f MB)", ((cpuNow - prev.cpu) / (wallNow - prev.wall)) * 100, rssMB)
        or string.format("baseline set (RSS: %.1f MB)", rssMB)
    _G._pobPerfSnap = { cpu = cpuNow, wall = wallNow }
    return res
end

return M
