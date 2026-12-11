#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

HOST_OS="$(uname -s)"
case "$HOST_OS" in
    Darwin)               PLATFORM="macos" ;;
    Linux)                PLATFORM="linux" ;;
    MINGW*|MSYS*|CYGWIN*) PLATFORM="windows" ;;
    *) echo "Unsupported OS: $HOST_OS"; exit 1 ;;
esac

DEFAULT_ARCH="$(uname -m)"
[[ "$DEFAULT_ARCH" == "aarch64" ]] && DEFAULT_ARCH="arm64"

print_help() {
    cat <<EOF
用法: ./scripts/build-local.sh [poe1|poe2|all] [x86_64|arm64] [选项]

当前检测平台: ${PLATFORM} (${DEFAULT_ARCH})

参数:
  poe1 | poe2 | all              指定构建目标（默认: all）
  x86_64 | arm64                 指定目标架构（默认: ${DEFAULT_ARCH}）

选项:
  -h, --help                     显示本帮助信息并退出
  --clean                        清理对应目标的 build、stage 目录及 i18n 缓存
  --list-versions                列出对应目标的当前本地版本与上游最新 15 个版本
  --sync-i18n                    从 Hsiung-Shao/PobTools-zh 拉取最新上游注入脚本
  --keep-trees=<N>               仅保留最近 N 个大版本的天赋树数据（默认: 2）
  --upgrade[=<version|tag|ref>]  升级上游子模块到最新正式版（或指定版本/分支/Commit）后编译
  --package                      强制生成最终归档包（macOS .dmg / Linux .tar.gz / Windows .zip）
EOF
}

TARGET_GAME="all"
TARGET_ARCH="$DEFAULT_ARCH"
DO_CLEAN=0
DO_UPGRADE=0
DO_LIST=0
DO_SYNC_I18N=0
DO_PACKAGE=0
EXPLICIT_TARGET=0
UPGRADE_REF=""
KEEP_TREES="${POB_KEEP_TREES:-2}"
[[ "${IS_RELEASE:-false}" == "true" ]] && DO_PACKAGE=1

for arg in "$@"; do
    case "$arg" in
        -h|--help) print_help; exit 0 ;;
        --clean) DO_CLEAN=1 ;;
        --list-versions) DO_LIST=1 ;;
        --sync-i18n) DO_SYNC_I18N=1 ;;
        --package) DO_PACKAGE=1 ;;
        --keep-trees=*) KEEP_TREES="${arg#--keep-trees=}" ;;
        --upgrade) DO_UPGRADE=1 ;;
        --upgrade=*) DO_UPGRADE=1; UPGRADE_REF="${arg#--upgrade=}" ;;
        poe1|poe2|all) TARGET_GAME="$arg"; EXPLICIT_TARGET=1 ;;
        x86_64|arm64) TARGET_ARCH="$arg" ;;
        *) echo "Unsupported argument: $arg (run '$0 --help' for usage)"; exit 1 ;;
    esac
done

case "${PLATFORM}:${TARGET_ARCH}" in
    macos:x86_64)   TRIPLET="x64-osx-pob" ;;
    macos:arm64)    TRIPLET="arm64-osx-pob" ;;
    linux:x86_64)   TRIPLET="x64-linux" ;;
    linux:arm64)    TRIPLET="arm64-linux" ;;
    windows:x86_64) TRIPLET="x64-windows" ;;
    windows:arm64)  TRIPLET="arm64-windows" ;;
    *) echo "Unsupported platform/arch: ${PLATFORM}/${TARGET_ARCH}"; exit 1 ;;
esac

PYTHON_BIN="python3"
command -v python3 >/dev/null 2>&1 || PYTHON_BIN="python"

gh_api_get() {
    local endpoint="$1"
    if command -v gh >/dev/null 2>&1; then
        gh api "$endpoint"
    else
        curl -fsSL "https://github.com{endpoint}"
    fi
}

sync_i18n_inject() {
    local repo="Hsiung-Shao/PobTools-zh" dest_dir="i18n"
    echo "=== Syncing upstream i18n scripts from ${repo} ==="
    mkdir -p "$dest_dir"

    local meta tree_json
    meta=$(gh_api_get "repos/${repo}/commits/HEAD" | "$PYTHON_BIN" -c 'import sys,json; d=json.load(sys.stdin); print(d.get("sha","")[:12], d.get("commit",{}).get("committer",{}).get("date","")[:10])')
    read -r head_sha head_date <<< "$meta"
    tree_json=$(gh_api_get "repos/${repo}/git/trees/${head_sha}?recursive=1")

    for fname in poecharm_inject.lua inject_poe1.lua inject_poe2.lua; do
        local rpath
        rpath=$(printf '%s' "$tree_json" | "$PYTHON_BIN" -c 'import sys,json; t=sys.argv[1]; print(next((i["path"] for i in json.load(sys.stdin).get("tree",[]) if i.get("path","").endswith(t)), ""))' "$fname")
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

fetch_latest_tags() {
    local sub_dir="$1" repo="$2"
    local raw_tags
    raw_tags=$(git -C "$sub_dir" ls-remote --tags --refs origin | awk '{print $2 "\t" $1}' | sed 's|^refs/tags/||')

    REPO="$repo" RAW_TAGS="$raw_tags" "$PYTHON_BIN" -c '
import concurrent.futures, json, os, re, subprocess, urllib.request
from collections import defaultdict

repo = os.environ["REPO"]
tag_sha = dict(line.split("\t") for line in os.environ["RAW_TAGS"].splitlines() if "\t" in line)

groups = defaultdict(list)
for tag in tag_sha:
    if m := re.match(r"^v?(\d+)\.", tag):
        groups[m.group(1)].append(tag)

ver_key = lambda s: tuple(int(x) for x in re.findall(r"\d+", s))
candidates = []
for g_tags in groups.values():
    candidates.extend(sorted(g_tags, key=ver_key, reverse=True)[:15])

def get_tag_date(tag):
    sha = tag_sha[tag]
    endpoint = f"repos/{repo}/commits/{sha}"
    try:
        out = subprocess.check_output(["gh", "api", endpoint], stderr=subprocess.DEVNULL)
        data = json.loads(out)
    except Exception:
        host = ".".join(["api", "github", "com"])
        with urllib.request.urlopen(f"https://{host}/{endpoint}") as resp:
            data = json.loads(resp.read().decode())
    date = (data.get("commit", {}).get("committer", {}).get("date") or "")[:10]
    return tag, date

with concurrent.futures.ThreadPoolExecutor(max_workers=8) as ex:
    items = list(ex.map(get_tag_date, candidates))

items.sort(key=lambda x: x[1], reverse=True)
for tag, date in items[:15]:
    print(f"{tag}\t{date}")
'
}
list_versions() {
    local sub_dir="$1" label="$2" repo="$3"
    echo "=== ${label} (${repo}) | Local: $(read_manifest_ver "$sub_dir") ($(git -C "$sub_dir" rev-parse --short HEAD 2>/dev/null || echo '?')) ==="
    fetch_latest_tags "$sub_dir" "$repo" | while IFS=$'\t' read -r tag date; do
        echo "  - ${tag} (${date})"
    done
}

upgrade_submodule() {
    local sub_dir="$1" repo="$2"
    (( DO_UPGRADE )) || return 0
    local target_ref="$UPGRADE_REF"
    if [[ -z "$target_ref" ]]; then
        target_ref=$(fetch_latest_tags "$sub_dir" "$repo" | awk -F'\t' 'NR==1 {print $1}')
        [[ -n "$target_ref" ]] || { echo "Error: Failed to resolve latest tag for ${repo}"; exit 1; }
    fi
    echo ">>> Upgrading ${sub_dir} to ${target_ref}..."
    local fetched=0
    for tag in "$target_ref" "v${target_ref#v}"; do
        if git -C "$sub_dir" fetch --force --depth=1 origin "refs/tags/${tag}:refs/tags/${tag}" 2>/dev/null; then
            git -C "$sub_dir" checkout --force "refs/tags/${tag}"
            fetched=1; break
        fi
    done
    if (( ! fetched )); then
        git -C "$sub_dir" fetch --force --depth=1 origin "${target_ref}"
        git -C "$sub_dir" checkout --force FETCH_HEAD
    fi
    echo ">>> ${sub_dir} is now at $(read_manifest_ver "$sub_dir") ($(git -C "$sub_dir" rev-parse --short HEAD))"
}

ensure_vcpkg() {
    local vcpkg_dir="SimpleGraphic/vcpkg"
    if [[ "$PLATFORM" == "windows" ]]; then
        if [[ ! -x "${vcpkg_dir}/vcpkg.exe" ]]; then
            echo ">>> Bootstrapping vcpkg.exe..."
            cmd.exe //c "SimpleGraphic\\vcpkg\\bootstrap-vcpkg.bat -disableMetrics"
        fi
    else
        if [[ ! -x "${vcpkg_dir}/vcpkg" ]] || ! "${vcpkg_dir}/vcpkg" version >/dev/null 2>&1; then
            echo ">>> Bootstrapping vcpkg executable..."
            "${vcpkg_dir}/bootstrap-vcpkg.sh" -disableMetrics
        fi
    fi
}

build_variant() {
    local id="$1" sub_dir="$2" repo="$3" bundle_name="$4" bundle_id="$5" app_support_dir="$6" pkg_prefix="$7"
    if (( DO_LIST )); then
        list_versions "$sub_dir" "$bundle_name" "$repo"
        return 0
    fi

    upgrade_submodule "$sub_dir" "$repo"

    local build_dir="build/${id}/${PLATFORM}-${TARGET_ARCH}"
    local stage_dir="stage/${id}/${PLATFORM}-${TARGET_ARCH}"

    echo "============================================================"
    echo "Building ${bundle_name} (${PLATFORM} / ${TARGET_ARCH} / ${TRIPLET})"
    echo "============================================================"

    if (( DO_CLEAN )); then
        rm -rf "$build_dir" "$stage_dir"
        [[ "$PLATFORM" == "macos" ]] && rm -rf "$HOME/Library/Application Support/${app_support_dir}/pob-i18n"
    else
        rm -rf "$stage_dir"
    fi

    ensure_vcpkg
    mkdir -p "$build_dir" "$stage_dir"
    [[ -f "/tmp/pob-cache/cacert.pem" && ! -f "${build_dir}/cacert.pem" ]] && cp "/tmp/pob-cache/cacert.pem" "${build_dir}/cacert.pem"

    local cmake_args=(
        -B "$build_dir"
        -DPOB_LUA_TREE="${PWD}/${sub_dir}"
        -DPOB_BUNDLE_NAME="${bundle_name}"
        -DVCPKG_TARGET_TRIPLET="${TRIPLET}"
    )

    if [[ "$PLATFORM" == "macos" ]]; then
        cmake_args+=(
            -U POB_BUNDLE_VERSION
            -DCMAKE_BUILD_TYPE=Release
            -DPOB_MAC_VERSION="${POB_MAC_VERSION:-dev}"
            -DPOB_BUNDLE_ID="${bundle_id}"
            -DPOB_APP_SUPPORT_DIR="${app_support_dir}"
            -DCMAKE_OSX_ARCHITECTURES="${TARGET_ARCH}"
        )
        cmake "${cmake_args[@]}"
        cmake --build "$build_dir" --parallel
        cmake --install "$build_dir" --prefix "$stage_dir"
    elif [[ "$PLATFORM" == "windows" ]]; then
        cmake "${cmake_args[@]}"
        cmake --build "$build_dir" --config Release --parallel
        cmake --install "$build_dir" --config Release --prefix "$stage_dir"
    else
        cmake_args+=(-DCMAKE_BUILD_TYPE=Release)
        cmake "${cmake_args[@]}"
        cmake --build "$build_dir" --parallel
        cmake --install "$build_dir" --prefix "$stage_dir"
    fi

    local resolved_ver res_dir artifact_name pkg_path=""
    if [[ "$PLATFORM" == "macos" ]]; then
        local app_path="${stage_dir}/${bundle_name}.app"
        res_dir="${app_path}/Contents/Resources"
        resolved_ver=$(defaults read "${PWD}/${app_path}/Contents/Info.plist" CFBundleShortVersionString)
        "$PYTHON_BIN" scripts/prune_bundle.py "$res_dir" --keep-trees="$KEEP_TREES"

        macos/sign.sh "$app_path"
        codesign --verify --deep --strict --verbose=2 "$app_path"

        artifact_name="${pkg_prefix}-${resolved_ver}-${TARGET_ARCH}"
        pkg_path="${stage_dir}/${artifact_name}.dmg"
        rm -f "$pkg_path"
        macos/make-dmg.sh "$app_path" "$pkg_path"
        [[ -n "${GITHUB_ENV:-}" ]] && echo "POB_DMG_PATH=${pkg_path}" >> "$GITHUB_ENV"
    else
        res_dir="$stage_dir"
        resolved_ver=$(read_manifest_ver "${stage_dir}/src")
        "$PYTHON_BIN" scripts/prune_bundle.py "$res_dir" --keep-trees="$KEEP_TREES"

        local plat_tag="Linux"
        [[ "$PLATFORM" == "windows" ]] && plat_tag="Win"
        local arch_tag="x64"
        [[ "$TARGET_ARCH" == "arm64" ]] && arch_tag="arm64"

        artifact_name="${pkg_prefix/Mac/$plat_tag}-${resolved_ver}-${arch_tag}"
        if (( DO_PACKAGE )); then
            if [[ "$PLATFORM" == "windows" ]]; then
                pkg_path="stage/${id}/${artifact_name}.zip"
                rm -f "$pkg_path"
                "$PYTHON_BIN" -c '
import pathlib, sys, zipfile
src, dst = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
with zipfile.ZipFile(dst, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
    for p in sorted(src.rglob("*")):
        if p.is_file():
            zf.write(p, p.relative_to(src))
' "$stage_dir" "$pkg_path"
            else
                pkg_path="stage/${id}/${artifact_name}.tar.gz"
                rm -f "$pkg_path"
                tar -czf "$pkg_path" -C "$stage_dir" .
            fi
        fi
    fi

    if [[ -n "${GITHUB_ENV:-}" ]]; then
        echo "POB_VERSION=${resolved_ver}" >> "$GITHUB_ENV"
        echo "POB_STAGE_DIR=${stage_dir}" >> "$GITHUB_ENV"
        echo "POB_ARTIFACT_NAME=${artifact_name}" >> "$GITHUB_ENV"
        [[ -n "$pkg_path" ]] && echo "POB_PKG_PATH=${pkg_path}" >> "$GITHUB_ENV"
    fi

    echo "Successfully built: ${artifact_name} ${pkg_path:+(${pkg_path})}"
}

mkdir -p /tmp/pob-cache
EXISTING_CACERT=$(find build -name "cacert.pem" 2>/dev/null | head -n 1 || true)
[[ -n "$EXISTING_CACERT" && -f "$EXISTING_CACERT" ]] && cp "$EXISTING_CACERT" /tmp/pob-cache/cacert.pem

if (( DO_SYNC_I18N )); then
    sync_i18n_inject
    (( EXPLICIT_TARGET )) || exit 0
fi

[[ "$TARGET_GAME" == "poe1" || "$TARGET_GAME" == "all" ]] && \
    build_variant "poe1" "PathOfBuilding" "PathOfBuildingCommunity/PathOfBuilding" "Path of Building" "ch.spidy.PathOfBuildingMac" "PathOfBuildingMac" "PathOfBuilding-Mac-PoE1"

[[ "$TARGET_GAME" == "poe2" || "$TARGET_GAME" == "all" ]] && \
    build_variant "poe2" "PathOfBuilding-PoE2" "PathOfBuildingCommunity/PathOfBuilding-PoE2" "Path of Building - PoE2" "ch.spidy.PathOfBuildingMacPoE2" "PathOfBuildingMacPoE2" "PathOfBuilding-Mac-PoE2"
