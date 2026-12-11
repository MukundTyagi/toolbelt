import AppKit
import CoreWLAN
import SwiftUI

/// Built-in commands: system controls, launcher and Toolbelt commands.
@MainActor
enum CommandsProvider {
    static func items(controller c: LauncherController) -> [SearchItem] {
        var out: [SearchItem] = []
        // Commands that belong to an app show that app's real icon.
        let appIcons: [String: ItemIcon] = [
            "search-files": .app("com.apple.finder", else: .symbol("doc.text.magnifyingglass", .blue)),
            "calc-history": .app("com.apple.calculator", else: .symbol("function", .orange)),
            "launcher-settings": .toolbelt, "toolbelt-settings": .toolbelt, "quit-toolbelt": .toolbelt,
            "system-settings": .app("com.apple.systempreferences", else: .symbol("gearshape.2", .gray)),
            "screen-saver": .app("com.apple.ScreenSaver.Engine", else: .symbol("sparkles.tv", .indigo)),
            "open-trash": .image(NSWorkspace.shared.icon(forFile: (Sandbox.home as NSString).appendingPathComponent(".Trash"))),
            "empty-trash": .image(NSWorkspace.shared.icon(forFile: (Sandbox.home as NSString).appendingPathComponent(".Trash"))),
            "script-folder": .file(ScriptCommands.defaultFolder.path),
        ]
        func cmd(_ id: String, _ title: String, _ symbol: String, _ color: Color = .gray, subtitle: String = "",
                 keywords: [String] = [], actionTitle: String? = nil, more: [LauncherAction] = [],
                 run: @escaping @MainActor (LauncherController) -> Void) {
            out.append(SearchItem(id: "cmd:" + id, title: title, subtitle: subtitle, icon: appIcons[id] ?? .symbol(symbol, color), kind: .command,
                                  keywords: keywords,
                                  actions: [LauncherAction(actionTitle ?? "Run Command", symbol: "return", run: run)] + more))
        }

        // AI
        cmd("ask-ai", "Ask AI", "sparkles", .purple, subtitle: "Quick answer in the launcher", keywords: ["ai", "claude", "chat", "question", "gpt"], actionTitle: "Open Command") { c in
            c.askAI("")
        }
        cmd("ai-chat", "AI Chat", "bubble.left.and.bubble.right.fill", .purple, keywords: ["ai", "claude", "conversation", "ollama"], actionTitle: "Open Chat") { c in
            c.hide(); AIChatWindow.shared.open()
        }
        cmd("new-ai-chat", "New AI Chat", "square.and.pencil", .purple, keywords: ["ai", "claude", "conversation"], actionTitle: "Open Chat") { c in
            c.hide(); AIChatWindow.shared.open(); AIChatWindow.shared.session.load(nil)
        }
        cmd("ai-commands", "Manage AI Commands", "wand.and.stars", .purple, keywords: ["ai", "prompts", "commands"], actionTitle: "Open Command") { c in
            c.openAICommands()
        }
        cmd("ai-model", "Choose AI Model", "cpu", .purple, keywords: ["ai", "claude", "ollama", "model", "sonnet", "opus", "haiku"], actionTitle: "Open Command") { c in
            c.pickAIModel()
        }

        // Speech and language
        cmd("translate", "Translate", "character.bubble", .blue, subtitle: "On this Mac", keywords: ["translation", "language", "spanish", "french"], actionTitle: "Open Command") { c in
            c.openTranslator()
        }
        cmd("dictate", Dictation.shared.state == .idle ? "Start Dictation" : "Stop Dictation", "mic.fill", .red,
            subtitle: "Types what you say into the front app", keywords: ["dictation", "speech", "voice", "talk", "transcribe"]) { c in
            c.hide()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { Dictation.shared.toggle() }
        }

        cmd("search-screenshots", "Search Screenshots", "camera.viewfinder", .teal, keywords: ["screenshot", "ocr", "text", "image", "find"], actionTitle: "Open Command") { c in
            c.openScreenshotSearch()
        }
        cmd("themes", "Change Theme", "paintpalette.fill", .pink, keywords: ["theme", "color", "appearance", "accent"], actionTitle: "Open Command") { c in
            c.openThemes()
        }
        cmd("import-theme", "Import Theme", "square.and.arrow.down", .pink, keywords: ["theme"]) { c in
            c.hide(); _ = ThemeStore.shared.importTheme()
        }
        cmd("sync-now", "Sync with iCloud Drive", "arrow.triangle.2.circlepath.icloud", .blue, subtitle: CloudSync.enabled ? "" : "Turn on in Settings first",
            keywords: ["sync", "icloud", "backup"]) { c in
            c.hide(); CloudSync.syncNow()
        }

        // Notes
        cmd("notes", "Notes", "note.text", .yellow, subtitle: "Floating notes window", keywords: ["notes", "write", "markdown", "scratchpad"], actionTitle: "Open Notes") { c in
            c.hide(); NotesWindow.shared.open()
        }
        cmd("create-note", "Create Note", "square.and.pencil", .yellow, keywords: ["note", "new"], actionTitle: "Create Note") { c in
            c.hide(); NotesWindow.shared.newNote()
        }
        cmd("daily-note", "Daily Note", "calendar", .yellow, keywords: ["note", "journal", "today"], actionTitle: "Open Daily Note") { c in
            c.hide(); NotesWindow.shared.openDaily()
        }
        cmd("search-notes", "Search Notes", "magnifyingglass", .yellow, keywords: ["notes", "find"], actionTitle: "Open Command") { c in
            c.openNotesSearch()
        }
        cmd("deleted-notes", "Recently Deleted Notes", "trash", .yellow, keywords: ["notes", "restore", "trash"], actionTitle: "Open Command") { c in
            c.openNotesSearch(deleted: true)
        }
        cmd("export-notes", "Export Notes", "square.and.arrow.up", .yellow, keywords: ["notes", "markdown", "backup"]) { c in
            c.hide(); NotesWindow.exportAll()
        }

        // Focus
        if FocusManager.shared.isActive {
            cmd("focus-complete", "Complete Focus Session", "checkmark.circle", .red, subtitle: FocusManager.shared.session?.goal ?? "", keywords: ["focus", "stop", "done"]) { c in
                FocusManager.shared.complete(); c.hide()
            }
            cmd("focus-snooze", FocusManager.shared.isSnoozed ? "Resume Focus Blocking" : "Snooze Focus Session", "moon.zzz", .red, keywords: ["focus", "pause", "break"]) { c in
                if FocusManager.shared.isSnoozed { FocusManager.shared.resume() } else { FocusManager.shared.snooze() }
                c.hide()
            }
        } else {
            cmd("focus-start", "Start Focus Session", "target", .red, keywords: ["focus", "pomodoro", "block", "distraction", "timer"], actionTitle: "Open Command") { c in
                c.openStartFocus()
            }
        }
        cmd("focus-settings", "Edit Focus Blocklist", "slider.horizontal.3", .red, keywords: ["focus", "block", "sites", "apps"], actionTitle: "Open Settings") { c in
            c.editFocusConfig()
        }

        // Launcher
        cmd("search-files", "Search Files", "doc.text.magnifyingglass", .blue, keywords: ["find", "finder", "documents"], actionTitle: "Open Command") { c in
            c.openFileSearch()
        }
        cmd("manage-widgets", "Manage Widgets", "square.grid.2x2.fill", .purple, keywords: ["widgets", "cards"], actionTitle: "Open Command") { c in
            c.openManageWidgets()
        }
        cmd("toggle-widgets", c.settings.showWidgets ? "Hide Widgets" : "Show Widgets", "rectangle.slash", .purple, keywords: ["widgets"]) { c in
            c.settings.showWidgets.toggle()
            c.stayOpen()
            c.resetToRoot()
        }
        cmd("calc-history", "Calculator History", "function", .orange, keywords: ["calculator", "math"], actionTitle: "Open Command") { c in
            c.openCalculatorHistory()
        }
        cmd("clipboard-history", "Clipboard History", "doc.on.clipboard.fill", .teal, keywords: ["paste", "copy", "pasteboard"], actionTitle: "Open Command") { c in
            c.openClipboardHistory()
        }
        cmd("search-snippets", "Search Snippets", "text.quote", .orange, keywords: ["text expansion", "templates", "paste"], actionTitle: "Open Command") { c in
            c.openSnippets()
        }
        cmd("create-snippet", "Create Snippet", "plus.bubble.fill", .orange, keywords: ["text expansion", "new"]) { c in c.createSnippet(text: "") }
        cmd("import-snippets", "Import Snippets", "square.and.arrow.down", .orange, keywords: ["espanso", "alfred", "text replacements"]) { c in
            c.importSnippetsFromFile()
        }
        cmd("search-quicklinks", "Search Quicklinks", "link", .blue, keywords: ["bookmarks", "links"], actionTitle: "Open Command") { c in
            c.openQuicklinks()
        }
        cmd("create-quicklink", "Create Quicklink", "link.badge.plus", .blue, keywords: ["bookmark", "new", "link"]) { c in c.createQuicklink() }
        cmd("emoji", "Search Emoji & Symbols", "face.smiling.inverse", .yellow, keywords: ["emoji", "symbols", "smiley", "characters"], actionTitle: "Open Command") { c in
            c.openEmojiPicker()
        }
        cmd("create-script", "Create Script Command", "terminal", .gray, keywords: ["script", "bash", "python"], actionTitle: "Open Command") { c in
            c.createScriptCommand()
        }
        cmd("script-folder", "Open Script Commands Folder", "folder", .gray, keywords: ["scripts"]) { _ in
            NSWorkspace.shared.open(ScriptCommands.defaultFolder)
        }
        cmd("reload-scripts", "Reload Script Commands", "arrow.clockwise", .green, keywords: ["scripts", "refresh"]) { c in
            ScriptCommands.shared.rescan(c.settings)
            c.reloadContext()
            c.showToast("\(ScriptCommands.shared.commands.count) script command\(ScriptCommands.shared.commands.count == 1 ? "" : "s")")
        }
        cmd("launcher-settings", "Launcher Settings", "gearshape", .gray, keywords: ["preferences", "hotkey", "toolbelt"]) { c in
            c.hooks.openSettings("launcher")
        }
        cmd("toolbelt-settings", "Toolbelt Settings", "wrench.and.screwdriver", .gray, keywords: ["preferences"]) { c in
            c.hooks.openSettings(nil)
        }
        cmd("file-wheel-selection", "Open File Wheel for Finder Selection", "circle.dashed", .teal, keywords: ["convert", "compress", "metadata"]) { c in
            c.hooks.openFileWheelForFinderSelection()
        }
        cmd("undo-file-change", "Undo Last File Change", "arrow.uturn.backward", .teal, keywords: ["file wheel", "restore"]) { c in
            c.hooks.undoLastFileChange()
        }
        cmd("quit-toolbelt", "Quit Toolbelt", "power", .gray) { _ in NSApp.terminate(nil) }

        // Keep Awake (only while that module runs)
        if AwakeEngine.shared.isRunning {
            let engine = AwakeEngine.shared
            let awakeWords = ["amphetamine", "caffeinate", "caffeine", "prevent sleep", "insomnia", "awake", "coffee"]
            if engine.isActive {
                cmd("awake-end", "End Keep Awake Session", "cup.and.saucer", .brown, subtitle: engine.session?.summary() ?? "",
                    keywords: awakeWords + ["allow sleep", "stop"], actionTitle: "End Session") { c in
                    engine.endByUser(); c.hide(); HUD.shared.success("Mac can sleep again")
                }
            } else {
                cmd("awake-start", "Keep Awake", "cup.and.saucer.fill", .brown,
                    subtitle: engine.settings.defaultMinutes > 0 ? "For \(AwakeFormat.title(for: TimeInterval(engine.settings.defaultMinutes * 60)))" : "Until you end it",
                    keywords: awakeWords, actionTitle: "Start Session") { c in
                    engine.start(engine.settings.defaultKind); c.hide()
                    if engine.isActive { HUD.shared.success("Keeping your Mac awake", detail: engine.session?.summary() ?? "") }
                }
            }
            cmd("awake-for", "Keep Awake For…", "timer", .brown, subtitle: "2h, 45 min, until 6pm",
                keywords: awakeWords + ["duration", "until", "timer"], actionTitle: "Choose Length") { c in
                c.push(LauncherPage(title: "Keep Awake", placeholder: "How long? e.g. 2h, 90 min, until 6pm", icon: .symbol("cup.and.saucer.fill", .brown),
                                    kind: .input(hint: "Type a length like 45 min, 2h or 1h30m, a time like until 6pm, or “forever”.") { text in
                    guard let kind = AwakeParser.parse(text) else { return "Couldn't read “\(text)”: try 2h or until 6pm" }
                    engine.start(kind)
                    return engine.session.map { "Keeping your Mac awake · \($0.summary())" } ?? "Not started"
                }))
            }
            cmd("awake-settings", "Keep Awake Settings", "gearshape", .gray, keywords: awakeWords + ["triggers", "drive alive"]) { c in
                c.hooks.openSettings("awake")
            }
        }

        // System
        cmd("lock-screen", "Lock Screen", "lock.fill", .gray, keywords: ["lock"]) { _ in SystemControl.lockScreen() }
        cmd("sleep", "Sleep", "moon.zzz.fill", .indigo) { _ in SystemControl.run("/usr/bin/pmset", ["sleepnow"]) }
        cmd("sleep-displays", "Sleep Displays", "display", .indigo, keywords: ["screen off", "monitor"]) { _ in
            SystemControl.run("/usr/bin/pmset", ["displaysleepnow"])
        }
        cmd("restart", "Restart", "arrow.clockwise.circle", .orange, keywords: ["reboot"]) { c in
            c.confirm(title: "Restart your Mac?", message: "Apps will be asked to quit first.", button: "Restart") {
                SystemControl.loginwindow("rrst")
            }
        }
        cmd("shut-down", "Shut Down", "power", .red, keywords: ["power off", "turn off"]) { c in
            c.confirm(title: "Shut down your Mac?", message: "Apps will be asked to quit first.", button: "Shut Down") {
                SystemControl.loginwindow("rsdn")
            }
        }
        cmd("log-out", "Log Out", "rectangle.portrait.and.arrow.right", .orange, keywords: ["sign out"]) { c in
            c.confirm(title: "Log out?", message: "Apps will be asked to quit first.", button: "Log Out") {
                SystemControl.loginwindow("rlgo")
            }
        }
        cmd("empty-trash", "Empty Trash", "trash.slash", .red, keywords: ["bin", "delete"]) { c in
            c.confirm(title: "Empty the Trash?", message: "Items in the Trash are deleted for good. This can't be undone.", button: "Empty Trash") {
                SystemControl.appleScript("tell application \"Finder\" to empty trash")
            }
        }
        cmd("open-trash", "Open Trash", "trash", .gray, keywords: ["bin"]) { _ in
            NSWorkspace.shared.open(Sandbox.homeURL.appendingPathComponent(".Trash"))
        }
        cmd("toggle-dark-mode", "Toggle Dark Mode", "circle.lefthalf.filled", .indigo, keywords: ["appearance", "light mode", "theme"]) { _ in
            SystemControl.appleScript("tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode")
        }
        cmd("volume-up", "Volume Up", "speaker.wave.3.fill", .pink, keywords: ["sound", "louder"]) { c in
            SystemControl.appleScript("set volume output volume ((output volume of (get volume settings)) + 10)")
            c.stayOpen()
        }
        cmd("volume-down", "Volume Down", "speaker.wave.1.fill", .pink, keywords: ["sound", "quieter"]) { c in
            SystemControl.appleScript("set volume output volume ((output volume of (get volume settings)) - 10)")
            c.stayOpen()
        }
        cmd("toggle-mute", "Toggle Mute", "speaker.slash.fill", .pink, keywords: ["sound", "volume", "silence"]) { _ in
            SystemControl.appleScript("set volume output muted (not (output muted of (get volume settings)))")
        }
        cmd("eject-all", "Eject All Disks", "eject.fill", .gray, keywords: ["unmount", "drives"]) { _ in
            SystemControl.appleScript("tell application \"Finder\" to eject (every disk whose ejectable is true)")
            HUD.shared.success("Ejecting disks")
        }
        cmd("hide-all-apps", "Hide All Apps", "eye.slash", .blue, keywords: ["clear desktop", "show desktop"]) { _ in
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.bundleIdentifier != "com.apple.finder" {
                app.hide()
            }
        }
        cmd("quit-all-apps", "Quit All Apps", "xmark.rectangle", .red, keywords: ["close everything"]) { c in
            c.confirm(title: "Quit all apps?", message: "Every open app except Finder is asked to quit. Apps with unsaved work will ask you first.", button: "Quit All") {
                for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular
                    && app.bundleIdentifier != "com.apple.finder" && app != NSRunningApplication.current {
                    app.terminate()
                }
            }
        }
        if let wifi = CWWiFiClient.shared().interface(), let name = wifi.interfaceName {
            let on = wifi.powerOn()
            cmd("toggle-wifi", on ? "Turn Wi-Fi Off" : "Turn Wi-Fi On", on ? "wifi.slash" : "wifi", .blue, keywords: ["wifi", "wireless", "network"]) { _ in
                SystemControl.run("/usr/sbin/networksetup", ["-setairportpower", name, on ? "off" : "on"])
                HUD.shared.success(on ? "Wi-Fi off" : "Wi-Fi on")
            }
        }
        cmd("screen-saver", "Start Screen Saver", "sparkles.tv", .gray) { _ in
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app"))
        }
        cmd("system-settings", "Open System Settings", "gearshape.2", .gray, keywords: ["preferences"]) { _ in
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
        }
        return out
    }
}

enum SystemControl {
    static func run(_ tool: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try? p.run()
    }

    static func appleScript(_ source: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
            if let error {
                let message = error[NSAppleScript.errorMessage] as? String ?? "AppleScript failed"
                DispatchQueue.main.async { HUD.shared.failure("Couldn't run that", detail: message) }
            }
        }
    }

    /// Restart (rrst), shut down (rsdn) or log out (rlgo) through loginwindow,
    /// which asks apps to quit and save as usual.
    static func loginwindow(_ code: String) {
        appleScript("tell application \"loginwindow\" to «event aevt\(code)»")
    }

    /// ⌃⌘Q, the system Lock Screen shortcut.
    static func lockScreen() {
        let src = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: 12, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: 12, keyDown: false)
        down?.flags = [.maskCommand, .maskControl]
        up?.flags = [.maskCommand, .maskControl]
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}
