-- i18n/platform/linux.lua: Linux-specific XDG path and POSIX profiling helpers.
local M = {}

function M.resolveUserDir(game)
    local xdg = os.getenv("XDG_DATA_HOME")
    if not xdg or xdg == "" then
        local home = os.getenv("HOME")
        xdg = (home and home ~= "") and (home .. "/.local/share") or nil
    end
    if xdg then
        local appDir = (game == "poe2") and "Path of Building - PoE2" or "Path of Building"
        return xdg .. "/" .. appDir
    end
    return nil
end

function M.sampleProcessStats()
    local okFfi, ffi = pcall(require, "ffi")
    if not okFfi or not ffi then return "N/A" end
    if not _G._pobRusageCdef then
        _G._pobRusageCdef = true
        pcall(ffi.cdef, [[
            typedef struct { long tv_sec; long tv_usec; } pob_timeval;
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
    if ffi.C.getrusage(0, ru) ~= 0 or ffi.C.gettimeofday(tv, nil) ~= 0 then return "N/A" end
    local cpuNow = tonumber(ru.ru_utime.tv_sec) + tonumber(ru.ru_utime.tv_usec) * 1e-6
                 + tonumber(ru.ru_stime.tv_sec) + tonumber(ru.ru_stime.tv_usec) * 1e-6
    local wallNow = tonumber(tv.tv_sec) + tonumber(tv.tv_usec) * 1e-6
    local rssMB = tonumber(ru.ru_maxrss) / 1024
    local prev = _G._pobPerfSnap
    local res = (prev and (wallNow - prev.wall) > 0.05)
        and string.format("%.1f%% (PeakRSS: %.1f MB)", ((cpuNow - prev.cpu) / (wallNow - prev.wall)) * 100, rssMB)
        or string.format("baseline set (PeakRSS: %.1f MB)", rssMB)
    _G._pobPerfSnap = { cpu = cpuNow, wall = wallNow }
    return res
end

return M
