import PaperModel
import PaperEngine

nonisolated extension OrigamiGraph {
    func handlesBase64(_ source: SourcePatch) -> Bool {
        source.builtin == 11004 || source.builtin == 11005
    }

    mutating func prepareBase64() throws {
        // Base64EncodePatch.h / Base64DecodePatch.h. Only the data side varies;
        // loading precedes the result even when an archive has no port names.
        func port(_ ports: [SourcePort], tag: UInt64, index: Int) -> SourcePort? {
            if let tagged = ports.first(where: { $0.tag == tag }) { return tagged }
            return ports.indices.contains(index) && ports[index].tag == 0 ? ports[index] : nil
        }
        var unplaced = 0
        // Account after expansion: many component instances can share one string in the archive.
        var remaining = 16 * 1024 * 1024
        for id in patchOrder {
            guard let source = patches[id], handlesBase64(source) else { continue }
            let encode = source.builtin == 11004
            let input = port(source.inputs, tag: 1001, index: 0)
            let output = port(source.outputs, tag: 2001, index: 1)
            let variant = encode ? input : output
            guard let type = OrigamiBase64Type(rawValue: variant?.type ?? OrigamiBase64Type.image.rawValue),
                  variant?.subtype ?? 0 == 0, !encode || type != .video else {
                let name = source.name.isEmpty ? source.prototype : source.name
                warnings.append("“\(name)” has a type Origami’s Base64 \(encode ? "Encode" : "Decode") doesn’t support and was omitted.")
                continue
            }
            var node = PatchNode(kind: type.kind(encode: encode), name: source.name.isEmpty ? nil : source.name)
            if let position = source.position { node.position = position }
            else {
                node.position = .init(x: Double(unplaced % 5) * 360, y: Double(unplaced / 5) * 360)
                unplaced += 1
            }
            if type == .text || type == .json { node.valueType = type == .json ? .json : .text }
            var mapped: [UInt64: String] = [:]
            if let input {
                let key = encode ? "data" : "text"
                mapped[input.id] = key
                if encode && type == .json {
                    node.inputs[key] = try jsonLiteral(input)
                } else if encode && type == .raw {
                    // ValueF.rawDataVal.data_ is expanded into Tango’s Base64 text.
                    if let raw = valueTables[input.id] ?? input.defaultTable,
                       try buffer.scalar(raw, 0, 1) == 28, let data = try buffer.table(raw, 19),
                       let bytes = try buffer.table(data, 0), try buffer.uint(bytes, 4) > UInt64(OrigamiBase64Type.byteLimit) {
                        warnings.append("Base64 Encode’s raw data exceeds 4 MiB. Its input was left empty.")
                    } else {
                        node.inputs[key] = try scalarLiteral(input, builtin: source.builtin)?.coerced(to: .text)
                    }
                } else if !encode, let raw = valueTables[input.id] ?? input.defaultTable, try buffer.hasLargeText(raw) {
                    let limit = min(remaining, ((OrigamiBase64Type.byteLimit + 2) / 3) * 4)
                    guard let text = try buffer.string(raw, 8, limit: limit) else { throw OrigamiImport.Error.invalidGraph }
                    remaining -= text.utf8.count
                    node.inputs[key] = .text(text)
                } else {
                    node.inputs[key] = (values[input.id] ?? input.defaultValue)?.coerced(to: .text)
                }
            }
            if let queue = port(source.inputs, tag: 1002, index: 1) {
                mapped[queue.id] = "queue"
                node.inputs["queue"] = (values[queue.id] ?? queue.defaultValue)?.coerced(to: .bool)
            }
            if let loading = port(source.outputs, tag: 2000, index: 0) { mapped[loading.id] = "loading" }
            if let output { mapped[output.id] = encode ? "text" : "data" }
            nodes[id] = node
            ports[id] = mapped
        }
    }
}
