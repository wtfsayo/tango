import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Accent Color (builtin 8012) has no PatchPrototype in Origami, so its output holds its stored
/// default whatever picture it is given. Preserve both ports when every reader takes a Color
/// and the stored type reads exactly.
@Suite struct OrigamiAccentColorImportTests {
    private typealias Port = OrigamiGraph.SourcePort

    private static let accent: UInt64 = 2, reader: UInt64 = 3

    /// Accent Color as material.Home stores it: Image (tag 100) in, Color (tag 200, VEC4
    /// subtype 4) out. The Color to HSL reads the output through a Color input.
    private func imported(
        output: Port = Port(id: 22, name: "Color", type: 3, subtype: 4, tag: 200),
        image: Value? = nil, readerType: UInt64 = 3, fed: Bool = true,
        data: Data = Data(), profile: OrigamiImport.SourceProfile = .sRGB
    ) throws -> OrigamiGraph {
        var graph = OrigamiGraph(data: data, assets: [:], sourceProfile: profile)
        graph.patches = [
            Self.accent: .init(builtin: 8012, prototype: "builtin.color.accentColor", name: "Accent Color",
                               inputs: [Port(id: 21, name: "Image", defaultValue: image, type: 7, tag: 100)],
                               outputs: [output]),
            Self.reader: .init(builtin: 8009, prototype: "builtin.color.toHsl", name: "",
                               inputs: [Port(id: 31, name: "Color", type: readerType, subtype: readerType == 3 ? 4 : 0, tag: 1)],
                               outputs: (0..<4).map { Port(id: 32 + UInt64($0), name: "", type: 0, tag: 11 + UInt64($0)) }),
        ]
        graph.patchOrder = [Self.accent, Self.reader]
        graph.connections = [(Self.accent, 22, Self.reader, 31)]
        if fed { graph.connections.insert((1, 11, Self.accent, 21), at: 0) }
        try graph.createNodes()
        try graph.prepareMedia()
        try graph.prepareColor()
        return graph
    }

    private func held(_ graph: OrigamiGraph) -> Value? { graph.nodes[Self.accent]?.inputs["value"] }

    private func unsupported(_ graph: OrigamiGraph) -> Bool {
        graph.nodes[Self.accent] == nil
            && graph.warnings.contains("Patch “Accent Color” (builtin 8012) is not supported and was omitted.")
    }

    /// A ValueF table (value.fbs) of the given type, with its slots written by `fill`.
    private func valueTable(type: UInt64?, _ fill: (inout OrigamiFixture.Builder, Int) -> Void = { _, _ in }) -> (Data, Int) {
        var builder = OrigamiFixture.Builder()
        let table = builder.table(9, type.map { _ in [0, 1, 2, 3, 4, 6, 7] } ?? [])
        if let type { builder.number(builder.slot(table, 0), type, 1) }
        fill(&builder, table)
        return (builder.data, table)
    }

    private func doubles(_ values: [Double], at slot: Int) -> (inout OrigamiFixture.Builder, Int) -> Void {
        { builder, table in
            for (index, value) in values.enumerated() { builder.number(builder.slot(table, slot) + index * 8, value.bitPattern, 8) }
        }
    }

    @Test func keepsThePictureAndAnIndependentEditableColor() throws {
        let graph = try imported(image: .text("wallpaper.png"))
        let node = try #require(graph.nodes[Self.accent])
        #expect(node.inputs["image"] == .text("wallpaper.png"))
        #expect(graph.ports[Self.accent] == [21: "image", 22: "value"])
        #expect(graph.warnings.contains { $0.contains("can’t pick a color from a picture") })
        #expect(!graph.warnings.contains { $0.contains("builtin 8012") })

        // Reopened, the held color reaches a Color reader as Origami's splitters cast it.
        let hsl = try #require(graph.nodes[Self.reader])
        let color = try #require(graph.ports[Self.reader]?[31])
        let document = PaperModel.Document(graph: Graph(nodes: [node, hsl], connections: [
            Connection(from: .init(node: node.id, port: "value"), to: .init(node: hsl.id, port: color)),
        ]))
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        let runtime = Runtime(document: reopened)
        for _ in 0..<3 { runtime.tick(dt: 1.0 / 60) }
        #expect(runtime.outputValue(.init(node: node.id, port: "value")) == .color(.clear))
        #expect(["hue", "saturation", "lightness", "alpha"].map { runtime.outputValue(.init(node: hsl.id, port: $0)) }
                == [.number(0), .number(0), .number(0), .number(0)])
    }

    @Test func thePictureNeverChangesTheColor() throws {
        // No picture, a stored picture and an unfed input all hold the same color.
        let absent = try imported(image: nil), stored = try imported(image: .text("7441732324811654125")), unfed = try imported(fed: false)
        #expect(held(absent) == .color(.clear) && held(stored) == .color(.clear) && held(unfed) == .color(.clear))
        #expect(unfed.warnings.contains { $0.contains("can’t pick a color from a picture") })
    }

    @Test func untypedStoredDefaultIsFloatZero() throws {
        // material.Home's output default carries only its source port ID.
        let (data, table) = valueTable(type: nil)
        let graph = try imported(output: Port(id: 22, name: "Color", defaultValue: .number(0), defaultTable: table, type: 3, subtype: 4, tag: 200),
                                 data: data, profile: .displayP3)
        #expect(held(graph) == .color(.clear))
    }

    @Test func authoredDefaultsReadThroughTheVec4Visitor() throws {
        func hold(_ type: UInt64, profile: OrigamiImport.SourceProfile = .sRGB,
                  _ fill: @escaping (inout OrigamiFixture.Builder, Int) -> Void) throws -> Value? {
            let (data, table) = valueTable(type: type, fill)
            return held(try imported(output: Port(id: 22, name: "Color", defaultTable: table, type: 3, subtype: 4, tag: 200),
                                     data: data, profile: profile))
        }
        let color = ColorValue(red: 0.2, green: 0.4, blue: 0.6, alpha: 0.8)
        #expect(try hold(3, doubles([0.2, 0.4, 0.6, 0.8], at: 4)) == .color(color))
        // Origami's components are Display P3 unless the document is sRGB.
        #expect(try hold(3, profile: .displayP3, doubles([0.2, 0.4, 0.6, 0.8], at: 4))
                == .color(OrigamiImport.SourceProfile.displayP3.sRGBColor(color)))
        #expect(try hold(0, doubles([0.5], at: 1)) == .color(ColorValue(white: 0.5, alpha: 0.5)))
        #expect(try hold(1, doubles([0.1, 0.2], at: 2)) == .color(ColorValue(red: 0.1, green: 0.2, blue: 0, alpha: 0)))
        #expect(try hold(2, doubles([0.1, 0.2, 0.3], at: 3)) == .color(ColorValue(red: 0.1, green: 0.2, blue: 0.3, alpha: 0)))
        #expect(try hold(5) { builder, table in builder.number(builder.slot(table, 6), 1, 1) } == .color(.white))
        #expect(try hold(6) { builder, table in builder.number(builder.slot(table, 7), 2, 8) } == .color(ColorValue(white: 2, alpha: 2)))
        // A missing VEC4 payload is zero.
        #expect(try hold(3) { _, _ in } == .color(.clear))
    }

    @Test func staysUnsupportedWhenTheHeldValueIsUncertain() throws {
        // A string default goes through Origami's string-to-float conversion, which isn't ported.
        let (data, table) = valueTable(type: 11)
        #expect(unsupported(try imported(output: Port(id: 22, name: "Color", defaultTable: table, type: 3, subtype: 4, tag: 200), data: data)))
        // A number reader takes the raw float, not a color.
        #expect(unsupported(try imported(readerType: 0)))
        // A reader Tango doesn't know.
        var graph = OrigamiGraph(data: Data(), assets: [:], sourceProfile: .sRGB)
        graph.patches[Self.accent] = .init(builtin: 8012, prototype: "builtin.color.accentColor", name: "Accent Color",
                                           inputs: [], outputs: [Port(id: 22, name: "Color", type: 3, subtype: 4, tag: 200)])
        graph.patchOrder = [Self.accent]
        graph.connections = [(Self.accent, 22, 9, 91)]
        try graph.prepareMedia()
        #expect(unsupported(graph))
    }
}

/// material.Home as Origami ships it. Point TANGO_ORIGAMI_SYSTEM_PATCHES at Origami's
/// Apps/Diamond/Patches directory.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
struct OrigamiMaterialHomeAccentTests {
    @Test func homeHoldsItsAccentInsteadOfReadingTheWallpaper() throws {
        let folder = try #require(ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"])
        let url = URL(fileURLWithPath: folder, isDirectory: true)
            .appendingPathComponent("Android.origami-system/patches/material.Home.diamond/graph")
        let result = try OrigamiImport.load(Data(contentsOf: url), sourceProfile: .sRGB)
        #expect(!result.warnings.contains { $0.contains("builtin 8012") }, "\(result.warnings)")
        #expect(result.warnings.contains { $0.hasPrefix("“Accent Color” can’t pick a color from a picture") })
        let document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let accent = try #require(document.graph.nodes.first { $0.kind == "origamiAccentColor" })
        let input = PortRef(node: accent.id, port: "image")
        let output = PortRef(node: accent.id, port: "value")
        let wallpaper = try #require(document.graph.connections.first { $0.to == input })
        #expect(document.graph.connections.contains { $0.from == output })
        let runtime = Runtime(document: document)
        runtime.advance(seconds: 0.1)
        #expect(runtime.inputValues(input) == runtime.outputValues(wallpaper.from))
        #expect(runtime.outputValues(output) == [.color(.clear)])
        var edited = document
        edited.graph.update(accent.id) { $0.inputs["value"] = .color(.white) }
        runtime.update(document: edited)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(output) == [.color(.white)])
    }
}
