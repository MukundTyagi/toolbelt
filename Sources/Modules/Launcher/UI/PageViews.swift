import AppKit
import SwiftUI
import QuickLookThumbnailing

/// Picks the list, list + preview, or grid body for the current page.
struct PageBody: View {
    @ObservedObject var controller: LauncherController

    var body: some View {
        switch controller.currentPage?.layout ?? .list {
        case .list:
            ResultsList(controller: controller)
        case .preview:
            HStack(spacing: 0) {
                ResultsList(controller: controller)
                    .frame(width: 300)
                Rectangle().fill(Theme.separator).frame(width: 1)
                PreviewPane(item: controller.focus == .list ? controller.selectedItem : nil)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .grid(let columns):
            GridResults(controller: controller, columns: columns)
        case .answer:
            AnswerPane(session: QuickAI.shared)
        }
    }
}

// MARK: - Preview

struct PreviewPane: View {
    let item: SearchItem?

    var body: some View {
        if let preview = item?.preview {
            VStack(spacing: 0) {
                content(preview.body)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if !preview.metadata.isEmpty {
                    Rectangle().fill(Theme.separator).frame(height: 1)
                    VStack(spacing: 0) {
                        ForEach(Array(preview.metadata.enumerated()), id: \.offset) { i, row in
                            HStack(alignment: .firstTextBaseline) {
                                Text(row.0).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.secondary)
                                Spacer(minLength: 12)
                                Text(row.1).font(.system(size: 12)).foregroundStyle(Color.primary).lineLimit(1).truncationMode(.middle)
                            }
                            .padding(.vertical, 5)
                            if i < preview.metadata.count - 1 { Rectangle().fill(Theme.separator.opacity(0.45)).frame(height: 1) }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, LauncherController.footerHeight + 2)

                }
            }
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private func content(_ body: ItemPreview.Body) -> some View {
        switch body {
        case .text(let text, let mono):
            ScrollView {
                Text(text.count > 20_000 ? String(text.prefix(20_000)) + "\n…" : text)
                    .font(mono ? .system(size: 12, design: .monospaced) : .system(size: 13.5))
                    .lineSpacing(mono ? 1 : 3)
                    .foregroundStyle(Color.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(16)
            }
        case .image(let path):
            PreviewImage(path: path)
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .file(let path):
            FileThumbnail(path: path)
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .color(let color, let label):
            VStack(spacing: 10) {
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .fill(Color(nsColor: color))
                    .frame(width: 150, height: 150)
                    .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.separator))
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
                Text(label).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.primary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .none:
            Color.clear
        }
    }
}

struct PreviewImage: View {
    let path: String
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.rowRadius))
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: path) {
            let p = path
            image = await Task.detached { PreviewImageCache.image(p) }.value
        }
    }
}

enum PreviewImageCache {
    private static let cache = NSCache<NSString, NSImage>()
    static func image(_ path: String) -> NSImage? {
        if let i = cache.object(forKey: path as NSString) { return i }
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                     kCGImageSourceThumbnailMaxPixelSize: 900,
                                                                     kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
        else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(img, forKey: path as NSString)
        return img
    }
}

struct FileThumbnail: View {
    let path: String
    @State private var thumb: NSImage?

    var body: some View {
        Image(nsImage: thumb ?? IconCache.icon(for: path))
            .resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            .frame(maxWidth: 240, maxHeight: 240)
            .task(id: path) {
                let req = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: 240, height: 240),
                                                       scale: 2, representationTypes: .thumbnail)
                thumb = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req).nsImage
            }
    }
}

// MARK: - Grid

struct GridResults: View {
    @ObservedObject var controller: LauncherController
    let columns: Int

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let sections = controller.sections
                    let offsets = offsets(sections)
                    ForEach(Array(sections.enumerated()), id: \.offset) { sIndex, section in
                        if !section.title.isEmpty {
                            SectionHeader(title: section.title, first: sIndex == 0).padding(.leading, -5)
                        }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
                            ForEach(Array(section.items.enumerated()), id: \.offset) { iIndex, item in
                                let flat = offsets[sIndex] + iIndex
                                GridCell(item: item, selected: controller.selection == flat && controller.focus == .list)
                                    .id(flat)
                                    .onTapGesture {
                                        controller.selection = flat
                                        controller.runPrimary()
                                    }
                            }
                        }
                    }
                    Spacer(minLength: LauncherController.footerHeight + 4)
                }
                .padding(.horizontal, 12)
            }
            .onChange(of: controller.selection) { _, new in
                withAnimation(.linear(duration: 0.06)) { proxy.scrollTo(new, anchor: nil) }
            }
        }
    }

    private func offsets(_ sections: [SearchSection]) -> [Int] {
        var out: [Int] = []
        var n = 0
        for s in sections { out.append(n); n += s.items.count }
        return out
    }
}

struct GridCell: View {
    let item: SearchItem
    let selected: Bool

    var body: some View {
        VStack(spacing: 5) {
            ItemIconView(icon: item.icon, size: 38)
                .frame(height: 48)
            Text(item.title)
                .font(.system(size: 10))
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 4)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 80)
        .background {
            if selected { CardFill(radius: Theme.rowRadius + 2, selected: true, outline: Theme.accent) }
            else { CardFill(radius: Theme.rowRadius + 2) }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Dropdown

struct FilterDropdown: View {
    @ObservedObject var controller: LauncherController
    let page: LauncherPage

    var body: some View {
        Menu {
            ForEach(Array(page.filters.enumerated()), id: \.offset) { i, f in
                Button(f) { controller.setPageFilter(i) }
            }
        } label: {
            HStack(spacing: 6) {
                Text(controller.pageFilter).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.primary)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(CardFill(radius: Theme.rowRadius))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("⌘P to switch")
    }
}
