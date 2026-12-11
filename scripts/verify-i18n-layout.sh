#!/usr/bin/env bash
# Static checks for cross-platform i18n entry decoupling. No macOS build required.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
fail=0
check() { if eval "$1"; then echo "  OK  $2"; else echo "  FAIL $2"; fail=1; fi; }

echo "==> Source layout"
check '[[ -d i18n && -f i18n/i18n.lua && -f i18n/i18n_utils.lua ]]' "root i18n/ present"
check '[[ -f i18n/platform/mac.lua && ! -f i18n/mac_platform.lua ]]' "platform glue is i18n/platform/mac.lua"
check '[[ ! -d macos/i18n ]]' "macos/i18n removed"
check '[[ -f entry.lua ]]' "root entry.lua present"
check 'grep -q "dofile(\"entry.lua\")" macos/mac_entry.lua' "mac_entry hands off to entry.lua"
check '! grep -q "pcall(dofile, \"i18n/i18n.lua\")" macos/mac_entry.lua' "mac_entry no longer loads i18n directly"
check 'grep -q "mibesr/PathOfBuilding-i18n" macos/mac_entry.lua' "update check points at mibesr/PathOfBuilding-i18n"
check '! grep -q stevschmid/PathOfBuilding-Mac macos/mac_entry.lua' "stevschmid update URLs removed"

echo "==> Packaging"
check 'grep -q "CMAKE_CURRENT_SOURCE_DIR}/i18n" CMakeLists.txt' "CMake installs root i18n/"
check 'grep -q "entry.lua" CMakeLists.txt' "CMake installs entry.lua"
check '! grep -q "macos/i18n" CMakeLists.txt' "CMake no longer references macos/i18n"
check 'grep -q "dest_dir=\"i18n\"" tools/build-local.sh' "build-local --sync-i18n targets i18n/"

echo "==> Launchers"
check 'grep -q entry.lua windows/launcher.cpp && grep -q push_back windows/launcher.cpp' "Windows launcher → entry.lua"
check 'grep -q crossEntryCandidate macos/launcher.cpp' "macOS launcher falls back to entry.lua"
check 'grep -q "refresh entry.lua" macos/launcher.cpp' "macOS RelocateRuntime refreshes entry.lua"


echo "==> Win/Linux launchers"
check '[[ -f linux/launcher.c ]]' "linux/launcher.c present"
check 'grep -q entry.lua linux/launcher.c' "Linux launcher defaults toward entry.lua"
check 'grep -q ResolveDefaultScript windows/launcher.cpp || grep -q entry.lua windows/launcher.cpp' "Windows launcher resolves entry.lua"
check 'grep -q sampleProcessStats i18n/i18n_utils.lua' "unified sampleProcessStats"
check 'grep -q sampleWindowsProcessStats i18n/i18n_utils.lua' "Windows F4 process stats helper"

echo "==> Lua syntax (luajit/luac if available)"
if command -v luajit >/dev/null 2>&1; then
  check 'luajit -bl entry.lua >/dev/null' "entry.lua bytecode"
  check 'luajit -bl macos/mac_entry.lua >/dev/null' "mac_entry.lua bytecode"
  check 'luajit -bl i18n/i18n_utils.lua >/dev/null' "i18n_utils.lua bytecode"
elif command -v luac >/dev/null 2>&1; then
  check 'luac -p entry.lua' "entry.lua parse"
  check 'luac -p macos/mac_entry.lua' "mac_entry.lua parse"
else
  echo "  SKIP Lua syntax (no luajit/luac)"
fi

if [[ $fail -ne 0 ]]; then
  echo "FAILED some checks" >&2
  exit 1
fi
echo "All static checks passed."
