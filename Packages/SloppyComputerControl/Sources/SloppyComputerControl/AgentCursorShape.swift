#if os(macOS)
import CoreGraphics
import Foundation

/// All frames share the same cubic segments. The leading point stays at
/// the event coordinate while the trailing edge follows the travel vector.
enum AgentCursorShape {
    static func caretDot(angle: CGFloat = 0) -> CGPath {
        // Same sequence of cubic and straight edges as the resting pointer.
        let path = CGMutablePath()
        path.move(to: CGPoint(x: -5, y: 0))
        path.addCurve(to: CGPoint(x: -4, y: 3), control1: CGPoint(x: -5, y: 1), control2: CGPoint(x: -4.6, y: 2.2))
        path.addLine(to: CGPoint(x: -3, y: 4))
        path.addCurve(to: CGPoint(x: 3, y: 4), control1: CGPoint(x: -1, y: 5.4), control2: CGPoint(x: 1, y: 5.4))
        path.addCurve(to: CGPoint(x: 5, y: 0), control1: CGPoint(x: 4.3, y: 3), control2: CGPoint(x: 5, y: 1.6))
        path.addCurve(to: CGPoint(x: 3, y: -4), control1: CGPoint(x: 5, y: -1.6), control2: CGPoint(x: 4.3, y: -3))
        path.addCurve(to: CGPoint(x: -3, y: -4), control1: CGPoint(x: 1, y: -5.4), control2: CGPoint(x: -1, y: -5.4))
        path.addLine(to: CGPoint(x: -4, y: -3))
        path.addCurve(to: CGPoint(x: -5, y: 0), control1: CGPoint(x: -4.6, y: -2.2), control2: CGPoint(x: -5, y: -1))
        path.closeSubpath()
        var transform = CGAffineTransform(rotationAngle: angle)
        return path.copy(using: &transform) ?? path
    }

    static func outline(dx: CGFloat = 0, dy: CGFloat = 0, phase: CGFloat = 0) -> CGPath {
        let distance = hypot(dx, dy)
        let stretch = min(1, max(0, phase)) * min(1, distance / 25)
        // The entire path extends back towards A. Phase changes only its
        // dimensions, never the heading, including the settled arrow at B.
        let angle = distance > 0 ? atan2(-dy, -dx) : -CGFloat.pi / 4
        let length = 20 + min(66, distance * 0.32) * stretch
        let width = 11 - 6.5 * stretch
        let radius = 3.2 - 2.8 * stretch
        let indentation = 6 - 7 * stretch
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x * cos(angle) - y * sin(angle), y: x * sin(angle) + y * cos(angle))
        }
        let path = CGMutablePath()
        path.move(to: .zero)
        path.addCurve(to: p(radius + 1, radius), control1: p(0, radius * 0.7), control2: p(radius * 0.6, radius))
        path.addLine(to: p(length - 3, width))
        path.addCurve(to: p(length, width - 3), control1: p(length - 0.8, width + 1), control2: p(length + 1, width - 1))
        path.addCurve(to: p(length - indentation, 0), control1: p(length - 1, width - 5), control2: p(length - indentation, 3))
        path.addCurve(to: p(length, 3 - width), control1: p(length - indentation, -3), control2: p(length - 1, 5 - width))
        path.addCurve(to: p(length - 3, -width), control1: p(length + 1, 1 - width), control2: p(length - 0.8, -width - 1))
        path.addLine(to: p(radius + 1, -radius))
        path.addCurve(to: .zero, control1: p(radius * 0.6, -radius), control2: p(0, -radius * 0.7))
        path.closeSubpath()
        return path
    }
}

/// Interpolate the heading at A before moving the tip. During translation
/// the tail stays on the A–B axis, including the last frame at B.
struct AgentCursorMotion {
    let start: CGPoint
    let end: CGPoint
    var previousHeading: CGFloat? = nil
    var dx: CGFloat { end.x - start.x }
    var dy: CGFloat { end.y - start.y }
    var angle: CGFloat { atan2(-dy, -dx) }

    private var turn: CGFloat {
        guard let previousHeading else { return 0 }
        let delta = angle - previousHeading
        return atan2(sin(delta), cos(delta))
    }

    var turnFraction: CGFloat { abs(turn) / .pi * 0.24 }

    /// Scale travel time smoothly with distance while keeping the overhead
    /// bounded even on very wide multi-display workspaces.
    func duration(nominal: Double, reducedMotion: Bool) -> Double {
        let distance = Double(hypot(dx, dy))
        guard !reducedMotion, distance.isFinite, distance > 0, nominal > 0 else { return 0 }
        return nominal * (0.64 + 0.84 * distance / (distance + 360))
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }

    private func ease(_ time: CGFloat) -> CGFloat {
        let t = min(1, max(0, time))
        return t * t * (3 - 2 * t)
    }

    private func travelTime(_ time: CGFloat) -> CGFloat {
        min(1, max(0, (time - turnFraction) / (1 - turnFraction)))
    }

    func position(at time: CGFloat) -> CGPoint {
        let progress = ease(travelTime(time))
        return CGPoint(x: lerp(start.x, end.x, progress), y: lerp(start.y, end.y, progress))
    }

    func shape(at time: CGFloat) -> CGPath {
        if time < turnFraction, let previousHeading {
            let direction = lerp(previousHeading, previousHeading + turn, ease(time / turnFraction))
            return AgentCursorShape.outline(dx: -cos(direction), dy: -sin(direction))
        }
        let t = travelTime(time)
        // Ease the stretch independently so its rate also reaches zero at A and B.
        let stretch = ease(1 - abs(2 * t - 1))
        return AgentCursorShape.outline(dx: dx, dy: dy, phase: stretch)
    }
}
#endif
