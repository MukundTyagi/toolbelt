import AppKit
import SwiftUI

struct WidgetRowView: View {
    @ObservedObject var controller: LauncherController
    @ObservedObject var host: WidgetHost

    var body: some View {
        GeometryReader { geo in
            let spacing: CGFloat = 8
            let count = host.active.count
            let usable = geo.size.width - spacing * CGFloat(max(0, count - 1))
            HStack(spacing: spacing) {
                ForEach(Array(host.active.enumerated()), id: \.element.id) { i, w in
                    let span = host.layout.spans[safe: i] ?? 3
                    WidgetCardView(widget: w, span: span, focused: controller.focus == .widgets(i))
                        .frame(width: usable * CGFloat(span) / 12)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            controller.focus = .widgets(i)
                            controller.runPrimary()
                        }
                }
            }
        }
        .padding(.horizontal, LauncherController.rowInset + 3)
        .padding(.bottom, 10)
        .animation(.easeOut(duration: 0.18), value: host.layout)
    }
}

struct WidgetCardView: View {
    @ObservedObject var widget: LauncherWidget
    let span: Int
    let focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: widget.symbol).font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(widget.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }
            WidgetTemplateView(template: widget.template, span: span)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(11)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardFill(radius: Theme.cardRadius, selected: focused, outline: focused ? Theme.accent : nil))
    }
}

struct WidgetTemplateView: View {
    let template: WidgetTemplate
    let span: Int

    var body: some View {
        switch template {
        case .loading:
            VStack { Spacer(); ProgressView().controlSize(.small); Spacer() }.frame(maxWidth: .infinity)
        case .empty(let symbol, let message, let hint):
            VStack(alignment: .leading, spacing: 4) {
                Spacer(minLength: 0)
                Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(Theme.faint)
                Text(message).font(.system(size: 12.5, weight: .medium)).lineLimit(2)
                if let hint { Text(hint).font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(2) }
            }
        case .status(let s):
            StatusTemplate(status: s, span: span)
        case .list(let items, let tiles):
            ListTemplate(items: items, tiles: tiles, span: span)
        case .stats(let stats):
            StatsTemplate(stats: stats, span: span)
        case .media(let m):
            MediaTemplate(media: m, span: span)
        case .chart(let c):
            ChartTemplate(chart: c)
        }
    }
}

struct StatusTemplate: View {
    let status: WStatus
    let span: Int

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: status.symbol)
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: span <= 3 ? 18 : 22))
                        .foregroundStyle(status.color)
                    Text(status.headline)
                        .font(.system(size: span <= 3 ? 26 : 30, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
                Text(status.title).font(.system(size: 12.5, weight: .medium)).lineLimit(span <= 3 ? 2 : 1)
                if !status.subtitle.isEmpty {
                    Text(status.subtitle).font(.system(size: 11)).foregroundStyle(Color.secondary).lineLimit(1)
                }
            }
            .frame(minWidth: 0, alignment: .leading)
            if span >= 6, !status.tiles.isEmpty {
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    ForEach(status.tiles.prefix(span >= 9 ? 8 : (span >= 8 ? 6 : 4))) { t in
                        VStack(spacing: 4) {
                            Text(t.label).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.faint)
                            if let sym = t.symbol {
                                Image(systemName: sym).symbolRenderingMode(.hierarchical).font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                            Text(t.value).font(.system(size: 12.5, weight: .semibold))
                        }
                        .frame(minWidth: 38)
                    }
                }
            }
        }
    }
}

struct ListTemplate: View {
    let items: [WItem]
    let tiles: Bool
    let span: Int

    var body: some View {
        let limit = span >= 6 ? 4 : 3
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(items.prefix(limit + 1).enumerated()), id: \.offset) { _, item in
                if item.isHeader {
                    Text(item.title).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.faint)
                } else {
                    HStack(spacing: 6) {
                        if let color = item.color {
                            RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 3, height: 22)
                        } else if let sym = item.symbol {
                            Image(systemName: sym).font(.system(size: 11)).foregroundStyle(Color.secondary).frame(width: 14)
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            Text(item.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            if !item.subtitle.isEmpty {
                                Text(item.subtitle).font(.system(size: 10.5)).foregroundStyle(Color.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        if !item.accessory.isEmpty {
                            Text(item.accessory).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.faint)
                        }
                    }
                }
            }
        }
    }
}

struct StatsTemplate: View {
    let stats: [WStat]
    let span: Int

    var body: some View {
        let shown = Array(stats.prefix(span >= 6 ? 4 : 2))
        HStack(spacing: 10) {
            ForEach(shown) { s in
                VStack(spacing: 5) {
                    ZStack {
                        DialGauge(fraction: s.fraction)
                        Text(s.value).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.6)
                            .padding(6)
                    }
                    .frame(width: 50, height: 50)
                    Text(s.label).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Color.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(maxHeight: .infinity)
    }
}

struct MediaTemplate: View {
    let media: WMedia
    let span: Int

    var body: some View {
        HStack(spacing: 10) {
            if let path = media.appPath, span >= 4 {
                Image(nsImage: IconCache.icon(for: path)).resizable().frame(width: 40, height: 40)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(media.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(media.artist).font(.system(size: 11.5)).foregroundStyle(Color.secondary).lineLimit(1)
                Spacer(minLength: 2)
                HStack(spacing: span >= 4 ? 16 : 10) {
                    Image(systemName: "backward.fill")
                    Image(systemName: media.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 15)).foregroundStyle(Theme.accent)
                    Image(systemName: "forward.fill")
                }
                .font(.system(size: 12))
                .foregroundStyle(Color.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}

struct ChartTemplate: View {
    let chart: WChart

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(chart.value).font(.system(size: 22, weight: .medium))
            GeometryReader { g in
                let pts = chart.points
                if pts.count > 1, let lo = pts.min(), let hi = pts.max() {
                    let range = max(hi - lo, 0.0001)
                    Path { p in
                        for (i, v) in pts.enumerated() {
                            let x = g.size.width * CGFloat(i) / CGFloat(pts.count - 1)
                            let y = g.size.height * (1 - CGFloat((v - lo) / range))
                            i == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }
}

/// A dial gauge: a 270° track filled in the system accent colour; red past 90%.
struct DialGauge: View {
    let fraction: Double?

    var body: some View {
        let f = max(0, min(1, fraction ?? 0))
        ZStack {
            Circle().trim(from: 0, to: 0.75)
                .stroke(Color.primary.opacity(0.1), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(135))
            if fraction != nil {
                Circle().trim(from: 0, to: 0.75 * max(0.002, f))
                    .stroke(f > 0.9 ? Color.red : Theme.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(135))
            }
        }
    }
}
