import CoreGraphics
import Foundation

/// Layout of the wheel. Angles are degrees, 0 at 12 o'clock, clockwise.
enum WheelGeometry {
    static let hubRadius: CGFloat = 74
    static let ringInner: CGFloat = 82
    static let ringOuter: CGFloat = 170
    static let subInner: CGFloat = 178
    static let subOuter: CGFloat = 250
    static let panelSize: CGFloat = 540
    /// Angular width of one sub-ring option.
    static let subStep: Double = 30
    /// Gap between slices, degrees.
    static let gap: Double = 1.6

    static func sliceAngle(count: Int) -> Double { 360 / Double(max(count, 1)) }

    static func centerAngle(index: Int, count: Int) -> Double {
        Double(index) * sliceAngle(count: count)
    }

    static func index(forAngle angle: Double, count: Int) -> Int {
        let step = sliceAngle(count: count)
        let a = (angle + step / 2).truncatingRemainder(dividingBy: 360)
        return min(count - 1, Int((a < 0 ? a + 360 : a) / step))
    }

    /// Centre angles of `count` sub-options fanned around `parentAngle`.
    static func childAngles(parentAngle: Double, count: Int) -> [Double] {
        let step = childStep(count: count)
        return (0..<count).map { j in parentAngle + (Double(j) - Double(count - 1) / 2) * step }
    }

    static func childStep(count: Int) -> Double {
        // Keep the fan under ~300° even with many options.
        min(subStep, 300 / Double(max(count, 1)))
    }

    /// Pointer angle from a vector in screen space (y up).
    static func angle(dx: CGFloat, dy: CGFloat) -> Double {
        var a = atan2(Double(dx), Double(dy)) * 180 / .pi
        if a < 0 { a += 360 }
        return a
    }

    static func angularDistance(_ a: Double, _ b: Double) -> Double {
        let d = abs((a - b).truncatingRemainder(dividingBy: 360))
        return min(d, 360 - d)
    }

    static func point(angle: Double, radius: CGFloat) -> CGPoint {
        let r = angle * .pi / 180
        return CGPoint(x: radius * CGFloat(sin(r)), y: -radius * CGFloat(cos(r)))
    }
}
