import Foundation
import Testing
@testable import PaperEngine

/// `OrigamiScroll` against Origami's own Scroll patch. The expected numbers are frames of
/// `ScrollPatch.cpp` (Origami's `xplat/diamond/Engine/Engine/builtins`, its evaluate body
/// and helpers compiled unchanged against a stub context and fed the touches below), at
/// 60 frames a second. Each scenario's touches are the ones described in its comment.
@Suite struct OrigamiScrollPhysicsTests {
    /// One expected frame: its number (from 1), position x and y, page x and y, velocity x and y.
    typealias Frame = (Int, Double, Double, Int, Int, Double, Double)

    struct Rig {
        var scroll = OrigamiScroll()
        var outputs: [OrigamiScroll.Output] = []
        var time = 0.0
        var layer = SIMD2<Double>(390, 800)
        var container = SIMD2<Double>(390, 700)
        var anchor = SIMD2<Double>.zero
        var edgePadding = SIMD2<Double>.zero
        var xStyle = OrigamiScroll.Style.off
        var yStyle = OrigamiScroll.Style.free
        var settings = OrigamiScroll.Settings()
        static let dt = 0.016666667

        mutating func frame(_ touch: SIMD2<Double>? = nil, dt: Double = Rig.dt, settings jump: OrigamiScroll.Settings? = nil) {
            time += dt
            outputs.append(scroll.step(OrigamiScroll.Frame(
                dt: dt, time: time, touch: touch, xStyle: xStyle, yStyle: yStyle, settings: jump ?? settings,
                layerSize: layer, anchor: anchor, edgePadding: edgePadding, container: container)))
        }

        mutating func idle(_ count: Int) { for _ in 0..<count { frame() } }

        /// A finger at `start` that then moves by each of `steps`, one a frame. Returns where it ends.
        @discardableResult
        mutating func drag(from start: SIMD2<Double>, _ steps: [SIMD2<Double>]) -> SIMD2<Double> {
            var point = start
            frame(point)
            for step in steps {
                point += step
                frame(point)
            }
            return point
        }

        mutating func jump(y position: Double? = nil, x xPosition: Double? = nil, animated: Bool) {
            var next = settings
            next.jumpY = position != nil
            next.jumpX = xPosition != nil
            next.animatedJumpX = animated
            next.animatedJumpY = animated
            next.jumpPosition = SIMD2(xPosition ?? 0, position ?? 0)
            frame(settings: next)
        }

        func expect(_ frames: [Frame], sourceLocation: SourceLocation = #_sourceLocation) {
            for (number, x, y, pageX, pageY, vx, vy) in frames {
                let output = outputs[number - 1]
                #expect(abs(output.position.x - x) < 0.02, "frame \(number) x \(output.position.x) vs \(x)", sourceLocation: sourceLocation)
                #expect(abs(output.position.y - y) < 0.02, "frame \(number) y \(output.position.y) vs \(y)", sourceLocation: sourceLocation)
                #expect(output.page == SIMD2(pageX, pageY), "frame \(number) page \(output.page)", sourceLocation: sourceLocation)
                #expect(abs(output.velocity.x - vx) < 0.2, "frame \(number) vx \(output.velocity.x) vs \(vx)", sourceLocation: sourceLocation)
                #expect(abs(output.velocity.y - vy) < 0.2, "frame \(number) vy \(output.velocity.y) vs \(vy)", sourceLocation: sourceLocation)
            }
        }
    }

    func v(_ x: Double, _ y: Double) -> SIMD2<Double> { SIMD2(x, y) }

    // MARK: Drag and release

    @Test func aFlickCoastsOnUIKitsDecayAndStopsOnAHalfPoint() {
        // 3000 tall in 700: a finger moves 30 points a frame for ten frames and sits a frame.
        var rig = Rig()
        rig.layer.y = 3000
        rig.idle(3)
        let end = rig.drag(from: v(200, 600), Array(repeating: v(0, 0), count: 2) + Array(repeating: v(0, -30), count: 10))
        rig.frame(end)
        rig.idle(400)
        rig.expect([
            (12, 0, -180, 0, 0, 0, -1800), (18, 0, -300, 0, 0, 0, -1200), (19, 0, -319.6503, 0, 0, 0, -1160.621),
            (22, 0, -374.8162, 0, 0, 0, -1050.070), (60, 0, -751.3478, 0, 0, 0, -295.507),
            (120, 0, -878.8906, 0, 0, 0, -39.914), (400, 0, -899, 0, 0, 0, 0),
        ])
        // It lands 0.499 s of the release speed past where it was let go: 1200 weighted points a
        // second (the last sample stood still) after 300 points, nearest half point.
        #expect(abs(rig.outputs[399].position.y - (-300 - 0.499 * 1200)) <= 0.5)
    }

    @Test func letGoOverTheEdgeItSpringsBackWithUIKitsRubberBand() {
        // Pulled 150 down from the top (a finger going 10 a frame, the content half that, less
        // as it stretches), held, then released.
        var rig = Rig()
        rig.idle(3)
        rig.drag(from: v(200, 100), Array(repeating: v(0, 10), count: 15) + Array(repeating: v(0, 0), count: 5))
        rig.idle(240)
        rig.expect([
            (12, 0, 48.1999, 0, 0, 0, 600), (20, 0, 86.3997, 0, 0, 0, 0), (26, 0, 84.6130, 0, 0, 0, -212.217),
            (30, 0, 59.4695, 0, 0, 0, -451.964), (45, 0, 4.3062, 0, 0, 0, -56.767), (100, 0, 0, 0, 0, 0, 0),
        ])
    }

    @Test func aFlickIntoTheEndBouncesOffItAndRestsOnIt() {
        // 1000 tall in 700: the end is at -300.
        var rig = Rig()
        rig.layer.y = 1000
        rig.idle(3)
        rig.drag(from: v(200, 650), Array(repeating: v(0, -28), count: 14))
        rig.idle(400)
        rig.expect([
            (17, 0, -339.4928, 0, 0, 0, -1680), (30, 0, -341.5662, 0, 0, 0, 389.282),
            (40, 0, -306.9226, 0, 0, 0, 87.644), (60, 0, -300, 0, 0, 0, 0), (300, 0, -300, 0, 0, 0, 0),
        ])
    }

    @Test func fastDecelerationDecaysAtPointNineNineAMillisecond() {
        var rig = Rig()
        rig.layer.y = 3000
        rig.settings.fastDeceleration = true
        rig.idle(3)
        rig.drag(from: v(200, 650), Array(repeating: v(0, -30), count: 10))
        rig.idle(300)
        rig.expect([(16, 0, -327.4835, 0, 0, 0, -1522.390), (40, 0, -475.4947, 0, 0, 0, -27.328), (300, 0, -478, 0, 0, 0, 0)])
    }

    // MARK: Direction locking

    @Test func aDragThatStartsSidewaysLocksOutTheOtherAxisForTheRestOfTheTouch() {
        var rig = Rig()
        rig.layer = v(900, 1200)
        rig.xStyle = .free
        rig.idle(3)
        rig.drag(from: v(200, 300), Array(repeating: v(-14, 3), count: 3) + Array(repeating: v(-6, -12), count: 10))
        rig.idle(120)
        rig.expect([
            (8, -48, 0, 0, 0, -360, 0), (15, -90, 0, 0, 0, -360, 0), (40, -195.4217, 0, 0, 0, -172.785, 0),
            (130, -277.3624, 0, 0, 0, -8.577, 0),
        ])
    }

    @Test func withoutLockingBothAxesFollowTheFinger() {
        var rig = Rig()
        rig.layer = v(900, 1200)
        rig.xStyle = .free
        rig.settings.directionalLock = false
        rig.idle(3)
        rig.drag(from: v(200, 300), Array(repeating: v(-3, -14), count: 3) + Array(repeating: v(-12, -6), count: 10))
        rig.idle(120)
        rig.expect([
            (8, -21, -48, 0, 0, -720, -360), (15, -105, -90, 0, 0, -720, -360), (40, -315.8433, -195.4217, 0, 0, -345.569, -172.785),
            (130, -479.7247, -277.3624, 0, 0, -17.154, -8.577),
        ])
    }

    @Test func aScrollThatIsOffInAnAxisNeverMovesInIt() {
        var rig = Rig()
        rig.layer.y = 1200
        rig.idle(3)
        rig.drag(from: v(200, 300), Array(repeating: v(-14, 3), count: 3) + Array(repeating: v(-6, -12), count: 10))
        rig.idle(120)
        rig.expect([(8, 0, 0, 0, 0, 0, 0), (40, 0, 0, 0, 0, 0, 0), (130, 0, 0, 0, 0, 0, 0)])
    }

    // MARK: Paging

    @Test func aFlickPastTheAccelerationThresholdTurnsOnePageAndASlowDragDoesNot() {
        // Three 390 pages. First a flick left (600 points a second, past 4 points a frame of
        // acceleration), then a small drag right that stops, then another flick.
        var rig = Rig()
        rig.layer = v(1170, 700)
        rig.xStyle = .paged
        rig.yStyle = .off
        rig.idle(3)
        rig.drag(from: v(300, 300), Array(repeating: v(-10, 0), count: 8))
        rig.idle(90)
        rig.drag(from: v(300, 300), Array(repeating: v(6, 0), count: 3) + Array(repeating: v(0, 0), count: 3))
        rig.idle(90)
        rig.drag(from: v(300, 300), Array(repeating: v(-12, 0), count: 8))
        rig.idle(90)
        rig.expect([
            (12, -80, 0, 0, 0, -600, 0), (17, -166.2348, 0, 1, 0, -1647.484, 0), (25, -324.8552, 0, 1, 0, -732.719, 0),
            (40, -387.2754, 0, 1, 0, -41.320, 0), (100, -390, 0, 1, 0, 0, 0), (130, -389.1573, 0, 1, 0, -10.828, 0),
            (175, -390, 0, 1, 0, 0, 0), (260, -780, 0, 2, 0, 0, 0),
        ])
    }

    @Test func pagePaddingAndTheContentsOwnPaddingMoveWherePagesStop() {
        // 2760 tall, 844 pages, 24 between them and 40 of the content's own padding.
        var rig = Rig()
        rig.layer = v(390, 2760)
        rig.container = v(390, 844)
        rig.edgePadding = v(0, 40)
        rig.xStyle = .off
        rig.yStyle = .paged
        rig.settings.pagePadding = v(0, 24)
        rig.idle(3)
        rig.drag(from: v(200, 700), Array(repeating: v(0, -25), count: 12))
        rig.idle(120)
        rig.expect([
            (3, 0, 0, 0, 0, 0, 0), (15, 0, -275, 0, 0, 0, -1500), (16, 0, -300, 0, 0, 0, -1500),
            (30, 0, -788.8422, 0, 1, 0, -1152.740), (60, 0, -888, 0, 1, 0, 0),
        ])
    }

    // MARK: Jumps

    @Test func animatedJumpsTakeThreeTenthsOfASecondAndInstantOnesLandAtOnce() {
        var rig = Rig()
        rig.layer.y = 1600
        rig.idle(5)
        rig.jump(y: -500, animated: true)
        rig.idle(40)
        rig.jump(y: -200, animated: false)
        rig.idle(10)
        rig.jump(y: -2000, animated: false)
        rig.idle(120)
        rig.jump(y: 0, animated: true)
        rig.idle(60)
        rig.expect([
            (6, 0, 0, 0, 0, 0, 0), (10, 0, -58.4889, 0, 0, 0, 0), (25, 0, -500, 0, 0, 0, 0), (46, 0, -500, 0, 0, 0, 0),
            (47, 0, -200, 0, 0, 0, 0),
            // Past the end (-900) it is left there, as Origami does, until a finger lands.
            (58, 0, -2000, 0, 3, 0, 0), (150, 0, -2000, 0, 3, 0, 0), (235, 0, 0, 0, 3, 0, 0),
        ])
    }

    @Test func aSidewaysJumpReportsThePageItLandsOn() {
        var rig = Rig()
        rig.layer = v(2000, 700)
        rig.xStyle = .free
        rig.yStyle = .off
        rig.idle(4)
        rig.jump(x: -700, animated: true)
        rig.idle(50)
        rig.jump(x: -300, animated: false)
        rig.idle(30)
        rig.expect([(10, -125.0243, 0, 0, 0, 0, 0), (30, -700, 0, 0, 0, 0, 0), (56, -300, 0, 1, 0, 0, 0), (86, -300, 0, 1, 0, 0, 0)])
    }
}
