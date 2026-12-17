# Changelog

Notable changes to Toolbelt. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- A rebuilt Settings window: a sidebar with search, plus General, Shortcuts, Features, a page per module, Permissions and About.
- Shortcuts: every global shortcut in one list, each recordable, removable and restorable, with a warning when another app holds it. New optional shortcuts for Clipboard History, Search Files, Snippets, Emoji, AI Chat, Dictation, the File Wheel on the Finder selection, Undo, the Finder Tools actions and Settings. The menu bar's ⌥⌘B and the File Wheel's ⌃⌥W can now be changed. Launcher item hotkeys are listed there too.
- Features: switches for each module and for parts of them, such as AI, window management, calculator, notes, focus, translator, emoji, screenshot search, system commands, quicklinks, scripts and dictation. Turned-off features leave search and keep their data.
- Export, import and reset of all settings (Settings → General).
- Keep Awake, a new module in the style of Amphetamine:
  - sessions that last indefinitely, for a while, until a time, while an app runs, or while a file downloads, with or without display sleep;
  - triggers made of conditions: an app, power, battery level, an external display, Wi-Fi, a drive, a schedule, CPU load;
  - a low-battery cutoff, Drive Alive, Keep Me Active, a menu bar icon with an optional countdown, a shortcut, launcher commands and `toolbelt://awake` URLs.
- A website at https://toolbelt.pulse-grid.app with a Privacy Policy, Terms of Use and Support page (source in `site/`). Settings → About links to them.
- Buy Me a Coffee in the Mac App Store version, as an optional in-app purchase.
- The launcher finds apps that ship inside other apps, such as Xcode's Simulator and Instruments.
- Right-clicking a launcher result opens its actions, like ⌘K. Apps gain Show Info in Finder (⌘I) and Show Package Contents (⌥⌘I).
- A sandboxed Mac App Store build (scheme `Toolbelt App Store`, configurations `AppStoreDebug` and `AppStore`), with `Scripts/appstore.sh` to archive and upload it. See [docs/app-store.md](docs/app-store.md).
- In that build: folder access you grant once (Settings → Permissions → Files), scripts run from Toolbelt's Application Scripts folder, and sync through Toolbelt's own iCloud container.
- PRIVACY.md.
- **Finder Tools**, a new module with a Finder Sync extension: a Toolbelt submenu in Finder's right-click menu and a Toolbelt toolbar button with Copy To…, Move To…, Copy Path, Compress, New File, New Folder and Open in Terminal.
- The File Wheel has the Finder Tools actions too: Copy To…, Move To…, Copy Path and Compress on every file, plus Terminal and New File / New Folder on folders.
- Holding fn over anything that isn't a file right-clicks at the pointer, in any app. Settings → File Wheel → "Right-click when not over a file" turns it off.
- A Transfers window for copies, moves and zips: progress, speed, time left, pause, stop. Same-drive copies are APFS clones and moves are renames. Copies can be checked against the original by checksum, and a copy to or from an unplugged drive waits and resumes from the last flushed chunk when the drive is back, even under a new name.

### Changed

- The download is signed with a Developer ID and notarized by Apple, so it opens without the "could not verify" warning and keeps its permissions across updates. `Scripts/release.sh --adhoc` still makes an ad-hoc build without a paid account.
- Home-folder paths now use the real home folder everywhere, so they stay right inside the sandbox.
- The launcher's settings are split into tabs: General, Clipboard, Snippets, Widgets, AI & Voice, Windows, Scripts, Sync & Data.
- The File Wheel's "Shortcut ⌃⌥W" trigger is now "Keyboard shortcut only"; its shortcut works with every trigger.

### Fixed

- File Wheel → Zip on a single file no longer stores it inside a folder named after its parent.

## [0.1.1] - 2026-12-11

### Added

- A downloadable app: each release now has a universal (Apple silicon and Intel) disk image.
- `Scripts/release.sh`, which builds that disk image.
- A Support section in Settings → General with a Buy Me a Coffee button and a link to the repository.

## [0.1.0] - 2026-12-10

First public release.

### Added

- **Menu Bar** module: hide menu-bar icons behind a divider, with an always-hidden section and a ⌥⌘B toggle.
- **File Wheel** module: hold fn over a file in Finder for a radial menu of actions.
  - Images, PDFs, video, audio, documents and archives each get their own actions.
  - Edits happen in place with Undo; conversions make a new file.
  - Unzip for zip, tar, 7z, rar and more.
- **Launcher** module on ⌘Space.
  - Root search for apps, files and commands with fuzzy matching and frecency.
  - Calculator with units, currencies, time zones, dates and percentages.
  - Widget row: weather, next event, schedule, now playing, system, clipboard, notes, focus, AI usage, AI chats, and script widgets.
  - Clipboard history, snippets with dynamic placeholders, quicklinks, window management, emoji picker.
  - Script commands compatible with the Raycast script-command format.
  - Double-tap modifier hotkeys and a Hyper key.
  - AI with an Anthropic API key or local Ollama models: Quick AI, AI Chat, AI commands, usage tracking.
  - On-device dictation and translation.
  - Floating Markdown notes, focus sessions, screenshot search by text.
  - Themes with import and export, and optional iCloud Drive sync.

[Unreleased]: https://github.com/MukundTyagi/toolbelt/compare/v0.1.1...HEAD
[0.1.1]: https://github.com/MukundTyagi/toolbelt/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/MukundTyagi/toolbelt/releases/tag/v0.1.0
