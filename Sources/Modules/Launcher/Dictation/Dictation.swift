import AppKit
import AVFoundation
import Speech
import SwiftUI

/// On-device speech to text. Hold the talk key (or run "Dictate"), speak, release:
/// the text is typed into the app in front, optionally tidied up by AI first.
@MainActor
final class Dictation: ObservableObject {
    static let shared = Dictation()

    enum State: Equatable { case idle, starting, listening, finishing, cleaning }
    @Published private(set) var state: State = .idle
    @Published private(set) var transcript = ""
    @Published private(set) var level: Float = 0
    @Published var lastError: String?

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var finalText: String?
    private var pendingStart: DispatchWorkItem?
    private var overlay: NSPanel?
    private var startedAt = Date()

    var settings: LauncherSettings? { LauncherModule.sharedSettings }

    // MARK: Hold key

    func handleHold(_ e: KeyboardHub.HoldEvent) {
        switch e {
        case .down:
            // Wait a moment so a quick tap or a modifier chord doesn't start the mic.
            let work = DispatchWorkItem { [weak self] in self?.start() }
            pendingStart = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        case .up:
            pendingStart?.cancel()
            if state == .listening || state == .starting { finish(insert: true) }
        case .interrupted:
            pendingStart?.cancel()
            if state == .listening || state == .starting { finish(insert: false) }
        }
    }

    /// Start, or finish and insert when already listening (for the launcher command).
    func toggle() {
        if state == .listening || state == .starting { finish(insert: true) } else if state == .idle { start() }
    }

    // MARK: Engine

    func start() {
        guard state == .idle else { return }
        state = .starting
        transcript = ""
        finalText = nil
        lastError = nil
        showOverlay()
        Task {
            guard await self.authorize() else { self.fail(self.lastError ?? "Speech recognition isn't allowed."); return }
            do { try self.begin() } catch { self.fail(error.localizedDescription) }
        }
    }

    private func authorize() async -> Bool {
        let speech: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        guard speech == .authorized else {
            lastError = "Allow Toolbelt under System Settings → Privacy & Security → Speech Recognition."
            return false
        }
        let mic = await AVCaptureDevice.requestAccess(for: .audio)
        if !mic { lastError = "Allow Toolbelt under System Settings → Privacy & Security → Microphone." }
        return mic
    }

    private func begin() throws {
        let localeID = settings?.dictationLocale ?? ""
        let locale = localeID.isEmpty ? Locale.current : Locale(identifier: localeID)
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(), recognizer.isAvailable else {
            throw NSError(domain: "Dictation", code: 1, userInfo: [NSLocalizedDescriptionKey: "Speech recognition isn't available for \(locale.identifier)."])
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        req.contextualStrings = Self.vocabulary(settings?.dictationVocabulary ?? "")
        request = req

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else {
            throw NSError(domain: "Dictation", code: 2, userInfo: [NSLocalizedDescriptionKey: "No microphone is available."])
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak req] buffer, _ in
            req?.append(buffer)
            guard let data = buffer.floatChannelData?[0] else { return }
            let n = Int(buffer.frameLength)
            var sum: Float = 0
            for i in stride(from: 0, to: n, by: 4) { sum += data[i] * data[i] }
            let rms = sqrt(sum / Float(max(1, n / 4)))
            DispatchQueue.main.async { Dictation.shared.level = min(1, rms * 12) }
        }
        engine.prepare()
        try engine.start()
        startedAt = Date()
        state = .listening
        task = recognizer.recognitionTask(with: req) { result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            DispatchQueue.main.async {
                let d = Dictation.shared
                if let text { d.transcript = text }
                if isFinal || error != nil { d.finalText = text ?? d.transcript }
            }
        }
    }

    private func finish(insert: Bool) {
        guard state == .listening || state == .starting else { return }
        state = .finishing
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        level = 0
        Task {
            // Wait briefly for the final result.
            for _ in 0..<15 where self.finalText == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
            self.task?.cancel()
            self.task = nil
            self.request = nil
            var text = (self.finalText ?? self.transcript).trimmingCharacters(in: .whitespacesAndNewlines)
            guard insert, !text.isEmpty else { self.reset(); return }
            if self.settings?.dictationCleanup == true {
                self.state = .cleaning
                text = await self.cleanUp(text)
            }
            self.reset()
            TextInserter.insert(text)
        }
    }

    private func cleanUp(_ text: String) async -> String {
        let model = AIModel.from(key: settings?.aiModel ?? AIModel.defaultModel.key)
        let vocab = Self.vocabulary(settings?.dictationVocabulary ?? "")
        let prompt = """
        Clean up this dictated text: fix punctuation, capitalization and obvious recognition mistakes, and remove filler words \
        ("um", "uh", false starts). Don't change the meaning, add anything, or answer it.\(vocab.isEmpty ? "" : " Spell these terms exactly: \(vocab.joined(separator: ", ")).") \
        Reply with only the cleaned text.

        \(text)
        """
        do {
            let out = try await AIService.shared.complete([AIMessage(role: .user, text: prompt)], model: model, effort: "low", feature: "dictation")
            let t = out.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? text : t
        } catch {
            HUD.shared.failure("AI clean-up failed; inserted the raw text", detail: error.localizedDescription)
            return text
        }
    }

    private func fail(_ message: String) {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        task?.cancel(); task = nil; request = nil
        reset()
        lastError = message
        HUD.shared.failure("Dictation", detail: message)
    }

    private func reset() {
        state = .idle
        level = 0
        hideOverlay()
    }

    static func vocabulary(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == "," || $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    // MARK: Overlay

    private func showOverlay() {
        if overlay == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 64), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = .statusBar
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            p.contentView = NSHostingView(rootView: DictationOverlay(d: self))
            overlay = p
        }
        if let screen = NSScreen.main, let p = overlay {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.midX - p.frame.width / 2, y: f.minY + 70))
        }
        overlay?.orderFrontRegardless()
    }

    private func hideOverlay() { overlay?.orderOut(nil) }
}

struct DictationOverlay: View {
    @ObservedObject var d: Dictation

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.red.opacity(0.18)).frame(width: 34, height: 34).scaleEffect(1 + CGFloat(d.level) * 0.5)
                Image(systemName: d.state == .cleaning ? "sparkles" : "mic.fill").foregroundStyle(.red)
            }
            .animation(.easeOut(duration: 0.1), value: d.level)
            Text(label).font(.system(size: 14)).lineLimit(2).truncationMode(.head)
                .foregroundStyle(d.transcript.isEmpty ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .frame(width: 420, height: 56)
        .floatingPill()
    }

    private var label: String {
        switch d.state {
        case .starting: return "Starting…"
        case .cleaning: return "Tidying up…"
        case .finishing: return d.transcript.isEmpty ? "Finishing…" : d.transcript
        default: return d.transcript.isEmpty ? "Listening…" : d.transcript
        }
    }
}

struct DictationSettingsSection: View {
    @ObservedObject var settings: LauncherSettings
    private var locales: [String] {
        SFSpeechRecognizer.supportedLocales().map(\.identifier).sorted { name($0) < name($1) }
    }
    private func name(_ id: String) -> String { Locale.current.localizedString(forIdentifier: id) ?? id }

    var body: some View {
        Section("Dictation") {
            Picker("Hold to talk", selection: $settings.dictationHoldKey) {
                Text("Off").tag(0)
                Text("Right ⌥ Option").tag(61)
                Text("Right ⌘ Command").tag(54)
                Text("Right ⌃ Control").tag(62)
            }
            Picker("Language", selection: $settings.dictationLocale) {
                Text("System (\(name(Locale.current.identifier)))").tag("")
                ForEach(locales, id: \.self) { Text(name($0)).tag($0) }
            }
            Toggle("Tidy up with AI before inserting", isOn: $settings.dictationCleanup)
            VStack(alignment: .leading, spacing: 4) {
                Text("Words to recognize (names, jargon), separated by commas")
                TextField("Toolbelt, Kubernetes, Anya", text: $settings.dictationVocabulary)
            }
            Text("Hold the key, speak, and let go: the text is typed where your cursor is. Recognition runs on this Mac when the language supports it. Pressing another key while holding cancels, so the key still works as a modifier.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
