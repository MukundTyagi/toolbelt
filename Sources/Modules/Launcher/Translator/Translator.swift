import AppKit
import SwiftUI
import NaturalLanguage
#if canImport(Translation)
import Translation
#endif

/// On-device translation with Apple's Translation framework (macOS 15+). Sessions
/// can only be made inside SwiftUI, so an invisible `TranslationHost` in the
/// launcher runs them.
@MainActor
final class Translator: ObservableObject {
    static let shared = Translator()

    struct Result: Equatable { var source: String; var text: String; var from: String; var to: String }

    @Published var result: Result?
    @Published var error: String?
    @Published var busy = false
    /// Set when the language pair isn't downloaded yet: (from, to).
    @Published var needsDownload: (from: String, to: String)?
    /// A `TranslationSession.Configuration` (typed `Any` for macOS 14).
    @Published var configuration: Any?
    private(set) var pendingText = ""
    private var pendingFrom: String?
    private var pendingTo = ""
    weak var controller: LauncherController?

    static var isSupported: Bool { if #available(macOS 15.0, *) { return true } else { return false } }

    /// Common languages for the picker (BCP-47 codes).
    static let languages: [String] = ["en", "es", "fr", "de", "it", "pt-BR", "nl", "pl", "ru", "uk", "tr", "ar", "hi", "id", "th", "vi",
                                      "ja", "ko", "zh-Hans", "zh-Hant"]
    static func name(_ code: String) -> String { Locale.current.localizedString(forIdentifier: code) ?? code }

    static func detect(_ text: String) -> String? {
        let r = NLLanguageRecognizer()
        r.processString(text)
        guard let lang = r.dominantLanguage, lang != .undetermined else { return nil }
        switch lang.rawValue {
        case "zh-Hans", "zh-Hant": return lang.rawValue
        case "pt": return "pt-BR"
        default: return lang.rawValue
        }
    }

    var defaultTarget: String {
        let t = controller?.settings.translateTarget ?? ""
        if !t.isEmpty { return t }
        return Locale.current.language.languageCode?.identifier ?? "en"
    }

    func translate(_ text: String, to target: String? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { result = nil; error = nil; return }
        if let r = result, r.source == trimmed, r.to == (target ?? defaultTarget) { return }
        if needsDownload != nil, trimmed == pendingText, target == nil { return }
        var to = target ?? defaultTarget
        let from = Self.detect(trimmed)
        // Translating into the language it's already in: go to English instead (or Spanish from English).
        if from.map({ $0.prefix(2) == to.prefix(2) }) == true { to = to.hasPrefix("en") ? "es" : "en" }
        pendingText = trimmed
        pendingFrom = from
        pendingTo = to
        error = nil
        needsDownload = nil
        busy = true
        guard #available(macOS 15.0, *) else { error = "Translation needs macOS 15 or later."; busy = false; return }
        // Asking a session to translate a pair that isn't downloaded opens a system sheet that
        // steals focus and closes the launcher, so check first and offer the download instead.
        guard let from else { startSession(from: nil, to: to); return }
        Task { @MainActor in
            let status = await LanguageAvailability().status(from: Locale.Language(identifier: from), to: Locale.Language(identifier: to))
            guard trimmed == self.pendingText else { return }
            switch status {
            case .installed: self.startSession(from: from, to: to)
            case .supported:
                self.busy = false
                self.result = nil
                self.needsDownload = (from, to)
                self.controller?.refreshPage()
            default:
                self.busy = false
                self.result = nil
                self.error = "\(Self.name(from)) to \(Self.name(to)) isn't available for on-device translation."
                self.controller?.refreshPage()
            }
        }
    }

    @available(macOS 15.0, *)
    private func startSession(from: String?, to: String) {
        let cfg = TranslationSession.Configuration(source: from.map { Locale.Language(identifier: $0) }, target: Locale.Language(identifier: to))
        if var existing = configuration as? TranslationSession.Configuration, existing.source == cfg.source, existing.target == cfg.target {
            existing.invalidate()
            configuration = existing
        } else {
            configuration = cfg
        }
    }

    @available(macOS 15.0, *)
    func run(_ session: TranslationSession) async {
        let text = pendingText, to = pendingTo, from = pendingFrom
        do {
            let r = try await session.translate(text)
            guard text == pendingText else { return }
            result = Result(source: text, text: r.targetText, from: r.sourceLanguage.minimalIdentifier, to: to)
            error = nil
        } catch {
            guard text == pendingText else { return }
            result = nil
            self.error = from == nil
                ? "Couldn't tell which language this is. Type a little more."
                : "Couldn't translate \(Self.name(from!)) to \(Self.name(to)). Download the languages in System Settings → General → Language & Region → Translation Languages."
        }
        busy = false
        controller?.refreshPage()
    }
}

@available(macOS 15.0, *)
struct TranslationHost: View {
    @ObservedObject var translator = Translator.shared

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .translationTask(translator.configuration as? TranslationSession.Configuration) { session in
                await translator.run(session)
            }
    }
}

extension LauncherController {
    func openTranslator(_ initial: String = "") {
        let t = Translator.shared
        t.controller = self
        t.result = nil
        t.error = nil
        var page = LauncherPage(title: "Translate", placeholder: "Type or paste text to translate…", icon: .symbol("character.bubble", .blue),
                                kind: .list({ [weak self] q in
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return [] }
            return await MainActor.run { self?.translatorSections(q) ?? [] }
        }))
        page.initialQuery = initial.isEmpty ? (selectionAtOpen ?? "") : initial
        page.layout = .preview
        push(page)
    }

    private func translatorSections(_ q: String) -> [SearchSection] {
        let t = Translator.shared
        guard Translator.isSupported else {
            return [SearchSection(title: "", items: [SearchItem(id: "tr:none", title: "Translation needs macOS 15 or later", icon: .symbol("exclamationmark.triangle", .orange), kind: .info, actions: [])])]
        }
        t.translate(q)
        let target = t.result?.to ?? t.defaultTarget
        let pick = LauncherAction("Change Target Language…", symbol: "globe", shortcut: .cmd("l")) { c in c.pickTranslateTarget(text: q) }
        var items: [SearchItem] = []
        if q.trimmingCharacters(in: .whitespaces).isEmpty {
            items.append(SearchItem(id: "tr:hint", title: "Type to translate into \(Translator.name(target))", subtitle: "Runs on this Mac",
                                    icon: .symbol("character.bubble", .blue), kind: .info, actions: [pick]))
        } else if let d = t.needsDownload {
            let pair = "\(Translator.name(d.from)) and \(Translator.name(d.to))"
            items.append(SearchItem(id: "tr:download", title: "Download \(pair)", icon: .symbol("arrow.down.circle", .blue), kind: .info, actions: [
                LauncherAction("Open Translation Languages", symbol: "gearshape") { c in
                    c.hide()
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension")!)
                },
                pick,
            ], preview: ItemPreview(body: .text("Translation runs entirely on this Mac, so \(pair) need to be downloaded once.\n\nPress ↵ to open Translation Languages in System Settings and download them, then come back here.", monospaced: false),
                                    metadata: [("From", Translator.name(d.from)), ("To", Translator.name(d.to))])))
        } else if let e = t.error {
            items.append(SearchItem(id: "tr:err", title: e, icon: .symbol("exclamationmark.triangle", .orange), kind: .info, actions: [pick]))
        } else if let r = t.result, r.source == q.trimmingCharacters(in: .whitespacesAndNewlines) {
            items.append(SearchItem(id: "tr:result", title: r.text, subtitle: "\(Translator.name(r.from)) → \(Translator.name(r.to))",
                                    icon: .symbol("character.bubble.fill", .blue), kind: .info, actions: [
                LauncherAction("Copy Translation", symbol: "doc.on.doc") { c in c.copyToClipboard(r.text, label: "Translation") },
                LauncherAction("Paste Translation", symbol: "doc.on.clipboard", shortcut: .cmdReturn) { c in c.paste(r.text) },
                LauncherAction("Swap Languages", symbol: "arrow.left.arrow.right", shortcut: .cmd("s")) { c in
                    Translator.shared.result = nil
                    Translator.shared.translate(r.text, to: r.from)
                    c.query = r.text
                },
                pick,
            ], preview: ItemPreview(body: .text(r.text, monospaced: false), metadata: [("From", Translator.name(r.from)), ("To", Translator.name(r.to))])))
        } else {
            items.append(SearchItem(id: "tr:busy", title: "Translating…", icon: .symbol("ellipsis", .gray), kind: .info, actions: [pick]))
        }
        return [SearchSection(title: "", items: items)]
    }

    func pickTranslateTarget(text: String) {
        push(LauncherPage(title: "Translate To", placeholder: "Search languages…", icon: .symbol("globe", .blue), kind: .list({ q in
            let items = Translator.languages
                .filter { q.isEmpty || Translator.name($0).localizedCaseInsensitiveContains(q) }
                .map { code in
                    SearchItem(id: "lang:" + code, title: Translator.name(code), icon: .symbol("globe", .blue), kind: .info,
                               actions: [LauncherAction("Translate to \(Translator.name(code))", symbol: "checkmark") { c in
                                   c.settings.translateTarget = code
                                   Translator.shared.result = nil
                                   c.pop()
                                   c.refreshPage()
                               }])
                }
            return [SearchSection(title: "Languages", items: items)]
        })))
    }
}
