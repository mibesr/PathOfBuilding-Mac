# Changelog

## Unreleased (2026-12-09)

- **Multi-language & CJK/Hangul Support**: Added built-in localization (`简体中文`, `繁體中文`, `한국어`, and `English`) with dynamic CoreText glyph fallback rendering in `SimpleGraphic` and automatic language pack downloads from `PobTools-zh`
- **Localization Hotkeys & Live Diagnostics**:
  - `F2` (or `Ctrl+L` / `Cmd+L`) to open an interactive language selector popup with background streaming download and live in-place progress updates
  - `F3` to check and install language pack updates on demand, with localized status, version verification, and error messages
  - `F4` to log real-time process CPU usage, peak RSS/Lua memory, and translation cache hit counts
- **macOS Native & Third-Party IME Support**: Added Objective-C FFI bridge on `GLFWContentView` (`insertText:replacementRange:`) so Chinese, Korean, and Japanese IME input works directly in search boxes, alongside clipboard reverse-translation on paste
- **Runtime & Bundle Size Optimizations**:
  - Added background passive tree translation cache pre-warming, zero-allocation `DrawString` wrappers, and isolated `displayCache`/`lookupCache`/`idCache` tables for instant search responsiveness
  - Reduced `.dmg` installer sizes by ~60% (to ~200 MB) via relative symlink deduplication of identical `TreeData` assets, configurable legacy tree pruning (`--keep-trees=2`), and Apple `ULFO` (LZFSE) DMG compression
- **Unified Local & CI Build Tooling (`build-local.sh`)**:
  - Added `--list-versions`, `--upgrade[=<version>]`, `--sync-i18n`, `--keep-trees=<N>`, and `--clean` CLI options
  - Unified `.github/workflows` (`_build.yml` and `update-submodules.yml`) to share `build-local.sh` and automatically sync upstream `PobTools-zh` injection scripts (`poecharm_inject.lua`, `inject_poe1.lua`, `inject_poe2.lua`)
  - Extracted `SimpleGraphic` macOS modifications into a clean, CRLF-preserving patch (`macos/patches/simplegraphic-macos.patch`)
## mac-v0.1.4 (2026-08-31)

- Update LuaJIT to the 2026-07-20 v2.1 head (matches upstream SimpleGraphic), adding the compound
  assignment syntax (`+=` etc.) that Path of Building 2.67+ uses — fixes "Error loading main
  script: Modules/Main.lua: '=' expected near '+'" after an in-app update
- Notify in-app when a new version of the Mac app is available, with a download shortcut
  ("Skip This Version" is remembered)

## mac-v0.1.3 (2026-08-04)

- Fix updater (thanks @ocombe)
- Update bundled Path of Building to 2.66.2

## mac-v0.1.2 (2026-05-17)

- Fix failure to boot on some machines due to missing dependency (OpenSSL)

## mac-v0.1.1 (2026-05-06)

- Fix an issue where startup errors would not show in the in-app popup

## mac-v0.1.0 (2026-04-18)

- Initial release
