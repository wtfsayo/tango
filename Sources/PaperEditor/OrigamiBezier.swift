import Foundation
import PaperModel
import PaperEngine

// Origami's Cubic Bezier Curve (builtin 4025) and Cubic Bezier Animation (4026) become the
// editable patches that run them (spec 7.9). Their handle inputs have no names in Origami,
// so ports are matched by tag (bezier_curve.h), then by position for a document without tags.
nonisolated extension OrigamiGraph {
    func handlesBezier(_ source: SourcePatch) -> Bool {
        source.builtin == 4025 || source.builtin == 4026
    }

    /// A stored literal as `Value::operator Float()` reads it: a vector gives its X, a boolean
    /// 0 or 1, and a gradient color whether it has any stop.
    static func bezierNumber(_ value: Value, sourceType: UInt64?) -> Double? {
        switch value {
        case let .number(number): return number
        case let .bool(on): return on ? 1 : 0
        case let .point(point): return point.x
        case let .size(size): return size.width
        case let .color(color): return sourceType == 30 ? 1 : color.red
        default: return nil
        }
    }

    mutating func prepareBezier() throws {
        let registry = PatchRegistry.standard
        for id in patchOrder {
            guard let source = patches[id], handlesBezier(source) else { continue }
            let animation = source.builtin == 4026
            let kind = animation ? "origamiCubicBezierAnimation" : "origamiCubicBezier"
            var node = PatchNode(kind: kind, position: source.position ?? .zero, name: source.name.isEmpty ? nil : source.name)
            let native = registry.ports(for: node)
            var mapped: [UInt64: String] = [:]
            for (sourcePorts, nativePorts, input) in [(source.inputs, native.inputs, true), (source.outputs, native.outputs, false)] {
                for (index, port) in sourcePorts.enumerated() {
                    guard let key = OrigamiBezier.port(tag: port.tag, input: input, animation: animation)
                        ?? (port.tag == 0 && index < nativePorts.count ? nativePorts[index].id : nil) else { continue }
                    mapped[port.id] = key
                    guard input, let value = values[port.id] ?? port.defaultValue else { continue }
                    if let number = Self.bezierNumber(value, sourceType: port.type) {
                        node.inputs[key] = .number(number)
                    } else {
                        warnings.append("“\(source.name)” has an unsupported \(port.name.isEmpty ? key : port.name) value. Tango’s default was used.")
                    }
                }
            }
            nodes[id] = node
            ports[id] = mapped
        }
    }
}
