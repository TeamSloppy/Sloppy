#if os(macOS)
import AppKit
@testable import SloppyComputerControl
import Testing

@MainActor
struct AgentPointerOverlayTests {
    @Test func distantTargetsHaveLongerBoundedTravelAndMotionCanBeDisabled() {
        func time(_ x: CGFloat, reduced: Bool = false) -> Double {
            AgentCursorMotion(start: .zero, end: CGPoint(x: x, y: 0))
                .duration(nominal: 0.18, reducedMotion: reduced)
        }
        #expect(time(0) == 0)
        #expect(time(10) < time(300))
        #expect(time(300) < time(1800))
        #expect(time(20000) < 0.27)
        #expect(time(1800, reduced: true) == 0)
    }
    @Test func directionsStretchBehindTheTipAndSettleBackToRest() {
        let rest = AgentCursorShape.outline()
        let moving = AgentCursorShape.outline(dx: 400, dy: 0, phase: 1)
        #expect(moving.boundingBoxOfPath.minX < -60)
        #expect(moving.boundingBoxOfPath.maxX <= 0.01)
        let settled = AgentCursorShape.outline(dx: 400, dy: 0, phase: 0).boundingBoxOfPath
        #expect(settled.minX > -23 && settled.maxX <= 0.01)
        #expect(AgentCursorShape.outline(dx: -400, dy: 0, phase: 1).boundingBoxOfPath.maxX > 60)
        #expect(AgentCursorShape.outline(dx: 0, dy: 0, phase: 1) == rest)
        #expect(AgentCursorShape.caretDot().boundingBoxOfPath.width <= 11)
    }

    @Test func travelAndSettlingShareOneAxisInEveryDirection() throws {
        let start = CGPoint(x: -100, y: 120)
        for dx in [-248, 0, 248] {
            for dy in [-82, 0, 82] where dx != 0 || dy != 0 {
                let end = CGPoint(x: start.x + CGFloat(dx), y: start.y + CGFloat(dy))
                let motion = AgentCursorMotion(start: start, end: end)
                #expect(motion.position(at: 0) == start)
                #expect(motion.position(at: 1) == end)
                var previous: CGFloat = -1
                for step in 0...20 {
                    let t = CGFloat(step) / 20
                    let point = motion.position(at: t)
                    let x = point.x - start.x, y = point.y - start.y
                    #expect(abs(x * motion.dy - y * motion.dx) < 0.00001)
                    let progress = x * motion.dx + y * motion.dy
                    #expect(progress >= previous)
                    previous = progress
                    var inverse = CGAffineTransform(rotationAngle: -motion.angle)
                    let path = try #require(motion.shape(at: t).copy(using: &inverse))
                    let box = path.boundingBoxOfPath
                    #expect(abs(box.minX) < 0.001 && abs(box.midY) < 0.001)
                    #expect(box.maxX > 15)
                }
            }
        }
    }

    @Test func reverseDirectionTurnsAtTheOriginBeforeTheTipMoves() {
        let start = CGPoint(x: 100, y: 120)
        let end = CGPoint(x: 350, y: 120)
        let motion = AgentCursorMotion(start: start, end: end, previousHeading: 0)
        #expect(motion.turnFraction > 0)
        #expect(motion.position(at: motion.turnFraction / 2) == start)
        #expect(motion.position(at: motion.turnFraction) == start)
        #expect(motion.shape(at: 0).boundingBoxOfPath.maxX > 18)
        #expect(abs(motion.shape(at: motion.turnFraction / 2).boundingBoxOfPath.midX) < 0.001)
        #expect(motion.shape(at: 1).boundingBoxOfPath.minX < -18)
        #expect(motion.position(at: 1) == end)
    }

    @Test func turnCrossesAngleWrapByTheShortArcAndStretchStartsGently() {
        let motion = AgentCursorMotion(start: .zero, end: CGPoint(x: 300, y: 1),
                                       previousHeading: .pi - 0.01)
        #expect(motion.turnFraction < 0.005)
        let resting = motion.shape(at: 1).boundingBoxOfPath.width
        let early = motion.shape(at: 0.025).boundingBoxOfPath.width
        let peak = motion.shape(at: 0.5).boundingBoxOfPath.width
        #expect(early - resting < 1)
        #expect(peak > resting + 50)
        #expect(motion.position(at: -1) == motion.start)
        #expect(motion.position(at: 2) == motion.end)
    }

    @Test func quartzToAppKitHasOneOriginForAllDisplays() {
        let left = AgentPointerOverlay.appKitPoint(CGPoint(x: -520, y: 205), primaryHeight: 900)
        #expect(left == CGPoint(x: -520, y: 695))
        let above = AgentPointerOverlay.appKitPoint(CGPoint(x: 220, y: -140), primaryHeight: 900)
        #expect(above == CGPoint(x: 220, y: 1040))
    }
}
#endif
