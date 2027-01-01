import Testing
import PaperModel
@testable import PaperEngine

@Suite struct OrigamiSmoothValuePrecisionTests {
    @Test func smoothValueFusesThePreviousOutputShare() throws {
        var smooth = try OrigamiAnimationTests.Driver("origamiSmoothValue")
        let inputs: [Value] = [.number(0.6865172740329979), .number(0.8), .number(-1), .bool(false)]
        let first = smooth.frame(inputs, dt: 1.0 / 60)
        let second = smooth.frame(inputs, dt: 1.0 / 60)
        #expect(first.numberValue == 0.13730345480659956)
        #expect(second.numberValue == 0.24714621865187922)
    }
}
