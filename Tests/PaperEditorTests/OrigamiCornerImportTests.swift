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

    @Test func shadowPortsStaySeparateFromLayerColorOpacityAndRadiusAfterReopening() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [42]
        graph.patches[42] = .init(builtin: 7000, prototype: "builtin.layer.layer", name: "Card", inputs: [
            .init(id: 1, name: "Opacity", tag: 161), .init(id: 2, name: "Color", tag: 160),
            .init(id: 3, name: "Opacity", tag: 7), .init(id: 4, name: "Color", tag: 6),
            .init(id: 5, name: "Offset", tag: 162), .init(id: 6, name: "Radius", tag: 163),
        ], outputs: [])
        let ink = ColorValue(white: 0, alpha: 0.5)
        graph.values = [1: .number(0.6), 2: .color(ink), 3: .number(0.8), 4: .color(.white),
                        5: .point(Point2(x: 3, y: 4)), 6: .number(0)]
        try graph.createNodes()
        let card = try #require(graph.layers[42])
        let view = try #require(graph.nodes[42])
        var wired = Graph(nodes: [view])
        for (id, value) in [(UInt64(1), Value.number(0.25)), (3, .number(0.75)), (2, .color(.white)), (4, .color(.black))] {
            let key = try #require(graph.ports[42]?[id])
            let source = wired.add(PatchNode(kind: "value", inputs: ["value": value], valueType: value.type))
            wired.connect(from: .init(node: source, port: "value"), to: .init(node: view.id, port: key))
        }
        let document = try PaperModel.Document.decode(from: PaperModel.Document(
            screen: Layer(kind: .screen, children: [card]), graph: wired).encoded())
        let saved = try #require(document.screen.find(card.id))
        #expect(saved.value(.shadowColor) == .color(ink))
        #expect(saved.value(.shadowOpacity) == .number(0.6))
        #expect(saved.value(.fill) == .color(.white))
        #expect(saved.value(.opacity) == .number(0.8))
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        let live = try #require(runtime.resolved.find(card.id))
        #expect(live.value(.shadowOpacity) == .number(0.25))
        #expect(live.value(.opacity) == .number(0.75))
        #expect(live.value(.shadowColor) == .color(.white))
        #expect(live.value(.fill) == .color(.black))
        #expect(live.value(.shadowOffset) == .point(Point2(x: 3, y: 4)))
        #expect(live.value(.cornerRadius) == .number(0))
    }

    @Test func untaggedShadowGroupUsesTheSameDestinationsAsTaggedShadows() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [42]
        graph.patches[42] = .init(builtin: 7000, prototype: "builtin.layer.layer", name: "Card", inputs: [
            .init(id: 1, name: "Color"), .init(id: 2, name: "Opacity"),
            .init(id: 3, name: "Color"), .init(id: 4, name: "Opacity"),
            .init(id: 5, name: "Radius"), .init(id: 6, name: "Offset"),
        ], outputs: [])
        graph.values = [1: .color(.white), 2: .number(0.8), 3: .color(.black),
                        4: .number(0.2), 5: .number(3), 6: .point(.zero)]
        try graph.createNodes()
        let card = try #require(graph.layers[42])
        #expect(card.value(.opacity) == .number(0.8))
        #expect(card.value(.shadowOpacity) == .number(0.2))
        #expect(card.value(.shadowRadius) == .number(3))
        #expect(graph.ports[42] == [1: "fill", 2: "opacity", 3: "shadowColor", 4: "shadowOpacity",
                                    5: "shadowRadius", 6: "shadowOffset"])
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

    @Test func legacyCornerFlagAppliesWithoutAStoredRadiusUntilEdited() throws {
        let data = Data("""
        {"id":"79B348D1-0845-476B-8931-5636F377F71D","name":"Card","kind":"view","properties":{},"smoothCorners":false}
        """.utf8)
        var layer = try JSONDecoder().decode(Layer.self, from: data)
        layer.set(.cornerRadius, .number(18))
        #expect(!ResolvedLayer(layer).continuousCorners)
        layer.set(.smoothing, .bool(true))
        let edited = try JSONDecoder().decode(Layer.self, from: JSONEncoder().encode(layer))
        #expect(ResolvedLayer(edited).continuousCorners)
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
