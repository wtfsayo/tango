import AppKit
import CoreGraphics
import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's Visual Effect (Material) fills the layer it is placed in without taking layout
/// space. Its body's group holds a Blur Effect and a Color Fill: a materialTint patch gives the
/// Color Fill the tint with Fade as its opacity and the Blur Effect its blur and saturation.
/// An import draws the tint alone, as the open-source renderer does; Frosted Backdrop on the
/// materialTint turns the working blur back on.
@MainActor
@Suite struct OrigamiVisualEffectTests {
    private typealias Port = OrigamiGraph.SourcePort

    private struct Imported {
        var graph: OrigamiGraph
        var cables: [Connection]
        var layer: Layer
        var blur: Layer
        var fill: Layer
        var tint: PatchNode

        /// The imported layer on a screen of `size`, over `behind`, with the imported graph.
        func document(behind: [Layer] = [], size: Size2 = Size2(width: 375, height: 667), frosted: Bool? = nil) throws -> PaperModel.Document {
            let view = try #require(graph.nodes[1])
            var nodes = graph.generated + [view]
            if let frosted, let index = nodes.firstIndex(where: { $0.id == tint.id }) {
                nodes[index].inputs["frosted"] = .bool(frosted)
            }
            return PaperModel.Document(screen: Layer(name: "Screen", kind: .screen, properties: [.size: .size(size)], children: behind + [layer]),
                                       graph: Graph(nodes: nodes, connections: cables))
        }
    }

    private func imported(fade: Double = 0.5, appearance: Double = 0) throws -> Imported {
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
        graph.values = [14: .number(fade), 15: .number(appearance), 16: .number(1)]
        graph.patchOrder = [1]
        try graph.createNodes()
        var cables: [Connection] = []
        graph.connectPresentation(cables: &cables)
        let layer = try #require(graph.layers[1])
        #expect(layer.children.map(\.name) == ["Blur Effect", "Color Fill"])
        let tint = try #require(graph.generated.first { $0.kind == "materialTint" })
        return Imported(graph: graph, cables: cables, layer: layer, blur: layer.children[0], fill: layer.children[1], tint: tint)
    }

    private func viewNode(of layer: Layer, in graph: OrigamiGraph) throws -> PatchNode {
        try #require(graph.generated.first { $0.kind == PatchKind.view && $0.layerID == layer.id })
    }

    @Test func visualEffectKeepsItsBodyLayersAndWiresThemFromItsMaterialTint() throws {
        let result = try imported()
        let graph = result.graph, layer = result.layer, tint = result.tint
        #expect(layer.value(.absolute) == .bool(true))
        #expect(layer.value(.position) == .point(.zero))
        #expect(layer.value(.anchor) == .point(.zero))
        #expect(layer.value(.widthMode) == .text("Grow"))
        #expect(layer.value(.heightMode) == .text("Grow"))
        #expect(graph.warnings.contains { $0.contains("Style") && $0.contains("was not imported") })
        // Both body layers cover the group from its top-left, out of any layout.
        for part in [result.blur, result.fill] {
            #expect(part.kind == .view)
            #expect(part.value(.absolute) == .bool(true))
            #expect(part.value(.position) == .point(.zero))
            #expect(part.value(.anchor) == .point(.zero))
            #expect(part.value(.widthMode) == .text("Grow"))
            #expect(part.value(.heightMode) == .text("Grow"))
            #expect(part.value(.fill) == .color(.clear))
        }

        #expect(tint.inputs["appearance"] == .number(0))
        #expect(tint.inputs["fade"] == .number(0.5))
        #expect(tint.inputs["material"] == .number(2))
        #expect(tint.inputs["frosted"] == .bool(false))
        #expect(graph.routedInputs[1]?[13]?.port == "material")
        #expect(graph.routedInputs[1]?[14]?.port == "fade")
        #expect(graph.routedInputs[1]?[15]?.port == "appearance")

        let view = try #require(graph.nodes[1])
        let blur = try viewNode(of: result.blur, in: graph), fill = try viewNode(of: result.fill, in: graph)
        func cabled(_ port: String, _ node: NodeID, _ property: LayerProperty) -> Bool {
            result.cables.contains { $0.from == PortRef(node: tint.id, port: port) && $0.to == PortRef(node: node, port: property.rawValue) }
        }
        #expect(cabled("blur", blur.id, .backgroundBlur))
        #expect(cabled("saturation", blur.id, .backgroundSaturation))
        #expect(cabled("tint", fill.id, .fill))
        #expect(cabled("opacity", fill.id, .opacity))
        // The group draws nothing of its own: its Opacity is the instance's.
        #expect(!result.cables.contains { $0.to.node == view.id })
    }

    @Test func theTintFollowsTheDeviceAndTheBackdropIsLeftAlone() throws {
        let result = try imported()
        let runtime = Runtime(document: try result.document())
        runtime.tick(dt: 0)
        let material = try #require(runtime.resolved.find(result.layer.id))
        #expect(material.opacity == 1)
        #expect(material.value(.fill) == .color(.clear))
        #expect(material.value(.backgroundBlur) == .number(0))
        var fill = try #require(runtime.resolved.find(result.fill.id))
        #expect(fill.value(.fill) == .color(ColorValue(white: 237 / 255, alpha: 0.8)))
        #expect(fill.opacity == 0.5)
        var blur = try #require(runtime.resolved.find(result.blur.id))
        #expect(blur.value(.backgroundBlur) == .number(0))
        #expect(blur.value(.backgroundSaturation) == .number(1))

        runtime.setDevice("device.dark", .bool(true))
        runtime.advance(seconds: 0.6)
        fill = try #require(runtime.resolved.find(result.fill.id))
        #expect(fill.value(.fill) == .color(ColorValue(white: 24 / 255, alpha: 0.7)))
        #expect(fill.opacity == 0.5)
        blur = try #require(runtime.resolved.find(result.blur.id))
        #expect(blur.value(.backgroundBlur) == .number(0))
        #expect(blur.value(.backgroundSaturation) == .number(1))
    }

    @Test func frostedBackdropBlursAndSaturatesWhatIsBehind() throws {
        let result = try imported()
        let runtime = Runtime(document: try result.document(frosted: true))
        runtime.tick(dt: 0)
        let blur = try #require(runtime.resolved.find(result.blur.id))
        #expect(blur.value(.backgroundBlur) == .number(25))
        #expect(blur.value(.backgroundSaturation) == .number(1.2))
        let fill = try #require(runtime.resolved.find(result.fill.id))
        #expect(fill.value(.fill) == .color(ColorValue(white: 237 / 255, alpha: 0.8)))
        #expect(fill.opacity == 0.5)
        runtime.setDevice("device.dark", .bool(true))
        runtime.advance(seconds: 0.6)
        let dark = try #require(runtime.resolved.find(result.blur.id))
        #expect(dark.value(.backgroundBlur) == .number(25))
        #expect(dark.value(.backgroundSaturation) == .number(1.2))
    }

    @Test func bothModesSurviveSavingAndReopening() throws {
        let result = try imported()
        for frosted in [false, true] {
            let saved = try JSONEncoder().encode(try result.document(frosted: frosted))
            let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: saved)
            let tint = try #require(reopened.graph.nodes.first { $0.kind == "materialTint" })
            #expect(tint.inputs["frosted"] == .bool(frosted))
            #expect(reopened.screen.flattened.first { $0.id == result.layer.id }?.children.map(\.name) == ["Blur Effect", "Color Fill"])
            let runtime = Runtime(document: reopened)
            runtime.tick(dt: 0)
            let blur = try #require(runtime.resolved.find(result.blur.id))
            #expect(blur.value(.backgroundBlur) == .number(frosted ? 25 : 0))
            #expect(blur.value(.backgroundSaturation) == .number(frosted ? 1.2 : 1))
            runtime.setDevice("device.dark", .bool(true))
            runtime.advance(seconds: 0.6)
            let fill = try #require(runtime.resolved.find(result.fill.id))
            #expect(fill.value(.fill) == .color(ColorValue(white: 24 / 255, alpha: 0.7)))
            #expect(fill.opacity == 0.5)
        }
    }

    /// A material saved before Frosted Backdrop existed has no such input: its single view
    /// keeps the faded tint and the working blur it had.
    @Test func aMaterialSavedBeforeStaysFrosted() throws {
        let layer = Layer(name: "Material", kind: .view)
        let view = PatchNode.view(of: layer.id)
        let tint = PatchNode(kind: "materialTint", inputs: ["appearance": .number(0), "fade": .number(0.5), "material": .number(2)])
        let wiring: [(port: String, property: LayerProperty)] = [("color", .fill), ("blur", .backgroundBlur), ("saturation", .backgroundSaturation)]
        let cables = wiring.map { Connection(from: PortRef(node: tint.id, port: $0.port), to: PortRef(node: view.id, port: $0.property.rawValue)) }
        let saved = try JSONEncoder().encode(PaperModel.Document(screen: Layer(name: "Screen", kind: .screen, children: [layer]),
                                                                 graph: Graph(nodes: [tint, view], connections: cables)))
        let runtime = Runtime(document: try JSONDecoder().decode(PaperModel.Document.self, from: saved))
        runtime.tick(dt: 0)
        let material = try #require(runtime.resolved.find(layer.id))
        #expect(material.value(.fill) == .color(ColorValue(white: 237 / 255, alpha: 0.4)))
        #expect(material.value(.backgroundBlur) == .number(25))
        #expect(material.value(.backgroundSaturation) == .number(1.2))
    }

    /// The color at a point of a picture of `document`, y down, each part from 0 to 1.
    private func colors(_ document: PaperModel.Document, at points: [Point2]) throws -> [(red: Double, green: Double, blue: Double)] {
        let bitmap = try #require(ViewerSnapshot.bitmaps(of: document, steps: [.look]).first)
        return try points.map { point in
            let found = try #require(bitmap.sRGBColorAt(x: Int(point.x), y: Int(point.y)))
            return (found.redComponent, found.greenComponent, found.blueComponent)
        }
    }

    @Test func drawnWithTheTintAloneOrOverAFrostedBackdrop() throws {
        let result = try imported()
        // Red on the left, blue on the right, under the material, which fills the screen.
        // The points are far from the screen's edges, where a blur would take in what is beyond.
        func half(_ name: String, x: Double, _ color: ColorValue) -> Layer {
            Layer(name: name, kind: .view, properties: [
                .position: .point(Point2(x: x, y: 0)), .size: .size(Size2(width: 200, height: 200)), .fill: .color(color),
            ])
        }
        let behind = [half("Red", x: 0, ColorValue(red: 1, green: 0, blue: 0)), half("Blue", x: 200, ColorValue(red: 0, green: 0, blue: 1))]
        let size = Size2(width: 400, height: 200)
        let points = [Point2(x: 100, y: 100), Point2(x: 196, y: 100)]

        // The light tint at alpha 0.8, at opacity 0.5, over sharp red right up to the edge.
        let plain = try colors(try result.document(behind: behind, size: size), at: points)
        let tinted = (red: 0.6 + 0.4 * 237 / 255, green: 0.4 * 237 / 255, blue: 0.4 * 237 / 255)
        for color in plain {
            #expect(abs(color.red - tinted.red) < 0.02 && abs(color.green - tinted.green) < 0.02 && abs(color.blue - tinted.blue) < 0.02,
                    "\(color)")
        }

        // Frosted, the blue across the edge runs into the red under the same tint.
        let frosted = try colors(try result.document(behind: behind, size: size, frosted: true), at: points)
        #expect(abs(frosted[0].red - tinted.red) < 0.03 && abs(frosted[0].blue - tinted.blue) < 0.03, "\(frosted[0])")
        #expect(frosted[1].blue > plain[1].blue + 0.05 && frosted[1].red < plain[1].red - 0.05, "\(frosted[1])")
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
        #expect(material.children.map(\.name) == ["Blur Effect", "Color Fill"])
        #expect(card.value(.absolute) == .bool(false))
        #expect(!result.warnings.contains {
            $0.contains("Property “Fade”") || $0.contains("Property “Material”") || $0.contains("Property “Appearance”")
        })

        let graph = document.graph
        let materialNode = try #require(graph.nodes.first { $0.layerID == material.id && $0.kind == PatchKind.view })
        let blurNode = try #require(graph.nodes.first { $0.layerID == material.children[0].id && $0.kind == PatchKind.view })
        let fillNode = try #require(graph.nodes.first { $0.layerID == material.children[1].id && $0.kind == PatchKind.view })
        let tint = try #require(graph.nodes.first { $0.kind == "materialTint" })
        #expect(tint.inputs["appearance"] == .number(0))
        #expect(tint.inputs["fade"] == .number(0.5))
        #expect(tint.inputs["material"] == .number(2))
        #expect(tint.inputs["frosted"] == .bool(false))

        func hasCable(_ from: NodeID, _ fromPort: String, _ to: NodeID, _ toPort: String) -> Bool {
            graph.connections.contains {
                $0.from == PortRef(node: from, port: fromPort) && $0.to == PortRef(node: to, port: toPort)
            }
        }
        #expect(hasCable(tint.id, "tint", fillNode.id, "fill"))
        #expect(hasCable(tint.id, "opacity", fillNode.id, "opacity"))
        #expect(hasCable(tint.id, "blur", blurNode.id, "backgroundBlur"))
        #expect(hasCable(tint.id, "saturation", blurNode.id, "backgroundSaturation"))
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
        for name in ["Blur Effect", "Color Fill"] {
            let part = try #require(named(name, in: material))
            #expect(part.origin == Point2(x: 0, y: 0))
            #expect(part.size == Size2(width: 315, height: 471))
        }
        #expect(try #require(named("Color Fill", in: material)).opacity == 0.5)
        #expect(try #require(named("Blur Effect", in: material)).value(.backgroundBlur) == .number(0))
    }

    @Test func appearanceChangesTheTintWhileTheBackdropStaysSharp() throws {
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
        var fill = try #require(named("Color Fill", in: material))
        #expect(fill.value(.fill) == .color(ColorValue(white: 24 / 255, alpha: 0.7)))
        #expect(fill.opacity == 0.5)
        #expect(try #require(named("Blur Effect", in: material)).value(.backgroundBlur) == .number(0))

        try tap("Day")
        material = try #require(named("Material", in: runtime.resolved))
        #expect(material.opacity > 0.99)
        fill = try #require(named("Color Fill", in: material))
        #expect(fill.value(.fill) == .color(ColorValue(white: 237 / 255, alpha: 0.8)))
        #expect(fill.opacity == 0.5)
        #expect(try #require(named("Blur Effect", in: material)).value(.backgroundBlur) == .number(0))
    }
}
