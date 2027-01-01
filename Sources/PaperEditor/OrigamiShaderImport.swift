import Foundation
import PaperEngine
import PaperModel

nonisolated extension OrigamiGraph.SourcePort {
    /// These do not participate in name-based view matching: a uniform can itself be
    /// called opacity, size or color. Stroke and Shadow are inert on the pinned Shader.
    var isShaderSpecific: Bool {
        (14001...14003).contains(tag) || (14100...14199).contains(tag)
            || [18, 20, 21, 22, 27, 29, 34, 160, 161, 162, 163].contains(tag)
            || (tag == 0 && ["_skslShaderSource", "_metalShaderSource", "_shaderUniforms"].contains(name))
    }
}

nonisolated extension OrigamiGraph {
    private struct ShaderMetadata: Decodable {
        let name: String
        let type: String?
        let isArray: Bool?
        let defaultValue: [Double]?
    }

    // shader_layer.cpp's default for a new layer, before the editor has applied code.
    private static let defaultSKSL = """
    // SKSL Shader
    // Standard uniforms:
    //   iResolution = Layer size in pixels (width, height, 0)

    half4 main(float2 fragCoord) {
      // Normalize coordinates to 0-1 range
      float2 uv = fragCoord/iResolution.xy;
      return half4(uv, 0, 1);
    }

    """

    mutating func applyShader(_ source: SourcePatch, id: UInt64, node: inout PatchNode, mapped: inout [UInt64: String]) throws {
        guard var layer = layers[id] else { return }
        func text(_ tag: UInt64, _ name: String) -> String? {
            guard let port = source.inputs.first(where: { $0.tag == tag || ($0.tag == 0 && $0.name == name) }),
                  case let .text(value)? = values[port.id] ?? port.defaultValue else { return nil }
            return value
        }
        let cachedMetal = text(14002, "_metalShaderSource")
        let original = text(14001, "_skslShaderSource") ?? ((cachedMetal ?? "").isEmpty ? Self.defaultSKSL : "")
        let metadata = text(14003, "_shaderUniforms") ?? ""
        if source.name.isEmpty { layer.name = "Shader" }
        if layer.properties[.size] == nil { layer.set(.size, .size(.init(width: 300, height: 300))) }
        layer.set(.fill, .color(.clear))
        var shader: ShaderUse
        do {
            var program = try OrigamiShaderProgram(original)
            shader = ShaderUse(source: try program.translate())
            let inputs = program.inputs
            let records: [ShaderMetadata]
            if metadata.isEmpty {
                records = inputs.map { .init(name: $0.name, type: nil, isArray: nil, defaultValue: nil) }
            } else {
                guard metadata.utf8.count <= 262_144,
                      let decoded = try? JSONDecoder().decode([ShaderMetadata].self, from: Data(metadata.utf8)),
                      decoded.count == inputs.count, Set(decoded.map(\.name)) == Set(inputs.map(\.name)) else {
                    throw OrigamiShaderProgram.Issue.unsupported("The stored uniform list does not match the SKSL declarations.")
                }
                records = decoded
            }
            var bindings: [UInt64: String] = [:]
            var seen = Set<UInt64>()
            for port in source.inputs where (14100...14199).contains(port.tag) {
                let slot = Int(port.tag - 14100)
                guard records.indices.contains(slot), seen.insert(port.tag).inserted else {
                    throw OrigamiShaderProgram.Issue.unsupported("An input has a duplicate or missing uniform slot.")
                }
                bindings[port.id] = records[slot].name
            }
            for record in records {
                guard let input = inputs.first(where: { $0.name == record.name }), record.isArray != true,
                      record.type == nil || record.type?.replacingOccurrences(of: "half", with: "float") == input.kind.rawValue else {
                    throw OrigamiShaderProgram.Issue.unsupported("Incompatible uniform metadata.")
                }
                let port = source.inputs.first { bindings[$0.id] == input.name }
                if let port, let value = try shaderLiteral(port, kind: input.kind) {
                    shader.inputs[input.name] = value
                } else if let defaults = record.defaultValue, let value = Self.shaderDefault(defaults, kind: input.kind) {
                    shader.inputs[input.name] = value
                } else if input.kind == .float3 || (input.kind == .float4 && !input.color) {
                    shader.inputs[input.name] = .color(.black)
                }
            }
            if inputs.contains(where: { ($0.kind == .float3 || $0.kind == .float4) && !$0.color }) {
                warnings.append("“\(layer.name)” uses color inputs for 3D and 4D shader vectors. Vector cables and out-of-range components may differ.")
            }
            if cachedMetal?.isEmpty == true {
                warnings.append("“\(layer.name)” has no compiled Origami shader. Tango uses its SKSL, as Origami’s Skia renderer does.")
            }
            for (port, name) in bindings { mapped[port] = ShaderUse.portID(name) }
        } catch OrigamiShaderProgram.Issue.unsupported(let reason) {
            // The editor reports a missing entry point and remains editable. Never put
            // untrusted text in this source, even as a comment or a cached Metal program.
            shader = ShaderUse(source: "// Unsupported Origami shader. \(reason)")
            warnings.append("“\(layer.name)” could not run as a Tango shader. \(reason) The original SKSL is stored with the view.")
        }
        shader.origamiSource = original
        layer.shader = shader
        layers[id] = layer
        node.script = shader.source
    }

    private func shaderLiteral(_ port: SourcePort, kind: ShaderSource.Kind) throws -> Value? {
        let value = values[port.id] ?? port.defaultValue
        if kind == .float3 || kind == .float4 {
            if case .color = value { return value }
            if let vector = try arrayLiteral(port) ?? value, case .array(let components) = vector {
                return Self.shaderDefault(components.map(\.numberValue), kind: kind)
            }
        }
        return value?.coerced(to: kind.portType)
    }

    private static func shaderDefault(_ values: [Double], kind: ShaderSource.Kind) -> Value? {
        switch kind {
        case .float, .int: return values.first.map(Value.number)
        case .float2 where values.count >= 2: return .point(.init(x: values[0], y: values[1]))
        case .float3 where values.count >= 3: return .color(.init(red: values[0], green: values[1], blue: values[2]))
        case .float4 where values.count >= 4: return .color(.init(red: values[0], green: values[1], blue: values[2], alpha: values[3]))
        default: return nil
        }
    }
}
