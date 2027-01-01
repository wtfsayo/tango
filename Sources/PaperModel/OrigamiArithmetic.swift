/// The patch's arithmetic type belongs to the variant, not to each cable.
/// Keep widths here because Tango represents both VEC3 and VEC4 as arrays.
package struct OrigamiArithmetic: Codable, Hashable, Sendable {
    package enum Operand: String, Codable, Sendable {
        case number, index, point, size, vector3, vector4, legacyColor, color, spacingAxis, spacing
    }

    package let inputs: [Operand]
    package let evaluation: Operand
    package let output: Operand
    package let displayP3: Bool

    package init(inputs: [Operand], evaluation: Operand, output: Operand, displayP3: Bool) {
        self.inputs = inputs
        self.evaluation = evaluation
        self.output = output
        self.displayP3 = displayP3
    }
}
