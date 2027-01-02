import Foundation
import PaperEngine
import PaperModel

nonisolated extension OrigamiTextFace {
    static func replacingName(in font: Value, with name: String) -> Value {
        guard case var .object(fields) = font else { return .text(name) }
        fields["name"] = .text(name)
        return .object(fields)
    }
}

nonisolated extension OrigamiGraph.SourcePort {
    /// UNSTRUCTURED with `SubtypeUnstructured::Font` (layer_ports.cpp, LayerPorts::FontName):
    /// a face name, or a variable font's map of its "name" and its axes.
    var isFontValue: Bool { type == 13 && subtype == 3 }

    /// Text Style shares its typography tags with text layers. Only the two range
    /// controls have their own tags (TextStyleInputPortTags).
    var textStyleInput: String? {
        switch tag {
        case 1100: "start"
        case 1101: "length"
        case 16: "font"
        case 17: "size"
        case 11: "color"
        case 6: "background"
        case 18: "stroke"
        case 20: "width"
        case 180: "spacing"
        case 185: "decoration"
        case 186: "transform"
        default: nil
        }
    }

    /// A Text Layer's or Text Input's Font Name (LayerPorts::FontName), as the layer's
    /// properties take it by name.
    var isFontName: Bool { name.lowercased() == "font name" }
}

nonisolated extension OrigamiGraph {
    /// A font port's stored value when it is UNSTRUCTURED, as Tango JSON; nil when it stores
    /// anything else, such as the STRING of an older file, which is read as it always was.
    /// An UnstructuredF without a value is UNDEFINED, whose name is empty.
    func fontLiteral(_ port: SourcePort) throws -> Value? {
        guard let raw = valueTables[port.id] ?? port.defaultTable, try buffer.scalar(raw, 0, 1) == 13 else { return nil }
        return try buffer.table(raw, 10).map { try buffer.unstructured($0) } ?? OrigamiJSON.undefined
    }

    /// A cable into an imported text's or field's Font Name carries a face name or a variable
    /// font's value, which Origami reads with `fontNameFromValue` on every frame
    /// (`TextConfiguratorHelper::updateValue`) and Tango keeps as a family, a weight and an
    /// italic (`applyText`): a Font Face patch on the cable splits it and drives all three, on
    /// the view and on every view that follows the same layer. Text Size measures by name;
    /// Text Style takes the entire value directly so the range retains its descriptor.
    /// Returns the output to cable into `target`, or nil when the cable is not a font's.
    mutating func fontFaceCable(_ output: PortRef, left: PortType, target: PortRef, toPatch: UInt64, at origin: Point2,
                                faces: inout [PortRef: NodeID], cables: inout [Connection]) -> PortRef? {
        guard left != .pulse, let node = nodes[toPatch], node.id == target.node else { return nil }
        let kind = layers[toPatch]?.kind
        let view = node.kind == PatchKind.view && target.port == LayerProperty.fontFamily.rawValue
            && (kind == .text || kind == .textField)
        let named = left == .json && target.port == "font" && node.kind == "origamiTextSize"
        guard view || named else { return nil }
        let face: NodeID
        if let existing = faces[output] {
            face = existing
        } else {
            let adapter = PatchNode(kind: "origamiFontFace", position: .init(x: origin.x - 288, y: origin.y))
            generated.append(adapter)
            cables.append(.init(from: output, to: .init(node: adapter.id, port: "font")))
            faces[output] = adapter.id
            face = adapter.id
        }
        guard view else { return .init(node: face, port: "name") }
        let drives: [(String, LayerProperty)] = [("weight", .fontWeight), ("italic", .italic)]
        for (port, property) in drives {
            let from = PortRef(node: face, port: port)
            cables.append(.init(from: from, to: .init(node: target.node, port: property.rawValue)))
            for route in routes[toPatch] ?? [] {
                cables.append(.init(from: from, to: .init(node: route, port: property.rawValue)))
            }
        }
        return .init(node: face, port: "family")
    }
}
