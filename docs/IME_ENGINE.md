# Engine-side IME / UTF-8 OnChar

## Root cause

GLFW already delivers committed Unicode text on all platforms via
`glfwSetCharCallback` → `sys->core->KeyEvent(codepoint, KE_CHAR)`.

The bug was in SimpleGraphic `ui_main.cpp` `CallKeyHandler`:

```cpp
if (key < 128)
    lua_pushfstring(L, "%c", key);
else
    lua_pushstring(L, NameForKey(key));  // → "?" for any unknown key / codepoint
```

CJK / Hangul codepoints are ≥ 128, so Lua `launch.OnChar` always saw `"?"`.
That is why `i18n/platform/mac.lua` swizzled Cocoa `insertText:` and substituted
queued UTF-8 when `key == "?"`.

Windows IME (TSF / WM_IME_COMPOSITION) and Linux IBus/Fcitx are handled **inside
GLFW**; SimpleGraphic does not need a second composition path if UTF-8 reaches Lua.

## Fix (SimpleGraphic)

Patch: `docs/patches/simplegraphic-ui_main-onchar-utf8.patch`

- For `OnChar`, encode the integer codepoint as UTF-8 and `lua_pushlstring`.
- Leave `OnKeyDown` / `OnKeyUp` on the existing `KEY_*` / `NameForKey` path.

Apply inside the SimpleGraphic submodule (or your `cross-platform` fork).

**Recommended** (CRLF-safe; `ui_main.cpp` is checked in with Windows line endings):

```bash
# from PathOfBuilding-i18n repo root
python3 docs/patches/apply-onchar-utf8.py SimpleGraphic/ui_main.cpp
```

The script writes `ui_main.cpp.bak`, is idempotent, and preserves CRLF/LF.

**Alternative** `patch(1)` often fails on this file because of CRLF. If you still want it:

```bash
cd SimpleGraphic
# convert to LF, patch, optionally restore CRLF
dos2unix ui_main.cpp   # or: sed -i 's/\r$//' ui_main.cpp
patch -p1 < ../docs/patches/simplegraphic-ui_main-onchar-utf8.patch
```

Rebuild SimpleGraphic, then reinstall next to the launcher.

## Platform notes

| Platform | After this fix |
|----------|----------------|
| Windows | GLFW char callback + UTF-8 OnChar; standard IME composition works |
| Linux | Same with IBus/Fcitx (ensure `GLFW_IM_MODULE=ibus` only if your GLFW build needs it; modern GLFW uses the system IME by default on X11/Wayland) |
| macOS | Prefer engine fix; keep `i18n/platform/mac.lua` as a fallback if a specific GLFW/Cocoa build still drops non-ASCII in `insertText:` |

## Out of scope (still optional)

- `textBuffer_c::KeyEvent` still inserts a single `char` for the **engine console**; PoB UI does not rely on it for build editing.
- Pre-edit / composition underline UI is not exposed to Lua; only committed characters are.

## Verify

1. Launch with i18n `entry.lua`.
2. Focus any text field, switch to 中文 / 한글 IME, type and commit.
3. Confirm characters appear (not `?`).
4. F2 language UI and search boxes still accept CJK.
