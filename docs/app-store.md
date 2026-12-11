# Mac App Store build

Toolbelt ships in two flavours from one codebase:

| | GitHub build | Mac App Store build |
|---|---|---|
| Configurations | `Debug`, `Release` | `AppStoreDebug`, `AppStore` |
| Scheme | `Toolbelt` | `Toolbelt App Store` |
| Sandboxed | No | Yes (`Sources/Toolbelt-AppStore.entitlements`) |
| Compile flag | — | `APP_STORE` |

Code that differs uses `#if APP_STORE` when it must not compile into the
store build, and `Sandbox.isActive` (see `Sources/Core/Sandbox.swift`) when it
only needs to behave differently at run time.

## What changes in the sandbox

- **Files.** The sandbox can see that a file exists but can't open it. The user
  grants folders once (Settings → Permissions → Files, or the prompt the File
  Wheel, file search and screenshot search show). `FolderAccess` keeps them as
  security-scoped bookmarks and reopens them at launch. Granting the home folder
  covers everything in it.
- **Home folder.** `NSHomeDirectory()` points into the container, so code uses
  `Sandbox.home`, `Sandbox.homeURL` and `Sandbox.expandTilde(_:)` instead.
- **Script commands** run through `NSUserUnixTask`, which only accepts
  executables in `~/Library/Application Scripts/com.mukund.toolbelt/`. Toolbelt
  can read that folder but not write it, so Create Script Command saves through
  a save panel. There are no extra script folders.
- **iCloud sync** uses Toolbelt's own iCloud container (`UbiquityContainer`)
  instead of the iCloud Drive folder.
- **Left out:** the Hyper key (hidutil), ffmpeg formats (WebM, MKV, MP3,
  size-targeted video) and the Spotlight ⌘Space check. The default launcher
  hotkey is ⌥Space.
- **Buy Me a Coffee** is an Apple in-app purchase here (`TipJar`, consumable
  `com.mukund.toolbelt.coffee`), not the web link, because of App Review rule
  3.1.1. The button hides itself if the product can't be loaded.
  `Toolbelt.storekit` lets you test it locally: run the `Toolbelt App Store`
  scheme from Xcode.
- **Finder Tools** ships a Finder Sync extension (`com.mukund.toolbelt.finder`,
  always sandboxed, in both builds). It only forwards menu picks to the app as
  `toolbelt://finder` URLs. Automatic signing registers its App ID and profile
  on the first archive. The folder picked in Copy To… / Move To… is allowed by
  the open panel itself; the source folder needs a grant like the File Wheel's.
- **Apple Events** go only to the apps listed under
  `temporary-exception.apple-events`: Finder, System Events, loginwindow and
  five browsers. Add an app there before scripting it.

## Building

```bash
xcodegen generate
xcodebuild -scheme "Toolbelt App Store" -configuration AppStoreDebug -derivedDataPath .build build
```

Run it from `.build/Build/Products/AppStoreDebug/Toolbelt.app`. It shares the
bundle id with the GitHub build, so quit that one first. Its data lives in
`~/Library/Containers/com.mukund.toolbelt/`.

Tests: `xcodebuild test -scheme "Toolbelt App Store" -configuration AppStoreDebug -derivedDataPath .build ENABLE_DEBUG_DYLIB=NO`.

## One-time setup in your Apple Developer account

1. **Agreements.** App Store Connect → Business: accept the Free Apps agreement,
   or the Paid Apps agreement plus tax and banking if Toolbelt will cost money.
2. **App ID and iCloud.** developer.apple.com → Identifiers: register
   `com.mukund.toolbelt` with the iCloud capability (CloudKit/iCloud Documents)
   and a container `iCloud.com.mukund.toolbelt`. Then add these to
   `Sources/Toolbelt-AppStore.entitlements`:
   ```xml
   <key>com.apple.developer.icloud-container-identifiers</key>
   <array><string>iCloud.com.mukund.toolbelt</string></array>
   <key>com.apple.developer.ubiquity-container-identifiers</key>
   <array><string>iCloud.com.mukund.toolbelt</string></array>
   <key>com.apple.developer.icloud-services</key>
   <array><string>CloudDocuments</string></array>
   ```
   These need a provisioning profile, so local `AppStoreDebug` builds then need
   automatic signing too. Without them sync shows as unavailable; nothing else changes.
3. **App record.** App Store Connect → Apps → New App: macOS, name, bundle id
   `com.mukund.toolbelt`, SKU (any string, e.g. `toolbelt-mac`).
4. **Team.** Put `DEVELOPMENT_TEAM = <team ID>` in `Config/Local.xcconfig`.

## Archive and upload

```bash
Scripts/appstore.sh            # archive + export dist/appstore/Toolbelt.pkg
Scripts/appstore.sh --upload   # archive + upload to App Store Connect
```

Xcode's automatic signing creates the Apple Distribution and Mac Installer
Distribution certificates and the store profile the first time. Bump
`CURRENT_PROJECT_VERSION` in `project.yml` before each upload.

## Store listing checklist

- Privacy policy URL: `https://toolbelt.pulse-grid.app/privacy`.
- Support URL: `https://toolbelt.pulse-grid.app/support`. Marketing URL:
  `https://toolbelt.pulse-grid.app`.
- License agreement: custom, pointing to `https://toolbelt.pulse-grid.app/terms`
  (it includes Apple's required terms), or keep Apple's standard EULA.
- In-app purchase: create a **Consumable** with product ID
  `com.mukund.toolbelt.coffee`, reference name "Coffee tip", display name
  "Buy Me a Coffee", price US$9.99 (or US$10.00 if offered), a screenshot of the
  About pane for review, and attach it to the version you submit. The Paid Apps
  agreement, tax and banking forms must be complete first.
- App Privacy: **Data Not Collected** (AI requests go from the Mac straight to
  the provider the user picks, with their own key; Apple handles tip purchases).
- Category: Utilities (Productivity as secondary).
- Screenshots: at least one 2880×1800 (or 1440×900) image; the ones in
  `docs/images` are a starting point.
- Age rating: 4+.

## Notes for App Review

Paste this into App Review Information → Notes:

> Toolbelt is a menu bar utility (no Dock icon): click the toolbelt icon in the
> menu bar, or press ⌥Space for the launcher.
>
> **Accessibility** is used to find the Finder file under the pointer for the
> File Wheel, to move and resize windows on request, and to paste clipboard
> history and snippets into the front app. **Input Monitoring** is used only to
> notice the user holding the fn key (listen-only event tap).
>
> **Apple Events** (temporary exception): Finder, to read the selected files and
> for Empty Trash / Eject; System Events, for the Toggle Dark Mode command; loginwindow,
> for Restart, Shut Down and Log Out (each confirmed by the user first); Safari,
> Chrome, Arc, Brave and Edge, to read the front tab's URL for a snippet
> placeholder and to show a "blocked" page during a focus session the user starts.
>
> **Finder extension:** adds a Toolbelt submenu to Finder's right-click menu and
> an optional toolbar button (Copy To, Move To, Copy Path, Compress, New File,
> New Folder, Open in Terminal). The user turns it on in Settings → Finder Tools.
>
> **Files:** the user grants folders through an open panel; nothing is read
> outside them. Scripts run only from the app's Application Scripts folder.
>
> AI features need the user's own Anthropic API key or a local Ollama server;
> without one they explain how to add it. No account or login exists.
