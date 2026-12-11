#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shellapi.h>
#include <vector>
#include <string>

typedef int (*RunLuaFileAsWinFn)(int argc, char** argv);

static std::string WideToUtf8(const wchar_t* wstr) {
    if (!wstr || !*wstr) return std::string();
    int len = WideCharToMultiByte(CP_UTF8, 0, wstr, -1, nullptr, 0, nullptr, nullptr);
    if (len <= 0) return std::string();
    std::string out(len - 1, '\0');
    WideCharToMultiByte(CP_UTF8, 0, wstr, -1, &out[0], len, nullptr, nullptr);
    return out;
}

static bool FileExistsA(const std::string& path) {
    DWORD attrs = GetFileAttributesA(path.c_str());
    return attrs != INVALID_FILE_ATTRIBUTES && !(attrs & FILE_ATTRIBUTE_DIRECTORY);
}

/* Prefer i18n entry.lua next to the install layout (exeDir/src/entry.lua). */
static std::string ResolveDefaultScript(const std::string& exeDir) {
    const char* names[] = {
        "src\\entry.lua",
        "src/entry.lua",
        "entry.lua",
        "src\\Launch.lua",
        "src/Launch.lua",
        "Launch.lua",
        nullptr
    };
    for (int i = 0; names[i]; ++i) {
        std::string rel = names[i];
        if (FileExistsA(rel))
            return rel;
        std::string abs = exeDir + "\\" + rel;
        if (FileExistsA(abs))
            return abs;
    }
    return "src\\entry.lua";
}

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
    wchar_t exePath[MAX_PATH] = {0};
    GetModuleFileNameW(nullptr, exePath, MAX_PATH);
    std::wstring dir(exePath);
    size_t slash = dir.find_last_of(L"\\/");
    if (slash != std::wstring::npos) {
        dir.resize(slash);
        SetCurrentDirectoryW(dir.c_str());
    }
    std::string exeDirUtf8 = WideToUtf8(dir.c_str());

    HMODULE sg = LoadLibraryW(L"SimpleGraphic.dll");
    if (!sg) {
        MessageBoxW(nullptr, L"Failed to load SimpleGraphic.dll", L"Path of Building", MB_ICONERROR | MB_OK);
        return 1;
    }

    auto runFn = reinterpret_cast<RunLuaFileAsWinFn>(GetProcAddress(sg, "RunLuaFileAsWin"));
    if (!runFn) {
        MessageBoxW(nullptr, L"RunLuaFileAsWin not found in SimpleGraphic.dll", L"Path of Building", MB_ICONERROR | MB_OK);
        FreeLibrary(sg);
        return 1;
    }

    // SimpleGraphic expects argv[0] to be the path to the root Lua script.
    // Prefer src\entry.lua (cross-platform i18n bootstrap).
    std::vector<std::string> utf8Args;
    utf8Args.push_back(ResolveDefaultScript(exeDirUtf8));

    int wargc = 0;
    LPWSTR* wargv = CommandLineToArgvW(GetCommandLineW(), &wargc);
    if (wargv) {
        for (int i = 1; i < wargc; ++i) {
            utf8Args.push_back(WideToUtf8(wargv[i]));
        }
        LocalFree(wargv);
    }

    std::vector<char*> argv;
    argv.reserve(utf8Args.size());
    for (auto& s : utf8Args) {
        argv.push_back(&s[0]);
    }

    int rc = runFn(static_cast<int>(argv.size()), argv.data());
    FreeLibrary(sg);
    return rc;
}
