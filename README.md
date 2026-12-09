# PathOfBuilding-Mac

Unofficial macOS port of Path of Building, an offline build planner for Path of Exile.

## Features

* Faithful port of Path of Building to macOS, with a focus on performance and user experience
* Supports both PoE 1 and PoE 2
* Native Apple Silicon (`arm64`) and Intel (`x86_64`) support
* Built-in multi-language localization (`简体中文`, `繁體中文`, `한국어`, `English`) with native macOS IME support
* Uses same engine as Windows (SimpleGraphic), with Metal backend via ANGLE
* Supports in-app updates (will update to latest version of the official PoB Lua core, i.e. passive tree etc.). The app itself is not auto-updated, but it notifies you when a new release is available.

## System requirements

* macOS 11 (Big Sur) or later
* Apple Silicon (`arm64`) or Intel (`x86_64`) Mac

## Localization & Shortcuts

Press **`F2`** (or **`Ctrl+L`** / **`Cmd+L`**) inside the app to cycle between **English**, **简体中文**, **繁體中文**, and **한국어**. On first switch, the matching language pack is automatically downloaded and cached in your user Application Support directory.

* **`F2` / `Ctrl+L` / `Cmd+L`**: Switch UI & item/passive tree language
* **`F3`**: Check for and install the latest language pack update
* **`F4`**: Print real-time CPU%, memory usage, and translation cache diagnostics to the console (`~`)

## Download

You can download the latest version from the [releases page](https://github.com/stevschmid/PathOfBuilding-Mac/releases).

* `PathOfBuilding-Mac.dmg` is the standalone app for Path of Building (Path of Exile 1).
* `PathOfBuilding-Mac-PoE2.dmg` is the standalone app for Path of Building (Path of Exile 2).

Download, open the DMG, drag the app to your Applications folder, and launch it from there.

## Credits

* [PathOfBuildingCommunity](https://github.com/PathOfBuildingCommunity) for the outstanding work on the upstream project
* [PR #98](https://github.com/PathOfBuildingCommunity/PathOfBuilding-SimpleGraphic/pull/98) by @velomeister for the Linux port that helped kickstart this project
- [PobTools-zh](https://github.com/Hsiung-Shao/PobTools-zh) by [@Hsiung-Shao](https://github.com/Hsiung-Shao) — for the non-invasive Lua localization injection framework and multi-language dictionary datasets (MIT License).

## How to file issues

Please use this [repository](https://github.com/stevschmid/PathOfBuilding-Mac/issues) to report any bugs or suggest features (**do not use the official PoB repo**).
Please include what PathOfBuilding-Mac version you are using, plus your macOS version and which port you use (PoE 1 or PoE 2).

## License

[MIT](https://github.com/stevschmid/PathOfBuilding-Mac/blob/master/LICENSE)

For 3rd-party licenses of Path of Building, see [License.md](https://github.com/PathOfBuildingCommunity/PathOfBuilding/blob/dev/LICENSE.md).

## Localization & Hotkeys (macOS i18n)

Supports real-time hot-switching across **English**, **Simplified Chinese (`zh-rCN`)**, **Traditional Chinese (`zh-rTW`)**, and **Korean (`ko-KR`)**:

| Hotkey | Action |
| :--- | :--- |
| `F2` / `Cmd+L` / `Ctrl+L` | Open the language selector popup; selecting a non-English locale automatically downloads and loads the latest language pack in the background |
| `F3` | Manually check for and download dictionary updates for the active locale (displays the current pack version if already up to date) |
| `F4` | Print localization performance and memory diagnostics (CPU usage, Lua memory, and cache hit counts) to the developer console |

* **Native IME Support**: Includes an Objective-C FFI bridge on `GLFWContentView` for native and third-party CJK/Hangul IME UTF-8 text input, plus automatic reverse translation when pasting localized affixes.
* **Environment Overrides**: Supports `POB_LOCALE` (`en`, `zh-rCN`, `zh-rTW`, `ko-KR`) and `POB_GAME` (`poe1`, `poe2`) to override the default startup locale and game target.
