import Foundation
import PaperModel
import PaperEngine

// Origami's Text Size (builtin 7200) becomes the editable patch that measures text the same
// way (spec 7.9). Ports are matched by the tags in TextSizePatch.h, then by their order in
// its prototype for a document without tags.
nonisolated extension OrigamiGraph {
    private static let textSizeInputs: [(tag: UInt64, port: String)] = [
        (3, "box"), (5, "text"), (1, "font"), (2, "fontSize"), (6, "characterSpacing"), (7, "lineHeight"), (8, "paragraphSpacing"),
    ]

    func handlesTextSize(_ source: SourcePatch) -> Bool {
        source.builtin == 7200 || source.prototype == "builtin.textSize"
    }

    /// `fontNameFromValue` (foundation/text_attributes.cpp): a variable font's "name" entry,
    /// empty without one, and otherwise the value as text. Its axes never change a measurement.
    static func textSizeFontName(_ value: Value) -> String {
        if case let .object(fields) = value { return fields["name"]?.textValue ?? "" }
        return value.textValue
    }

    mutating func prepareTextSize() throws {
        let registry = PatchRegistry.standard
        for id in patchOrder {
            guard let source = patches[id], handlesTextSize(source) else { continue }
            var node = PatchNode(kind: "origamiTextSize", position: source.position ?? .zero,
                                 name: source.name.isEmpty ? nil : source.name)
            let native = registry.ports(for: node)
            var mapped: [UInt64: String] = [:]
            for (index, port) in source.inputs.enumerated() {
                let names = Self.textSizeInputs
                guard let key = names.first(where: { $0.tag == port.tag })?.port
                    ?? (port.tag == 0 && index < names.count ? names[index].port : nil),
                      let type = native.input(key)?.type else { continue }
                mapped[port.id] = key
                let literal: Value?
                if key == "font", let raw = valueTables[port.id] ?? port.defaultTable,
                   try buffer.scalar(raw, 0, 1) == 13 {
                    // An UnstructuredF without a value is UNDEFINED, whose text is empty.
                    let name = try buffer.table(raw, 10).map { try Self.textSizeFontName(buffer.unstructured($0)) }
                    literal = .text(name ?? "")
                } else {
                    literal = values[port.id] ?? port.defaultValue
                }
                if let value = literal?.coerced(to: type) {
                    node.inputs[key] = value
                } else if literal != nil || valueTables[port.id] != nil {
                    warnings.append("“\(source.name.isEmpty ? "Text Size" : source.name)” has an unsupported \(port.name.isEmpty ? key : port.name) value. Tango’s default was used.")
                }
            }
            for (index, port) in source.outputs.enumerated() where port.tag == 101 || (port.tag == 0 && index == 0) {
                mapped[port.id] = "size"
            }
            nodes[id] = node
            ports[id] = mapped
        }
    }
}
