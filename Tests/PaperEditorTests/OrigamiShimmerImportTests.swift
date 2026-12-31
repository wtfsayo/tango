import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// An origami.Shimmer layer keeps its editable settings and gets the layer cables its
/// base fill, sweep progress and band width need.
@Suite struct OrigamiShimmerImportTests {
    private typealias Port = OrigamiGraph.SourcePort

    @Test func shimmerKeepsItsSettingsAndWiresItsBaseAndBand() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [
            1: .init(builtin: 7000, prototype: "origami.Shimmer", name: "Shimmer",
                     inputs: [
                        Port(id: 11, name: "Enable", defaultValue: .bool(true), type: 5),
                        Port(id: 12, name: "Shimmer", defaultValue: .bool(false), type: 5),
                        Port(id: 13, name: "Position", defaultValue: .point(.zero), type: 2, subtype: 1),
                        Port(id: 14, name: "Anchor", defaultValue: .point(Point2(x: 0.5, y: 0.5)), type: 1, subtype: 5),
                        Port(id: 15, name: "Size", defaultValue: .point(Point2(x: 380, y: 667)), type: 1, subtype: 2),
                        Port(id: 16, name: "Length", defaultValue: .number(0.5), type: 0, subtype: 6),
                        Port(id: 17, name: "Speed", defaultValue: .number(400), type: 0),
                     ],
                     outputs: [Port(id: 18, name: "Shimmering", type: 5)]),
        ]
        graph.values = [16: .number(0.25), 17: .number(800)]
        graph.patchOrder = [1]
        try graph.createNodes()
        var cables: [Connection] = []
        graph.connectPresentation(cables: &cables)

        let layer = try #require(graph.layers[1])
        #expect(layer.value(.fill) == .color(.black))
        #expect(layer.value(.clips) == .bool(true))
        #expect(layer.value(.shimmerWidth) == .number(95))

        let shimmer = try #require(graph.generated.first { $0.kind == "shimmerProgress" })
        #expect(shimmer.inputs["trigger"] == .bool(false))
        #expect(shimmer.inputs["length"] == .number(0.25))
        #expect(shimmer.inputs["speed"] == .number(800))
        #expect(graph.routedInputs[1]?[12]?.port == "trigger")
        #expect(graph.routedOutputs[1]?[18]?.port == "active")

        let view = try #require(graph.nodes[1])
        #expect(cables.contains { $0.from == PortRef(node: view.id, port: "frameWidth") && $0.to == PortRef(node: shimmer.id, port: "width") })
        #expect(cables.contains { $0.from == PortRef(node: shimmer.id, port: "progress") && $0.to == PortRef(node: view.id, port: LayerProperty.shimmer.rawValue) })
        #expect(cables.contains { $0.from == PortRef(node: shimmer.id, port: "base") && $0.to == PortRef(node: view.id, port: LayerProperty.fill.rawValue) })
        #expect(cables.contains { $0.from == PortRef(node: shimmer.id, port: "slope") && $0.to == PortRef(node: view.id, port: LayerProperty.shimmerWidth.rawValue) })
    }
}
