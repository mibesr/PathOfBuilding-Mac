/* Linux launcher for PathOfBuilding-i18n.
 *
 * Based on PathOfBuilding-SimpleGraphic linux/launcher.c (PR #98 / cross-platform
 * fork): dlopen libSimpleGraphic.so, set SG_BASE_PATH / LUA_PATH / LUA_CPATH, then
 * RunLuaFileAsWin. Defaults the script to src/entry.lua (i18n bootstrap) when no
 * script argument is given — same contract as windows/launcher.cpp.
 */
#include <dlfcn.h>
#include <libgen.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef int (*RunLuaFileAsWin_t)(int argc, char** argv);

static int file_exists(const char* path)
{
    return path && access(path, R_OK) == 0;
}

/* Prefer i18n entry.lua, then upstream Launch.lua, relative to cwd or exe dir. */
static int resolve_default_script(const char* exeDir, char* out, size_t outSz)
{
    static const char* candidates[] = {
        "src/entry.lua",
        "entry.lua",
        "src/Launch.lua",
        "Launch.lua",
        NULL
    };
    char trial[PATH_MAX];
    for (int i = 0; candidates[i]; ++i) {
        if (file_exists(candidates[i])) {
            if (realpath(candidates[i], out) != NULL)
                return 0;
        }
        snprintf(trial, sizeof(trial), "%s/%s", exeDir, candidates[i]);
        if (file_exists(trial)) {
            if (realpath(trial, out) != NULL)
                return 0;
        }
    }
    return -1;
}

int main(int argc, char** argv)
{
    char exePath[PATH_MAX];
    ssize_t len = readlink("/proc/self/exe", exePath, sizeof(exePath) - 1);
    if (len == -1) {
        perror("readlink /proc/self/exe");
        return 1;
    }
    exePath[len] = '\0';

    char exeDirBuf[PATH_MAX];
    strncpy(exeDirBuf, exePath, sizeof(exeDirBuf) - 1);
    exeDirBuf[sizeof(exeDirBuf) - 1] = '\0';
    char* dir = dirname(exeDirBuf);

    char libPath[PATH_MAX];
    snprintf(libPath, sizeof(libPath), "%s/libSimpleGraphic.so", dir);

    void* lib = dlopen(libPath, RTLD_LAZY | RTLD_GLOBAL);
    if (!lib) {
        fprintf(stderr, "Failed to load %s: %s\n", libPath, dlerror());
        return 1;
    }

    RunLuaFileAsWin_t runLua = (RunLuaFileAsWin_t)dlsym(lib, "RunLuaFileAsWin");
    if (!runLua) {
        fprintf(stderr, "dlsym RunLuaFileAsWin: %s\n", dlerror());
        return 1;
    }

    char scriptAbs[PATH_MAX];
    char* scriptArg = NULL;
    int useHeapArgv = 0;
    char** runArgv = NULL;
    int runArgc = 0;

    if (argc >= 2) {
        if (realpath(argv[1], scriptAbs) == NULL) {
            perror(argv[1]);
            return 1;
        }
        argv[1] = scriptAbs;
        runArgc = argc - 1;
        runArgv = argv + 1;
    } else {
        if (resolve_default_script(dir, scriptAbs, sizeof(scriptAbs)) != 0) {
            fprintf(stderr,
                "Usage: %s [script.lua] [args...]\n"
                "No script given and could not find src/entry.lua (or Launch.lua).\n",
                argv[0]);
            return 1;
        }
        /* Build argv: [scriptAbs, ...] */
        runArgc = 1;
        runArgv = (char**)calloc(1, sizeof(char*));
        if (!runArgv)
            return 1;
        runArgv[0] = scriptAbs;
        useHeapArgv = 1;
    }

    char scriptDirBuf[PATH_MAX];
    strncpy(scriptDirBuf, scriptAbs, sizeof(scriptDirBuf) - 1);
    scriptDirBuf[sizeof(scriptDirBuf) - 1] = '\0';
    char* scriptDir = dirname(scriptDirBuf);

    char pobRoot[PATH_MAX];
    snprintf(pobRoot, sizeof(pobRoot), "%s/..", scriptDir);
    char pobRootAbs[PATH_MAX];
    if (!realpath(pobRoot, pobRootAbs))
        strncpy(pobRootAbs, pobRoot, sizeof(pobRootAbs) - 1);

    if (!getenv("SG_BASE_PATH"))
        setenv("SG_BASE_PATH", dir, 1);

    if (!getenv("LUA_PATH")) {
        char luaPath[PATH_MAX * 4];
        snprintf(luaPath, sizeof(luaPath),
            "%s/runtime/lua/?.lua;%s/runtime/lua/?/init.lua;"
            "%s/?.lua;%s/?/init.lua;;",
            pobRootAbs, pobRootAbs, scriptDir, scriptDir);
        setenv("LUA_PATH", luaPath, 1);
    }

    if (!getenv("LUA_CPATH")) {
        char luaCPath[PATH_MAX * 4];
        snprintf(luaCPath, sizeof(luaCPath), "%s/?.so;;", dir);
        setenv("LUA_CPATH", luaCPath, 1);
    }

    int rc = runLua(runArgc, runArgv);
    if (useHeapArgv)
        free(runArgv);
    return rc;
}
