import CoreGraphics
import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's Visual Effect (Material) fills the layer it is placed in without taking layout
/// space, and its Material, Fade and Appearance inputs drive a materialTint patch that sets
/// both the tint and the blur radius.
@MainActor
@Suite struct OrigamiVisualEffectTests {
    private typealias Port = OrigamiGraph.SourcePort

    @Test func visualEffectIsAbsoluteAndWiresMaterialTintInputsAndBlur() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [
            1: .init(builtin: 7000, prototype: "ios.VisualEffect", name: "Material", inputs: [
                Port(id: 11, name: "Enable", defaultValue: .bool(true), type: 5),
                Port(id: 12, name: "Opacity", defaultValue: .number(1), type: 0, subtype: 6),
                Port(id: 13, name: "Material", defaultValue: .number(2), type: 6, subtype: 2),
                Port(id: 14, name: "Fade", defaultValue: .number(1), type: 0, subtype: 6),
                Port(id: 15, name: "Appearance", defaultValue: .number(0), type: 6, subtype: 2),
                Port(id: 16, name: "Style", defaultValue: .number(1), type: 0),
            ], outputs: []),
        ]
        graph.values = [14: .number(0.5), 16: .number(1)]
        graph.patchOrder = [1]
        try graph.createNodes()
        var cables: [Connection] = []
        graph.connectPresentation(cables: &cables)

        let layer = try #require(graph.layers[1])
        #expect(layer.value(.absolute) == .bool(true))
        #expect(layer.value(.position) == .point(.zero))
        #expect(layer.value(.anchor) == .point(.zero))
        #expect(layer.value(.widthMode) == .text("Grow"))
        #expect(layer.value(.heightMode) == .text("Grow"))
        #expect(graph.warnings.contains { $0.contains("Style") && $0.contains("was not imported") })

        let tint = try #require(graph.generated.first { $0.kind == "materialTint" })
        #expect(tint.inputs["appearance"] == .number(0))
        #expect(tint.inputs["fade"] == .number(0.5))
        #expect(tint.inputs["material"] == .number(2))
        #expect(graph.routedInputs[1]?[13]?.port == "material")
        #expect(graph.routedInputs[1]?[14]?.port == "fade")
        #expect(graph.routedInputs[1]?[15]?.port == "appearance")

        let view = try #require(graph.nodes[1])
        #expect(cables.contains {
            $0.from == PortRef(node: tint.id, port: "color") && $0.to == PortRef(node: view.id, port: LayerProperty.fill.rawValue)
        })
        #expect(cables.contains {
            $0.from == PortRef(node: tint.id, port: "blur") && $0.to == PortRef(node: view.id, port: LayerProperty.backgroundBlur.rawValue)
        })
    }
}

// Point TANGO_ORIGAMI_EXAMPLES at Origami's WelcomeWindowExternal directory.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"] != nil))
struct OrigamiVisualEffectExampleTests {
    private func imported() throws -> (package: DocumentPackage, warnings: [String]) {
        let path = try #require(ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"])
        let file = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("Component_Visual Blur.origami")
        return try OrigamiImport.load(Data(contentsOf: file))
    }

    private func named(_ name: String, in layer: ResolvedLayer) -> ResolvedLayer? {
        if layer.name == name { return layer }
        for child in layer.children {
            if let found = named(name, in: child) { return found }
        }
        return nil
    }

    @Test func visualEffectIsAbsoluteAndKeepsItsMaterialConnections() throws {
        let result = try imported()
        let document = result.package.document
        let card = try #require(document.screen.flattened.first { $0.name == "Card" })
        let material = try #require(document.screen.flattened.first { $0.name == "Material" })

        #expect(material.value(.absolute) == .bool(true))
        #expect(material.value(.position) == .point(.zero))
        #expect(material.value(.anchor) == .point(.zero))
        #expect(material.value(.widthMode) == .text("Grow"))
        #expect(material.value(.heightMode) == .text("Grow"))
        #expect(card.value(.absolute) == .bool(false))
        #expect(!result.warnings.contains {
            $0.contains("Property “Fade”") || $0.contains("Property “Material”") || $0.contains("Property “Appearance”")
        })

        let graph = document.graph
        let materialNode = try #require(graph.nodes.first { $0.layerID == material.id && $0.kind == PatchKind.view })
        let tint = try #require(graph.nodes.first { $0.kind == "materialTint" })
        #expect(tint.inputs["appearance"] == .number(0))
        #expect(tint.inputs["fade"] == .number(0.5))
        #expect(tint.inputs["material"] == .number(2))

        func hasCable(_ from: NodeID, _ fromPort: String, _ to: NodeID, _ toPort: String) -> Bool {
            graph.connections.contains {
                $0.from == PortRef(node: from, port: fromPort) && $0.to == PortRef(node: to, port: toPort)
            }
        }
        #expect(hasCable(tint.id, "color", materialNode.id, "fill"))
        #expect(hasCable(tint.id, "blur", materialNode.id, "backgroundBlur"))
        #expect(graph.connections.contains { $0.to == PortRef(node: materialNode.id, port: "opacity") })
        #expect(graph.connections.contains { $0.to == PortRef(node: tint.id, port: "appearance") })
    }

    @Test func theCardFillsTheGroupAndTheMaterialCoversIt() throws {
        let document = try imported().package.document
        let runtime = Runtime(document: document)
        runtime.advance(seconds: 0.1)

        let group = try #require(named("Group", in: runtime.resolved))
        let card = try #require(named("Card", in: runtime.resolved))
        let material = try #require(named("Material", in: runtime.resolved))
        #expect(group.origin == Point2(x: 30, y: 50))
        #expect(group.size == Size2(width: 315, height: 471))
        #expect(card.origin == Point2(x: 0, y: 0))
        #expect(card.size == Size2(width: 315, height: 471))
        #expect(material.origin == Point2(x: 0, y: 0))
        #expect(material.size == Size2(width: 315, height: 471))
        #expect(material.opacity == 0)
        #expect(material.value(.backgroundBlur) == .number(25))
    }

    @Test func appearanceChangesTheTintWhileTheRegularBlurStays() throws {
        let document = try imported().package.document
        let runtime = Runtime(document: document)
        runtime.advance(seconds: 0.1)
        func tap(_ name: String) throws {
            let layer = try #require(document.screen.flattened.first { $0.name == name })
            let point = try #require(ViewerSnapshot.center(of: layer.id, in: runtime.resolved))
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1.0 / 60)
            runtime.send(.touchUp(point))
            runtime.advance(seconds: 1.0)
        }

        try tap("Night")
        var material = try #require(named("Material", in: runtime.resolved))
        #expect(material.opacity > 0.99)
        #expect(material.value(.fill) == .color(ColorValue(red: 0.094, green: 0.094, blue: 0.094, alpha: 0.35)))
        #expect(material.value(.backgroundBlur) == .number(25))

        try tap("Day")
        material = try #require(named("Material", in: runtime.resolved))
        #expect(material.opacity > 0.99)
        #expect(material.value(.fill) == .color(ColorValue(red: 0.929, green: 0.929, blue: 0.929, alpha: 0.40)))
        #expect(material.value(.backgroundBlur) == .number(25))
    }
}
