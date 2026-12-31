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
        return try #require(graph.layers[42])
    }
}
