#if os(macOS)
import AppKit
import QuartzCore

private final class AgentPointerPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A display-only pointer. Input and authorization stay with the caller.
@MainActor
public final class AgentPointerOverlay {
    private let panel: NSPanel
    private let canvas = CALayer()
    private let pointer = CAShapeLayer()
    private let ring = CAShapeLayer()
    private let badge = CALayer()
    private let label = CATextLayer()
    private let activity = CATextLayer()
    private var screenFrame: CGRect?
    private var heading = -CGFloat.pi / 4
    private let ink = NSColor(white: 0.045, alpha: 1)
    public var showsBadge = true { didSet { badge.isHidden = !showsBadge } }

    public init(mascot: CGImage? = nil) {
        panel = AgentPointerPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.setAccessibilityElement(false)
        panel.level = .floating
        panel.collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        let view = NSView(frame: .zero)
        view.layer = canvas
        view.wantsLayer = true
        panel.contentView = view
        configureLayers(mascot: mascot)
    }

    public var windowID: CGWindowID { CGWindowID(panel.windowNumber) }

    /// AX and CGEvent use the top-left of the primary display, including for
    /// secondary displays positioned above or to the left of the primary one.
    public static func appKitPoint(_ point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    public static func appKitPoint(_ point: CGPoint) -> CGPoint {
        appKitPoint(point, primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
    }

    public func hide() {
        panel.orderOut(nil)
        screenFrame = nil
        pointer.removeAllAnimations()
        ring.removeAllAnimations()
    }

    /// Returns the time until the tip arrives, so a caller can revalidate
    /// the target and perform its operation before drawing the feedback ring.
    public func move(to point: CGPoint, agent: String, status: String, seconds: Double) -> Duration {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else {
            hide()
            return .zero
        }
        let frame = screen.frame
        let visible = screen.visibleFrame.offsetBy(dx: -frame.minX, dy: -frame.minY)
        let target = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        let changed = frame != screenFrame
        screenFrame = frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if changed {
            panel.setFrame(frame, display: true)
            canvas.frame = CGRect(origin: .zero, size: frame.size)
            panel.orderFrontRegardless()
        }
        badge.position = CGPoint(x: visible.midX, y: visible.maxY - 38)
        if badge.frame.insetBy(dx: -18, dy: -18).contains(target) {
            badge.position.x = visible.minX + badge.bounds.width / 2 + 16
        }
        label.contentsScale = screen.backingScaleFactor
        activity.contentsScale = screen.backingScaleFactor
        label.string = agent
        activity.string = status
        let visiblePointer = pointer.presentation()
        let from = changed ? badge.position : visiblePointer?.position ?? pointer.position
        let visiblePath = changed ? nil : visiblePointer?.path
        let previousHeading = changed || visiblePointer?.opacity == 0 ? nil : heading
        pointer.position = target
        pointer.removeAnimation(forKey: "idle")
        pointer.removeAnimation(forKey: "travel")
        pointer.removeAnimation(forKey: "text")
        pointer.removeAnimation(forKey: "press")
        let motion = AgentCursorMotion(start: from, end: target, previousHeading: previousHeading)
        let duration = motion.duration(nominal: seconds, reducedMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        if from != target {
            heading = motion.angle
            pointer.path = motion.shape(at: 1)
            if duration > 0 {
                let frames = max(24, Int(ceil(duration * 120)))
                let samples = (0...frames).map { CGFloat($0) / CGFloat(frames) }
                let travel = CAKeyframeAnimation(keyPath: "position")
                travel.values = samples.map { NSValue(point: motion.position(at: $0)) }
                let shape = CAKeyframeAnimation(keyPath: "path")
                var paths = samples.map { motion.shape(at: $0) }
                if let visiblePath { paths[0] = visiblePath }
                shape.values = paths
                let group = CAAnimationGroup()
                travel.duration = duration
                shape.duration = duration
                group.animations = [travel, shape]
                group.duration = duration
                group.timingFunction = CAMediaTimingFunction(name: .linear)
                pointer.add(group, forKey: "travel")
            }
        }
        CATransaction.commit()
        CATransaction.flush()
        return .seconds(duration)
    }

    public func markAction(fadeWhenIdle: Bool = false, textEntry: Bool = false) {
        if fadeWhenIdle {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.beginTime = CACurrentMediaTime() + 1.4
            fade.duration = 0.2
            fade.fromValue = 1
            fade.toValue = 0
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            pointer.add(fade, forKey: "idle")
        }
        guard screenFrame != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.position = pointer.position
        let expand = CABasicAnimation(keyPath: "transform.scale")
        expand.fromValue = 0.22
        expand.toValue = 1
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let pulse = CAAnimationGroup()
        pulse.animations = [expand, fade]
        pulse.duration = 0.32
        pulse.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.add(pulse, forKey: "action")
        if textEntry {
            let morph = CAKeyframeAnimation(keyPath: "path")
            let arrow = pointer.path ?? AgentCursorShape.outline()
            let dot = AgentCursorShape.caretDot(angle: heading)
            morph.values = [arrow, dot, dot, arrow]
            morph.keyTimes = [0, 0.4, 0.6, 1]
            morph.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 3)
            morph.duration = 0.23
            pointer.add(morph, forKey: "text")
        }
        let press = CAKeyframeAnimation(keyPath: "transform.scale")
        press.values = [1, 0.91, 1.015, 1]
        press.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 3)
        press.duration = 0.19
        pointer.add(press, forKey: "press")
        CATransaction.commit()
    }

    private func configureLayers(mascot: CGImage?) {
        ring.bounds = CGRect(x: 0, y: 0, width: 36, height: 36)
        ring.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 2, dy: 2), transform: nil)
        ring.fillColor = ink.withAlphaComponent(0.09).cgColor
        ring.strokeColor = ink.cgColor
        ring.lineWidth = 1.25
        ring.opacity = 0
        canvas.addSublayer(ring)

        // Keep the tip at the layer anchor during movement and press feedback.
        pointer.anchorPoint = .zero
        pointer.path = AgentCursorShape.outline()
        pointer.fillColor = ink.cgColor
        pointer.strokeColor = NSColor.white.withAlphaComponent(0.96).cgColor
        pointer.lineWidth = 1.7
        pointer.lineJoin = .round
        shadow(pointer)
        canvas.addSublayer(pointer)

        badge.bounds = CGRect(x: 0, y: 0, width: 192, height: 44)
        badge.cornerRadius = 22
        badge.backgroundColor = NSColor(white: 0.105, alpha: 0.98).cgColor
        badge.borderColor = NSColor(white: 1, alpha: 0.17).cgColor
        badge.borderWidth = 1
        shadow(badge)
        let avatar = CALayer()
        avatar.frame = CGRect(x: 7, y: 7, width: 30, height: 30)
        avatar.contentsGravity = .resizeAspect
        if let mascot {
            avatar.contents = mascot
        } else {
            configureStandaloneBot(avatar)
        }
        badge.addSublayer(avatar)
        for text in [label, activity] {
            text.truncationMode = .end
            text.fontSize = 13
            text.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            badge.addSublayer(text)
        }
        label.frame = CGRect(x: 44, y: 13, width: 86, height: 18)
        label.foregroundColor = NSColor.white.cgColor
        activity.frame = CGRect(x: 131, y: 13, width: 45, height: 18)
        activity.alignmentMode = .right
        activity.foregroundColor = NSColor(white: 0.83, alpha: 1).cgColor
        canvas.addSublayer(badge)
    }

    // The standalone macOS 14 tool runs without the client UI package.
    private func configureStandaloneBot(_ face: CALayer) {
        face.backgroundColor = NSColor(srgbRed: 244/255, green: 198/255, blue: 87/255, alpha: 1).cgColor
        if let url = Bundle.main.url(forResource: "bot-square", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            let mask = CALayer()
            mask.frame = face.bounds
            mask.contents = image
            face.mask = mask
            let shading = CALayer()
            shading.frame = face.bounds
            shading.contents = image
            shading.compositingFilter = "multiplyBlendMode"
            face.addSublayer(shading)
        } else {
            face.cornerRadius = 8
        }
        for offset in [-3.1, 3.1] {
            let eye = CALayer()
            eye.frame = CGRect(x: face.bounds.midX + offset - 1.45, y: face.bounds.midY, width: 2.9, height: 2.9)
            eye.backgroundColor = NSColor(srgbRed: 71/255, green: 48/255, blue: 35/255, alpha: 1).cgColor
            eye.cornerRadius = 0.65
            face.addSublayer(eye)
        }
    }

    private func shadow(_ layer: CALayer) {
        layer.shadowOffset = CGSize(width: 0, height: -2)
        layer.shadowRadius = 4
        layer.shadowOpacity = 0.28
    }
}
#endif
