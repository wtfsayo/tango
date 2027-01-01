import AppKit
import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiReflectiveTests {
    @Test func storedPropsSurviveEditingWithoutPaintingTheTint() throws {
        var b = OrigamiFixture.Builder()
        let props = OrigamiStructureImportTests.Literal.json(.map([
            ("lensProps", .map([("disabled", .bool(true)), ("values", .array([.float(0.25), .string("a\nb")]))])),
        ])).write(&b)
        var source = OrigamiGraph(data: b.data, assets: [:], sourceProfile: .sRGB)
        source.patchOrder = [1]
        let red = Value.color(ColorValue(red: 1, green: 0, blue: 0))
        source.patches[1] = .init(builtin: 7022, prototype: "private.layer.reflective", name: "Panel", inputs: [
            .init(id: 11, name: "Position", defaultValue: .point(.zero), type: 2, tag: 2),
            .init(id: 12, name: "Size", defaultValue: .size(.init(width: 40, height: 40)), type: 17, tag: 3),
            .init(id: 13, name: "Background", defaultValue: red, type: 30, tag: 6),
            .init(id: 14, name: "Settings", type: 13, tag: 174),
            .init(id: 15, name: "Opacity", defaultValue: .number(0.75), type: 0, tag: 7),
        ], outputs: [])
        source.valueTables[14] = props
        try source.createNodes()
        let panel = try #require(source.layers[1])
        let value = panel.value(.reflectiveProps)
        #expect(value.value(atPath: "lensProps.disabled") == .bool(true))
        #expect(value.value(atPath: "lensProps.values") == .array([.number(0.25), .text("a\nb")]))
        #expect(try Value.parseJSON(OrigamiJSONEditor.text(value)) == value)
        #expect(panel.applicable.contains(.reflectiveProps) && panel.applicable.contains(.reflectiveTint))
        #expect(source.warnings.contains { $0.contains("no glass") })
        let native = Layer(kind: .view, properties: [.fill: red])
        #expect(!native.applicable.contains(.reflectiveProps) && !native.applicable.contains(.reflectiveTint))
        let screen = Layer(kind: .screen, properties: [.size: .size(.init(width: 40, height: 40)), .fill: .color(.black)], children: [panel])
        let store = DocumentStore(package: DocumentPackage(document: PaperModel.Document(screen: screen)))
        let edited = try #require(Value.parseJSON(#"{"lensProps":{"values":[true,2,"three"]}}"#))
        let view = try #require(store.viewNode(for: panel.id))
        let input = try #require(source.ports[1]?[14])
        store.setLiteral(edited, node: view.id, port: input)
        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        let drawn = try #require(runtime.resolved.find(panel.id))
        #expect(drawn.value(.reflectiveProps) == edited)
        #expect(drawn.value(.reflectiveTint) == red)
        #expect(drawn.value(.opacity) == .number(0.75))
        #expect(drawn.value(.fill) == .color(.clear))
        let bitmap = try #require(ViewerSnapshot.bitmaps(of: reopened, steps: [.look]).first)
        let pixel = try #require(bitmap.sRGBColorAt(x: 20, y: 20))
        #expect(pixel.redComponent < 0.01)
        let ordinary = PaperModel.Document(screen: Layer(kind: .screen, children: [native]))
        let nativeRuntime = Runtime(document: ordinary)
        nativeRuntime.tick(dt: 0)
        #expect(nativeRuntime.resolved.find(native.id)?.value(.fill) == red)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
    func stockSelectorsDriveTheReflectiveLayerAfterReopening() throws {
        let (source, document) = try OrigamiFixture.stock("origami.LiquidGlass")
        let layer = try #require(document.screen.flattened.first { $0.properties[.reflectiveProps] != nil })
        let store = DocumentStore(package: DocumentPackage(document: document))
        let view = try #require(store.viewNode(for: layer.id))
        let props = PortRef(node: view.id, port: LayerProperty.reflectiveProps.rawValue)
        let binding = try #require(document.graph.connection(into: props))
        #expect(document.graph.node(binding.from.node)?.name == "Props")
        #expect(!source.warnings.contains { $0.contains("could not be represented") || $0.contains("was omitted") }, "\(source.warnings)")
        func input(_ name: String, _ value: Value) throws {
            let node = try #require(document.graph.nodes.first { $0.kind == PatchKind.componentInput && $0.name == name })
            store.setLiteral(value, node: node.id, port: "value")
        }
        func reopen() throws -> ResolvedLayer {
            let runtime = Runtime(document: try PaperModel.Document.decode(from: store.document.encoded()))
            for _ in 0..<3 { runtime.tick(dt: 1 / 60) }
            return try #require(runtime.resolved.find(layer.id))
        }
        let light = try reopen()
        #expect(light.size == Size2(width: 200, height: 200))
        #expect(light.value(.reflectiveProps).value(atPath: "highlightProps.fillColor.type") == .text("color"))
        #expect(light.value(.reflectiveProps).value(atPath: "reflectiveProps.inputBleedDarkenBlend") == .bool(true))
        try input("Appearance", .number(2))
        try input("Size", .size(.init(width: 148, height: 76)))
        try input("Radius", .array(Array(repeating: .number(12), count: 4)))
        try input("Tint Color", .color(.white))
        let dark = try reopen()
        #expect(dark.size == Size2(width: 148, height: 76))
        #expect(dark.value(.cornerRadius) == .number(12))
        #expect(dark.value(.reflectiveTint) == .color(.white))
        #expect(dark.value(.fill) == .color(.clear))
        #expect(dark.value(.reflectiveProps).value(atPath: "reflectiveProps.inputBleedDarkenBlend") == .bool(false))
        try input("Type", .number(1))
        let clear = try reopen()
        #expect(clear.value(.reflectiveProps).value(atPath: "reflectiveProps.inputBleedAmount") == .number(0))
        let driver = try #require(document.graph.nodes.first { $0.name == "Clear" && $0.kind == "origamiJSONValue" })
        let replacement = Value.object(["custom": .array([.object(["active": .bool(true)])])])
        let live = Runtime(document: store.document)
        live.tick(dt: 0)
        store.setLiteral(replacement, node: driver.id, port: "value")
        live.update(document: store.document)
        live.tick(dt: 0)
        #expect(live.resolved.find(layer.id)?.value(.reflectiveProps) == replacement)
        #expect(try reopen().value(.reflectiveProps) == replacement)
        store.setLiteral(.array([replacement]), node: driver.id, port: "value")
        live.update(document: store.document)
        live.tick(dt: 0)
        #expect(live.outputValue(binding.from) == .array([replacement]))
        #expect(live.resolved.find(layer.id)?.value(.reflectiveProps) == .object([:]))
        store.disconnect(input: props)
        #expect(try reopen().value(.reflectiveProps) == .object([:]))
    }
}
