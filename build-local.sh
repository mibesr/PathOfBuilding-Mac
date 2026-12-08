#!/usr/bin/env bash
set -euo pipefail

print_help() {
    cat <<EOF
用法:
  ./build-local.sh [poe1|poe2|all] [x86_64|arm64] [选项]

参数:
  poe1 | poe2 | all              指定构建目标（默认: all，即同时构建 PoE1 与 PoE2）
  x86_64 | arm64                 指定目标 CPU 架构（默认: 当前本机架构 $(uname -m)）

选项:
  -h, --help                     显示本帮助信息并退出
  --clean                        构建前清理对应目标的 build、stage 目录以及已下载的 i18n 语言包缓存
  --list-versions                同步并列出对应目标的当前本地版本与上游最新 15 个版本标签
  --upgrade                      拉取上游默认分支最新代码后进行编译打包
  --upgrade=<version|tag|commit> 切换上游子模块到指定版本标签（自动兼容 v 前缀）、分支或 Commit 后编译打包

示例:
  ./build-local.sh                         # 编译当前本机架构的 PoE1 和 PoE2
  ./build-local.sh poe2                    # 仅编译当前本机架构的 PoE2
  ./build-local.sh poe1 x86_64             # 仅编译 x86_64 架构的 PoE1
  ./build-local.sh poe2 --clean            # 清理 PoE2 编译产物与语言包缓存后重新编译
  ./build-local.sh --list-versions         # 查看 PoE1 与 PoE2 当前版本及可用上游版本列表
  ./build-local.sh poe2 --upgrade          # 升级 PoE2 至上游最新代码并编译
  ./build-local.sh poe2 --upgrade=0.14.0   # 切换 PoE2 至指定版本标签并编译
EOF
}

TARGET_GAME="all"
TARGET_ARCH="$(uname -m)"
CLEAN_FLAG=""
UPGRADE_FLAG=""
UPGRADE_REF=""
LIST_VERSIONS_FLAG=""

for arg in "$@"; do
    case "$arg" in
        -h|--help)
            print_help
            exit 0
            ;;
        --clean)
            CLEAN_FLAG="--clean"
            ;;
        --upgrade)
            UPGRADE_FLAG="--upgrade"
            ;;
        --upgrade=*)
            UPGRADE_FLAG="--upgrade"
            UPGRADE_REF="${arg#--upgrade=}"
            ;;
        --list-versions)
            LIST_VERSIONS_FLAG="--list-versions"
            ;;
        poe1|poe2|all)
            TARGET_GAME="$arg"
            ;;
        x86_64|arm64)
            TARGET_ARCH="$arg"
            ;;
        *)
            echo "Unsupported argument: $arg"
            echo "Run '$0 --help' for usage."
            exit 1
            ;;
    esac
done

fetch_latest_release_tag() {
    local repo="$1"
    if command -v gh >/dev/null 2>&1; then
        gh api "repos/${repo}/releases/latest" --jq .tag_name 2>/dev/null || true
    else
        curl -fsSL "https://github.com{repo}/releases/latest" 2>/dev/null | python3 -c "import sys,json; print(json.load(sys.stdin).get('tag_name',''))" 2>/dev/null || true
    fi
}

list_submodule_versions() {
    local sub_dir="$1"
    local label="$2"
    local repo="$3"
    echo "============================================================"
    echo "Available GitHub Releases for ${label} (${repo})"
    echo "============================================================"
    local cur_ver cur_rev
    cur_ver=$(grep -oE '<Version[^>]*number="[^"]+"' "${sub_dir}/manifest.xml" 2>/dev/null | head -n 1 | sed -E 's/.*number="([^"]+)".*/\1/' || echo "unknown")
    cur_rev=$(git -C "$sub_dir" rev-parse --short HEAD 2>/dev/null || echo "unknown")
    echo "Current local version : ${cur_ver} (${cur_rev})"
    echo "Latest GitHub releases:"
    if command -v gh >/dev/null 2>&1; then
        gh api "repos/${repo}/releases?per_page=15" --jq '.[] | "  - \(.tag_name) (\(.published_at[:10]))"'
    else
        curl -fsSL "https://github.com{repo}/releases?per_page=15" | python3 -c "import sys,json; [print(f'  - {r[\"tag_name\"]} ({r.get(\"published_at\",\"\")[:10]})') for r in json.load(sys.stdin)]"
    fi
}

if [[ "$LIST_VERSIONS_FLAG" == "--list-versions" ]]; then
    case "$TARGET_GAME" in
        poe1) list_submodule_versions "PathOfBuilding" "PoE1" "PathOfBuildingCommunity/PathOfBuilding" ;;
        poe2) list_submodule_versions "PathOfBuilding-PoE2" "PoE2" "PathOfBuildingCommunity/PathOfBuilding-PoE2" ;;
        all)
            list_submodule_versions "PathOfBuilding" "PoE1" "PathOfBuildingCommunity/PathOfBuilding"
            list_submodule_versions "PathOfBuilding-PoE2" "PoE2" "PathOfBuildingCommunity/PathOfBuilding-PoE2"
            ;;
    esac
    exit 0
fi

if [[ "$TARGET_ARCH" == "x86_64" ]]; then
    TRIPLET="x64-osx-pob"
elif [[ "$TARGET_ARCH" == "arm64" ]]; then
    TRIPLET="arm64-osx-pob"
else
    echo "Unsupported architecture: $TARGET_ARCH (expected x86_64 or arm64)"
    exit 1
fi

# 备份已缓存的 cacert.pem 避免重复网络下载
CACHE_DIR="/tmp/pob-cache"
mkdir -p "$CACHE_DIR"
EXISTING_CACERT=$(find build -name "cacert.pem" 2>/dev/null | head -n 1 || true)
if [[ -n "$EXISTING_CACERT" && -f "$EXISTING_CACERT" ]]; then
    cp "$EXISTING_CACERT" "$CACHE_DIR/cacert.pem"
fi

upgrade_submodule() {
    local sub_dir="$1"
    local repo="$2"
    if [[ "$UPGRADE_FLAG" != "--upgrade" ]]; then
        return
    fi
    echo "============================================================"
    echo "Upgrading upstream submodule: ${sub_dir} (${repo}) ${UPGRADE_REF:+(target: $UPGRADE_REF)}"
    echo "============================================================"

    local target_ref="$UPGRADE_REF"
    if [[ -z "$target_ref" ]]; then
        target_ref=$(fetch_latest_release_tag "$repo")
        if [[ -z "$target_ref" ]]; then
            echo "Error: Failed to resolve latest GitHub release for ${repo}"
            exit 1
        fi
        echo "Resolved latest release: ${target_ref}"
    fi

    # Normalize tag candidates: try exact ref first, then with leading 'v'
    local fetched_tag=""
    for cand in "$target_ref" "v${target_ref#v}"; do
        if git -C "$sub_dir" fetch --force --depth=1 origin "refs/tags/${cand}:refs/tags/${cand}" 2>/dev/null; then
            fetched_tag="$cand"
            break
        fi
    done

    if [[ -n "$fetched_tag" ]]; then
        git -C "$sub_dir" checkout --force "refs/tags/${fetched_tag}"
    else
        echo "Tag not found directly, fetching origin ref '${target_ref}'..."
        git -C "$sub_dir" fetch --force --depth=1 origin "${target_ref}"
        git -C "$sub_dir" checkout --force FETCH_HEAD
    fi

    local new_ver
    new_ver=$(grep -oE '<Version[^>]*number="[^"]+"' "${sub_dir}/manifest.xml" | head -n 1 | sed -E 's/.*number="([^"]+)".*/\1/' || echo "unknown")
    echo "Updated ${sub_dir} to version ${new_ver} ($(git -C "$sub_dir" rev-parse --short HEAD))"
}

build_variant() {
    local id="$1"
    local lua_tree="$2"
    local bundle_name="$3"
    local bundle_id="$4"
    local app_support_dir="$5"
    local dmg_prefix="$6"

    local build_dir="build/${id}/${TARGET_ARCH}"
    local stage_dir="stage/${id}/${TARGET_ARCH}"
    local app_path="${stage_dir}/${bundle_name}.app"

    echo "============================================================"
    echo "Building ${bundle_name} (${TARGET_ARCH} / ${TRIPLET})"
    echo "============================================================"

    if [[ "$CLEAN_FLAG" == "--clean" ]]; then
        local user_i18n_dir="$HOME/Library/Application Support/${app_support_dir}/pob-i18n"
        echo "Cleaning ${build_dir}, ${stage_dir}, and i18n cache (${user_i18n_dir})..."
        rm -rf "$build_dir" "$stage_dir" "$user_i18n_dir"
    fi

    mkdir -p "$build_dir"
    if [[ -f "$CACHE_DIR/cacert.pem" && ! -f "${build_dir}/cacert.pem" ]]; then
        cp "$CACHE_DIR/cacert.pem" "${build_dir}/cacert.pem"
    fi

    # 1. CMake 配置（自动从 manifest.xml 提取版本号并应用架构补丁）
    cmake -B "$build_dir" -U POB_BUNDLE_VERSION -DCMAKE_BUILD_TYPE=Release \
        -DPOB_LUA_TREE="${PWD}/${lua_tree}" \
        -DPOB_MAC_VERSION="dev" \
        -DPOB_BUNDLE_NAME="${bundle_name}" \
        -DPOB_BUNDLE_ID="${bundle_id}" \
        -DPOB_APP_SUPPORT_DIR="${app_support_dir}" \
        -DVCPKG_TARGET_TRIPLET="${TRIPLET}" \
        -DCMAKE_OSX_ARCHITECTURES="${TARGET_ARCH}"

    # 2. 编译与安装
    cmake --build "$build_dir"
    cmake --install "$build_dir" --prefix "$stage_dir"

    # 3. 读取写入 Info.plist 的实际版本号
    local resolved_ver
    resolved_ver=$(defaults read "${PWD}/${app_path}/Contents/Info.plist" CFBundleShortVersionString)
    echo "Resolved version: ${resolved_ver}"

    # 4. Ad-hoc 签名与严格校验
    macos/sign.sh "$app_path"
    codesign --verify --deep --strict --verbose=2 "$app_path"

    # 5. 打包最终 DMG
    local dmg_path="${stage_dir}/${dmg_prefix}-${resolved_ver}-${TARGET_ARCH}.dmg"
    rm -f "$dmg_path"
    macos/make-dmg.sh "$app_path" "$dmg_path"

    echo "Successfully packaged: ${dmg_path}"
}

case "$TARGET_GAME" in
    poe1)
        upgrade_submodule "PathOfBuilding" "PathOfBuildingCommunity/PathOfBuilding"
        build_variant "poe1" "PathOfBuilding" "Path of Building" "ch.spidy.PathOfBuildingMac" "PathOfBuildingMac" "PathOfBuilding-Mac-PoE1"
        ;;
    poe2)
        upgrade_submodule "PathOfBuilding-PoE2" "PathOfBuildingCommunity/PathOfBuilding-PoE2"
        build_variant "poe2" "PathOfBuilding-PoE2" "Path of Building - PoE2" "ch.spidy.PathOfBuildingMacPoE2" "PathOfBuildingMacPoE2" "PathOfBuilding-Mac-PoE2"
        ;;
    all)
        upgrade_submodule "PathOfBuilding" "PathOfBuildingCommunity/PathOfBuilding"
        upgrade_submodule "PathOfBuilding-PoE2" "PathOfBuildingCommunity/PathOfBuilding-PoE2"
        build_variant "poe1" "PathOfBuilding" "Path of Building" "ch.spidy.PathOfBuildingMac" "PathOfBuildingMac" "PathOfBuilding-Mac-PoE1"
        build_variant "poe2" "PathOfBuilding-PoE2" "Path of Building - PoE2" "ch.spidy.PathOfBuildingMacPoE2" "PathOfBuildingMacPoE2" "PathOfBuilding-Mac-PoE2"
        ;;
    *)
        print_help
        exit 1
        ;;
esac

echo "============================================================"
echo "All requested builds completed:"
find stage -name "*.dmg" -exec ls -lh {} +
