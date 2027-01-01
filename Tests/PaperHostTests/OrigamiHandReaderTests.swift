import PaperEngine
import PaperModel
import Testing
import Vision
@testable import PaperHost

@Suite struct OrigamiHandReaderTests {
    @Test func visionPointsStartAtBottomLeftAndUncertainJointsStayZero() {
        let location = CGPoint(x: 0.25, y: 0.75)
        let measured = OrigamiHandReader.pixel(location, confidence: 0.011, width: 400, height: 160)
        #expect(measured == Point2(x: 100, y: 40))
        #expect(OrigamiHandReader.pixel(location, confidence: 0.009, width: 400, height: 160) == .zero)
    }

    @Test func thumbHasItsOwnJointNamesAndChiralityIsNotMirrored() {
        let hand = OrigamiHandReader.feature(chirality: .left) { name in
            switch name {
            case .wrist: Point2(x: 30, y: 60)
            case .thumbTip: Point2(x: 1, y: 2)
            case .thumbIP: Point2(x: 3, y: 4)
            case .thumbMP: Point2(x: 5, y: 6)
            case .thumbCMC: Point2(x: 7, y: 8)
            case .indexDIP: Point2(x: 10, y: 12)
            case .middlePIP: Point2(x: 14, y: 16)
            case .ringMCP: Point2(x: 18, y: 20)
            case .littleTip: Point2(x: 22, y: 24)
            default: .zero
            }
        }
        #expect(hand.chirality == .left)
        #expect(hand.wrist == Point2(x: 30, y: 60))
        #expect(hand.fingers == [
            [.init(x: 1, y: 2), .init(x: 3, y: 4), .init(x: 5, y: 6), .init(x: 7, y: 8)],
            [.zero, .init(x: 10, y: 12), .zero, .zero], [.zero, .zero, .init(x: 14, y: 16), .zero],
            [.zero, .zero, .zero, .init(x: 18, y: 20)], [.init(x: 22, y: 24), .zero, .zero, .zero]
        ])
        let right = OrigamiHandReader.feature(chirality: .right) { _ in .zero }
        let unknown = OrigamiHandReader.feature(chirality: .unknown) { _ in .zero }
        #expect(right.chirality == .right)
        #expect(unknown.chirality == .unknown)
    }
}
