#!/usr/bin/env python3
"""Cross-platform helper to toggle debug_native_update and simulate language pack updates."""
import argparse
import json
import os
import pathlib
import platform
import sys

def get_prefs_paths(game: str = "all"):
    sys_name = platform.system()
    home = pathlib.Path.home()
    if sys_name == "Darwin":
        base = home / "Library/Application Support"
        mapping = {"poe2": "PathOfBuildingMacPoE2", "poe1": "PathOfBuildingMac"}
    elif sys_name == "Windows":
        base = pathlib.Path(os.environ.get("APPDATA", home / "AppData/Roaming"))
        mapping = {"poe2": "Path of Building - PoE2", "poe1": "Path of Building"}
    else:
        base = pathlib.Path(os.environ.get("XDG_DATA_HOME", home / ".local/share"))
        mapping = {"poe2": "Path of Building - PoE2", "poe1": "Path of Building"}

    keys = ["poe1", "poe2"] if game == "all" else [game]
    return [base / mapping[k] / "pob-i18n/prefs.json" for k in keys]

def main():
    parser = argparse.ArgumentParser(
        description="Toggle native UpdateCheck debug mode or simulate language pack updates across macOS/Windows/Linux."
    )
    parser.add_argument(
        "action",
        nargs="?",
        default="toggle",
        choices=["on", "off", "toggle", "status", "test-pack"],
        help="Action: on | off | toggle | status | test-pack (default: toggle)",
    )
    parser.add_argument("--game", choices=["poe1", "poe2", "all"], default="all", help="Target game profile (default: all)")
    parser.add_argument("--data-num", type=int, default=28, help="Set data_num for test-pack simulation (default: 28)")
    parser.add_argument("--locale", default="zh-rCN", help="Set locale for test-pack simulation (default: zh-rCN)")
    parser.add_argument("--clean-data", action="store_true", help="Remove cached Data/ directory to simulate first-time install")
    args = parser.parse_args()

    targets = [p for p in get_prefs_paths(args.game) if p.exists()]
    if not targets:
        print("No prefs.json found yet (run Path of Building at least once first).")
        sys.exit(1)

    for p in targets:
        data = json.loads(p.read_text(encoding="utf-8"))
        app_name = p.parent.parent.name

        if args.action == "status":
            print(
                f"[{app_name}] debug_native_update={bool(data.get('debug_native_update', False))} | "
                f"locale={data.get('locale')} | data_num={data.get('data_num')}"
            )
            continue

        if args.action == "test-pack":
            import shutil
            old_num, old_loc = data.get("data_num"), data.get("locale")
            if args.clean_data:
                data_dir = p.parent / "Data"
                if data_dir.exists(): shutil.rmtree(data_dir)
                data["data_num"] = 0
            else:
                data["data_num"] = args.data_num
            data["locale"] = args.locale
            p.write_text(json.dumps(data, indent=2, ensure_ascii=False), encoding="utf-8")
            print(
                f"[{app_name}] Prepared pack update test: "
                f"data_num {old_num} -> {args.data_num}, locale {old_loc} -> {args.locale}"
            )
            continue

        cur = bool(data.get("debug_native_update", False))
        new_val = (not cur) if args.action == "toggle" else (args.action == "on")
        data["debug_native_update"] = new_val
        p.write_text(json.dumps(data, indent=2, ensure_ascii=False), encoding="utf-8")
        print(f"[{app_name}] debug_native_update: {cur} -> {new_val}")

if __name__ == "__main__":
    main()
