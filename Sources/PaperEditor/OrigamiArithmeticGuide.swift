import PaperEngine
import PaperModel

extension PatchGuide {
    static let origamiArithmetic: [String: PatchGuide] = {
        var guides: [String: PatchGuide] = [:]
        for operation in OrigamiArithmetic.Operation.allCases {
            guides[operation.rawValue] = PatchGuide("\(operation.name) each component separately, starting with the first two inputs and continuing in order.",
                inputs: ["value": "A number applies to every component, including alpha. Shorter loops repeat."],
                outputs: ["result": "The result for each loop item. Nonfinite components become zero after each step; whole-number math drops fractions toward zero."],
                tags: ["origami", "math", "vector", "color"])
        }
        return guides
    }()
}
