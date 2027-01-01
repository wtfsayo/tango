import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiCornerImportTests {
    @Test func importedRadiusResolvesAutoCornersAndKeepsFixedSquareCorners() throws {
        let bottomSheet = try layer(radius: (20, -10000, 0, -10000), smoothing: false)
        #expect(bottomSheet.value(.cornerRadius) == .number(20))
        #expect(bottomSheet.value(.cornerMask) == .number(3))
        #expect(bottomSheet.smoothCorners == false)

        let lowerOnly = try layer(radius: (0, -10000, 20, -10000), smoothing: true)
        #expect(lowerOnly.value(.cornerRadius) == .number(20))
        #expect(lowerOnly.value(.cornerMask) == .number(12))
        #expect(lowerOnly.smoothCorners == true)
    }

    @Test func borderPositionDoesNotReplaceLayerPositionAfterReopening() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1]
        graph.patches[1] = .init(builtin: 7000, prototype: "builtin.layer.layer", name: "Card", inputs: [
            .init(id: 2, name: "Position", tag: 2), .init(id: 3, name: "Position", tag: 29),
        ], outputs: [])
        graph.values = [2: .point(.init(x: 30, y: 40)), 3: .number(2)]
        try graph.createNodes()
        let card = try #require(graph.layers[1])
        let saved = try JSONEncoder().encode(card)
        let reopened = try JSONDecoder().decode(Layer.self, from: saved)
        #expect(reopened.value(.position) == .point(.init(x: 30, y: 40)))
        #expect(ResolvedLayer(reopened).origamiBorderPosition == .outside)
    }

    @Test func absentSmoothCornersDrawsCircularCorners() throws {
        let layer = try layer(radius: (20, -10000, -10000, -10000), smoothing: nil)
        #expect(layer.value(.cornerRadius) == .number(20))
        #expect(layer.value(.cornerMask) == .number(15))
        #expect(layer.smoothCorners == false)
    }

    @Test func legacyCornerRadiusNameAndShadowRadiusAreKeptApart() throws {
        let legacy = try layer(radius: (16, 16, 0, 0), smoothing: true, portName: "Corner Radius", radiusTag: 0)
        #expect(legacy.value(.cornerRadius) == .number(16))
        #expect(legacy.value(.cornerMask) == .number(3))
        #expect(legacy.smoothCorners == true)

        // The shadow blur's Radius shares its name but is not the corner radius.
        let shadowOnly = try layer(radius: nil, smoothing: nil, shadowRadius: 6)
        #expect(shadowOnly.value(.cornerRadius) == .number(0))
        #expect(shadowOnly.value(.cornerMask) == .number(15))
    }

    /// Loop_Rating's heart card: top-left, top-right and bottom-left 55, bottom-right 20.
    /// Each corner keeps its own radius, followed corners are resolved, and radii that do
    /// not vary leave the single corner radius alone.
    @Test func distinctRadiiKeepEachCornerThroughSaveAndReopen() throws {
        let graph = try imported(radius: (55, 55, 55, 20), smoothing: false)
        let card = try #require(graph.layers[42])
        #expect(card.value(.cornerRadius) == .number(55))
        #expect(card.value(.cornerMask) == .number(15))
        #expect(card.value(.cornerRadii) == .array([55, 55, 55, 20].map(Value.number)))
        #expect(!graph.warnings.contains { $0.contains("corner radii") })
        let reopened = try JSONDecoder().decode(Layer.self, from: JSONEncoder().encode(card))
        #expect(reopened.value(.cornerRadii) == .array([55, 55, 55, 20].map(Value.number)))

        let followed = try layer(radius: (20, -10000, 8, -10000), smoothing: false)
        #expect(followed.value(.cornerRadii) == .array([20, 20, 8, 8].map(Value.number)))
        let square = try layer(radius: (20, 10, 0, -10000), smoothing: false)
        #expect(square.value(.cornerMask) == .number(3))
        #expect(square.value(.cornerRadii) == .array([20, 10, 0, 0].map(Value.number)))
        let uniform = try layer(radius: (16, 16, 0, 0), smoothing: true)
        #expect(uniform.properties[.cornerRadii] == nil)
    }

    /// A Radius cabled from a local component's input reaches its view through the corner
    /// conversion as one radius per corner, after the document is saved and reopened.
    @Test func cabledDistinctRadiiReachEachCornerAfterReopening() throws {
        let card = Layer(name: "Card", kind: .view, properties: [.size: .size(Size2(width: 110, height: 110))])
        let screen = Layer(name: "Screen", kind: .screen, children: [card])
        let radii = PatchNode(kind: "origamiCornerRadii", inputs: ["value": .array([55, 55, 55, 20].map(Value.number))])
        let view = PatchNode(kind: PatchKind.view, layerID: card.id)
        var graph = Graph(nodes: [radii, view])
        for (output, input) in [("radius", "cornerRadius"), ("mask", "cornerMask"), ("corners", "cornerRadii")] {
            graph.connect(from: PortRef(node: radii.id, port: output), to: PortRef(node: view.id, port: input))
        }
        let document = try PaperModel.Document.decode(from: PaperModel.Document(screen: screen, graph: graph).encoded())
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        let resolved = try #require(runtime.resolved.find(card.id))
        #expect(resolved.value(.cornerRadius) == .number(55))
        #expect(resolved.value(.cornerMask) == .number(15))
        #expect(resolved.value(.cornerRadii) == .array([55, 55, 55, 20].map(Value.number)))
    }

    @Test func smoothCornersSurvivesSerializationAndResolvesToTheLayer() throws {
        var layer = Layer(name: "Card", kind: .view, properties: [.cornerRadius: .number(20), .cornerMask: .number(3)])
        layer.smoothCorners = false
        let data = try JSONEncoder().encode(layer)
        let decoded = try JSONDecoder().decode(Layer.self, from: data)
        #expect(decoded.smoothCorners == false)
        #expect(ResolvedLayer(decoded).continuousCorners == false)

        let native = Layer(name: "Native", kind: .view, properties: [.cornerRadius: .number(20)])
        let nativeData = try JSONEncoder().encode(native)
        let nativeDecoded = try JSONDecoder().decode(Layer.self, from: nativeData)
        #expect(nativeDecoded.smoothCorners == nil)
        #expect(ResolvedLayer(nativeDecoded).continuousCorners)
    }

    private func layer(
        radius: (Double, Double, Double, Double)?, smoothing: Bool?,
        portName: String = "Radius", radiusTag: UInt64 = 24, shadowRadius: Double? = nil
    ) throws -> Layer {
        let graph = try imported(radius: radius, smoothing: smoothing, portName: portName,
                                 radiusTag: radiusTag, shadowRadius: shadowRadius)
        return try #require(graph.layers[42])
    }

    private func imported(
        radius: (Double, Double, Double, Double)?, smoothing: Bool?,
        portName: String = "Radius", radiusTag: UInt64 = 24, shadowRadius: Double? = nil
    ) throws -> OrigamiGraph {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        var inputs: [OrigamiGraph.SourcePort] = []
        if let radius {
            inputs.append(.init(id: 99, name: portName, tag: radiusTag))
            graph.values[99] = .color(ColorValue(red: radius.0, green: radius.1, blue: radius.2, alpha: radius.3))
        }
        if let smoothing {
            inputs.append(.init(id: 98, name: "Smoothing", tag: 40))
            graph.values[98] = .bool(smoothing)
        }
        if let shadowRadius {
            inputs.append(.init(id: 97, name: "Radius", tag: 163))
            graph.values[97] = .number(shadowRadius)
        }
        graph.patchOrder = [42]
        graph.patches[42] = .init(builtin: 7000, prototype: "builtin.layer.layer", name: "Card", inputs: inputs, outputs: [])
        try graph.createNodes()
        return graph
    }
}
