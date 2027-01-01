import Foundation
import PaperModel

extension StandardPatches {
    private struct LogState: Sendable {
        let values: [Value]
        let count: Int
    }

    // DebugOutputLogPatch.h (builtin 1020). isDirtyAtLoopIndex means a dirty Value
    // port (all rows) OR a new row, not a comparison of corresponding row values.
    static let origamiLog = PatchDefinition(
        kind: "origamiLog", name: "Log", category: .utility,
        summary: "Writes changes to the running document’s log while Enable is on.",
        inputs: [PortSpec("enable", "Enable", .bool, .bool(true)), .generic("value", "Value")],
        genericTypes: PortType.allCases
    ).wholeLoop { ctx in
        let enabled = ctx.inputs[0], values = ctx.inputs[1]
        let count = max(1, enabled.count, values.count)
        let previous = ctx.state(as: LogState.self)
        // Even disabled rows consume changes. No history beyond the previous loop.
        ctx.state = LogState(values: values, count: count)
        guard let listener = ScriptLog.listener, !enabled.isEmpty else { return }
        let dirty = ctx.triggerForcedDirty || values.contains(where: \.pulseValue)
            || previous?.values.count != values.count
            || !zip(previous?.values ?? [], values).allSatisfy { DelayState.same($0, $1) }
        let start = dirty ? 0 : previous?.count ?? 0
        guard start < count else { return }
        let type = ctx.origamiLogType.flatMap { $0.accepts(ctx.valueType) ? $0 : nil } ?? .native(ctx.valueType)
        for row in start..<count where enabled[row % enabled.count].boolValue {
            // valueAtLoopIndex returns nullValue (Boolean false) on an empty loop.
            let message = values.isEmpty ? (type == .boolean ? "false" : "0") : type.message(values[row % values.count])
            var line = ScriptLine(extensionID: nil, item: "Log", message: message, isError: false,
                                  node: ctx.node, row: count > 1 ? row : -1)
            line.valueType = type.rawValue
            listener(line)
        }
    }
}

private extension OrigamiLogType {
    /// DebugOutputLogPatch spells out booleans; other values use ToStringVisitor.
    func message(_ value: Value) -> String {
        func pair(_ a: Double, _ b: Double) -> String { OrigamiJSON.format(a) + ", " + OrigamiJSON.format(b) }
        func fixed(_ n: Double) -> String { "Type: FIXED Value: " + OrigamiJSON.format(n) }
        func spacingText(_ axis: Value) -> String {
            let fields = axis.arrayValue
            let mode = fields.first?.numberValue
            let name = mode == 1 ? "BETWEEN" : mode == 2 ? "AROUND" : "FIXED"
            return "Type: \(name) Value: " + OrigamiJSON.format(fields.count == 2 ? fields[1].numberValue : 0)
        }
        switch self {
        case .boolean: return value.boolValue ? "true" : "false"
        case .float: return OrigamiJSON.format(value.numberValue)
        case .integer: return String(OrigamiJSON.integer(value.numberValue))
        case .string: return value.textValue
        case .rawData:
            guard let bytes = OrigamiBase64Type.raw.decodedBytes(value.textValue) else { return "" }
            return String(decoding: bytes, as: UTF8.self)
        case .patchIndexPath:
            var id: UInt64 = 0
            for case let .object(step) in value.arrayValue {
                if let part = step["patch"].flatMap({ UInt64($0.textValue) }) { id ^= part }
            }
            return String(id)
        case .vec2: return pair(value.pointValue.x, value.pointValue.y)
        case .vec3, .vec4:
            if case let .color(c) = value { return pair(c.red, c.green) + ", " + pair(c.blue, c.alpha) }
            let parts = value.arrayValue
            return (0..<(self == .vec3 ? 3 : 4)).map { OrigamiJSON.format($0 < parts.count ? parts[$0].numberValue : 0) }.joined(separator: ", ")
        case .color: return "Color"
        case .unstructured:
            if case let .text(text) = value { return text }
            return "unstructured"
        case .path: return value.arrayValue.isEmpty ? "Empty Path" : "Path"
        case .textAttributes: return value.arrayValue.isEmpty ? "Empty Text Attributes" : "Text Attributes"
        case .layerEffects: return value.arrayValue.isEmpty ? "Empty Layer Effects" : "Layer Effects"
        case .dimension: return fixed(value.numberValue)
        case .dimensionPair: return "X: \(fixed(value.sizeValue.width)) Y: \(fixed(value.sizeValue.height))"
        case .spacing: return spacingText(value)
        case .spacingPair:
            let axes = OrigamiSpacing.pair(value).arrayValue
            return "X: \(spacingText(axes[0])) Y: \(spacingText(axes[1]))"
        }
    }
}
