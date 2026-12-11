#!/usr/bin/env bash
# One-shot migration: macos/i18n → root i18n/ + ensure entry.lua exists.
# Safe to re-run. Does NOT rewrite already-patched CMake/launcher files.
# Usage (from repo root):  ./scripts/apply-i18n-root-layout.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ -d macos/i18n && ! -d i18n ]]; then
  echo "==> Moving macos/i18n -> i18n/"
  mv macos/i18n i18n
elif [[ -d i18n ]]; then
  echo "==> i18n/ already at repo root"
  if [[ -d macos/i18n ]]; then
    echo "WARN: both macos/i18n and i18n/ exist; leaving macos/i18n in place for manual merge"
  fi
else
  echo "ERROR: neither macos/i18n nor i18n/ found" >&2
  exit 1
fi

if [[ ! -f entry.lua ]]; then
  echo "==> Writing entry.lua"
  cat > entry.lua << 'ENTRY'
-- entry.lua: Cross-platform bootstrap entry for PathOfBuilding-i18n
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
local _i18n_ok, _i18n_bridge = pcall(dofile, "i18n/i18n.lua")
if not _i18n_ok and type(ConPrintf) == "function" then
    ConPrintf("[PoB-i18n] FAILED to load i18n/i18n.lua: %s", tostring(_i18n_bridge))
end
dofile("Launch.lua")
if _i18n_ok and type(_i18n_bridge) == "table" and type(_i18n_bridge.onAfterLaunch) == "function" then
    pcall(_i18n_bridge.onAfterLaunch)
end
ENTRY
else
  echo "==> entry.lua already present"
fi

echo "==> Layout check"
test -f i18n/i18n.lua
test -f entry.lua
test -f macos/mac_entry.lua
echo "OK. Rebuild with your usual tools/build-local.sh / CMake flow."
echo "Note: mac_entry.lua must dofile(\"entry.lua\"); CMake must install root i18n/ + entry.lua."
