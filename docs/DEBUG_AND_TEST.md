# 调试与语言包更新测试指南

本文档说明如何控制原生更新调试开关，以及如何在 macOS、Windows、Linux 三端验证语言包自动检查、下载与热重载流程。

## 1. 原生更新 Debug 开关 (`debug_native_update`)

默认情况下，三端（macOS / Windows / Linux）均禁用原生上游 `UpdateCheck` 的文件覆盖逻辑，确保：
- `--keep-trees` 裁剪掉的旧赛季 `TreeData` 不会被重新下载回本地；
- 本地注入的 i18n 脚本不会被覆盖；
- 三端点击左下角「检查更新」时表现完全一致。

如需排查原生 `UpdateCheck.lua` 行为，可通过以下任一方式开启 Debug 模式：

### 方式 A：使用跨平台辅助脚本（推荐）

```bash
# 查看当前配置状态（debug_native_update、当前语言、本地词典版本号）
python3 scripts/toggle-debug-update.py status

# 一键切换 Debug 开关
python3 scripts/toggle-debug-update.py toggle

# 显式开启 / 关闭（支持 --game=poe1|poe2|all）
python3 scripts/toggle-debug-update.py on --game=poe2
python3 scripts/toggle-debug-update.py off --game=poe2
```

### 方式 B：通过环境变量临时开启（不修改配置文件）

- **macOS / Linux**:
  ```bash
  POB_DEBUG_NATIVE_UPDATE=1 open "stage/poe2/macos-\$(uname -m)/Path of Building - PoE2.app"
  ```
- **Windows (PowerShell)**:
  ```powershell
  \$env:POB_DEBUG_NATIVE_UPDATE="1"; .\PathOfBuilding.exe
  ```

---

## 2. 语言包下载与更新测试流程

### 步骤 1：关闭 PoB 并降级本地 `data_num`

退出正在运行的 Path of Building，执行以下脚本将本地 `prefs.json` 中的 `data_num` 设为旧版本号（默认 `28`）并启用 `zh-rCN`：

```bash
python3 scripts/toggle-debug-update.py test-pack --game=poe2 --data-num=28 --locale=zh-rCN

# 如需模拟新用户冷启动首次下载（清空本地 Data/ 目录并将 data_num 归零）：
python3 scripts/toggle-debug-update.py test-pack --game=poe2 --clean-data --locale=zh-rCN
```

*(如需手动修改，配置文件位于以下路径：)*
- **macOS**: `~/Library/Application Support/PathOfBuildingMacPoE2/pob-i18n/prefs.json`
- **Windows**: `%APPDATA%\Path of Building - PoE2\pob-i18n\prefs.json`
- **Linux**: `~/.local/share/Path of Building - PoE2/pob-i18n/prefs.json`

### 步骤 2：启动 PoB 观察预下载与更新日志

1. 启动 Path of Building，等待联网检查完成：
   - 左下角按钮显示紧凑进度 `下载语言包 0%` → `100%`；
   - 下载完成后按钮自动变为绿色的 **「更新已就绪」**。
2. 点击 **「更新已就绪」** 打开原生更新日志弹窗：
   - 列表合并展示 **`Language Pack data-XX`** 更新说明且长文本自动折行不破框。
3. 点击弹窗底部 **「更新」** 按钮：
   - 进程内通过 LuaJIT FFI `zlib` 完成解压并热重载词典（无需重启客户端）；
   - 左下角弹出本地化 Toast 提示 **「语言包已更新 / 已加载 data-XX 词典。」**。
