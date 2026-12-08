#!/usr/bin/env bash
set -euo pipefail

# 用法:
#   ./build-local.sh [poe1|poe2|all] [x86_64|arm64] [--clean]
# 示例:
#   ./build-local.sh                 # 默认编译当前本机架构的 poe1 和 poe2
#   ./build-local.sh poe1 x86_64     # 仅编译 x86_64 架构的 PoE1
#   ./build-local.sh poe2            # 仅编译当前本机架构的 PoE2
#   ./build-local.sh all x86_64 --clean  # 清理缓存后全量编译 x86_64 的 PoE1 与 PoE2

TARGET_GAME="all"
TARGET_ARCH="$(uname -m)"
CLEAN_FLAG=""
for arg in "$@"; do
    case "$arg" in
        --clean) CLEAN_FLAG="--clean" ;;
        poe1|poe2|all) TARGET_GAME="$arg" ;;
        x86_64|arm64) TARGET_ARCH="$arg" ;;
        *) echo "Unsupported argument: $arg"; exit 1 ;;
    esac
done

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
    cmake -B "$build_dir" -DCMAKE_BUILD_TYPE=Release \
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
        build_variant "poe1" "PathOfBuilding" "Path of Building" "ch.spidy.PathOfBuildingMac" "PathOfBuildingMac" "PathOfBuilding-Mac-PoE1"
        ;;
    poe2)
        build_variant "poe2" "PathOfBuilding-PoE2" "Path of Building - PoE2" "ch.spidy.PathOfBuildingMacPoE2" "PathOfBuildingMacPoE2" "PathOfBuilding-Mac-PoE2"
        ;;
    all)
        build_variant "poe1" "PathOfBuilding" "Path of Building" "ch.spidy.PathOfBuildingMac" "PathOfBuildingMac" "PathOfBuilding-Mac-PoE1"
        build_variant "poe2" "PathOfBuilding-PoE2" "Path of Building - PoE2" "ch.spidy.PathOfBuildingMacPoE2" "PathOfBuildingMacPoE2" "PathOfBuilding-Mac-PoE2"
        ;;
    *)
        echo "Usage: $0 [poe1|poe2|all] [x86_64|arm64] [--clean]"
        exit 1
        ;;
esac

echo "============================================================"
echo "All requested builds completed:"
find stage -name "*.dmg" -exec ls -lh {} +
