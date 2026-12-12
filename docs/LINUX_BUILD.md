# Linux local build (PathOfBuilding-i18n + SimpleGraphic)

This guide covers a **developer install**: native SimpleGraphic on Linux (from the
`cross-platform` fork / upstream PR #98 lineage), the i18n wrapper launcher, and
how paths relate to PoB’s `runtime/` tree.

End-user packaging (Flatpak / AppImage) is out of scope here.

## Architecture

```
PathOfBuilding-i18n/                 # this wrapper repo
├── entry.lua                        # shared i18n bootstrap
├── i18n/                            # language bridge + platform glue
├── linux/launcher.c                 # dlopen libSimpleGraphic.so → entry.lua
├── SimpleGraphic/                   # submodule: engine (libSimpleGraphic.so)
├── PathOfBuilding/                  # submodule: upstream Lua (PoE1)
└── PathOfBuilding-PoE2/             # optional PoE2 Lua tree
```

At runtime the process is:

1. `PathOfBuilding` (C launcher) loads `libSimpleGraphic.so` from **its own directory**.
2. Sets `SG_BASE_PATH` to that directory (fonts / SimpleGraphic.cfg).
3. Sets `LUA_PATH` / `LUA_CPATH` for PoB `runtime/lua` and `?.so` modules.
4. Calls `RunLuaFileAsWin` with `src/entry.lua` (default) or the script you pass.
5. `entry.lua` loads `i18n/i18n.lua`, then upstream `Launch.lua`.

## Dependencies

### System packages (Debian/Ubuntu example)

```bash
sudo apt update
sudo apt install -y \
  build-essential cmake ninja-build pkg-config git curl \
  libgl1-mesa-dev libgles2-mesa-dev libegl1-mesa-dev \
  libx11-dev libxcursor-dev libxrandr-dev libxinerama-dev libxi-dev \
  libcurl4-openssl-dev
```

Fedora: `gcc g++ cmake ninja-build pkgconf-pkg-config mesa-libGL-devel mesa-libGLES-devel mesa-libEGL-devel libX11-devel libcurl-devel`.

Tooling notes from upstream Linux port:

- GCC ≥ 13 recommended (GCC 15 needs a few `-Wno-*` flags already in the fork).
- CMake ≥ 3.15.
- vcpkg (bundled under `SimpleGraphic/vcpkg`) pulls GLFW, ANGLE, LuaJIT, curl, etc.

### Optional IME

- Install IBus or Fcitx5 for CJK input.
- After the **OnChar UTF-8 engine patch** (`docs/IME_ENGINE.md`), committed text should reach PoB without extra env vars on typical X11/Wayland setups.

## Clone and submodules

```bash
git clone --recursive https://github.com/mibesr/PathOfBuilding-i18n.git
cd PathOfBuilding-i18n
# Ensure SimpleGraphic tracks the cross-platform branch
git -C SimpleGraphic status
```

Apply the OnChar UTF-8 patch if not already merged into your SimpleGraphic fork:

```bash
patch -d SimpleGraphic -p1 < docs/patches/simplegraphic-ui_main-onchar-utf8.patch
# adjust -p if file paths differ
```

## Configure and build

From the **wrapper** repo root (so `PlatformLinux.cmake` can replace the launcher
sources with `linux/launcher.c` that defaults to `entry.lua`):

```bash
cmake -S . -B build-linux -G Ninja \
  -DCMAKE_BUILD_TYPE=Release

cmake --build build-linux -j"$(nproc)"
```

Or build SimpleGraphic alone first (engine only + upstream-style launcher):

```bash
cmake -S SimpleGraphic -B SimpleGraphic/build -G Ninja
cmake --build SimpleGraphic/build -j"$(nproc)"
```

## Install layout vs PoB `runtime/`

Upstream PR #98 installs **into** PathOfBuilding’s `runtime/` directory so fonts
and binaries sit together:

```bash
# Example: install engine + launcher next to upstream runtime assets
cmake --install build-linux --prefix /path/to/PathOfBuilding/runtime
```

Expected layout after install:

```
PathOfBuilding/                    # PoB Lua repo root (or a staging tree)
├── src/
│   ├── Launch.lua                 # upstream
│   ├── entry.lua                  # from i18n wrapper install
│   └── i18n/                      # from i18n wrapper install
├── runtime/
│   ├── PathOfBuilding             # Linux launcher binary
│   ├── libSimpleGraphic.so
│   ├── socket.so  lcurl.so  lua-utf8.so  lzip.so
│   └── SimpleGraphic/
│       ├── Fonts/
│       └── SimpleGraphic.cfg
└── ...
```

Wrapper CMake installs Lua extras (`entry.lua`, `i18n/`) under `POB_RES_DEST`
(default `.` on Linux). Point `--prefix` so that:

- Launcher + `.so` modules land where you run the binary from (often `runtime/`).
- `entry.lua` / `i18n/` land under the tree that becomes cwd / script dir
  (typically `…/src/` next to `Launch.lua`).

### `SG_BASE_PATH`

| Variable | Role |
|----------|------|
| `SG_BASE_PATH` | Directory containing `SimpleGraphic/Fonts/` (and usually the launcher + `libSimpleGraphic.so`). Set automatically by `linux/launcher.c` to the launcher’s directory if unset. |
| `LUA_PATH` | Must include PoB `runtime/lua/?.lua` (launcher sets this from the script path: `src/entry.lua` → parent → `runtime/lua`). |
| `LUA_CPATH` | Must include the directory with `socket.so`, `lcurl.so`, etc. (launcher directory). |

Override only when the binary is not beside the font tree:

```bash
export SG_BASE_PATH=/path/to/runtime
./PathOfBuilding /path/to/src/entry.lua
```

## Run

From the PoB root (directory that contains `src/` and `runtime/`):

```bash
# Default: launcher searches src/entry.lua then Launch.lua
./runtime/PathOfBuilding

# Explicit
./runtime/PathOfBuilding src/entry.lua

# Dev: run from build dir with explicit base path
SG_BASE_PATH=/path/to/runtime \
  /path/to/build-linux/PathOfBuilding /path/to/src/entry.lua
```

Working directory should be the PoB root (or any cwd where relative
`src/entry.lua` resolves); the launcher also tries paths relative to the
executable directory.

## Verify i18n

```bash
# Static checks in the wrapper tree
bash scripts/verify-i18n-layout.sh

# In-app: F2 language UI, type CJK with IME, F4 process line (POSIX getrusage)
```

## Troubleshooting

| Symptom | Check |
|---------|--------|
| `Failed to load …/libSimpleGraphic.so` | Launcher not next to the `.so`; or run from wrong prefix |
| Missing fonts / black UI | `SG_BASE_PATH` does not contain `SimpleGraphic/Fonts` |
| `module 'socket' not found` | `LUA_CPATH` / install of `socket.so` without `lib` prefix |
| OnChar shows `?` | Apply `docs/patches/simplegraphic-ui_main-onchar-utf8.patch` and rebuild |
| `lua_newstate` NULL crash | LuaJIT needs `LUAJIT_ENABLE_GC64` when the `.so` is loaded at high addresses (already in the cross-platform vcpkg port) |

## References

- Upstream Linux port write-up: PathOfBuildingCommunity/PathOfBuilding-SimpleGraphic#98
- IME / OnChar engine fix: `docs/IME_ENGINE.md`
- Wrapper entry bootstrap: root `entry.lua`, `linux/launcher.c`
