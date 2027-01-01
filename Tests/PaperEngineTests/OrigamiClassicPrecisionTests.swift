import Testing
import PaperModel

@Suite struct OrigamiClassicPrecisionTests {
    @Test func scalarEaseOutRoundsOnlyAfterAddingTheStartValue() throws {
        // Origami's Loop_Expand and Interaction_Touch, normalized to a one-second duration.
        // Rounding the product first moves each result by one ULP in opposite directions.
        for (curve, start, progress, expected) in [
            (2.0, 1.0, 0.20000000399999995, 0.6399999936000001),
            (11.0, 0.052335957288706138, 0.4333333419999992, 0.019399871628109782),
        ] {
            var classic = try OrigamiAnimationTests.Driver("origamiClassicAnimation")
            classic.frame([.number(start), .number(1), .number(curve)], dt: 0)
            let target: [Value] = [.number(0), .number(1), .number(curve)]
            classic.frame(target, dt: 0)
            let output = classic.frame(target, dt: progress).numberValue
            #expect(output == expected, "curve \(curve)")
        }
    }
}
