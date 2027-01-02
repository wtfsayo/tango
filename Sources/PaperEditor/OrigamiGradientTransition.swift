import PaperEngine

nonisolated extension OrigamiGraph {
    /// Only COLOR is GradientColor. A legacy VEC4 Transition still interpolates four axes.
    func colorTransition(_ source: SourcePatch) -> Bool {
        source.builtin == 1007 && source.outputs.count == 1 && source.outputs[0].type == 30
    }

    /// Read the complete literal before arithmeticLiteral reduces it to a scalar color.
    /// The same reachability pass promotes these and transitions driven only by cables.
    func transitionGradient(_ source: SourcePatch, port: SourcePort) throws -> LayerGradient? {
        guard colorTransition(source), port.type == 30, let raw = valueTables[port.id] ?? port.defaultTable else { return nil }
        if let gradient = try buffer.gradient(raw, space: sourceProfile == .displayP3 ? .displayP3 : .sRGB) {
            return gradient
        }
        // An explicitly empty gradient is not transparent black: it yields to the other
        // endpoint at every intermediate progress. A one-stop literal is still a solid.
        if try buffer.scalar(raw, 0, 1) == 30, let table = try buffer.table(raw, 20),
           try buffer.vector(table, 0).isEmpty {
            let radial = try buffer.scalar(table, 1, 1) == 2
            return LayerGradient(shape: radial ? .radial : .linear, stops: [], start: .zero, end: .init(x: 1, y: 1))
        }
        return nil
    }
}
