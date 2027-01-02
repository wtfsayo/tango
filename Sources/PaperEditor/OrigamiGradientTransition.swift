import PaperEngine

nonisolated extension OrigamiGraph {
    /// Only COLOR is GradientColor. VEC4 retains its ordinary component arithmetic.
    func gradientBlendKind(_ source: SourcePatch) -> String? {
        guard source.outputs.count == 1, source.outputs[0].type == 30 else { return nil }
        switch source.builtin {
        case 1007: return LayerGradient.transitionKind
        case 4018 where source.inputs.count == 4: return LayerGradient.combinerKind
        default: return nil
        }
    }

    /// Read the complete literal before arithmeticLiteral reduces it to a scalar color.
    /// The same reachability pass promotes blends driven only by cables.
    func blendGradientLiteral(_ source: SourcePatch, port: SourcePort) throws -> LayerGradient? {
        guard gradientBlendKind(source) != nil, port.type == 30,
              let raw = valueTables[port.id] ?? port.defaultTable else { return nil }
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
