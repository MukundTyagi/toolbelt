import AppKit
import SwiftUI

// MARK: - Root

struct LauncherRootView: View {
    @ObservedObject var controller: LauncherController
    @ObservedObject var settings: LauncherSettings
    @ObservedObject var widgets: WidgetHost
    @ObservedObject private var theme = ThemeStore.shared

    init(controller: LauncherController) {
        self.controller = controller
        self.settings = controller.settings
        self.widgets = controller.widgets
    }

    var body: some View {
        VStack(spacing: 0) {
            if #available(macOS 15.0, *) { TranslationHost() }
            SearchBar(controller: controller)
                .frame(height: LauncherController.barHeight)
            if controller.showsWidgetRow {
                WidgetRowView(controller: controller, host: widgets)
                    .frame(height: LauncherController.widgetsHeight)
            }
            if controller.showsList {
                PageBody(controller: controller)
                    .frame(height: controller.listHeight)
                    .overlay(alignment: .bottom) { FooterBar(controller: controller) }
            }
        }
        .frame(width: LauncherController.width, height: controller.preferredHeight, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.28))
        .background(theme.current.tintColor?.opacity(theme.current.tintOpacity) ?? .clear)
        .clipShape(RoundedRectangle(cornerRadius: Theme.panelRadius, style: .continuous))
        .glassSurface(radius: Theme.panelRadius)
        .tint(theme.current.accentColor)
        .overlay(alignment: .bottomTrailing) {
            if controller.actionPanelOpen {
                ActionPanelView(controller: controller)
                    .padding(.trailing, LauncherController.rowInset)
                    .padding(.bottom, LauncherController.footerHeight)
                    .transition(.opacity.combined(with: .offset(y: 6)))
            }
        }
        .overlay {
            if let req = controller.confirmRequest {
                ConfirmView(request: req, controller: controller)
            }
        }
        .animation(.easeOut(duration: 0.12), value: controller.actionPanelOpen)
        .onChange(of: controller.preferredHeight) { _, _ in controller.updatePanelHeight() }
        .onChange(of: settings.showWidgets) { _, _ in controller.updatePanelHeight() }
        .onChange(of: settings.compactMode) { _, _ in controller.updatePanelHeight() }
        .onChange(of: widgets.layout) { _, _ in controller.updatePanelHeight() }
    }

}

// MARK: - Search bar

struct SearchBar: View {
    @ObservedObject var controller: LauncherController

    var body: some View {
        HStack(spacing: 10) {
            if let page = controller.currentPage {
                Button { controller.pop() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color.secondary)
                        .frame(width: 26, height: 26)
                        .background(CardFill(radius: Theme.rowRadius))
                }
                .buttonStyle(.plain)
                .help("Back (esc)")
                ItemIconView(icon: page.icon, size: 22)
                Text(page.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Rectangle().fill(Theme.separator).frame(width: 1, height: 22)
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color.secondary)
                    .frame(width: LauncherController.iconSize)
                    .padding(.trailing, LauncherController.textColumn - LauncherController.iconColumn - LauncherController.iconSize - 10)
            }
            SearchField(controller: controller)
            if controller.isSearchingFiles {
                Text("Searching files")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.faint)
            }
            if let page = controller.currentPage, !page.filters.isEmpty {
                FilterDropdown(controller: controller, page: page)
            }
            if case .recordHotkey = controller.currentPage?.kind {
                HStack(spacing: 4) { KeyCap("⌫"); Text("removes").foregroundStyle(Theme.faint); KeyCap("esc"); Text("cancels").foregroundStyle(Theme.faint) }
                    .font(.system(size: 11.5))
            }
        }
        .padding(.leading, LauncherController.iconColumn)
        .padding(.trailing, 18)
    }
}

/// An AppKit text field so the launcher controls focus and keys precisely.
struct SearchField: NSViewRepresentable {
    @ObservedObject var controller: LauncherController

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }

    func makeNSView(context: Context) -> NSTextField {
        let f = LauncherTextField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = NSFont.systemFont(ofSize: 20)
        f.textColor = NSColor.labelColor
        f.delegate = context.coordinator
        f.cell?.lineBreakMode = .byTruncatingTail
        f.cell?.isScrollable = true
        controller.searchField = f
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        if f.stringValue != controller.query { f.stringValue = controller.query }
        let placeholder = controller.currentPage?.placeholder ?? "Search apps, files and commands, or calculate"
        if f.placeholderString != placeholder {
            f.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
                .foregroundColor: NSColor.placeholderTextColor, .font: NSFont.systemFont(ofSize: 20)])
            f.placeholderString = placeholder
        }
        let recording: Bool = { if case .recordHotkey = controller.currentPage?.kind { return true }; return false }()
        f.isEditable = !recording
        Theme.style(editor: f.currentEditor() as? NSTextView)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let controller: LauncherController
        init(controller: LauncherController) { self.controller = controller }
        func controlTextDidChange(_ obj: Notification) {
            guard let f = obj.object as? NSTextField else { return }
            MainActor.assumeIsolated { controller.query = f.stringValue }
        }
        func controlTextDidBeginEditing(_ obj: Notification) {
            guard let f = obj.object as? NSTextField else { return }
            Theme.style(editor: f.currentEditor() as? NSTextView)
        }
    }
}

final class LauncherTextField: NSTextField {
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        Theme.style(editor: currentEditor() as? NSTextView)
        return ok
    }
}

// MARK: - Results

struct SectionHeader: View {
    let title: String
    let first: Bool
    var body: some View {
        Text(title)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Color.secondary)
            .padding(.leading, LauncherController.iconColumn - LauncherController.rowInset)
            .padding(.top, first ? 4 : 16)
            .padding(.bottom, 6)
    }
}

struct ResultsList: View {
    @ObservedObject var controller: LauncherController

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let sections = controller.sections
                    let offsets = sectionOffsets(sections)
                    ForEach(Array(sections.enumerated()), id: \.offset) { sIndex, section in
                        if !section.title.isEmpty {
                            SectionHeader(title: section.title, first: sIndex == 0)
                        }
                        ForEach(Array(section.items.enumerated()), id: \.offset) { iIndex, item in
                            let flat = offsets[sIndex] + iIndex
                            Group {
                                if let calc = item.calculation {
                                    CalculatorCard(input: calc.input, output: calc.output, detail: calc.detail,
                                                   selected: isSelected(flat))
                                } else {
                                    ResultRow(item: item, selected: isSelected(flat))
                                }
                            }
                            .id(flat)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                controller.focus = .list
                                controller.selection = flat
                                controller.runPrimary()
                            }
                            .overlay(RightClickCatcher {
                                controller.focus = .list
                                controller.selection = flat
                                controller.openActionPanel()
                            })
                        }
                    }
                    Spacer(minLength: LauncherController.footerHeight + 4)
                }
                .padding(.horizontal, LauncherController.rowInset)
            }
            .onChange(of: controller.selection) { _, new in
                withAnimation(.linear(duration: 0.06)) { proxy.scrollTo(new, anchor: nil) }
            }
        }
    }

    private func isSelected(_ flat: Int) -> Bool {
        controller.focus == .list && controller.selection == flat
    }

    private func sectionOffsets(_ sections: [SearchSection]) -> [Int] {
        var out: [Int] = []
        var n = 0
        for s in sections { out.append(n); n += s.items.count }
        return out
    }
}

struct ResultRow: View {
    let item: SearchItem
    let selected: Bool

    var body: some View {
        HStack(spacing: 0) {
            ItemIconView(icon: item.icon, size: LauncherController.iconSize)
                .frame(width: LauncherController.textColumn - LauncherController.iconColumn, alignment: .leading)
            HighlightedText(text: item.title, positions: item.matched)
                .lineLimit(1)
                .layoutPriority(1)
            if !item.subtitle.isEmpty {
                Text(item.subtitle)
                    .font(.system(size: 14))
                    .padding(.leading, 10)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let accessory = item.accessory ?? (item.kind.rawValue.isEmpty ? nil : item.kind.rawValue) {
                Text(accessory)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.leading, LauncherController.iconColumn - LauncherController.rowInset)
        .padding(.trailing, 16)
        .frame(height: LauncherController.rowHeight)
        .background { if selected { SelectionFill() } }
    }
}

/// The title with matched letters in brass.
struct HighlightedText: View {
    let text: String
    let positions: [Int]

    var body: some View {
        if positions.isEmpty {
            Text(text).font(.system(size: 14, weight: .medium)).foregroundStyle(Color.primary)
        } else {
            let set = Set(positions)
            Text(AttributedString(text.enumerated().reduce(into: NSMutableAttributedString()) { result, pair in
                let attrs: [NSAttributedString.Key: Any] = set.contains(pair.offset)
                    ? [.foregroundColor: NSColor.labelColor, .font: NSFont.systemFont(ofSize: 14, weight: .bold)]
                    : [.foregroundColor: NSColor.labelColor, .font: NSFont.systemFont(ofSize: 14, weight: .medium)]
                result.append(NSAttributedString(string: String(pair.element), attributes: attrs))
            }))
        }
    }
}

/// A reading on a gauge: the question on the left, the answer stamped large on the right.
struct CalculatorCard: View {
    let input: String
    let output: String
    let detail: String
    let selected: Bool

    var body: some View {
        HStack(spacing: 0) {
            Text(input).font(.system(size: 17)).foregroundStyle(Color.secondary).lineLimit(1).minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "equal").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.accent)
                .frame(width: 40)
            VStack(alignment: .trailing, spacing: 6) {
                Text(output).font(.system(size: 30, weight: .semibold)).foregroundStyle(Color.primary).lineLimit(1).minimumScaleFactor(0.4).textSelection(.enabled)
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 18)
        .frame(height: 92)
        .background(CardFill(radius: Theme.cardRadius, selected: selected, outline: selected ? Theme.accent.opacity(0.9) : nil))
        .padding(.vertical, 3)
    }
}

// MARK: - Icons

struct ItemIconView: View {
    let icon: ItemIcon
    let size: CGFloat

    var body: some View {
        switch icon {
        case .symbol(let name, let color):
            SymbolTile(name: name, color: color, size: size)
        case .file(let path):
            Image(nsImage: IconCache.icon(for: path))
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        case .image(let img):
            Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).frame(width: size, height: size)
        case .text(let t):
            Text(t).font(.system(size: size * 0.8)).frame(width: size, height: size)
        }
    }
}

enum IconCache {
    private static let cache = NSCache<NSString, NSImage>()
    static func icon(for path: String) -> NSImage {
        if let i = cache.object(forKey: path as NSString) { return i }
        let i = NSWorkspace.shared.icon(forFile: path)
        i.size = NSSize(width: 64, height: 64)
        cache.setObject(i, forKey: path as NSString)
        return i
    }
}

// MARK: - Footer

/// Floating controls over the bottom of the list: a hint on the left when there is one,
/// the primary action and the actions shortcut on the right.
struct FooterBar: View {
    @ObservedObject var controller: LauncherController

    var body: some View {
        HStack(spacing: 8) {
            if let hint = footerHint {
                Text(hint)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .floatingPill()
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                if let primary = primaryTitle {
                    Text(primary).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                    KeyCap("↵")
                    Spacer().frame(width: 6)
                }
                Text("Actions").font(.system(size: 13.5)).foregroundStyle(.secondary)
                HStack(spacing: 3) { KeyCap("⌘"); KeyCap("K") }
            }
            .padding(.leading, 16)
            .padding(.trailing, 7)
            .frame(height: 34)
            .floatingPill()
            .contentShape(Capsule())
            .onTapGesture { controller.runPrimary() }
        }
        .padding(.horizontal, LauncherController.rowInset)
        .padding(.bottom, LauncherController.rowInset)
    }

    private var footerHint: String? {
        if case .widgets(let i) = controller.focus, let w = controller.widgets.active[safe: i] {
            return "\(w.title): arrows move, ⌘+ ⌘− resize, ⌥⌘ arrows reorder"
        }
        return nil
    }

    private var primaryTitle: String? {
        if case .widgets(let i) = controller.focus { return controller.widgets.active[safe: i]?.primaryTitle }
        if let page = controller.currentPage, case .input = page.kind { return "Save" }
        if let page = controller.currentPage, case .recordHotkey = page.kind { return nil }
        return controller.selectedItem?.actions.first?.title
    }
}

// MARK: - Action panel

struct ActionPanelView: View {
    @ObservedObject var controller: LauncherController

    var body: some View {
        let actions = controller.filteredActions
        VStack(alignment: .leading, spacing: 0) {
            Text(controller.panelTitle)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.top, 11)
                .padding(.bottom, 5)
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 1) {
                        ForEach(Array(actions.enumerated()), id: \.offset) { i, a in
                            let destructive = a.style == .destructive
                            HStack(spacing: 10) {
                                Image(systemName: a.symbol)
                                    .font(.system(size: 12))
                                    .frame(width: 18)
                                    .foregroundStyle(destructive ? Color.red : Color.secondary)
                                Text(a.title)
                                    .font(.system(size: 13))
                                    .foregroundStyle(destructive ? Color.red : Color.primary)
                                    .lineLimit(1)
                                Spacer()
                                if i == 0 { KeyCap("↵", primary: true) }
                                else if let s = a.shortcut { KeyCap(s.display) }
                            }
                            .padding(.leading, 11)
                            .padding(.trailing, 8)
                            .frame(height: 31)
                            .background { if i == controller.actionSelection { SelectionFill(radius: 5) } }
                            .contentShape(Rectangle())
                            .onTapGesture { controller.runActionFromPanel(a) }
                            .id(i)
                        }
                        if actions.isEmpty {
                            Text("No actions match").font(.system(size: 12.5)).foregroundStyle(Theme.faint)
                                .frame(maxWidth: .infinity, minHeight: 31)
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .onChange(of: controller.actionSelection) { _, n in proxy.scrollTo(n) }
            }
            .frame(maxHeight: 300)
            Rectangle().fill(Theme.separator).frame(height: 1).padding(.top, 6)
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease").font(.system(size: 11)).foregroundStyle(Theme.faint)
                Text(controller.actionFilter.isEmpty ? "Filter actions" : controller.actionFilter)
                    .font(.system(size: 12.5))
                    .foregroundStyle(controller.actionFilter.isEmpty ? Theme.faint : Color.primary)
                if !controller.actionFilter.isEmpty { Rectangle().fill(Theme.accent).frame(width: 1.5, height: 15) }
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
        }
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .glassSurface(radius: Theme.cardRadius, fallback: .popover)
        .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
    }
}

// MARK: - Confirm

struct ConfirmView: View {
    let request: ConfirmRequest
    @ObservedObject var controller: LauncherController

    var body: some View {
        ZStack {
            Color.black.opacity(0.25)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(.yellow)
                    Text(request.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.primary)
                }
                Text(request.message).font(.system(size: 12.5)).foregroundStyle(Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button { controller.confirmRequest = nil } label: {
                        HStack(spacing: 8) { Text("Cancel").foregroundStyle(Color.primary); KeyCap("esc") }
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(CardFill(radius: Theme.rowRadius))
                    }
                    .buttonStyle(.plain)
                    Button {
                        controller.confirmRequest = nil
                        request.run()
                        controller.hide()
                    } label: {
                        HStack(spacing: 8) {
                            Text(request.button).fontWeight(.semibold).foregroundStyle(.white)
                            Text("↵").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                        }
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous).fill(Color.red))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)
            }
            .padding(20)
            .frame(width: 380)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius + 4, style: .continuous))
            .glassSurface(radius: Theme.cardRadius + 4, fallback: .popover)
            .shadow(color: .black.opacity(0.2), radius: 20, y: 8)
        }
    }
}


/// Catches right-clicks (and ⌃-clicks) only; every other click passes through.
struct RightClickCatcher: NSViewRepresentable {
    let action: () -> Void

    final class CatcherView: NSView {
        var action: (() -> Void)?

        private static func isSecondary(_ event: NSEvent?) -> Bool {
            guard let event else { return false }
            switch event.type {
            case .rightMouseDown, .rightMouseUp: return true
            case .leftMouseDown, .leftMouseUp: return event.modifierFlags.contains(.control)
            default: return false
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            Self.isSecondary(NSApp.currentEvent) ? super.hitTest(point) : nil
        }

        override func rightMouseDown(with event: NSEvent) { action?() }
        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) { action?() } else { super.mouseDown(with: event) }
        }
        override func menu(for event: NSEvent) -> NSMenu? { nil }
    }

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.action = action
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) { view.action = action }
}
