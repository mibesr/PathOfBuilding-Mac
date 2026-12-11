#!/usr/bin/env python3
"""Cross-platform bundle pruning & asset deduplication for Path of Building."""
import argparse
import hashlib
import os
import pathlib
import re
import shutil
import sys


def prune_bundle(res_dir: pathlib.Path, keep_trees: int = 2, deduplicate: bool = True) -> None:
    src_dir = res_dir / "src" if (res_dir / "src").is_dir() else res_dir
    gv_file = src_dir / "GameVersions.lua"
    tree_root = src_dir / "TreeData"

    if keep_trees > 0 and gv_file.exists() and tree_root.exists():
        gv = gv_file.read_text(encoding="utf-8")
        m = re.search(r"treeVersionList\s*=\s*\{(.*?)\}", gv, flags=re.DOTALL)
        if m:
            all_vers = [v for v in re.findall(r'"([^"]+)"', m.group(1)) if (tree_root / v).is_dir()]
            majors = list(dict.fromkeys("_".join(v.split("_")[:2]) for v in all_vers))
            keep_majors = set(majors[-keep_trees:])
            kept_vers = [v for v in all_vers if "_".join(v.split("_")[:2]) in keep_majors]

            gv = (
                gv[: m.start()]
                + "treeVersionList = { "
                + ", ".join(f'"{v}"' for v in kept_vers)
                + " }"
                + gv[m.end() :]
            )
            gv = re.sub(
                r"defaultTreeVersion\s*=\s*treeVersionList\[\d+\]",
                "defaultTreeVersion = treeVersionList[1]",
                gv,
            )
            gv_file.write_text(gv, encoding="utf-8")

            removed, freed = 0, 0
            for d in tree_root.iterdir():
                if d.is_dir() and d.name not in kept_vers:
                    freed += sum(
                        f.stat().st_size for f in d.rglob("*") if f.is_file() and not f.is_symlink()
                    )
                    shutil.rmtree(d)
                    removed += 1
            print(
                f"Kept latest {keep_trees} tree eras ({sorted(keep_majors)}); "
                f"pruned {removed} legacy dirs ({freed / 1048576:.1f} MB freed)"
            )

    if deduplicate and os.name != "nt":
        hashes, saved, count = {}, 0, 0
        for f in sorted(res_dir.rglob("*")):
            if f.is_file() and not f.is_symlink() and f.stat().st_size >= 4096:
                h = hashlib.sha256(f.read_bytes()).hexdigest()
                if h in hashes and f.resolve() != hashes[h].resolve():
                    saved += f.stat().st_size
                    count += 1
                    rel = os.path.relpath(hashes[h], start=f.parent)
                    f.unlink()
                    os.symlink(rel, f)
                else:
                    hashes[h] = f
        print(f"Deduplicated {count} files ({saved / 1048576:.1f} MB saved)")


def main() -> None:
    parser = argparse.ArgumentParser(description="Prune legacy TreeData and deduplicate assets.")
    parser.add_argument("res_dir", type=pathlib.Path, help="Bundle resource/stage root directory")
    parser.add_argument("--keep-trees", type=int, default=2, help="Number of recent tree eras to keep")
    parser.add_argument("--no-dedup", action="store_true", help="Disable symlink deduplication")
    args = parser.parse_args()

    if not args.res_dir.is_dir():
        print(f"Error: directory not found: {args.res_dir}", file=sys.stderr)
        sys.exit(1)

    prune_bundle(args.res_dir, keep_trees=args.keep_trees, deduplicate=not args.no_dedup)


if __name__ == "__main__":
    main()
