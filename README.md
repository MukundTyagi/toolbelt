<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="Toolbelt icon">
</p>

<h1 align="center">Toolbelt</h1>

<p align="center">
  A keyboard launcher, a radial file menu and a menu-bar tidier for macOS,<br>
  in one small native app.
</p>

<p align="center">
  <a href="https://github.com/MukundTyagi/toolbelt/actions/workflows/ci.yml"><img src="https://github.com/MukundTyagi/toolbelt/actions/workflows/ci.yml/badge.svg" alt="CI status"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-111111?logo=apple&logoColor=white" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white" alt="Swift 5">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-2ea44f" alt="MIT license"></a>
</p>

<p align="center">
  <img src="docs/images/launcher-widgets.png" width="760" alt="The Toolbelt launcher with its row of live widgets: weather, next event and system stats">
</p>

Toolbelt is written in Swift with SwiftUI and AppKit. It has no Electron, no account and no telemetry, and almost everything runs on your Mac. It is made of three modules that you can switch on and off separately.

| Module | What it does |
|---|---|
| [**Launcher**](#launcher) | **⌘Space** opens one search for apps, files, commands and maths, with live widgets above the results. Clipboard history, snippets, window management, notes, AI and more live inside it. |
| [**File Wheel**](#file-wheel) | Hover a file in Finder, **hold fn**, and a radial menu opens around the pointer: convert, shrink, resize, strip metadata, unzip. |
| [**Menu Bar**](#menu-bar) | Hides the menu-bar icons you don't need behind a divider and shows them again with a click. |

## Launcher

<table>
  <tr>
    <td width="50%"><img src="docs/images/calculator.png" alt="Typing $120 to eur shows the converted amount"></td>
    <td width="50%"><img src="docs/images/ai-commands.png" alt="The list of built-in AI commands"></td>
  </tr>
  <tr>
    <td><b>Calculator.</b> Maths, units, currencies, time zones and dates as you type.</td>
    <td><b>AI commands.</b> Rewrite, summarize or explain the selected text with Claude or a local model.</td>
  </tr>
  <tr>
    <td><img src="docs/images/emoji.png" alt="The emoji and symbol picker grid"></td>
    <td><img src="docs/images/themes.png" alt="The theme list with nine colour sets"></td>
  </tr>
  <tr>
    <td><b>Emoji and symbols.</b> Search, pin, pick a skin tone, paste.</td>
    <td><b>Themes.</b> Nine colour sets; import and export your own.</td>
  </tr>
</table>

**Search**
- Apps, files, system commands and your own shortcuts in one ranked list that learns what you pick.
- A calculator that understands `15% of 240`, `5 ft 11 in to cm`, `$120 to eur`, `3pm london in delhi` and `days until 25 dec`.
- Every result has actions under **⌘K**: aliases, per-item global hotkeys, favorites, Quick Look, and more.

**Widgets**
- Up to four live cards above the results: weather, next event, schedule, now playing, system stats, clipboard, notes, focus, AI usage.
- Driven from the keyboard: ↑ enters the row, ←/→ move, ⌘+/⌘- resize, ⌥⌘←/→ reorder.
- [Write your own](docs/scripts.md#script-widgets) with a script that prints a few lines of JSON.

**Productivity**
- **Clipboard history** with images, files, colours, pins, and text recognition in images.
- **Snippets** that expand as you type, with placeholders for dates, the clipboard and arguments.
- **Quicklinks**, **window management** (halves, thirds, quarters, saved layouts), and an **emoji picker**.
- **Script commands** in bash, Python, Node or AppleScript. The metadata format matches Raycast's script commands, so existing scripts run unchanged.
- **Notes** in a floating Markdown window, **focus sessions** that block distracting apps and sites, and **screenshot search** by the text inside them.

**AI** (optional)
- Works with your own [Anthropic API key](https://console.anthropic.com/) or with local models through [Ollama](https://ollama.com). Nothing is sent anywhere until you set one up.
- **Quick AI**: type a question, press ⇥, read the answer in place. **AI Chat** keeps longer conversations with projects and attachments.
- **Dictation** and **translation** run on-device with Apple's speech and translation frameworks.

The full list, with every shortcut, is in **[docs/launcher.md](docs/launcher.md)**.

## File Wheel

<p align="center">
  <img src="docs/images/file-wheel.png" width="620" alt="The File Wheel open on an image, with the Convert slice fanned out into formats">
</p>

Hold **fn** over a file in Finder or on the Desktop. Point at a slice and let go.

| File | What you can do |
|---|---|
| Images | Convert (PNG, JPEG, HEIC, WebP, AVIF, TIFF, PDF, icon), shrink to a size, resize, strip or edit metadata, remove the background, copy the text |
| PDFs | Split, merge, shrink, export pages as images, copy the text |
| Video and audio | Convert, shrink, extract audio, grab a frame |
| Archives | Unzip here, unzip and trash, unzip to a folder |

- Edits change the file itself, and every one has an **Undo** button.
- Select several files first to act on all of them, for example to merge PDFs.
- Everything uses Apple's frameworks. `ffmpeg` is optional and only adds a few formats.

Details and the reliability notes are in **[docs/file-wheel.md](docs/file-wheel.md)**.

## Menu Bar

- **⌘-drag** an icon to the left of the divider to hide it.
- Click the chevron (or press **⌥⌘B**) to show and hide the hidden icons.
- **⌥-click** the chevron to reveal a second, always-hidden section.

## Install

There is no prebuilt download yet, so you build it yourself. It takes a few minutes.

**You need** macOS 14 or later, Xcode 26, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
```

```bash
git clone https://github.com/MukundTyagi/toolbelt.git && cd toolbelt
```

```bash
Scripts/install.sh
```

The script builds a Release copy, puts it in `~/Applications/Toolbelt.app` and opens it. Toolbelt has no Dock icon; look for it in the menu bar, where its menu has Settings.

### First run

1. **Permissions.** Toolbelt asks for what each feature needs, and Settings → Permissions shows what is granted.

   | Permission | Used for |
   |---|---|
   | Accessibility | Finding the file under the pointer, pasting, moving windows, expanding snippets |
   | Input Monitoring | Seeing the fn key and snippet keywords |
   | Calendar, Location | The schedule and weather widgets (both optional) |
   | Microphone, Speech Recognition | Dictation (optional) |
   | Automation | Controlling Finder, Music and your browser for attachments, now playing and focus (optional) |

2. **⌘Space.** macOS gives ⌘Space to Spotlight. Turn that off in System Settings → Keyboard → Keyboard Shortcuts → Spotlight, or pick another hotkey in Settings → Launcher.

3. **Rebuilding.** The default build is ad-hoc signed, so macOS asks for permissions again after every rebuild. [Use your own certificate](docs/development.md#code-signing-and-permissions) to make them stick.

## Privacy

Toolbelt has no analytics and no account. Your clipboard history, notes, snippets and settings stay in `~/Library/Application Support/Toolbelt`. It talks to the network only for these:

| Request | Goes to | When |
|---|---|---|
| Weather | [Open-Meteo](https://open-meteo.com) | The weather widget is in your row |
| Exchange rates | [Frankfurter](https://frankfurter.dev) (ECB rates) | Once a day, for currency maths |
| Site icons | The site itself | You add a quicklink |
| AI requests | Anthropic, or Ollama on your own Mac | You have set up AI and you ask it something |
| Sync | Your own iCloud Drive | You turn sync on |

Your Anthropic API key is stored in the macOS Keychain.

## Documentation

- [Launcher](docs/launcher.md): every feature and shortcut
- [File Wheel](docs/file-wheel.md): actions by file type, and how it stays reliable
- [Script commands and script widgets](docs/scripts.md): extend the launcher with your own scripts
- [Development](docs/development.md): building, signing, tests, code layout, debug URLs
- [Changelog](CHANGELOG.md)

## Status

Toolbelt is at **0.1.0**. It is young and was built for one person's Mac first, so expect rough edges. Not built yet: a window grid overlay, pasting several clips in sequence, and rich-text snippets.

## Contributing

Bug reports, ideas and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md); it explains how to build, test and send a change. Please report security problems privately, as described in [SECURITY.md](SECURITY.md).

## Credits

- Finder hit testing is adapted from [FinderHover](https://github.com/KoukeNeko/FinderHover) by KoukeNeko (MIT).
- WebP encoding uses [SDWebImageWebPCoder](https://github.com/SDWebImage/SDWebImageWebPCoder) (MIT) and libwebp (BSD).
- Weather data comes from [Open-Meteo](https://open-meteo.com), and exchange rates from the European Central Bank through [Frankfurter](https://frankfurter.dev).
- The radial-menu idea was inspired by [Loop](https://github.com/MrKai77/Loop). None of its code is used.

License texts are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Toolbelt is an independent project and is not affiliated with Raycast, Loop or any other app mentioned here.

## License

[MIT](LICENSE) © 2026 Mukund Tyagi
