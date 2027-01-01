import PaperModel
import Testing
@testable import PaperEngine

@Suite struct OrigamiHandDetectionTests {
    private typealias Hand = OrigamiHandDetection
    private let projection = OrigamiImageProjection(origin: .init(x: 10, y: -20), scale: .init(x: 2, y: 0.5))

    @Test func projectsEveryJointBeforePackingOneArray() {
        let fingers = (0..<5).map { index in
            (0..<4).map { joint in Point2(x: Double(index), y: Double(joint * 2)) }
        }
        let left = Hand.Feature(chirality: .left, wrist: .init(x: 5, y: 80), fingers: fingers)
        let right = Hand.Feature(chirality: .right, wrist: .zero, fingers: fingers)
        var inputs: [[Value]] = [[.bool(true)], [.text("")], [.number(1), .number(2)], [.number(0), .number(1)]]
        func point(_ x: Double, _ y: Double) -> Value { .object(["x": .number(x), "y": .number(y)]) }
        func hand(_ side: Double, _ wrist: Value, _ digits: [Value]) -> Value {
            .object(["chirality": .number(side), "wrist": wrist, "fingers": .array(digits)])
        }
        let projected: [Value] = [10.0, 12, 14, 16, 18].map { x in
            .array([point(x, -20), point(x, -19), point(x, -18), point(x, -17)])
        }
        let relative = Hand.rows([left, right], inputs: inputs, projection: projection)
        #expect(relative == [[.array([hand(1, point(20, 20), projected)])]])

        inputs[2] = [.number(2)]
        inputs[3] = [.number(1)]
        let pixels: [Value] = [0.0, 1, 2, 3, 4].map { x in
            .array([point(x, 0), point(x, 2), point(x, 4), point(x, 6)])
        }
        let absolute = Hand.rows([left, right], inputs: inputs, projection: projection)
        #expect(absolute == [[.array([hand(1, point(5, 80), pixels), hand(2, point(0, 0), pixels)])]])
    }

    @Test func emptyDetectionIsAnEmptyArrayNotAnEmptyLoop() {
        var inputs: [[Value]] = [[.bool(true)], [.text("")], [], []]
        #expect(Hand.settings(inputs) == 2)
        #expect(Hand.rows([], inputs: inputs, projection: projection) == [[.array([])]])
        inputs[2] = [.number(-1e308)]
        #expect(Hand.settings(inputs) == 1)
        inputs[2] = [.number(1e308)]
        #expect(Hand.settings(inputs) == 16)
    }
}
