import PaperModel
import Testing
@testable import PaperEngine

@Suite struct OrigamiSaliencyDetectionTests {
    private let projection = OrigamiImageProjection(origin: Point2(x: -8, y: 30), scale: Point2(x: 0.5, y: 2))
    private let inputs: [[Value]] = [[.bool(true)], [.text("")], [.number(1), .number(0)]]

    @Test func firstModeAndOneProjectedRectanglePerRegion() {
        #expect(OrigamiSaliencyDetection.settings(inputs) == 1)
        #expect(OrigamiSaliencyDetection.settings([[], [], []]) == 0)
        let columns = OrigamiSaliencyDetection.columns([
            .init(position: Point2(x: 40, y: 12), size: Point2(x: 32, y: 9)),
            .init(position: Point2(x: 4, y: 55), size: Point2(x: 16, y: 17))
        ], projection: projection)
        #expect(columns == [
            [.bool(true)], [.point(Point2(x: 12, y: 54)), .point(Point2(x: -6, y: 140))],
            [.point(Point2(x: 16, y: 18)), .point(Point2(x: 8, y: 34))], [.bool(false)], [.text("")]
        ])
    }

    @Test func failureAndNoRegionsBothClearGeometryWithoutApplyingOrigin() {
        let failure = OrigamiSaliencyDetection.columns([.init(error: "Vision failed")], projection: projection)
        #expect(failure == [[.bool(false)], [.point(.zero)], [.point(.zero)], [.bool(true)], [.text("Vision failed")]])
        let empty = OrigamiSaliencyDetection.columns([], projection: projection)
        #expect(empty == [[.bool(false)], [.point(.zero)], [.point(.zero)], [.bool(false)], [.text("")]])
    }
}
