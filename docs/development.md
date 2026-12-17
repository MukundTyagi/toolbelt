# Development

## Requirements

- macOS 14 or later to run; **Xcode 26** (macOS 26 SDK) to build, because the launcher uses Liquid Glass where it is available.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`. The Xcode project is generated from `project.yml` and is not checked in.
- Optional: `ffmpeg` (`brew install ffmpeg`) for WebM, MP3 and size-targeted video shrinking, and for the media test fixtures.

## Build, install, test

```bash
xcodegen generate                 # writes Toolbelt.xcodeproj
Scripts/install.sh                # Release build → ~/Applications/Toolbelt.app, then relaunches it
xcodebuild test -scheme Toolbelt -derivedDataPath .build ENABLE_DEBUG_DYLIB=NO
```

- Run `xcodegen generate` again whenever you add, move or delete a source file.
- Tests generate their own fixtures at run time. The launcher suites use the real database in `~/Library/Application Support/Toolbelt`; every row they add is named "Toolbelt Test…" and removed afterwards.
- `ENABLE_DEBUG_DYLIB=NO` matters: with the debug dylib, a failing assertion can hang XCTest's symbolication and look like a stuck test.
- The AI tests use a mocked network layer, so they need no API key and send nothing.

## Code signing and permissions

Toolbelt needs Accessibility and Input Monitoring, and macOS ties those grants to the app's code signature.

- Out of the box the build is **ad-hoc signed** (`Config/Signing.xcconfig`). It builds on any Mac, but the signature changes on every build, so macOS asks for the permissions again after each rebuild.
- To keep your grants, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and put your own certificate in it (`security find-identity -v -p codesigning` lists them). A free Apple ID "Apple Development" certificate is enough. `Local.xcconfig` is gitignored.
- Entitlements are plain files: `Sources/Toolbelt.entitlements` for the GitHub build and `Sources/Toolbelt-AppStore.entitlements` for the sandboxed Mac App Store build. A new capability usually belongs in both.
- The Mac App Store build (scheme `Toolbelt App Store`) is covered in [app-store.md](app-store.md).

## Making a release

```bash
Scripts/release.sh
```

The script archives a universal Release copy, signs it with the team's Developer ID Application certificate, has Apple notarize it, staples the ticket and packs it into `dist/Toolbelt-<version>.dmg` with a shortcut to Applications. It prints the SHA-256 for the release notes. It needs `DEVELOPMENT_TEAM` in `Config/Local.xcconfig` and Xcode signed in to that team (paid Apple Developer Program, Account Holder or Admin); Xcode creates the certificate and talks to the notary service with that account, so no password or API key goes in the script. Notarizing usually takes a few minutes.

Without a paid account, `Scripts/release.sh --adhoc` makes an ad-hoc signed disk image instead. People then have to approve it once in System Settings → Privacy & Security → Open Anyway.

1. Set `MARKETING_VERSION` (and raise `CURRENT_PROJECT_VERSION`) in `project.yml`, and move the Unreleased notes in `CHANGELOG.md` under the new version.
2. Commit, then run the script from a clean checkout of that commit.
3. Tag the commit `v<version>`, push the tag, and attach the disk image to a GitHub release.

## Adding a module

Each tool is a `ToolModule` (`Sources/App/ToolModule.swift`) registered with the `ModuleHost`: it gets a start/stop lifecycle, a settings pane and menu items. Menu Bar, File Wheel, Launcher and Finder Tools are the four that exist. Inside the launcher, new features are usually a `LauncherPage` plus a command in `Providers/CommandsProvider.swift`, and new cards subclass `LauncherWidget`.

## Layout

```
Sources/App/                  app delegate, module host, settings window, debug snapshot
Sources/Core/                 hotkey (Carbon), permissions, toast HUD, logging
Sources/Modules/MenuBar/      status items, divider, hide/show logic
Sources/Modules/FileWheel/
  Trigger/                    CGEventTap fn / right-⌥ monitor, trigger settings
  Hit/                        Finder hit testing via Accessibility
  Wheel/                      radial panel, geometry, SwiftUI view
  Actions/                    wheel contents per file kind, runner, output naming
  Engines/                    Image, PDF, Media, Doc, Vision, Misc, WebP, Shrink
Sources/Modules/FinderTools/  module, settings, Transfers window
  Transfer/                   copy/move engine (resume, checksums), Compress, job queue
Extensions/FinderSync/        Finder Sync extension (forwards menu picks as toolbelt://finder URLs)
  Engines/Shrink/             size-targeted compressors (adapted from Compressaton)
  UI/                         metadata editor
Sources/Modules/Launcher/
  Core/                       SQLite store, settings, hooks into other modules
  Search/                     item model, fuzzy matcher, ranker
  Calculator/                 expression parser, units, currency, time zones, date math
  Providers/                  apps, commands, file search
  UI/                         controller (search, keys, pages, actions), panel, SwiftUI views
  Widgets/                    12-unit layout, widget base + templates, built-in widgets
  Keyboard/                   one event tap for snippets, double-tap and Hyper key; text insertion; hidutil remap
  Clipboard/                  history engine (all pasteboard types, OCR/QR) and its page + widget
  Snippets/                   placeholders, keyword matcher, expander, importers, snippets page
  Quicklinks/                 quicklinks, inline arguments, favicons
  Windows/                    window geometry (pure) and the Accessibility mover, layouts
  Emoji/                      emoji and symbol catalog, grid page
  Scripts/                    script commands (Raycast-compatible metadata)
  AI/                         Claude and Ollama clients, Quick AI, chat window, AI commands, Markdown view
  Notes/  Focus/  Dictation/  Translator/  Screenshots/  Themes/  Sync/
Config/                       code-signing xcconfig (ad-hoc by default)
Tests/ToolbeltTests/          XCTest suites; fixtures are generated at run time
```

## Debug URL scheme

Toolbelt has no Dock icon and its panels close when they lose focus, which makes it awkward to drive from a script. These URLs open, steer and inspect it (`open -g "toolbelt://…"`). They are how the screenshots and most manual checks are done.

| URL | Does |
|---|---|
| `toolbelt://wheel` | Wheel for the file under the pointer |
| `toolbelt://wheel?path=/abs/file` | Wheel for a given file (no Accessibility needed) |
| `toolbelt://debug-highlight?top=0&child=2` | Freeze the open wheel on a slice |
| `toolbelt://debug-pick` | Run the highlighted slice |
| `toolbelt://snapshot?dir=/abs/dir` | Write every visible Toolbelt window to PNGs |
| `toolbelt://settings?pane=filewheel` | Open Settings on a pane |
| `toolbelt://undo` | Undo the last in-place file change (also in the menu) |
| `toolbelt://diagnostics?out=/abs/file.json` | Permissions, key-tap health, last hit test, open latency |
| `toolbelt://debug-hitscan?x0=&y0=&x1=&y1=&step=&out=` | Hit-test a grid of screen points (AX coords) and write what each resolves to |
| `toolbelt://debug-ax?x=&y=&out=` | Dump the accessibility tree under a point |
| `toolbelt://launcher?query=2%2B2` | Open the launcher with a query (`&page=manage-widgets\|files\|calc-history`) |
| `toolbelt://launcher-key?name=up,cmdk` | Press launcher keys: up down left right enter esc cmdk tab cmdplus cmdminus space cmdp cmdshiftp cmdenter optenter shiftenter |
| `toolbelt://launcher-debug?out=/abs/file.json` | Launcher state: sections, selection, actions, widgets, latencies, hotkey status |
| `toolbelt://launcher-hide` | Close the launcher |
| `toolbelt://launcher?page=clipboard\|snippets\|quicklinks\|emoji` | Open a launcher page |
| `toolbelt://launcher?page=screenshots\|themes\|translate\|ai-commands\|focus\|notes\|ai-chat` | Open an M3 page or window (`&query=` for screenshots and translate) |
| `toolbelt://launcher-reload` | Re-read snippets, quicklinks, script commands and script widgets |
| `toolbelt://launcher-window?cmd=leftHalf&out=/abs/file.json` | Run a window command on the front window; write before/after frames |
