import AppKit
import SwiftUI

/// Native look: Liquid Glass surfaces, SF Pro, semantic label colours and the user's system accent.
/// Everything follows the system's light or dark appearance.
enum Theme {
    /// Corner radii are concentric: panel → card (panel minus its 8 pt inset) → row → key cap.
    static let panelRadius: CGFloat = 26
    static let cardRadius: CGFloat = 18
    static let rowRadius: CGFloat = 10
    static let capRadius: CGFloat = 5

    static let faint = Color(nsColor: .tertiaryLabelColor)
    static let separator = Color(nsColor: .separatorColor)

    /// System accent caret in the search field; selection uses the system's own highlight.
    static func style(editor: NSTextView?) {
        editor?.insertionPointColor = .controlAccentColor
    }
}

extension View {
    /// A Liquid Glass surface on macOS 26, a matching system material before that.
    @ViewBuilder
    func glassSurface(radius: CGFloat, fallback: NSVisualEffectView.Material = .hudWindow) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(VisualEffect(material: fallback)).clipShape(shape)
        }
    }
}

/// A quiet filled surface inside the glass: cards, buttons, dropdowns.
struct CardFill: View {
    var radius: CGFloat = Theme.cardRadius
    var selected = false
    var outline: Color? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape
            .fill(Color.primary.opacity(selected ? 0.10 : 0.05))
            .overlay { if let outline { shape.strokeBorder(outline, lineWidth: 2) } }
    }
}

/// The highlight behind the selected row, action or grid cell.
struct SelectionFill: View {
    var radius: CGFloat = Theme.rowRadius
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.primary.opacity(0.10))
    }
}

/// A keyboard key hint.
struct KeyCap: View {
    let text: String
    init(_ text: String, primary: Bool = false) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(minWidth: 20, minHeight: 20)
            .padding(.horizontal, text.count > 1 ? 5 : 0)
            .background(RoundedRectangle(cornerRadius: Theme.capRadius, style: .continuous).fill(Color.primary.opacity(0.08)))
    }
}

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}

extension ItemIcon {
    /// The real icon of an installed app, or `fallback` when it isn't installed.
    static func app(_ bundleID: String, else fallback: ItemIcon) -> ItemIcon {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) { return .file(url.path) }
        return fallback
    }

    /// The default web browser's icon.
    static func browser(else fallback: ItemIcon) -> ItemIcon {
        if let url = URL(string: "https://example.com"), let app = NSWorkspace.shared.urlForApplication(toOpen: url) { return .file(app.path) }
        return fallback
    }

    /// A website's own icon (fetched from the site once and cached), else `fallback`.
    @MainActor
    static func site(_ host: String, else fallback: ItemIcon) -> ItemIcon {
        if let img = Favicons.cached(host) { return .image(img) }
        Favicons.fetch(host)
        return fallback
    }

    /// Toolbelt's own app icon.
    static var toolbelt: ItemIcon { .file(Bundle.main.bundlePath) }
}

/// A coloured squircle with a white glyph, drawn the way macOS draws its settings icons.
struct SymbolTile: View {
    let name: String
    let color: Color
    let size: CGFloat

    var body: some View {
        let base = color == .gray ? Color(nsColor: NSColor(srgbRed: 0.47, green: 0.49, blue: 0.53, alpha: 1)) : color
        let shape = RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)
        Image(systemName: name)
            .font(.system(size: size * 0.5, weight: .semibold))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                shape.fill(base)
                    .overlay(shape.fill(LinearGradient(colors: [Color.white.opacity(0.22), Color.black.opacity(0.12)],
                                                       startPoint: .top, endPoint: .bottom)))
            )
            .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
    }
}

extension View {
    /// A control floating over content: glass with a slightly raised fill and a hairline edge.
    func floatingPill() -> some View {
        self
            .background(Capsule().fill(Color(nsColor: .windowBackgroundColor).opacity(0.72)))
            .background(Capsule().fill(Color.primary.opacity(0.06)))
            .glassSurface(radius: 17, fallback: .popover)
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.22), radius: 10, y: 3)
    }
}
