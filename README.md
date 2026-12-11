<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="Toolbelt icon">
</p>

<h1 align="center">Toolbelt</h1>

<p align="center">
  One free, open-source app that replaces <b>Raycast</b> or <b>Alfred</b>, <b>Bartender</b> and <b>Amphetamine</b>,<br>
  and adds a hold-fn file menu that none of them has.
</p>

<p align="center">
  <a href="https://github.com/MukundTyagi/toolbelt/actions/workflows/ci.yml"><img src="https://github.com/MukundTyagi/toolbelt/actions/workflows/ci.yml/badge.svg" alt="CI status"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-111111?logo=apple&logoColor=white" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white" alt="Swift 5">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-2ea44f" alt="MIT license"></a>
  <a href="https://github.com/MukundTyagi/toolbelt/releases/latest"><img src="https://img.shields.io/github/v/release/MukundTyagi/toolbelt?label=download&color=0A84FF" alt="Download the latest release"></a>
  <a href="https://razorpay.me/@Pulse-grid"><img src="https://img.shields.io/badge/Buy%20me%20a%20coffee-FFDD00?logo=buymeacoffee&logoColor=black" alt="Buy me a coffee"></a>
</p>

<p align="center">
  <img src="docs/images/launcher-widgets.png" width="760" alt="The Toolbelt launcher with its row of live widgets: weather, next event and system stats">
</p>

Most Macs end up running a launcher, a menu-bar manager, a keep-awake app and a handful of converter apps, each with its own settings, its own permissions and often its own subscription. Toolbelt does those jobs in one native app. It is written in Swift, has no account and no telemetry, and almost everything runs on your Mac.

## What it replaces

| If you use | For | Toolbelt has |
|---|---|---|
| **Raycast** or **Alfred** | Launching apps, finding files, calculator, clipboard history, snippets, quicklinks, window snapping, emoji, scripts | The [**Launcher**](#launcher) on ⌘Space. All of it is built in, with nothing extra to install. |
| The paid tier of a launcher | AI, sync, themes, translation | AI on your own API key or a local model, sync through your own iCloud Drive, nine themes, on-device translation and dictation. No subscription. |
| **Bartender** | Hiding menu-bar icons | The [**Menu Bar**](#menu-bar) module: a hidden section, an always-hidden section, show on hover, hide again automatically. |
| Converter and compressor apps | Changing a file's format or size | The [**File Wheel**](#file-wheel): hold fn over a file in Finder. |
| Finder add-ons | New File, Copy To, Move To, Copy Path, Open in Terminal, copies you can pause | [**Finder Tools**](#finder-tools): a Toolbelt submenu in Finder's right-click menu and toolbar. |
| **Amphetamine** or **Caffeine** | Keeping the Mac awake | [**Keep Awake**](#keep-awake): sessions for a while, until a time, while an app runs or a file downloads, triggers, Drive Alive. |

Coming from Raycast? Your script commands run unchanged, because Toolbelt reads the same metadata format.

### What's new here

- **The File Wheel.** Hover a file in Finder, hold **fn**, and a radial menu opens around the pointer: convert, shrink to a size, resize, strip metadata, remove a background, split a PDF, unzip, copy or move with progress. Edits change the file itself and every one has Undo. Hold fn anywhere else and it right-clicks.
- **Script widgets.** Any script that prints a few lines of JSON becomes a live card above your search results.
- **One app.** One settings window, one set of permissions, and each module can be switched off.
- **Open source.** MIT licensed, so you can read what an app with Accessibility access is doing, and change it.

### What it doesn't replace

- An extension store or Alfred workflows. You extend Toolbelt with [scripts](docs/scripts.md), not plugins.
- Bartender's triggers, menu-bar search and bar styling. The Menu Bar module only hides and shows icons.
- Team features, or apps for iPhone and Windows.

## Launcher

<table>
  <tr>
    <td width="50%"><img src="docs/images/search-actions.png" alt="Searching for Safari, with its actions open: open, show in Finder, copy path, add to favorites, add alias, record hotkey"></td>
    <td width="50%"><img src="docs/images/calculator.png" alt="Typing $120 to eur shows the converted amount"></td>
  </tr>
  <tr>
    <td><b>Launch and act.</b> Find an app, then press ⌘K to give it an alias or its own global hotkey.</td>
    <td><b>Calculator.</b> Maths, units, currencies, time zones and dates as you type.</td>
  </tr>
  <tr>
    <td><img src="docs/images/window-management.png" alt="Typing third lists the window commands: first third, center third, last two thirds and more"></td>
    <td><img src="docs/images/ai-commands.png" alt="The list of built-in AI commands"></td>
  </tr>
  <tr>
    <td><b>Window snapping.</b> Halves, thirds, quarters and saved layouts, by name or by hotkey.</td>
    <td><b>AI commands.</b> Rewrite, summarize or explain the selected text with Claude or a local model.</td>
  </tr>
  <tr>
    <td><img src="docs/images/focus.png" alt="Starting a focus session with a goal and a length"></td>
    <td><img src="docs/images/themes.png" alt="The theme list with nine colour sets"></td>
  </tr>
  <tr>
    <td><b>Focus sessions.</b> Set a goal and a timer; distracting apps and sites are blocked until it ends.</td>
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

## Finder Tools

Right-click in Finder and choose **Toolbelt**, or add the Toolbelt button to Finder's toolbar:

- **Copy To… / Move To…** with a Transfers window: speed, time left, pause and stop. Copies can be checked against the original, and a copy to a drive that gets unplugged waits and carries on when it's plugged back in.
- **Copy Path**, **Compress** (the same zip as Finder's), **New File**, **New Folder** and **Open in Terminal** (Terminal, iTerm, Ghostty, Warp and others).

Turn the extension on once in Settings → Finder Tools. Details are in **[docs/finder-tools.md](docs/finder-tools.md)**.

## Keep Awake

A cup in the menu bar keeps your Mac from sleeping, like Amphetamine:

- **Sessions:** indefinitely, for a length of time, until a time, while an app is running, or while a file downloads. Optionally let the display sleep while the Mac stays awake.
- **Triggers:** stay awake by themselves while all of a trigger's conditions hold: an app running or in front, power adapter or battery, battery level, an external display, a Wi-Fi network, a drive connected, a schedule, or a busy CPU.
- **Safeguards:** end sessions when the battery runs low, and get told when a session ends.
- **Drive Alive** keeps chosen external drives from spinning down, and **Keep Me Active** nudges the pointer so chat apps don't mark you away.
- From the launcher, type `keep awake` or `Keep Awake For…` then `2h` or `until 6pm`. Scripts can use `open "toolbelt://awake?for=2h"`, `?end` or `?toggle`.

A MacBook with its lid closed still sleeps unless it's on power with an external display; that's up to macOS.

## Menu Bar

- **⌘-drag** an icon to the left of the divider to hide it.
- Click the chevron (or press **⌥⌘B**, changeable in Settings → Shortcuts) to show and hide the hidden icons.
- **⌥-click** the chevron to reveal a second, always-hidden section.
- Optional: show the icons when you hover over the chevron, and hide them again automatically.

## Settings

One window for everything: a searchable sidebar with **General** (login item, modules, export, import and reset), **Shortcuts** (every global shortcut, recordable, with conflict warnings), **Features** (switch off any part you don't use), a page per module, **Permissions** and **About**.

## Install

### Download

1. Download the `.dmg` file from the [latest release](https://github.com/MukundTyagi/toolbelt/releases/latest). It runs on Apple silicon and Intel Macs with macOS 14 or later.
2. Open it and drag **Toolbelt** into **Applications**.
3. Open Toolbelt. macOS will say it could not verify the app, because the download is not notarized by Apple (that needs a paid developer account). Click **Done**, then go to **System Settings → Privacy & Security**, scroll down to the message about Toolbelt, and click **Open Anyway**. You only do this once per version.

Toolbelt has no Dock icon; look for it in the menu bar, where its menu has Settings.

If you would rather not trust a download, build it yourself. The result is the same app.

### Build from source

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

The script builds a Release copy, puts it in `~/Applications/Toolbelt.app` and opens it.

### First run

1. **Permissions.** Toolbelt asks for what each feature needs, and Settings → Permissions shows what is granted.

   | Permission | Used for |
   |---|---|
   | Accessibility | Finding the file under the pointer, pasting, moving windows, expanding snippets |
   | Input Monitoring | Seeing the fn key and snippet keywords |
   | Calendar, Location | The schedule and weather widgets (both optional) |
   | Microphone, Speech Recognition | Dictation (optional) |
   | Automation | Controlling Finder, Music and your browser for attachments, now playing and focus (optional) |

2. **⌘Space.** macOS gives ⌘Space to Spotlight. Turn that off in System Settings → Keyboard → Keyboard Shortcuts → Spotlight, or pick another shortcut in Settings → Shortcuts.

3. **Updating.** macOS ties permissions to an app's signature, and the download is ad-hoc signed, so macOS asks for them again after each update. If you build from source, [use your own certificate](docs/development.md#code-signing-and-permissions) to make them stick.

## Privacy

The full [Privacy Policy](https://toolbelt.pulse-grid.app/privacy) and [Terms of Use](https://toolbelt.pulse-grid.app/terms) are on the website. In short: Toolbelt has no analytics and no account. Your clipboard history, notes, snippets and settings stay in `~/Library/Application Support/Toolbelt`. It talks to the network only for these:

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
- [Finder Tools](docs/finder-tools.md): the Finder menu, transfers, checking copies, unplugged drives
- [Script commands and script widgets](docs/scripts.md): extend the launcher with your own scripts
- [Development](docs/development.md): building, signing, tests, code layout, debug URLs
- [Changelog](CHANGELOG.md)

## Status

Toolbelt is at **0.1.1**. It is young and was built for one person's Mac first, so expect rough edges. Not built yet: a window grid overlay, pasting several clips in sequence, and rich-text snippets.

## Support

Toolbelt is free and open source. If it saves you time, you can [buy me a coffee](https://razorpay.me/@Pulse-grid). The same button is in the app under Settings → About; in the Mac App Store version it's an in-app purchase. For help, see [toolbelt.pulse-grid.app/support](https://toolbelt.pulse-grid.app/support).

## Contributing

Bug reports, ideas and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md); it explains how to build, test and send a change. Please report security problems privately, as described in [SECURITY.md](SECURITY.md).

## Credits

- Finder hit testing is adapted from [FinderHover](https://github.com/KoukeNeko/FinderHover) by KoukeNeko (MIT).
- WebP encoding uses [SDWebImageWebPCoder](https://github.com/SDWebImage/SDWebImageWebPCoder) (MIT) and libwebp (BSD).
- Weather data comes from [Open-Meteo](https://open-meteo.com), and exchange rates from the European Central Bank through [Frankfurter](https://frankfurter.dev).
- The radial-menu idea was inspired by [Loop](https://github.com/MrKai77/Loop). None of its code is used.

License texts are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Raycast, Alfred and Bartender are trademarks of their owners. Toolbelt is an independent project; it is not affiliated with or endorsed by them, or by any other app mentioned here.

## License

[MIT](LICENSE) © 2026 Mukund Tyagi
