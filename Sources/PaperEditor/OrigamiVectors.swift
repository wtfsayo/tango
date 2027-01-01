import Foundation
import PaperEngine
import PaperModel

nonisolated extension OrigamiGraph.SourcePort {
    var isLayoutSpacing: Bool { tag == 407 || (type == 20 && name.lowercased() == "spacing") }
}

nonisolated extension OrigamiGraph.SourcePatch {
    var vectorBuiltin: UInt64? {
        switch builtin {
        case 8000...8005, 8013, 8014: builtin
        case 0:
            switch prototype {
            case "builtin.point": 8000
            case "builtin.point3D": 8001
            case "builtin.vec4": 8002
            case "builtin.getPoint": 8003
            case "builtin.getPoint3D": 8004
            case "builtin.getVec4": 8005
            case "builtin.makeSpacingVec2": 8013
            case "builtin.getSpacingVec2": 8014
            default: nil
            }
        default: nil
        }
    }

    var vectorKind: String? {
        switch vectorBuiltin {
        case 8000: outputs.first?.signalType == .size ? "makeSize" : "makePoint"
        case 8001: "vector3D"
        case 8002: "origamiMake" + vectorSuffix
        case 8005: "origamiGet" + vectorSuffix
        case 8003: inputs.first?.signalType == .size ? "origamiGetSize" : "splitPoint"
        case 8004: "split3D"
        case 8013: "origamiMakeSpacingVec2"
        case 8014: "origamiGetSpacingVec2"
        default: nil
        }
    }

    private var vectorSuffix: String {
        let subtype = (vectorBuiltin == 8002 ? outputs : inputs).first?.subtype
        return subtype == 12 ? "Edges" : subtype == 13 ? "Corners" : "Vec4"
    }

    // makevec.h and getvec.h use different tag ranges. Only untagged files
    // depend on declaration order, including the two unnamed spacing outputs.
    func vectorIndex(tag: UInt64, input: Bool, index: Int) -> Int? {
        guard let builtin = vectorBuiltin else { return nil }
        if tag == 0 { return index }
        switch builtin {
        case 8000...8002, 8013: return input ? Int(exactly: tag - 1) : 0
        case 8014: return input ? 0 : tag == 100 ? 0 : tag == 200 ? 1 : nil
        default: return input ? 0 : tag >= 201 ? Int(exactly: tag - 201) : nil
        }
    }
}

nonisolated extension OrigamiGraph {
    func layoutAlignment(_ source: SourcePatch) -> Point2 {
        guard let port = source.inputs.first(where: { $0.tag == 403 || $0.name == "Alignment" }) else { return .zero }
        return (values[port.id] ?? port.defaultValue)?.pointValue ?? .zero
    }

    mutating func vectorBridge(_ output: PortRef, source: SourcePort?, target: SourcePort?,
                               left: PortType, right: PortType, at origin: Point2, cables: inout [Connection]) -> PortRef? {
        let fromSpacing = (left == .array || left == .json) && (source?.type == 19 || source?.type == 20)
        let toSpacing = right == .array && (target?.type == 19 || target?.type == 20)
        let position = Point2(x: origin.x - 288, y: origin.y)
        if left == .array && source?.type == 3 && right == .color
            || left == .color && right == .array && target?.type == 3 {
            let toColor = right == .color
            var cast = PatchNode(kind: toColor ? "origamiVectorToColor" : "origamiColorToVector", position: position)
            if sourceProfile == .displayP3 { cast.inputs["colorSpace"] = .text(OrigamiColorSpace.displayP3.rawValue) }
            generated.append(cast)
            cables.append(.init(from: output, to: .init(node: cast.id, port: toColor ? "vector" : "color")))
            return .init(node: cast.id, port: toColor ? "color" : "vector")
        }
        if toSpacing && (source?.type != target?.type || left != .array)
            || fromSpacing && (right == .number || right == .point || right == .size) {
            let layout = PatchNode(kind: "origamiSpacingLayout", position: position)
            generated.append(layout)
            cables.append(.init(from: output, to: .init(node: layout.id, port: "value")))
            let port = toSpacing ? (target?.type == 19 ? "selected" : "spacing") : right == .number ? "amount" : "size"
            return .init(node: layout.id, port: port)
        }
        if right == .array && target?.type == 3 && (left == .number || left == .bool || left == .point || left == .size || source?.type == 2)
            || left == .array && source?.type == 3 && (right == .point || right == .size) {
            let cast = PatchNode(kind: "origamiVectorValue", position: position)
            generated.append(cast)
            cables.append(.init(from: output, to: .init(node: cast.id, port: "value")))
            return .init(node: cast.id, port: right == .array ? "vector" : "point")
        }
        if left == .array, source?.type == 3, right == .number, target?.isCornerRadius != true {
            let split = PatchNode(kind: "origamiGetVec4", position: position)
            generated.append(split)
            cables.append(.init(from: output, to: .init(node: split.id, port: "vector")))
            return .init(node: split.id, port: "x")
        }
        return nil
    }
}
