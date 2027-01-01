import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@Suite struct OrigamiImageFillStyleImportTests {
    private func imported(_ style: Double, tagged: Bool, cabled: Bool) throws -> (PaperModel.Document, LayerID, NodeID?) {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1]
        graph.patches[1] = .init(builtin: 7019, prototype: "builtin.layer.image", name: "Pattern", inputs: [
            .init(id: 11, name: "Image", defaultValue: .text("42.png"), type: 7, tag: 9),
            .init(id: 12, name: tagged ? "Renamed" : "Fill Style", defaultValue: .number(0), type: 6, subtype: 2, tag: tagged ? 26 : 0),
        ], outputs: [])
        graph.values[12] = .number(style)
        if cabled { graph.connections = [(2, 21, 1, 12)] }
        try graph.createNodes()
        let layer = try #require(graph.layers[1])
        let view = try #require(graph.nodes[1])
        var screen = OrigamiGraph.importedScreen(children: [layer])
        graph.resourceNames[42] = "42.png"
        screen.origamiImageScales = graph.imageScales([42: .init(type: 7, size: Size2(width: 60, height: 30), scale: 3)])
        var cables: [Connection] = []
        try graph.connectMedia(screen: screen, cables: &cables)
        #expect(graph.warnings.isEmpty, "\(graph.warnings)")
        var wired = Graph(nodes: [view] + graph.generated, connections: cables)
        var source: NodeID?
        if cabled {
            let target = try #require(graph.routedInputs[1]?[12])
            let driver = wired.add(PatchNode(kind: "value", inputs: ["value": .number(3)], valueType: .number))
            wired.connect(from: .init(node: driver, port: "value"), to: target)
            source = driver
        } else {
            #expect(graph.generated.isEmpty)
        }
        return (PaperModel.Document(screen: screen, graph: wired), layer.id, source)
    }

    @Test func taggedAndLegacyLiteralsRemainEditableOnlyOnImportedImages() throws {
        for (style, expected) in [(0.0, "Fill"), (1, "Fit"), (2, "Stretch"), (3, "Tile"), (259, "Tile"), (-1, "Stretch")] {
            let (document, id, _) = try imported(style, tagged: style != 3, cabled: false)
            let store = DocumentStore(package: DocumentPackage(document: document))
            let image = try #require(store.document.layer(id))
            #expect(image.value(.contentMode) == .text(expected))
            let input = try #require(image.inputs.first { $0.property == .contentMode })
            #expect(input.options == ["Fill", "Fit", "Stretch", "Tile"])
            store.setInput(input, of: id, to: .text("Tile"))
            let reopened = try PaperModel.Document.decode(from: store.document.encoded())
            #expect(reopened.layer(id)?.value(.contentMode) == .text("Tile"))
            #expect(ResolvedLayer(reopened.screen).origamiImageScales?["42.png"] == 3)
        }
        #expect(!Layer(kind: .image).applicable.contains(.contentMode))
        #expect(Layer(kind: .video).inputs.first { $0.property == .contentMode }?.options == ["Fill", "Fit", "Stretch"])
    }

    @Test func editedCableNamesModesAfterReopening() throws {
        for tagged in [true, false] {
            let (document, id, driver) = try imported(1, tagged: tagged, cabled: true)
            let store = DocumentStore(package: DocumentPackage(document: document))
            let source = try #require(driver)
            let view = try #require(store.viewNode(for: id))
            let port = try #require(store.visiblePorts(for: view).input("contentMode"))
            #expect(port.options == ["Fill", "Fit", "Stretch", "Tile"])
            for (style, expected) in [(3.0, "Tile"), (2, "Stretch"), (1, "Fit"), (256, "Fill"), (-253, "Tile")] {
                store.setLiteral(.number(style), node: source, port: "value")
                let reopened = try PaperModel.Document.decode(from: store.document.encoded())
                let runtime = Runtime(document: reopened)
                runtime.tick(dt: 0)
                #expect(runtime.resolved.find(id)?.value(.contentMode) == .text(expected))
                #expect(reopened.layer(id)?.value(.contentMode) == .text("Fit"))
            }
        }
    }
}
