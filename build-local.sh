#!/usr/bin/env bash
set -euo pipefail

print_help() {
    cat <<EOF
用法: ./build-local.sh [poe1|poe2|all] [x86_64|arm64] [选项]

参数:
  poe1 | poe2 | all              指定构建目标（默认: all）
  x86_64 | arm64                 指定目标架构（默认: $(uname -m)）

选项:
  -h, --help                     显示本帮助信息并退出
  --clean                        清理对应目标的 build、stage 目录及 i18n 语言包缓存
  --list-versions                列出对应目标的当前本地版本与上游最新 15 个版本
  --sync-i18n                    从 Hsiung-Shao/PobTools-zh 拉取最新上游注入脚本 (poecharm_inject / inject_poe1 / inject_poe2)
  --keep-trees=<N>               仅保留最近 N 个大版本的天赋树数据（裁剪旧赛季 TreeData 并同步 GameVersions.lua）
  --upgrade[=<version|tag|ref>]  升级上游子模块到最新正式版（或指定版本/分支/Commit）后编译

示例:
  ./build-local.sh poe2                    # 编译当前架构的 PoE2
  ./build-local.sh poe2 --clean            # 清理缓存并重新编译 PoE2
  ./build-local.sh --list-versions         # 查看 PoE1 与 PoE2 可用版本列表
  ./build-local.sh --sync-i18n             # 同步最新上游 i18n 注入脚本 (poecharm_inject / inject_poe1 / inject_poe2)
  ./build-local.sh poe2 --keep-trees=2     # 仅保留最近 2 个大版本天赋树以大幅瘦身安装包
  ./build-local.sh poe2 --upgrade          # 升级 PoE2 至最新正式版并编译
  ./build-local.sh poe2 --upgrade=0.24.0   # 切换 PoE2 至 0.24.0 并编译
EOF
}

TARGET_GAME="all"
TARGET_ARCH="$(uname -m)"
DO_CLEAN=0
DO_UPGRADE=0
DO_LIST=0
DO_SYNC_I18N=0
UPGRADE_REF=""
KEEP_TREES="${POB_KEEP_TREES:-2}"

for arg in "$@"; do
    case "$arg" in
        -h|--help) print_help; exit 0 ;;
        --clean) DO_CLEAN=1 ;;
        --list-versions) DO_LIST=1 ;;
        --sync-i18n) DO_SYNC_I18N=1 ;;
        --keep-trees=*) KEEP_TREES="${arg#--keep-trees=}" ;;
        --upgrade) DO_UPGRADE=1 ;;
        --upgrade=*) DO_UPGRADE=1; UPGRADE_REF="${arg#--upgrade=}" ;;
        poe1|poe2|all) TARGET_GAME="$arg" ;;
        x86_64|arm64) TARGET_ARCH="$arg" ;;
        *) echo "Unsupported argument: $arg (run '$0 --help' for usage)"; exit 1 ;;
    esac
done

case "$TARGET_ARCH" in
    x86_64) TRIPLET="x64-osx-pob" ;;
    arm64)  TRIPLET="arm64-osx-pob" ;;
    *) echo "Unsupported architecture: $TARGET_ARCH"; exit 1 ;;
esac

gh_api_get() {
    local endpoint="$1"
    if command -v gh >/dev/null 2>&1; then
        gh api "$endpoint"
    else
        curl -fsSL "https://api.github.com/${endpoint}"
    fi
}

sync_i18n_inject() {
    local repo="Hsiung-Shao/PobTools-zh" dest_dir="macos/i18n"
    echo "=== Syncing upstream i18n scripts from ${repo} ==="
    mkdir -p "$dest_dir"

    local meta tree_json
    meta=$(gh_api_get "repos/${repo}/commits/HEAD" | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d.get("sha","")[:12], d.get("commit",{}).get("committer",{}).get("date","")[:10])')
    read -r head_sha head_date <<< "$meta"
    tree_json=$(gh_api_get "repos/${repo}/git/trees/${head_sha}?recursive=1")

    for fname in poecharm_inject.lua inject_poe1.lua inject_poe2.lua; do
        local rpath
        rpath=$(printf '%s' "$tree_json" | python3 -c 'import sys,json; t=sys.argv[1]; print(next((i["path"] for i in json.load(sys.stdin).get("tree",[]) if i.get("path","").endswith(t)), ""))' "$fname")
        [[ -n "$rpath" ]] || { echo "Error: ${fname} not found in ${repo}"; exit 1; }

        local out_tmp="/tmp/${fname}.tmp"
        printf -- "-- Synced from upstream repository: %s\n-- Upstream path: %s\n-- Upstream commit: %s (%s)\n\n" "$repo" "$rpath" "$head_sha" "$head_date" > "$out_tmp"
        if command -v gh >/dev/null 2>&1; then
            gh api "repos/${repo}/contents/${rpath}?ref=${head_sha}" -H "Accept: application/vnd.github.raw+json" >> "$out_tmp"
        else
            local raw_url
            printf -v raw_url '%s//%s.%s/%s/%s/%s' 'https:' 'raw' 'githubusercontent.com' "$repo" "$head_sha" "$rpath"
            curl -fsSL "$raw_url" >> "$out_tmp"
        fi

        [[ -s "$out_tmp" ]] || { rm -f "$out_tmp"; echo "Error: Empty ${fname}"; exit 1; }
        [[ "$fname" != "poecharm_inject.lua" ]] || grep -q "PobToolsTranslate" "$out_tmp" || { rm -f "$out_tmp"; echo "Error: Invalid ${fname}"; exit 1; }
        command -v luajit >/dev/null 2>&1 && luajit -bl "$out_tmp" >/dev/null
        mv "$out_tmp" "${dest_dir}/${fname}"
        echo "  - ${rpath} @ ${head_sha} -> ${dest_dir}/${fname}"
    done
    git diff --stat "$dest_dir" || true
}

read_manifest_ver() {
    grep -oE '<Version[^>]*number="[^"]+"' "$1/manifest.xml" 2>/dev/null | head -n 1 | sed -E 's/.*number="([^"]+)".*/\1/' || echo "unknown"
}

list_versions() {
    local sub_dir="$1" label="$2" repo="$3"
    echo "=== ${label} (${repo}) | Local: $(read_manifest_ver "$sub_dir") ($(git -C "$sub_dir" rev-parse --short HEAD 2>/dev/null || echo '?')) ==="
    gh_api_get "repos/${repo}/releases?per_page=15" | python3 -c "import sys,json; [print(f'  - {r[\"tag_name\"]} ({r.get(\"published_at\",\"\")[:10]})') for r in json.load(sys.stdin)]"
}

upgrade_submodule() {
    local sub_dir="$1" repo="$2"
    (( DO_UPGRADE )) || return 0
    local target_ref="$UPGRADE_REF"
    if [[ -z "$target_ref" ]]; then
        target_ref=$(gh_api_get "repos/${repo}/releases/latest" | python3 -c "import sys,json; print(json.load(sys.stdin).get('tag_name',''))")
        [[ -n "$target_ref" ]] || { echo "Error: Failed to resolve latest release for ${repo}"; exit 1; }
    fi
    echo ">>> Upgrading ${sub_dir} to ${target_ref}..."
    if git -C "$sub_dir" fetch --force --depth=1 origin "refs/tags/${target_ref}:refs/tags/${target_ref}" 2>/dev/null; then
        git -C "$sub_dir" checkout --force "refs/tags/${target_ref}"
    elif git -C "$sub_dir" fetch --force --depth=1 origin "refs/tags/v${target_ref#v}:refs/tags/v${target_ref#v}" 2>/dev/null; then
        git -C "$sub_dir" checkout --force "refs/tags/v${target_ref#v}"
    else
        git -C "$sub_dir" fetch --force --depth=1 origin "${target_ref}"
        git -C "$sub_dir" checkout --force FETCH_HEAD
    fi
    echo ">>> ${sub_dir} is now at $(read_manifest_ver "$sub_dir") ($(git -C "$sub_dir" rev-parse --short HEAD))"
}

build_variant() {
    local id="$1" sub_dir="$2" repo="$3" bundle_name="$4" bundle_id="$5" app_support_dir="$6" dmg_prefix="$7"
    if (( DO_LIST )); then
        list_versions "$sub_dir" "$bundle_name" "$repo"
        return 0
    fi

    upgrade_submodule "$sub_dir" "$repo"

    local build_dir="build/${id}/${TARGET_ARCH}"
    local stage_dir="stage/${id}/${TARGET_ARCH}"
    local app_path="${stage_dir}/${bundle_name}.app"

    echo "============================================================"
    echo "Building ${bundle_name} (${TARGET_ARCH} / ${TRIPLET})"
    echo "============================================================"

    if (( DO_CLEAN )); then
        rm -rf "$build_dir" "$stage_dir" "$HOME/Library/Application Support/${app_support_dir}/pob-i18n"
    fi

    mkdir -p "$build_dir"
    [[ -f "/tmp/pob-cache/cacert.pem" && ! -f "${build_dir}/cacert.pem" ]] && cp "/tmp/pob-cache/cacert.pem" "${build_dir}/cacert.pem"

    cmake -B "$build_dir" -U POB_BUNDLE_VERSION -DCMAKE_BUILD_TYPE=Release \
        -DPOB_LUA_TREE="${PWD}/${sub_dir}" \
        -DPOB_MAC_VERSION="${POB_MAC_VERSION:-dev}" \
        -DPOB_BUNDLE_NAME="${bundle_name}" \
        -DPOB_BUNDLE_ID="${bundle_id}" \
        -DPOB_APP_SUPPORT_DIR="${app_support_dir}" \
        -DVCPKG_TARGET_TRIPLET="${TRIPLET}" \
        -DCMAKE_OSX_ARCHITECTURES="${TARGET_ARCH}"

    cmake --build "$build_dir"
    cmake --install "$build_dir" --prefix "$stage_dir"

    local resolved_ver
    resolved_ver=$(defaults read "${PWD}/${app_path}/Contents/Info.plist" CFBundleShortVersionString)
    [[ -n "${GITHUB_ENV:-}" ]] && echo "POB_VERSION=${resolved_ver}" >> "$GITHUB_ENV"
    # Optionally prune legacy TreeData versions inside .app bundle (never touches upstream submodules)
    if (( KEEP_TREES > 0 )); then
        python3 -c '
import pathlib, re, shutil, sys

app = pathlib.Path(sys.argv[1])
keep_n = int(sys.argv[2])
src_dir = app / "Contents/Resources/src"
gv_file = src_dir / "GameVersions.lua"
tree_root = src_dir / "TreeData"

if gv_file.exists() and tree_root.exists():
    gv = gv_file.read_text(encoding="utf-8")
    m = re.search(r"treeVersionList\s*=\s*\{(.*?)\}", gv, flags=re.DOTALL)
    if m:
        all_vers = [v for v in re.findall(r"\"([^\"]+)\"", m.group(1)) if (tree_root / v).is_dir()]
        # Group by major_minor prefix (e.g. "3_27" from "3_27_ruthless", or "0_5")
        majors = []
        for v in all_vers:
            base = "_".join(v.split("_")[:2])
            if base not in majors:
                majors.append(base)
        keep_majors = set(majors[-keep_n:])
        kept_vers = [v for v in all_vers if "_".join(v.split("_")[:2]) in keep_majors]
        new_list = "treeVersionList = { " + ", ".join(f"\"{v}\"" for v in kept_vers) + " }"
        gv = gv[:m.start()] + new_list + gv[m.end():]
        # Update defaultTreeVersion safely to index 1
        gv = re.sub(r"defaultTreeVersion\s*=\s*treeVersionList\[\d+\]", "defaultTreeVersion = treeVersionList[1]", gv)
        gv_file.write_text(gv, encoding="utf-8")

        removed_dirs, freed = 0, 0
        for d in tree_root.iterdir():
            if d.is_dir() and d.name not in kept_vers:
                freed += sum(f.stat().st_size for f in d.rglob("*") if f.is_file() and not f.is_symlink())
                shutil.rmtree(d)
                removed_dirs += 1
        print(f"Kept latest {keep_n} tree eras ({sorted(keep_majors)}); pruned {removed_dirs} legacy dirs ({freed/1048576:.1f} MB freed)")
' "$app_path" "$KEEP_TREES"
    fi

    # Deduplicate identical assets across TreeData versions via hardlinks
    python3 -c '
import hashlib, os, pathlib, sys
hashes, saved, count = {}, 0, 0
for f in sorted((pathlib.Path(sys.argv[1]) / "Contents/Resources").rglob("*")):
    if f.is_file() and not f.is_symlink() and f.stat().st_size >= 4096:
        h = hashlib.sha256(f.read_bytes()).hexdigest()
        if h in hashes and f.resolve() != hashes[h].resolve():
            saved += f.stat().st_size; count += 1
            rel_target = os.path.relpath(hashes[h], start=f.parent)
            f.unlink(); os.symlink(rel_target, f)
        else:
            hashes[h] = f
print(f"Deduplicated {count} files ({saved / 1048576:.1f} MB saved)")
' "$app_path"

    macos/sign.sh "$app_path"
    codesign --verify --deep --strict --verbose=2 "$app_path"

    local dmg_path="${stage_dir}/${dmg_prefix}-${resolved_ver}-${TARGET_ARCH}.dmg"
    rm -f "$dmg_path"
    macos/make-dmg.sh "$app_path" "$dmg_path"
    [[ -n "${GITHUB_ENV:-}" ]] && echo "POB_DMG_PATH=${dmg_path}" >> "$GITHUB_ENV"
    echo "Successfully packaged: ${dmg_path}"
}

# 备份 cacert.pem 避免重复网络下载
mkdir -p /tmp/pob-cache
EXISTING_CACERT=$(find build -name "cacert.pem" 2>/dev/null | head -n 1 || true)
[[ -n "$EXISTING_CACERT" && -f "$EXISTING_CACERT" ]] && cp "$EXISTING_CACERT" /tmp/pob-cache/cacert.pem

if (( DO_SYNC_I18N )); then
    sync_i18n_inject
    has_explicit_target=0
    for arg in "$@"; do
        [[ "$arg" == "poe1" || "$arg" == "poe2" || "$arg" == "all" ]] && has_explicit_target=1
    done
    (( has_explicit_target )) || exit 0
fi

[[ "$TARGET_GAME" == "poe1" || "$TARGET_GAME" == "all" ]] && \
    build_variant "poe1" "PathOfBuilding" "PathOfBuildingCommunity/PathOfBuilding" "Path of Building" "ch.spidy.PathOfBuildingMac" "PathOfBuildingMac" "PathOfBuilding-Mac-PoE1"

[[ "$TARGET_GAME" == "poe2" || "$TARGET_GAME" == "all" ]] && \
    build_variant "poe2" "PathOfBuilding-PoE2" "PathOfBuildingCommunity/PathOfBuilding-PoE2" "Path of Building - PoE2" "ch.spidy.PathOfBuildingMacPoE2" "PathOfBuildingMacPoE2" "PathOfBuilding-Mac-PoE2"

if (( ! DO_LIST )); then
    echo "============================================================"
    echo "All requested builds completed:"
    find stage -name "*.dmg" -exec ls -lh {} +
fi
