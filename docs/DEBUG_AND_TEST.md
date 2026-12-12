# 调试与语言包更新测试指南

本文档说明原生更新调试开关的使用方式、macOS / Windows / Linux 三端语言包测试流程，以及底层实现原理。

---

## 1. 测试原理与底层架构

### 1.1 统一更新流水线（Sequential Update Pipeline）
为了避免与 Path of Building 原生更新机制冲突，同时保持三端（macOS / Windows / Linux）一致的用户体验，`i18n/i18n.lua` 通过在 `launch:OnInit` 之后挂载钩子（Hook），将语言包更新无缝融合进左下角原生更新状态机：

1. **检查与顺序预下载（`CheckForUpdate` + `OnFrame` 协调器）**
   - 启动或点击左下角「检查更新」时，调用 `queryLatestPackRelease()` 请求 GitHub Releases API，解析最新的 `data-<N>` 版本号、发布日期与 Release Notes。
   - 若远程版本号大于本地 `prefs.json` 中的 `data_num`（或本地缺失对应语言目录），协调器 `syncSequentialUpdatePipeline()` 会先等待原生 `UpdateCheck` 结束，随后启动后台子脚本（`LaunchSubScript`）将 `.zip` 预下载至用户目录暂存文件，并接管 `launch.updateProgress` 在左下角 `140px` 按钮上展示紧凑进度（`下载语言包 XX%`）。
   - 只有当原生更新（如有）与语言包暂存包**均下载完毕**后，才将 `launch.updateAvailable` 置为 `"normal"`，使左下角按钮亮起绿色的 **「更新已就绪」**。

2. **更新日志合并与防破框折行（`main.OpenUpdatePopup`）**
   - 点击「更新已就绪」打开原生 `800x600` 更新日志弹窗时，钩子自动将 `Language Pack data-XX` 标题及清理后的 Release Notes 追加至 `changeLog.list`。
   - 所有文本行均调用 PoB 原生 `main:WrapString(clean, 14, 730)` 严格按 `730px` 宽度折行，确保文字不会超出 `780px` 滚动列表或遮挡底部按钮。

3. **顺序应用与免重启热重载（`launch.ApplyUpdate`）**
   - 点击弹窗底部「更新」按钮后，立即将按钮置为不可重入的 `语言包更新中...` 状态，并通过后台子脚本解压暂存包、更新 `prefs.data_num` 并删除暂存 zip。
   - 若同时存在原生本体更新，解压完成后自动链式调用原生 `origApplyUpdate` 触发重启；若仅语言包更新，则直接通过 `loadDictionariesAsync` 按帧切片热加载新词典（免重启生效），并在左下角弹出本地化 Toast 提示。

### 1.2 纯进程内 Central Directory 解压（`zlib-ffi`）
- 引擎自带的 C++ `lzip` 绑定仅顺序读取 Local File Header，不支持流式压缩生成的带 `Data Descriptor (0x08)` 标志的 ZIP 包。
- `i18n/i18n_utils.lua` 中的 `extractZip()` 直接通过 LuaJIT `ffi` 调用引擎已链接的 `zlib`（macOS/Linux 为 `z`，Windows 为 `zlib1`），从文件尾部定位 End of Central Directory (`0x06054b50`) 读取精确偏移与压缩大小，在进程内存中完成解压，零外部命令依赖且跨平台行为一致。

### 1.3 跨平台系统抽象层（`i18n/platform/`）
- 所有操作系统差异统一收归于 `i18n/platform/init.lua` 门面之下：
  - **`win.lua`**：通过 Windows API `MultiByteToWideChar` + `_wmkdir` / `_wfopen` 以 UTF-16LE 宽字符建目录与写文件，解决含空格或非 ASCII（中文）用户名路径下的文件创建失败问题；通过 `GetProcessTimes` / `GetProcessMemoryInfo` 采样性能。
  - **`mac.lua`**：解析 `~/Library/Application Support/` 路径、桥接 Cocoa 原生中文输入法（IME）候选框，并通过 `getrusage` 采样性能。
  - **`linux.lua`**：遵循 `XDG_DATA_HOME` 规范解析用户目录，并通过 `getrusage` 采样性能。
- 渲染层（`SimpleGraphic/engine/render/sys_glyph_cache.h`）在三端分别接入系统原生字体栈（macOS CoreText、Windows GDI `Microsoft YaHei UI`、Linux Fontconfig + FreeType2），确保所有 CJK/韩文/西里尔字符均可直接栅格化，不回退为 `[U+XXXX]` 码点。

### 1.4 原生更新拦截与 Debug 开关生效原理
Debug 开关之所以无需重新编译即可在运行时即时切换原生更新行为，依赖以下两层机制的配合：

1. **构建期解锁 `devMode`（`manifest.xml` 属性注入）**
   - PoB 原生 `Launch.lua` 在 `OnInit()` 中检查 `manifest.xml` 的 `<Version>` 节点：若同时缺少 `branch` 和 `platform` 属性，会自动置 `self.devMode = true`，并彻底隐藏左下角更新按钮、跳过启动更新检查。
   - 本项目在构建打包时为 `manifest.xml` 保留了 `branch` 与 `platform` 属性，确保三端运行时的 `launch.devMode` 均为 `false`，使原生更新按钮与 `CheckForUpdate` 调用链处于激活状态。
2. **运行时 `LaunchSubScript` 动态路由（零重编译切换）**
   - 若直接放行原生 `UpdateCheck.lua`，Windows 端（`platform="win32"`）会命中上游清单并把 `--keep-trees` 裁剪掉的旧赛季 `TreeData` 重新下载回来，而 macOS/Linux 因上游无对应 `platform` 节点不会下载，导致三端行为分裂。
   - 因此 `i18n/i18n.lua` 在 `M.onAfterLaunch()` 中包装了全局 `LaunchSubScript`：
     - **关闭状态（默认 `debug_native_update = false`）**：识别到 `UpdateCheck` 子脚本时，将其源码替换为 `return "none"`，使子虚拟机干净退出，三端行为保持完全一致且不破坏资源瘦身；
     - **开启状态（`debug_native_update = true` 或 `POB_DEBUG_NATIVE_UPDATE=1`）**：原样放行 `UpdateCheck.lua` 源码进入子虚拟机。由于第 1 层已解除 `devMode` 锁定，原生检查器会立即连网比对上游 `manifest.xml` 并向控制台打印逐文件校验与缺失警告日志，实现即时开启/关闭调试。

---

## 2. 原生更新 Debug 开关 (`debug_native_update`)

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

## 3. 语言包下载与更新测试流程

### 步骤 1：关闭 PoB 并模拟旧版本或冷启动状态

退出正在运行的 Path of Building，运行辅助脚本修改本地 `prefs.json`：

```bash
# 场景 A：模拟版本落后（将 data_num 设为 28 并启用简体中文，测试增量更新）
python3 scripts/toggle-debug-update.py test-pack --game=poe2 --data-num=28 --locale=zh-rCN

# 场景 B：模拟新用户冷启动首次下载（清空本地 Data/ 目录并将 data_num 归零）
python3 scripts/toggle-debug-update.py test-pack --game=poe2 --clean-data --locale=zh-rCN
```

*(配置文件实际存储路径：)*
- **macOS**: `~/Library/Application Support/PathOfBuildingMacPoE2/pob-i18n/prefs.json`
- **Windows**: `%APPDATA%\Path of Building - PoE2\pob-i18n\prefs.json`
- **Linux**: `~/.local/share/Path of Building - PoE2/pob-i18n/prefs.json`

### 步骤 2：启动 PoB 观察预下载、日志合并与热更新

1. **自动检查与预下载**：启动 Path of Building，等待原生检查完成后，左下角按钮显示紧凑进度 `下载语言包 0%` → `100%`，随后变为绿色的 **「更新已就绪」**。
2. **更新日志合并检查**：点击 **「更新已就绪」** 打开原生更新日志弹窗，确认列表展示 **`Language Pack data-XX`** 更新说明且长文本自动折行不破框。
3. **解压与热重载检查**：点击弹窗底部 **「更新」** 按钮，按钮短暂显示 **`语言包更新中...`** 后恢复为 **「检查更新」**，左下角弹出本地化 Toast 提示 **「语言包已更新 / 已加载 data-XX 词典。」**，界面词典即时刷新且无需重启客户端。
4. **最新状态幂等检查**：在已更新至最新版本号后，再次手动点击 **「检查更新」**，确认提示无可用更新且不重复下载。
