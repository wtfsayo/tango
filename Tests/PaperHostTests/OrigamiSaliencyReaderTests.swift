import CoreGraphics
import PaperEngine
import PaperModel
import Testing
@testable import PaperHost

@Suite struct OrigamiSaliencyReaderTests {
    @Test func normalizedBoxUsesTopEdgeNotBottomOrCenter() {
        let box = CGRect(x: 0.125, y: 0.25, width: 0.5, height: 0.125)
        let region = OrigamiSaliencyReader.region(box, width: 640, height: 480)
        #expect(region.position == Point2(x: 80, y: 300))
        #expect(region.size == Point2(x: 320, y: 60))
    }
}
