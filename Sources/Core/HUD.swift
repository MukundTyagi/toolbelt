import AppKit
import SwiftUI

/// A small floating toast near the bottom of the screen the pointer is on.
/// Shows progress while a file action runs, then the result with a Reveal button.
@MainActor
final class HUD {
    static let shared = HUD()

    enum Style { case working, success, partial, failure }

    final class Model: ObservableObject {
        @Published var style: Style = .working
        @Published var title = ""
        @Published var detail = ""
        @Published var revealURLs: [URL] = []
        @Published var undo: (() -> Void)?
        @Published var cancel: (() -> Void)?
    }

    private let model = Model()
    private var panel: NSPanel?
    private var dismissWork: DispatchWorkItem?

    private init() {}

    func working(_ title: String, detail: String = "", cancel: (() -> Void)? = nil) {
        show(style: .working, title: title, detail: detail, reveal: [], cancel: cancel, autoHide: nil)
    }

    /// Updates the progress text if that job's toast is still showing.
    func updateWorking(_ title: String, detail: String) {
        guard model.style == .working, model.title == title else { return }
        model.detail = detail
    }

    /// Some files worked, some didn't.
    func partial(_ title: String, detail: String, reveal: [URL], undo: (() -> Void)? = nil) {
        show(style: .partial, title: title, detail: detail, reveal: reveal, undo: undo, autoHide: 9)
    }

    func success(_ title: String, detail: String = "", reveal: [URL] = [], undo: (() -> Void)? = nil) {
        show(style: .success, title: title, detail: detail, reveal: reveal, undo: undo,
             autoHide: undo != nil ? 8 : (reveal.isEmpty ? 2.5 : 5))
    }

    func failure(_ title: String, detail: String = "") {
        show(style: .failure, title: title, detail: detail, reveal: [], autoHide: 6)
    }

    func hide() {
        dismissWork?.cancel()
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak panel] in
            Task { @MainActor in panel?.orderOut(nil) }
        })
    }

    private func show(style: Style, title: String, detail: String, reveal: [URL], undo: (() -> Void)? = nil,
                      cancel: (() -> Void)? = nil, autoHide: TimeInterval?) {
        model.style = style
        model.title = title
        model.detail = detail
        model.revealURLs = reveal
        model.undo = undo
        model.cancel = cancel

        let panel = self.panel ?? makePanel()
        self.panel = panel
        if let content = panel.contentView {
            let size = content.fittingSize
            let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
            let frame = screen?.visibleFrame ?? .zero
            panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.minY + 80,
                                  width: size.width, height: size.height), display: true)
        }
        if !panel.isVisible || panel.alphaValue < 1 {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                panel.animator().alphaValue = 1
            }
        }

        dismissWork?.cancel()
        if let autoHide {
            let work = DispatchWorkItem { [weak self] in self?.hide() }
            dismissWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + autoHide, execute: work)
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 64),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let host = FirstClickHostingView(rootView: HUDView(model: model) { [weak self] in self?.hide() })
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        return panel
    }
}

/// The toast never becomes key, so its buttons must take the very first click.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct HUDView: View {
    @ObservedObject var model: HUD.Model
    var close: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Group {
                switch model.style {
                case .working:
                    ProgressView().controlSize(.small)
                case .success:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .partial:
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.yellow)
                case .failure:
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            .font(.title2)
            .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(model.title).font(.system(size: 13, weight: .semibold))
                if !model.detail.isEmpty {
                    Text(model.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
            .frame(maxWidth: 320, alignment: .leading)

            if model.style == .working, let cancel = model.cancel {
                Button("Cancel") {
                    model.cancel = nil
                    cancel()
                }
                .controlSize(.small)
            }
            if let undo = model.undo {
                Button("Undo") {
                    model.undo = nil
                    undo()
                }
                .controlSize(.small)
            }
            if !model.revealURLs.isEmpty {
                Button("Reveal") {
                    NSWorkspace.shared.activateFileViewerSelecting(model.revealURLs)
                    close()
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .fixedSize()
    }
}
