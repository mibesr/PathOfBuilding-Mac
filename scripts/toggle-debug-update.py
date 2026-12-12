#!/usr/bin/env python3
"""Toggle debug_native_update in prefs.json across macOS, Windows, and Linux."""
import json
import os
import pathlib
import platform
import sys

def get_prefs_paths():
    sys_name = platform.system()
    home = pathlib.Path.home()
    if sys_name == "Darwin":
        base = home / "Library/Application Support"
        dirs = ["PathOfBuildingMacPoE2", "PathOfBuildingMac"]
    elif sys_name == "Windows":
        base = pathlib.Path(os.environ.get("APPDATA", home / "AppData/Roaming"))
        dirs = ["Path of Building - PoE2", "Path of Building"]
    else:
        base = pathlib.Path(os.environ.get("XDG_DATA_HOME", home / ".local/share"))
        dirs = ["Path of Building - PoE2", "Path of Building"]
    return [base / d / "pob-i18n/prefs.json" for d in dirs]

def main():
    mode = sys.argv[1].lower() if len(sys.argv) > 1 else "toggle"
    if mode not in ("on", "off", "toggle", "status"):
        print("Usage: python3 scripts/toggle-debug-update.py [on|off|toggle|status]")
        sys.exit(1)

    targets = [p for p in get_prefs_paths() if p.exists()]
    if not targets:
        print("No prefs.json found yet (run Path of Building at least once first).")
        sys.exit(1)

    for p in targets:
        data = json.loads(p.read_text(encoding="utf-8"))
        cur = bool(data.get("debug_native_update", False))
        if mode == "status":
            print(f"[{p.parent.parent.name}] debug_native_update = {cur}")
            continue
        new_val = (not cur) if mode == "toggle" else (mode == "on")
        data["debug_native_update"] = new_val
        p.write_text(json.dumps(data, indent=2, ensure_ascii=False), encoding="utf-8")
        print(f"[{p.parent.parent.name}] debug_native_update: {cur} -> {new_val}")

if __name__ == "__main__":
    main()
