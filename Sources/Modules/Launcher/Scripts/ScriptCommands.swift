import AppKit
import SwiftUI

/// Script Commands in the Raycast format: any executable file with
/// `# @raycast.title`, `@raycast.mode`, `@raycast.argument1…3` etc. comments
/// (`@toolbelt.` works too), run from the scripts folders.
struct ScriptCommand: Equatable {
    enum Mode: String { case fullOutput, compact, silent, inline }

    struct Argument: Equatable {
        var placeholder: String
        var optional: Bool
        var percentEncoded: Bool
        var options: [String]
        var secure: Bool
    }

    var path: String
    var title: String
    var mode: Mode
    var packageName: String?
    var icon: String?
    var description: String?
    var arguments: [Argument]
    var needsConfirmation: Bool
    var refreshTime: TimeInterval?
    var currentDirectory: String?
    var author: String?
    /// `@toolbelt.widget true`: the script feeds a widget card instead of being a command.
    var isWidget = false

    var id: String { "script:" + path }

    /// Parses the metadata block; nil if the file isn't a script command.
    static func parse(path: String, text: String) -> ScriptCommand? {
        var meta: [String: String] = [:]
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false).prefix(80) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let r = line.range(of: #"@(raycast|toolbelt)\.([A-Za-z0-9]+)\s*(.*)$"#, options: .regularExpression) else { continue }
            let body = String(line[r]).drop { $0 != "." }.dropFirst()
            let parts = body.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard let key = parts.first else { continue }
            meta[String(key)] = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
        }
        guard let title = meta["title"], !title.isEmpty else { return nil }
        var args: [Argument] = []
        for i in 1...3 {
            guard let json = meta["argument\(i)"], let d = json.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
            let options = (obj["data"] as? [[String: Any]])?.compactMap { ($0["value"] ?? $0["title"]) as? String } ?? []
            args.append(Argument(placeholder: (obj["placeholder"] as? String) ?? "Argument \(i)",
                                 optional: (obj["optional"] as? Bool) ?? false,
                                 percentEncoded: (obj["percentEncoded"] as? Bool) ?? false,
                                 options: options, secure: (obj["secure"] as? Bool) ?? false))
        }
        func seconds(_ s: String?) -> TimeInterval? {
            guard let s, let n = Double(s.dropLast()) else { return nil }
            switch s.last { case "s": return max(10, n); case "m": return n * 60; case "h": return n * 3600; case "d": return n * 86400; default: return nil }
        }
        return ScriptCommand(path: path, title: title, mode: Mode(rawValue: meta["mode"] ?? "") ?? .fullOutput,
                             packageName: meta["packageName"], icon: meta["icon"], description: meta["description"],
                             arguments: args, needsConfirmation: meta["needsConfirmation"] == "true",
                             refreshTime: seconds(meta["refreshTime"]), currentDirectory: meta["currentDirectoryPath"],
                             author: meta["author"], isWidget: meta["widget"].map { $0.isEmpty || $0 == "true" } ?? false)
    }
}

@MainActor
final class ScriptCommands {
    static let shared = ScriptCommands()

    #if APP_STORE
    /// The sandbox only runs user scripts from ~/Library/Application Scripts/<bundle id>,
    /// which Toolbelt may read but not write: new scripts are saved there through a save panel.
    nonisolated static let defaultFolder: URL = {
        (try? FileManager.default.url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? Sandbox.homeURL.appendingPathComponent("Library/Application Scripts/\(Bundle.main.bundleIdentifier ?? "com.mukund.toolbelt")", isDirectory: true)
    }()
    #else
    static let defaultFolder: URL = {
        let d = LauncherStore.defaultURL.deletingLastPathComponent().appendingPathComponent("Script Commands", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    #endif

    private(set) var commands: [ScriptCommand] = []
    private var inlineOutput: [String: (text: String, date: Date)] = [:]
    private var running: Set<String> = []
    private var scannedAt = Date.distantPast

    func folders(_ settings: LauncherSettings) -> [String] {
        #if APP_STORE
        [Self.defaultFolder.path]
        #else
        [Self.defaultFolder.path] + settings.scriptFolders
        #endif
    }

    func rescan(_ settings: LauncherSettings) {
        var out: [ScriptCommand] = []
        for folder in folders(settings) {
            let url = URL(fileURLWithPath: Sandbox.expandTilde(folder))
            let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
            for f in files where !f.lastPathComponent.hasSuffix(".template") {
                guard let h = try? FileHandle(forReadingFrom: f) else { continue }
                let head = h.readData(ofLength: 8192)
                try? h.close()
                guard let text = String(data: head, encoding: .utf8), let cmd = ScriptCommand.parse(path: f.path, text: text) else { continue }
                out.append(cmd)
            }
        }
        commands = out.sorted { $0.title < $1.title }
        scannedAt = Date()
    }

    func rescanIfStale(_ settings: LauncherSettings) {
        if Date().timeIntervalSince(scannedAt) > 30 { rescan(settings) }
    }

    // MARK: - Items

    func items(controller c: LauncherController) -> [SearchItem] {
        commands.filter { !$0.isWidget }.map { cmd in
            if cmd.mode == .inline { refreshInlineIfNeeded(cmd) }
            let icon: ItemIcon = {
                guard let i = cmd.icon, !i.isEmpty else { return .symbol("terminal", .gray) }
                if i.hasPrefix("http") { return .symbol("terminal", .gray) }
                if i.contains("/") || i.contains(".") {
                    let p = i.hasPrefix("/") ? i : ((cmd.path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(i)
                    if let img = NSImage(contentsOfFile: p) { return .image(img) }
                }
                // An SF Symbol name becomes an icon tile; emoji stay as the author chose.
                if NSImage(systemSymbolName: i, accessibilityDescription: nil) != nil { return .symbol(i, .gray) }
                return .text(i)
            }()
            let subtitle = cmd.mode == .inline ? (inlineOutput[cmd.path]?.text ?? "…") : (cmd.packageName ?? "Script")
            return SearchItem(id: cmd.id, title: cmd.title, subtitle: subtitle, icon: icon, kind: .script,
                              keywords: [cmd.packageName ?? "", "script"].filter { !$0.isEmpty },
                              actions: [
                                LauncherAction("Run Script", symbol: "play") { c in c.runScript(cmd) },
                                LauncherAction("Edit Script", symbol: "pencil", shortcut: .cmd("e")) { _ in
                                    NSWorkspace.shared.open(URL(fileURLWithPath: cmd.path))
                                },
                                LauncherAction("Show in Finder", symbol: "folder", shortcut: .cmdShift("f")) { _ in
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cmd.path)])
                                },
                                LauncherAction("Copy Path", symbol: "doc.on.doc", shortcut: .cmdShift("c")) { c in c.copyToClipboard(cmd.path, label: cmd.path) },
                              ])
        }
    }

    private func refreshInlineIfNeeded(_ cmd: ScriptCommand) {
        let interval = cmd.refreshTime ?? 600
        if let last = inlineOutput[cmd.path], Date().timeIntervalSince(last.date) < interval { return }
        guard !running.contains(cmd.path), cmd.arguments.allSatisfy(\.optional) else { return }
        running.insert(cmd.path)
        Task.detached {
            let r = ScriptRunner.run(cmd, arguments: [])
            await MainActor.run {
                self.running.remove(cmd.path)
                let line = r.output.split(separator: "\n").first.map(String.init) ?? (r.status == 0 ? "" : "Failed")
                self.inlineOutput[cmd.path] = (ANSI.strip(line), Date())
            }
        }
    }

    /// Writes a starter script and returns its path.
    func createTemplate(title: String, language: String) -> URL? {
        let slug = title.lowercased().replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let ext: String, shebang: String, comment: String, body: String
        switch language {
        case "python": ext = "py"; shebang = "#!/usr/bin/env python3"; comment = "#"; body = "import sys\n\nprint(\"Hello \" + (sys.argv[1] if len(sys.argv) > 1 else \"world\"))"
        case "node": ext = "js"; shebang = "#!/usr/bin/env node"; comment = "//"; body = "console.log(`Hello ${process.argv[2] ?? 'world'}`)"
        case "applescript": ext = "applescript"; shebang = "#!/usr/bin/osascript"; comment = "#"; body = "on run argv\n  return \"Hello \" & (item 1 of argv)\nend run"
        default: ext = "sh"; shebang = "#!/bin/bash"; comment = "#"; body = "echo \"Hello ${1:-world}\""
        }
        let text = """
        \(shebang)

        \(comment) Required parameters:
        \(comment) @raycast.schemaVersion 1
        \(comment) @raycast.title \(title)
        \(comment) @raycast.mode compact

        \(comment) Optional parameters:
        \(comment) @raycast.icon terminal
        \(comment) @raycast.argument1 { "type": "text", "placeholder": "Name", "optional": true }
        \(comment) @raycast.packageName My Scripts

        \(body)

        """
        let fileName = "\(slug.isEmpty ? "script" : slug).\(ext)"
        #if APP_STORE
        let panel = NSSavePanel()
        panel.directoryURL = Self.defaultFolder
        panel.nameFieldStringValue = fileName
        panel.message = "Save the script here, in Toolbelt's Application Scripts folder: it's the only place the Mac App Store version can run scripts from."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        #else
        let url = Self.defaultFolder.appendingPathComponent(fileName)
        guard !FileManager.default.fileExists(atPath: url.path) else { return url }
        #endif
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        } catch { return nil }
    }
}

enum ScriptRunner {
    struct Result { var status: Int32; var output: String; var error: String }

    #if APP_STORE
    /// Sandboxed: scripts run outside the sandbox through NSUserUnixTask, which
    /// only accepts executables in the Application Scripts folder.
    static func run(_ cmd: ScriptCommand, arguments: [String], timeout: TimeInterval = 60) -> Result {
        let url = URL(fileURLWithPath: cmd.path)
        guard FileManager.default.isExecutableFile(atPath: cmd.path) else {
            return Result(status: -1, output: "", error: "Make the script executable: chmod +x \"\(url.lastPathComponent)\"")
        }
        let task: NSUserUnixTask
        do { task = try NSUserUnixTask(url: url) } catch {
            return Result(status: -1, output: "", error: "Scripts must be in Toolbelt's Application Scripts folder (\(Sandbox.abbreviate(ScriptCommands.defaultFolder.path))).")
        }
        let out = Pipe(), err = Pipe()
        task.standardOutput = out.fileHandleForWriting
        task.standardError = err.fileHandleForWriting
        // FileHandle.nullDevice can't cross to the task's XPC service (it throws); a real /dev/null can.
        task.standardInput = FileHandle(forReadingAtPath: "/dev/null")
        var outData = Data(), errData = Data()
        let group = DispatchGroup()
        group.enter(); DispatchQueue.global().async { outData = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter(); DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        let done = DispatchSemaphore(value: 0)
        let failure = LockedBox<Error?>(nil)
        task.execute(withArguments: arguments) { error in failure.value = error; done.signal() }
        let finished = done.wait(timeout: .now() + timeout) == .success
        // Our copies of the write ends keep the readers waiting until closed.
        try? out.fileHandleForWriting.close()
        try? err.fileHandleForWriting.close()
        _ = group.wait(timeout: .now() + 2)
        var errText = String(data: errData, encoding: .utf8) ?? ""
        let status: Int32
        if !finished {
            status = -1
            errText += errText.isEmpty ? "Timed out after \(Int(timeout)) s" : ""
        } else if let e = failure.value as NSError? {
            // The exit status only appears in the reason text: "Script task exited with status 3".
            let reason = e.userInfo[NSLocalizedFailureReasonErrorKey] as? String ?? ""
            if let r = reason.range(of: #"status (\d+)"#, options: .regularExpression),
               let n = Int32(reason[r].dropFirst("status ".count)) {
                status = n
            } else {
                status = 1
                if errText.isEmpty { errText = e.localizedDescription }
            }
        } else {
            status = 0
        }
        return Result(status: status, output: String(data: outData, encoding: .utf8) ?? "", error: errText)
    }
    #else
    static func run(_ cmd: ScriptCommand, arguments: [String], timeout: TimeInterval = 60) -> Result {
        let p = Process()
        let fm = FileManager.default
        if fm.isExecutableFile(atPath: cmd.path) {
            p.executableURL = URL(fileURLWithPath: cmd.path)
            p.arguments = arguments
        } else {
            // Not executable: use its shebang, or bash.
            let head = (try? String(contentsOfFile: cmd.path, encoding: .utf8))?.split(separator: "\n").first.map(String.init) ?? ""
            if head.hasPrefix("#!") {
                let parts = head.dropFirst(2).split(separator: " ").map(String.init)
                p.executableURL = URL(fileURLWithPath: parts.first ?? "/bin/bash")
                p.arguments = Array(parts.dropFirst()) + [cmd.path] + arguments
            } else {
                p.executableURL = URL(fileURLWithPath: "/bin/bash")
                p.arguments = [cmd.path] + arguments
            }
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        p.environment = env
        let dir = cmd.currentDirectory.map { Sandbox.expandTilde($0) } ?? (cmd.path as NSString).deletingLastPathComponent
        p.currentDirectoryURL = URL(fileURLWithPath: dir.hasPrefix("/") ? dir : ((cmd.path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(dir))
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return Result(status: -1, output: "", error: error.localizedDescription) }
        let deadline = Date().addingTimeInterval(timeout)
        var outData = Data(), errData = Data()
        let group = DispatchGroup()
        group.enter(); DispatchQueue.global().async { outData = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter(); DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate() }
        _ = group.wait(timeout: .now() + 2)
        p.waitUntilExit()
        return Result(status: p.terminationStatus, output: String(data: outData, encoding: .utf8) ?? "",
                      error: String(data: errData, encoding: .utf8) ?? "")
    }
    #endif
}

/// A value shared with a callback on another thread.
final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ value: T) { _value = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}

enum ANSI {
    static func strip(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
    }
}

extension LauncherController {
    func runScript(_ cmd: ScriptCommand, values: [String]? = nil) {
        if values == nil, !cmd.arguments.isEmpty {
            stayOpen()
            let specs = cmd.arguments.enumerated().map { i, a in
                Placeholders.ArgumentSpec(name: a.placeholder.isEmpty ? "argument\(i + 1)" : a.placeholder,
                                          defaultValue: a.optional ? "" : nil, options: a.options)
            }
            askArguments(specs, title: cmd.title, icon: .symbol("terminal", .gray)) { [weak self] dict in
                let vals = zip(specs, cmd.arguments).map { spec, a -> String in
                    let v = dict[spec.name] ?? ""
                    return a.percentEncoded ? (v.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? v) : v
                }
                self?.runScript(cmd, values: vals)
            }
            return
        }
        if cmd.needsConfirmation {
            confirm(title: "Run “\(cmd.title)”?", message: "This script asks to be confirmed before it runs.", button: "Run") {
                // The confirmation closes the launcher; reopen it for scripts that show output.
                DispatchQueue.main.async { [weak self] in
                    if cmd.mode == .fullOutput { self?.show() }
                    self?.executeScript(cmd, values: values ?? [])
                }
            }
            return
        }
        executeScript(cmd, values: values ?? [])
    }

    private func executeScript(_ cmd: ScriptCommand, values: [String]) {
        switch cmd.mode {
        case .fullOutput:
            stayOpen()
            let page = LauncherPage(title: cmd.title, placeholder: "Script output", icon: .symbol("terminal", .gray), kind: .list({ _ in
                let r = await Task.detached { ScriptRunner.run(cmd, arguments: values) }.value
                let text = ANSI.strip(r.output + (r.error.isEmpty ? "" : "\n" + r.error)).trimmingCharacters(in: .newlines)
                let item = SearchItem(id: "script-output", title: r.status == 0 ? "Finished" : "Failed (exit \(r.status))",
                                      icon: .symbol(r.status == 0 ? "checkmark.circle" : "xmark.octagon", r.status == 0 ? .green : .red),
                                      kind: .info,
                                      actions: [
                                        LauncherAction("Copy Output", symbol: "doc.on.doc") { c in c.copyToClipboard(text, label: "Output") },
                                        LauncherAction("Run Again", symbol: "arrow.clockwise", shortcut: .cmd("r")) { c in c.pop(); c.runScript(cmd, values: values) },
                                      ],
                                      preview: ItemPreview(body: .text(text.isEmpty ? "(no output)" : text, monospaced: true),
                                                           metadata: [("Exit status", "\(r.status)"), ("Script", (cmd.path as NSString).lastPathComponent)]))
                return [SearchSection(title: "", items: [item])]
            }), layout: .preview)
            push(page)
        case .compact, .silent, .inline:
            hide()
            Task.detached {
                let r = ScriptRunner.run(cmd, arguments: values)
                let last = ANSI.strip(r.output).split(separator: "\n").last.map(String.init) ?? ""
                await MainActor.run {
                    if r.status != 0 {
                        let e = ANSI.strip(r.error).split(separator: "\n").last.map(String.init) ?? last
                        HUD.shared.failure("\(cmd.title) failed", detail: e)
                    } else if cmd.mode == .compact || cmd.mode == .inline {
                        HUD.shared.success(last.isEmpty ? cmd.title : last)
                    } else if !last.isEmpty {
                        HUD.shared.success(last)
                    }
                }
            }
        }
    }

    func createScriptCommand() {
        push(LauncherPage(title: "Create Script Command", placeholder: "Name the command, e.g. Toggle VPN", icon: .symbol("terminal", .gray),
                          kind: .input(hint: "Creates a Bash script in the Script Commands folder and opens it. Add “python”, “node” or “applescript” in brackets to pick a language: Name (python)") { [weak self] text in
            guard let self, !text.isEmpty else { return "Give the command a name" }
            var title = text, lang = "bash"
            if let r = text.range(of: #"\((bash|python|node|applescript)\)\s*$"#, options: .regularExpression) {
                lang = String(text[r]).trimmingCharacters(in: CharacterSet(charactersIn: "() "))
                title = String(text[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            guard let url = ScriptCommands.shared.createTemplate(title: title, language: lang) else { return "Couldn't create the script" }
            ScriptCommands.shared.rescan(self.settings)
            self.reloadContext()
            NSWorkspace.shared.open(url)
            return "Created \(url.lastPathComponent)"
        }))
    }
}
