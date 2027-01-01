import Foundation
import Testing
import PaperModel
import PaperEngine
import PaperRender
@testable import PaperEditor

@Suite struct OrigamiShaderImportTests {
    private static let source = """
    uniform float time;
    layout(color) uniform half4 tint;
    uniform float opacity;
    half4 main(float2 fragCoord) {
        float2 uv = fragCoord / iResolution.xy;
        float pulse = 0.5 + 0.5 * sin(time);
        return half4(mix(tint.rgb, float3(uv, pulse), opacity), 1);
    }
    """

    @Test func shaderAndTimeCableSurviveEditingAndReopening() throws {
        let (package, warnings) = try OrigamiImport.load(Self.file(), sourceProfile: .sRGB)
        #expect(!warnings.contains { $0.contains("Sky") || $0.contains("omitted") }, "\(warnings)")
        let store = DocumentStore(package: package)
        let layer = try #require(store.document.screen.children.first)
        let shader = try #require(layer.shader)
        #expect(layer.type == .shader)
        #expect(shader.origamiSource == Self.source)
        #expect(!shader.source.contains("unsafeCache"))
        #expect(layer.value(.opacity) == .number(1))
        #expect(shader.inputs["opacity"] == .number(0.75))
        #expect(shader.inputs["tint"] == .color(.init(red: 0.75, green: 0.25, blue: 0.5)))
        let node = try #require(store.viewNode(for: layer.id))
        let ports = store.visiblePorts(for: node)
        #expect(ports.input("shader.tint")?.type == .color)
        #expect(ports.input("shader.opacity")?.type == .number)
        #expect(store.document.graph.connections.map(\.to) == [.init(node: node.id, port: "shader.time")])
        store.setLiteral(.number(0.25), node: node.id, port: "shader.opacity")
        let color = store.addPatch("makeColor")
        store.setLiteral(.number(1), node: color, port: "green")
        #expect(store.connect(from: .init(node: color, port: "color"), to: .init(node: node.id, port: "shader.tint")))
        let edited = shader.source.replacingOccurrences(of: "sin(", with: "cos(")
        store.setShader(edited, of: layer.id)
        let saved = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(saved.layer(layer.id)?.shader?.origamiSource == Self.source)
        let runtime = Runtime(document: saved)
        runtime.tick(dt: 0)
        runtime.advance(seconds: 0.25)
        let frame = try #require(runtime.resolvedLayer(layer.id)?.shader)
        #expect(frame.source == edited)
        #expect(frame.values["opacity"] == .number(0.25))
        #expect(frame.values["tint"] == .color(.init(red: 0, green: 1, blue: 0)))
        #expect((frame.values["time"]?.numberValue ?? 0) > 0.2)
        #expect(ShaderCompiler.error(in: frame.source) == nil)
    }

    @Test func defaultGradientUsesPixelCoordinatesAndChildSamplingUsesTheLayerImage() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1, 2]
        graph.patches[1] = .init(builtin: 7025, prototype: "builtin.layer.shader", name: "", inputs: [], outputs: [])
        let sample = "half4 main(float2 p) { return iImage1.eval(p); }"
        graph.patches[2] = .init(builtin: 7025, prototype: "builtin.layer.shader", name: "Child", inputs: [
            .init(id: 21, name: "_skslShaderSource", defaultValue: .text(sample), tag: 14001),
        ], outputs: [])
        try graph.createNodes()
        let gradient = try #require(graph.layers[1]?.shader)
        let child = try #require(graph.layers[2]?.shader)
        #expect(!ShaderSource.interface(of: gradient.source).readsContent)
        #expect(ShaderSource.interface(of: child.source).readsContent)
        let picture = ViewerSnapshot.bitmap(of: ShaderViewTests.document(gradient.source))
        #expect(ShaderViewTests.near(ShaderViewTests.color(picture, 45, 95), [65, 193, 0]))
        let blue = ShaderViewTests.document(child.source, fill: .init(red: 0, green: 0, blue: 1))
        #expect(ShaderViewTests.near(ShaderViewTests.color(ViewerSnapshot.bitmap(of: blue), 60, 60), [0, 0, 255]))
    }

    @Test func metadataDefaultsAndStoredValuesUseTheNamedSlots() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        let source = """
        uniform float2 center;
        uniform int rings;
        half4 main(float2 p) {
            float r = distance(p / iResolution.xy, center);
            return half4(float3(fract(r * float(rings))), 1);
        }
        """
        let metadata = #"[{"name":"rings","type":"int","defaultValue":[3]},{"name":"center","type":"float2","defaultValue":[0.25,0.5]}]"#
        graph.patchOrder = [1]
        graph.patches[1] = .init(builtin: 7025, prototype: "builtin.layer.shader", name: "Rings", inputs: [
            .init(id: 11, name: "_skslShaderSource", defaultValue: .text(source), tag: 14001),
            .init(id: 12, name: "_shaderUniforms", defaultValue: .text(metadata), tag: 14003),
            .init(id: 13, name: "Size", defaultValue: .number(3), type: 6, tag: 14100),
            .init(id: 14, name: "Position", type: 1, tag: 14101),
        ], outputs: [])
        graph.values[13] = .number(7)
        try graph.createNodes()
        let shader = try #require(graph.layers[1]?.shader)
        #expect(shader.inputs["rings"] == .number(7))
        #expect(shader.inputs["center"] == .point(.init(x: 0.25, y: 0.5)))
        #expect(graph.ports[1]?[13] == "shader.rings")
        #expect(graph.ports[1]?[14] == "shader.center")
        #expect(ShaderCompiler.error(in: shader.source) == nil)
    }

    @Test func incompatibleCodeAndStaleMetadataAreInertAfterReopening() throws {
        for source in ["#include <metal_stdlib>\nhalf4 main(float2 p) { return half4(1); }",
                       "half4 main(float2 p) { while (true) {} return half4(0); }",
                       "half4 main(float2 p) { return arbitraryCall(p); }",
                       "half4 main(float2 p) { return half4(1); }",
                       "half4 main(float2 p) { return half4(" + String(repeating: "-", count: 512) + "1); }"] {
            let (package, warnings) = try OrigamiImport.load(Self.file(source: source))
            #expect(warnings.contains { $0.contains("could not run") })
            let saved = try PaperModel.Document.decode(from: package.document.encoded())
            let use = try #require(saved.screen.children.first?.shader)
            #expect(use.origamiSource == source)
            #expect(ShaderSource.interface(of: use.source).error != nil)
            #expect(!use.source.contains("unsafeCache"))
            #expect(!use.source.contains(source))
            #expect(saved.graph.connections.isEmpty)
        }
    }

    /// A real ORGM graph with dynamic inputs in a different order from their tags.
    /// The display labels are not what binds a shader input to a declaration.
    private static func file(source: String = Self.source) -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file(), graph = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), graph)
        let hierarchy = b.table(2, [1]), children = b.vector(1), child = b.table(1, [0])
        b.link(b.slot(graph, 3), hierarchy)
        b.link(b.slot(hierarchy, 1), children)
        b.link(children + 4, child)
        b.number(b.slot(child, 0), 1, 8)
        let patches = b.vector(2), layer = b.table(6, [0, 1, 4, 5]), time = b.table(7, [0, 1, 6])
        b.link(b.slot(graph, 9), patches)
        b.link(patches + 4, layer)
        b.link(patches + 8, time)
        b.number(b.slot(layer, 0), 1, 8)
        b.number(b.slot(layer, 1), 7025, 2)
        let name = b.string("Sky")
        b.link(b.slot(layer, 4), name)
        b.number(b.slot(time, 0), 2, 8)
        b.number(b.slot(time, 1), 5000, 2)
        let inputs = b.vector(6), outputs = b.vector(1)
        b.link(b.slot(layer, 5), inputs)
        b.link(b.slot(time, 6), outputs)
        func port(_ location: Int, _ id: UInt64, _ tag: UInt64, _ name: String, _ type: UInt64) -> Int {
            let p = b.table(5, [0, 1, 2, 3, 4])
            b.link(location, p)
            b.number(b.slot(p, 0), id, 8)
            b.number(b.slot(p, 1), tag, 8)
            let label = b.string(name), info = OrigamiFixture.typeInfo(&b, type: type)
            b.link(b.slot(p, 2), label)
            b.link(b.slot(p, 3), info)
            return b.slot(p, 4)
        }
        let records = #"[{"name":"time","type":"float"},{"name":"tint","type":"float4","isColor":true},{"name":"opacity","type":"float"}]"#
        for (i, pair) in [("_skslShaderSource", source), ("_metalShaderSource", "kernel void unsafeCache() {}"), ("_shaderUniforms", records)].enumerated() {
            let location = port(inputs + 4 * (i + 1), 10 + UInt64(i), 14001 + UInt64(i), pair.0, 11)
            let value = b.table(9, [0, 8]), text = b.string(pair.1)
            b.link(location, value)
            b.number(b.slot(value, 0), 11, 1)
            b.link(b.slot(value, 8), text)
        }
        let opacity = port(inputs + 16, 13, 14102, "opacity", 0)
        let tint = port(inputs + 20, 14, 14101, "Color", 30)
        let clock = port(inputs + 24, 15, 14100, "Clock", 0)
        let output = port(outputs + 4, 20, 0, "Time", 0)
        let amount = OrigamiFixture.numberValue(&b, 0.75), zero = OrigamiFixture.numberValue(&b, 0)
        b.link(opacity, amount)
        b.link(clock, zero)
        b.link(output, zero)
        let color = b.table(21, [0, 20]), gradient = b.table(1, [0]), stops = b.vector(1), stop = b.table(5, [1])
        b.link(tint, color)
        b.number(b.slot(color, 0), 30, 1)
        b.link(b.slot(color, 20), gradient)
        b.link(b.slot(gradient, 0), stops)
        b.link(stops + 4, stop)
        for (i, channel) in [0.75, 0.25, 0.5, 1.0].enumerated() { b.number(b.slot(stop, 1 + i), channel.bitPattern, 8) }
        let cables = b.vector(1)
        b.link(b.slot(graph, 10), cables)
        OrigamiFixture.cable(&b, vector: cables, index: 0, from: (2, 20), to: (1, 15))
        return b.data
    }
}
