import AppKit
import SwiftUI
import Quartz

/// The floating launcher window. Non-activating, so the app you were in stays
/// frontmost (paste and window commands act on it) while the panel takes the keyboard.
final class LauncherPanel: NSPanel {
    private weak var controller: LauncherController?

    @MainActor
    init(controller: LauncherController) {
        self.controller = controller
        super.init(contentRect: NSRect(x: 0, y: 0, width: LauncherController.width, height: 500),
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovableByWindowBackground = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        animationBehavior = .utilityWindow
        let host = NSHostingView(rootView: LauncherRootView(controller: controller))
        host.sizingOptions = []
        contentView = host
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    // Quick Look support.
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = controller
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}
}
