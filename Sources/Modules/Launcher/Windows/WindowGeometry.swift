import CoreGraphics

/// Where a window goes for each command. Pure math on a screen's visible frame
/// (top-left origin, like Accessibility coordinates), so it's unit-tested.
enum WindowCommand: String, CaseIterable {
    case leftHalf, rightHalf, topHalf, bottomHalf, centerHalf
    case firstThird, centerThird, lastThird, firstTwoThirds, centerTwoThirds, lastTwoThirds
    case firstFourth, secondFourth, thirdFourth, lastFourth, firstThreeFourths, lastThreeFourths
    case topLeftQuarter, topRightQuarter, bottomLeftQuarter, bottomRightQuarter
    case topLeftSixth, topCenterSixth, topRightSixth, bottomLeftSixth, bottomCenterSixth, bottomRightSixth
    case maximize, almostMaximize, maximizeHeight, maximizeWidth, center, reasonableSize
    case makeLarger, makeSmaller, moveUp, moveDown, moveLeft, moveRight
    case nextDisplay, previousDisplay, restore, toggleFullscreen

    var title: String {
        switch self {
        case .leftHalf: return "Left Half"
        case .rightHalf: return "Right Half"
        case .topHalf: return "Top Half"
        case .bottomHalf: return "Bottom Half"
        case .centerHalf: return "Center Half"
        case .firstThird: return "First Third"
        case .centerThird: return "Center Third"
        case .lastThird: return "Last Third"
        case .firstTwoThirds: return "First Two Thirds"
        case .centerTwoThirds: return "Center Two Thirds"
        case .lastTwoThirds: return "Last Two Thirds"
        case .firstFourth: return "First Fourth"
        case .secondFourth: return "Second Fourth"
        case .thirdFourth: return "Third Fourth"
        case .lastFourth: return "Last Fourth"
        case .firstThreeFourths: return "First Three Fourths"
        case .lastThreeFourths: return "Last Three Fourths"
        case .topLeftQuarter: return "Top Left Quarter"
        case .topRightQuarter: return "Top Right Quarter"
        case .bottomLeftQuarter: return "Bottom Left Quarter"
        case .bottomRightQuarter: return "Bottom Right Quarter"
        case .topLeftSixth: return "Top Left Sixth"
        case .topCenterSixth: return "Top Center Sixth"
        case .topRightSixth: return "Top Right Sixth"
        case .bottomLeftSixth: return "Bottom Left Sixth"
        case .bottomCenterSixth: return "Bottom Center Sixth"
        case .bottomRightSixth: return "Bottom Right Sixth"
        case .maximize: return "Maximize"
        case .almostMaximize: return "Almost Maximize"
        case .maximizeHeight: return "Maximize Height"
        case .maximizeWidth: return "Maximize Width"
        case .center: return "Center"
        case .reasonableSize: return "Reasonable Size"
        case .makeLarger: return "Make Larger"
        case .makeSmaller: return "Make Smaller"
        case .moveUp: return "Move Up"
        case .moveDown: return "Move Down"
        case .moveLeft: return "Move Left"
        case .moveRight: return "Move Right"
        case .nextDisplay: return "Next Display"
        case .previousDisplay: return "Previous Display"
        case .restore: return "Restore"
        case .toggleFullscreen: return "Toggle Fullscreen"
        }
    }

    var symbol: String {
        switch self {
        case .leftHalf: return "rectangle.lefthalf.filled"
        case .rightHalf: return "rectangle.righthalf.filled"
        case .topHalf: return "rectangle.tophalf.filled"
        case .bottomHalf: return "rectangle.bottomhalf.filled"
        case .topLeftQuarter, .topLeftSixth: return "rectangle.inset.topleft.filled"
        case .topRightQuarter, .topRightSixth: return "rectangle.inset.topright.filled"
        case .bottomLeftQuarter, .bottomLeftSixth: return "rectangle.inset.bottomleft.filled"
        case .bottomRightQuarter, .bottomRightSixth: return "rectangle.inset.bottomright.filled"
        case .maximize, .almostMaximize, .toggleFullscreen: return "rectangle.inset.filled"
        case .center, .centerHalf, .centerThird, .centerTwoThirds, .reasonableSize, .topCenterSixth, .bottomCenterSixth: return "rectangle.center.inset.filled"
        case .maximizeHeight: return "arrow.up.and.down.square"
        case .maximizeWidth: return "arrow.left.and.right.square"
        case .makeLarger: return "plus.rectangle"
        case .makeSmaller: return "minus.rectangle"
        case .moveUp: return "arrow.up.square"
        case .moveDown: return "arrow.down.square"
        case .moveLeft: return "arrow.left.square"
        case .moveRight: return "arrow.right.square"
        case .nextDisplay, .previousDisplay: return "display.2"
        case .restore: return "arrow.uturn.backward.square"
        case .firstThird, .firstTwoThirds, .firstFourth, .firstThreeFourths: return "rectangle.leadingthird.inset.filled"
        case .lastThird, .lastTwoThirds, .lastFourth, .lastThreeFourths: return "rectangle.trailingthird.inset.filled"
        case .secondFourth, .thirdFourth: return "rectangle.center.inset.filled"
        }
    }

    /// Pressing these again cycles through sizes (½ → ⅔ → ⅓).
    var cycle: [WindowCommand]? {
        switch self {
        case .leftHalf: return [.leftHalf, .firstTwoThirds, .firstThird]
        case .rightHalf: return [.rightHalf, .lastTwoThirds, .lastThird]
        case .center: return [.center, .centerTwoThirds, .centerThird]
        default: return nil
        }
    }
}

enum WindowGeometry {
    /// The target frame for a command on `screen` (visible frame), given the window's current frame.
    /// Returns nil for commands that aren't pure geometry (display moves, restore, fullscreen).
    static func frame(for cmd: WindowCommand, screen s: CGRect, window w: CGRect, gap g: CGFloat = 0) -> CGRect? {
        let x = s.minX, y = s.minY, W = s.width, H = s.height
        func cell(_ col: CGFloat, _ row: CGFloat, _ cols: CGFloat, _ rows: CGFloat, spanC: CGFloat = 1, spanR: CGFloat = 1) -> CGRect {
            let cw = W / cols, rh = H / rows
            return CGRect(x: x + col * cw, y: y + row * rh, width: cw * spanC, height: rh * spanR)
        }
        var r: CGRect
        switch cmd {
        case .leftHalf: r = cell(0, 0, 2, 1)
        case .rightHalf: r = cell(1, 0, 2, 1)
        case .topHalf: r = cell(0, 0, 1, 2)
        case .bottomHalf: r = cell(0, 1, 1, 2)
        case .centerHalf: r = CGRect(x: x + W / 4, y: y, width: W / 2, height: H)
        case .firstThird: r = cell(0, 0, 3, 1)
        case .centerThird: r = cell(1, 0, 3, 1)
        case .lastThird: r = cell(2, 0, 3, 1)
        case .firstTwoThirds: r = cell(0, 0, 3, 1, spanC: 2)
        case .centerTwoThirds: r = CGRect(x: x + W / 6, y: y, width: W * 2 / 3, height: H)
        case .lastTwoThirds: r = cell(1, 0, 3, 1, spanC: 2)
        case .firstFourth: r = cell(0, 0, 4, 1)
        case .secondFourth: r = cell(1, 0, 4, 1)
        case .thirdFourth: r = cell(2, 0, 4, 1)
        case .lastFourth: r = cell(3, 0, 4, 1)
        case .firstThreeFourths: r = cell(0, 0, 4, 1, spanC: 3)
        case .lastThreeFourths: r = cell(1, 0, 4, 1, spanC: 3)
        case .topLeftQuarter: r = cell(0, 0, 2, 2)
        case .topRightQuarter: r = cell(1, 0, 2, 2)
        case .bottomLeftQuarter: r = cell(0, 1, 2, 2)
        case .bottomRightQuarter: r = cell(1, 1, 2, 2)
        case .topLeftSixth: r = cell(0, 0, 3, 2)
        case .topCenterSixth: r = cell(1, 0, 3, 2)
        case .topRightSixth: r = cell(2, 0, 3, 2)
        case .bottomLeftSixth: r = cell(0, 1, 3, 2)
        case .bottomCenterSixth: r = cell(1, 1, 3, 2)
        case .bottomRightSixth: r = cell(2, 1, 3, 2)
        case .maximize: r = s
        case .almostMaximize: r = CGRect(x: x + W * 0.05, y: y + H * 0.05, width: W * 0.9, height: H * 0.9)
        case .maximizeHeight: r = CGRect(x: w.minX, y: y, width: w.width, height: H)
        case .maximizeWidth: r = CGRect(x: x, y: w.minY, width: W, height: w.height)
        case .center:
            let cw = min(w.width, W), ch = min(w.height, H)
            return CGRect(x: (x + (W - cw) / 2).rounded(), y: (y + (H - ch) / 2).rounded(), width: cw, height: ch)
        case .reasonableSize:
            let cw = (W * 0.6).rounded(), ch = (H * 0.7).rounded()
            return CGRect(x: (x + (W - cw) / 2).rounded(), y: (y + (H - ch) / 2).rounded(), width: cw, height: ch)
        case .makeLarger, .makeSmaller:
            let step: CGFloat = (cmd == .makeLarger ? 1 : -1) * 30
            var n = w.insetBy(dx: -step, dy: -step)
            n.size.width = max(200, min(W, n.width)); n.size.height = max(150, min(H, n.height))
            n.origin.x = max(x, min(x + W - n.width, n.minX)); n.origin.y = max(y, min(y + H - n.height, n.minY))
            return n.integral
        case .moveUp: return CGRect(x: w.minX, y: y + g, width: w.width, height: w.height)
        case .moveDown: return CGRect(x: w.minX, y: y + H - w.height - g, width: w.width, height: w.height)
        case .moveLeft: return CGRect(x: x + g, y: w.minY, width: w.width, height: w.height)
        case .moveRight: return CGRect(x: x + W - w.width - g, y: w.minY, width: w.width, height: w.height)
        case .nextDisplay, .previousDisplay, .restore, .toggleFullscreen: return nil
        }
        return applyGap(r, screen: s, gap: g)
    }

    /// Gaps: `g` at the screen edges and between neighbouring windows (g/2 each side).
    static func applyGap(_ r: CGRect, screen s: CGRect, gap g: CGFloat) -> CGRect {
        guard g > 0 else { return r.integral }
        let eps: CGFloat = 1
        let left = abs(r.minX - s.minX) < eps ? g : g / 2
        let right = abs(r.maxX - s.maxX) < eps ? g : g / 2
        let top = abs(r.minY - s.minY) < eps ? g : g / 2
        let bottom = abs(r.maxY - s.maxY) < eps ? g : g / 2
        return CGRect(x: r.minX + left, y: r.minY + top, width: r.width - left - right, height: r.height - top - bottom).integral
    }

    /// The next command in a cycle when the window already sits at one of its frames.
    static func cycled(_ cmd: WindowCommand, screen: CGRect, window: CGRect, gap: CGFloat) -> WindowCommand {
        guard let steps = cmd.cycle else { return cmd }
        for (i, step) in steps.enumerated() {
            guard let f = frame(for: step, screen: screen, window: window, gap: gap) else { continue }
            if close(f, window) { return steps[(i + 1) % steps.count] }
        }
        return cmd
    }

    static func close(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 4) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance &&
            abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    /// Moves a frame to another screen keeping its relative position and size (clamped).
    static func move(_ w: CGRect, from a: CGRect, to b: CGRect) -> CGRect {
        let rx = (w.minX - a.minX) / max(1, a.width), ry = (w.minY - a.minY) / max(1, a.height)
        let rw = w.width / max(1, a.width), rh = w.height / max(1, a.height)
        let width = min(b.width, (rw * b.width).rounded()), height = min(b.height, (rh * b.height).rounded())
        return CGRect(x: (b.minX + rx * b.width).rounded(), y: (b.minY + ry * b.height).rounded(), width: width, height: height)
    }
}
