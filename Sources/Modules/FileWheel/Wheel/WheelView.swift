import SwiftUI

/// State the wheel draws from; mutated by `WheelController`.
@MainActor
final class WheelModel: ObservableObject {
    @Published var actions: [WheelAction] = []
    @Published var highlighted: Int?
    @Published var expanded: Int?
    @Published var highlightedChild: Int?
    @Published var visible = false

    @Published var thumbnail: NSImage?
    @Published var title = ""
    @Published var subtitle = ""
    @Published var kindSymbol = "doc"
    @Published var holdMode = true

    var focusedAction: WheelAction? {
        guard let i = highlighted, actions.indices.contains(i) else { return nil }
        if let c = highlightedChild, expanded == i, actions[i].children.indices.contains(c) {
            return actions[i].children[c]
        }
        return actions[i]
    }
}

/// An annular sector: the shape of one slice.
struct AnnularSector: Shape {
    var startAngle: Double
    var endAngle: Double
    var inner: CGFloat
    var outer: CGFloat

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        // SwiftUI angles: 0 = 3 o'clock, clockwise in a flipped space. Ours: 0 = 12 o'clock.
        let s = Angle.degrees(startAngle - 90), e = Angle.degrees(endAngle - 90)
        var p = Path()
        p.addArc(center: c, radius: outer, startAngle: s, endAngle: e, clockwise: false)
        p.addArc(center: c, radius: inner, startAngle: e, endAngle: s, clockwise: true)
        p.closeSubpath()
        return p
    }
}

struct WheelView: View {
    @ObservedObject var model: WheelModel
    private typealias G = WheelGeometry

    var body: some View {
        ZStack {
            // Ring backdrop
            Circle()
                .fill(.ultraThinMaterial)
                .frame(width: G.ringOuter * 2 + 8, height: G.ringOuter * 2 + 8)
                .environment(\.colorScheme, .dark)
            Circle()
                .fill(Color.black.opacity(0.35))
                .frame(width: G.ringOuter * 2 + 8, height: G.ringOuter * 2 + 8)

            ForEach(Array(model.actions.enumerated()), id: \.element.id) { i, action in
                slice(i, action)
            }

            if let e = model.expanded, model.actions.indices.contains(e) {
                subRing(parent: e)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            }

            hub
        }
        .frame(width: G.panelSize, height: G.panelSize)
        .scaleEffect(model.visible ? 1 : 0.55)
        .opacity(model.visible ? 1 : 0)
        .animation(.spring(response: 0.26, dampingFraction: 0.78), value: model.visible)
        .animation(.easeOut(duration: 0.12), value: model.highlighted)
        .animation(.easeOut(duration: 0.12), value: model.highlightedChild)
        .animation(.easeOut(duration: 0.16), value: model.expanded)
        .environment(\.colorScheme, .dark)
    }

    // MARK: Top ring

    private func slice(_ i: Int, _ action: WheelAction) -> some View {
        let n = model.actions.count
        let step = G.sliceAngle(count: n)
        let center = G.centerAngle(index: i, count: n)
        let on = model.highlighted == i
        let mid = (G.ringInner + G.ringOuter) / 2
        let p = G.point(angle: center, radius: mid)

        return ZStack {
            AnnularSector(startAngle: center - step / 2 + G.gap / 2, endAngle: center + step / 2 - G.gap / 2,
                          inner: G.ringInner, outer: on ? G.ringOuter + 6 : G.ringOuter)
                .fill(on ? AnyShapeStyle(Color.white.opacity(0.94)) : AnyShapeStyle(Color.black.opacity(0.42)))
                .overlay(
                    AnnularSector(startAngle: center - step / 2 + G.gap / 2, endAngle: center + step / 2 - G.gap / 2,
                                  inner: G.ringInner, outer: on ? G.ringOuter + 6 : G.ringOuter)
                        .stroke(Color.white.opacity(on ? 0 : 0.10), lineWidth: 1)
                )
                .shadow(color: on ? .white.opacity(0.35) : .clear, radius: 14)

            VStack(spacing: 4) {
                Image(systemName: action.symbol)
                    .font(.system(size: 21, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                Text(action.title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: 74)
                if action.hasChildren {
                    Image(systemName: "chevron.compact.up")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(center))
                        .opacity(0.6)
                }
            }
            .foregroundStyle(on ? Color.black : Color.white)
            .offset(x: p.x, y: p.y)
        }
        .frame(width: G.panelSize, height: G.panelSize)
    }

    // MARK: Sub ring

    private func subRing(parent: Int) -> some View {
        let n = model.actions.count
        let parentAngle = G.centerAngle(index: parent, count: n)
        let children = model.actions[parent].children
        let angles = G.childAngles(parentAngle: parentAngle, count: children.count)
        let step = G.childStep(count: children.count)
        let mid = (G.subInner + G.subOuter) / 2

        return ZStack {
            ForEach(Array(children.enumerated()), id: \.element.id) { j, child in
                let on = model.highlightedChild == j
                let a = angles[j]
                let p = G.point(angle: a, radius: mid)
                ZStack {
                    AnnularSector(startAngle: a - step / 2 + G.gap / 2, endAngle: a + step / 2 - G.gap / 2,
                                  inner: G.subInner, outer: on ? G.subOuter + 6 : G.subOuter)
                        .fill(on ? AnyShapeStyle(Color.white.opacity(0.95)) : AnyShapeStyle(.ultraThinMaterial))
                        .overlay(
                            AnnularSector(startAngle: a - step / 2 + G.gap / 2, endAngle: a + step / 2 - G.gap / 2,
                                          inner: G.subInner, outer: on ? G.subOuter + 6 : G.subOuter)
                                .fill(Color.black.opacity(on ? 0 : 0.45))
                        )
                        .shadow(color: on ? .white.opacity(0.35) : .clear, radius: 12)
                    VStack(spacing: 2) {
                        Image(systemName: child.symbol)
                            .font(.system(size: 15, weight: .semibold))
                        Text(child.title)
                            .font(.system(size: 9.5, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .frame(width: 58)
                    }
                    .foregroundStyle(on ? Color.black : Color.white)
                    .offset(x: p.x, y: p.y)
                }
                .frame(width: G.panelSize, height: G.panelSize)
            }
        }
    }

    // MARK: Hub

    private var hub: some View {
        ZStack {
            Circle()
                .fill(Color.black.opacity(0.82))
                .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 1))
                .frame(width: G.hubRadius * 2, height: G.hubRadius * 2)

            VStack(spacing: 3) {
                if let focused = model.focusedAction {
                    Image(systemName: focused.symbol)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(height: 30)
                    Text(focused.title)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(focused.detail.isEmpty ? (focused.hasChildren ? "Move out to choose" : model.title) : focused.detail)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                } else {
                    Group {
                        if let thumb = model.thumbnail {
                            Image(nsImage: thumb)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                        } else {
                            Image(systemName: model.kindSymbol)
                                .font(.system(size: 28))
                                .foregroundStyle(.white.opacity(0.85))
                        }
                    }
                    .frame(width: 54, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    Text(model.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(model.subtitle)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                }
            }
            .frame(width: G.hubRadius * 1.55)
        }
    }
}

/// Full-screen dim behind the wheel, darker at the edges (the "slow-mo" look).
struct DimView: View {
    @ObservedObject var model: WheelModel

    var body: some View {
        RadialGradient(colors: [Color.black.opacity(0.12), Color.black.opacity(0.45)],
                       center: .center, startRadius: 120, endRadius: 1100)
            .opacity(model.visible ? 1 : 0)
            .animation(.easeOut(duration: 0.2), value: model.visible)
            .ignoresSafeArea()
    }
}
