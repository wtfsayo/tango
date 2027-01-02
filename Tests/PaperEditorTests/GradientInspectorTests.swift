import Foundation
import struct SwiftUI.Color
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct GradientInspectorTests {
    private func editor(_ store: DocumentStore, _ id: NodeID, _ input: String) throws -> OrigamiJSONEditor {
        let node = try #require(store.document.graph.node(id))
        let port = try #require(store.registry.ports(for: node).input(input))
        return try #require(PatchInputRow(store: store, node: node, port: port).gradientEditor)
    }

    @Test func builderEditsProgressAndHexWithoutInterpretingAStopAsAGradient() throws {
        let builder = PatchNode(kind: LayerGradient.builderKind, inputCount: 3)
        let document = PaperModel.Document(graph: Graph(nodes: [builder]))
        let store = DocumentStore(package: DocumentPackage(document: document))
        let stop = try editor(store, builder.id, "stop2")
        let undo = UndoManager()
        store.undoManager = undo
        let initial = try OrigamiJSONEditor.text(stop.editableValue)
        let revision = store.documentRevision
        #expect(stop.apply(initial))
        #expect(!stop.apply("{"))
        #expect(store.documentRevision == revision && !undo.canUndo)
        #expect(store.document.graph.node(builder.id)?.inputs["stop2"] == nil)

        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        #expect(stop.apply(##"{"progress":-0.25,"color":"#FF0000","stops":[]}"##))
        undo.endUndoGrouping()
        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(reopened.graph.node(builder.id)?.inputs["stop2"] == .object([
            "progress": .number(-0.25), "color": .text("#FF0000"), "stops": .array([]),
        ]))
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        let built = try #require(runtime.outputValue(.init(node: builder.id, port: "gradient")).flatMap(LayerGradient.init))
        #expect(built.stops.last == LayerGradient.Stop(position: -0.25, color: ColorValue(red: 1, green: 0, blue: 0)))
        undo.undo()
        #expect(store.document.graph.node(builder.id)?.inputs["stop2"] == nil)
    }

    @Test func disconnectedGradientInputsCanSwitchBetweenSolidAndGradient() throws {
        for (kind, input) in [(LayerGradient.relayKind, "value"), (LayerGradient.pickerKind, "value1"),
                              (LayerGradient.delayKind, "value"), (LayerGradient.sampleKind, "value"),
                              (LayerGradient.transitionKind, "start"), (LayerGradient.transitionKind, "end"),
                              (LayerGradient.combinerKind, "start"), (LayerGradient.combinerKind, "value")] {
            let node = PatchNode(kind: kind)
            let store = DocumentStore(package: DocumentPackage(document: PaperModel.Document(graph: Graph(nodes: [node]))))
            let solid = try editor(store, node.id, input)
            let initial = try OrigamiJSONEditor.text(solid.editableValue)
            #expect(solid.apply(initial))
            #expect(store.document.graph.node(node.id)?.inputs[input] == nil)
            #expect(solid.apply(##"{"stops":[{"position":0.75,"color":"#FFFFFF"},{"position":0.25,"color":"#000000"}]}"##))
            let reopened = try PaperModel.Document.decode(from: store.document.encoded())
            let saved = try #require(reopened.graph.node(node.id)?.inputs[input].flatMap(LayerGradient.init))
            #expect(saved.stops.map(\.position) == [0.75, 0.25])
            #expect(saved.stops.map(\.color) == [.white, .black])
            let gradient = try editor(store, node.id, input)
            #expect(gradient.apply("[1.1, -0.125, 0, 0.625]"))
            #expect(store.document.graph.node(node.id)?.inputs[input] == .color(ColorValue(red: 1.1, green: -0.125, blue: 0, alpha: 0.625)))
        }
    }

    @Test func graphDraftsRoundTripStopsTypedSolidsAndViewProperties() throws {
        let builder = PatchNode(kind: LayerGradient.builderKind, inputCount: 3)
        let color = ColorValue(red: 1.125, green: -0.125, blue: 0, alpha: 0.625)
        let relay = PatchNode(kind: LayerGradient.relayKind, inputs: ["value": .color(color)])
        let document = PaperModel.Document(graph: Graph(nodes: [builder, relay]))
        let store = DocumentStore(package: DocumentPackage(document: document))
        let layer = store.addView(.view)
        store.setPort(ViewInput(.gradient), of: layer, shown: true)
        let view = try #require(store.viewNode(for: layer))
        let graph = PatchEditorView(store: store)
        let undo = UndoManager()
        store.undoManager = undo

        let solid = try #require(graph.gradientEditor(for: .init(node: relay.id, port: "value")))
        let text = try OrigamiJSONEditor.text(solid.editableValue)
        let revision = store.documentRevision
        #expect(solid.apply(text))
        #expect(!solid.apply("{"))
        #expect(store.documentRevision == revision && !undo.canUndo)

        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        #expect(solid.apply("[1.125,-0.125,0,0.25]"))
        undo.endUndoGrouping()
        let stop = try #require(graph.gradientEditor(for: .init(node: builder.id, port: "stop2")))
        undo.beginUndoGrouping()
        #expect(stop.apply(##"{"color":"#FF0000","progress":0.75}"##))
        undo.endUndoGrouping()
        let fill = try #require(graph.gradientEditor(for: .init(node: view.id, port: "gradient")))
        undo.beginUndoGrouping()
        #expect(!fill.apply("[]"))
        #expect(fill.apply(##"{"stops":[{"position":0,"color":"#FFFFFF"},{"position":1,"color":"#000000"}]}"##))
        undo.endUndoGrouping()

        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(reopened.graph.node(relay.id)?.inputs["value"] == .color(ColorValue(red: 1.125, green: -0.125, blue: 0, alpha: 0.25)))
        #expect(reopened.graph.node(builder.id)?.inputs["stop2"] == .object(["color": .text("#FF0000"), "progress": .number(0.75)]))
        let saved = try #require(reopened.layer(layer)?.value(.gradient))
        #expect(LayerGradient(saved)?.stops.map(\.color) == [.white, .black])
        #expect(reopened.graph.node(view.id)?.inputs.isEmpty == true)
        undo.undo()
        #expect(store.document.layer(layer)?.value(.gradient) == fill.value)
        undo.undo()
        #expect(store.document.graph.node(builder.id)?.inputs["stop2"] == nil)
        undo.undo()
        #expect(store.document.graph.node(relay.id)?.inputs["value"] == .color(color))
        #expect(!undo.canUndo)
    }

    @Test func publishedStrokeEditsKeepFillAndWideColorSeparate() throws {
        let store = DocumentStore()
        let card = store.addView(.view, name: "Card")
        store.open(card)
        let dot = store.addView(.ellipse, name: "Dot")
        let wide = OrigamiColorSpace.displayP3.color(fromSource: .init(red: 1, green: 0.2, blue: 0))
        var stroke = LayerGradient(shape: .radial, stops: [.init(position: 0, color: wide), .init(position: 1, color: .white)],
                                   start: .init(x: 0.12345678901234567, y: 0), end: .init(x: 1, y: 0.5))
        let fill = LayerGradient(shape: .linear, stops: [.init(position: 0, color: .black)], start: .zero, end: .zero)
        store.setProperty(.gradient, of: dot, to: fill.value)
        store.setProperty(.strokeGradient, of: dot, to: stroke.value)
        let inner = try #require(store.viewNode(for: dot))
        let port = try #require(store.publish(.init(node: inner.id, port: "strokeGradient"), output: false))
        let outer = try #require(store.viewNode(for: card))
        stroke.ratio = 0.5
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "set_inputs", "patch": AssistantToolbox.short(outer.id), "inputs": [port: AssistantToolbox.plain(stroke.editableValue)]]
        ] as [[String: Any]]])
        #expect(!result.isError, "\(result.text)")
        let saved = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(saved.layer(dot)?.value(.strokeGradient) == stroke.value)
        #expect(saved.layer(dot)?.value(.gradient) == fill.value)
        let field = try editor(store, outer.id, port)
        #expect(!field.apply("[]"))
        #expect(field.apply("{}"))
        #expect(store.document.layer(dot)?.value(.strokeGradient) == .object([:]))
        #expect(store.document.layer(dot)?.value(.gradient) == fill.value)
    }

    @Test func graphDraftCannotOverwriteANewCableOrFollowNavigation() throws {
        let builder = PatchNode(kind: LayerGradient.builderKind, inputCount: 3)
        let relay = PatchNode(kind: LayerGradient.relayKind)
        let document = PaperModel.Document(graph: Graph(nodes: [builder, relay]))
        let store = DocumentStore(package: DocumentPackage(document: document))
        let layer = store.addView(.view)
        let graph = PatchEditorView(store: store)
        let input = PortRef(node: relay.id, port: "value")
        let beforeNavigation = try #require(graph.gradientEditor(for: input))
        store.open(layer)
        _ = beforeNavigation.apply("[1,0,0,1]")
        #expect(store.document.graph.node(relay.id)?.inputs["value"] == nil)
        store.open(nil)
        let beforeCable = try #require(graph.gradientEditor(for: input))
        #expect(store.connect(from: .init(node: builder.id, port: "gradient"), to: input))
        _ = beforeCable.apply("[1,0,0,1]")
        #expect(graph.gradientEditor(for: input) == nil)
        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(reopened.graph.connection(into: input)?.from.node == builder.id)
        #expect(reopened.graph.node(relay.id)?.inputs["value"] == nil)
    }

    @Test func pickerOpacityPreservesOriginalSolidChannels() throws {
        var color = OrigamiColorSpace.displayP3.color(fromSource: ColorValue(red: 1, green: 0.1, blue: 0))
        let node = PatchNode(kind: LayerGradient.relayKind, inputs: ["value": .color(color)])
        let store = DocumentStore(package: DocumentPackage(document: PaperModel.Document(graph: Graph(nodes: [node]))))
        let port = try #require(store.registry.ports(for: node).input("value"))
        let picker = PatchInputRow(store: store, node: node, port: port).gradientColor(color)
        let revision = store.documentRevision
        let shown = picker.wrappedValue
        picker.wrappedValue = shown
        #expect(store.documentRevision == revision)
        picker.wrappedValue = Color(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: 0.5)
        store.endInteractive("Change Value")
        color.alpha = 0.5
        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(reopened.graph.node(node.id)?.inputs["value"] == .color(color))
    }

    @Test func editingOnlyRatioPreservesP3AndGeometryOnViewAndPatch() throws {
        let color = OrigamiColorSpace.displayP3.color(fromSource: ColorValue(red: 1, green: 0.12345678901234567, blue: 0, alpha: 0.7))
        var gradient = LayerGradient(shape: .radial, stops: [.init(position: -0.2, color: color), .init(position: 1, color: .white)],
                                     start: Point2(x: 0.12345678901234567, y: -1), end: Point2(x: 1.125, y: 0.5), ratio: 0.25)
        let layer = Layer(kind: .view, properties: [.gradient: gradient.value])
        let patch = PatchNode(kind: LayerGradient.relayKind, inputs: ["value": gradient.value])
        let document = PaperModel.Document(screen: Layer(kind: .screen, children: [layer]), graph: Graph(nodes: [patch]))
        let store = DocumentStore(package: DocumentPackage(document: document))
        let view = PropertyEditor(store: store, layer: layer, property: .gradient).gradientEditor
        let relay = try editor(store, patch.id, "value")
        let undo = UndoManager()
        store.undoManager = undo
        let revision = store.documentRevision
        for field in [view, relay] {
            let text = try OrigamiJSONEditor.text(field.editableValue)
            #expect(field.apply("\n" + text))
        }
        #expect(!view.apply("[]"))
        #expect(store.documentRevision == revision && !undo.canUndo)

        undo.groupsByEvent = false
        gradient.ratio = 0.875
        let draft = try OrigamiJSONEditor.text(gradient.editableValue)
        undo.beginUndoGrouping()
        #expect(view.apply(draft))
        #expect(relay.apply(draft))
        undo.endUndoGrouping()
        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        #expect(reopened.layer(layer.id)?.value(.gradient) == gradient.value)
        #expect(reopened.graph.node(patch.id)?.inputs["value"] == gradient.value)
        undo.undo()
        #expect(store.document.layer(layer.id)?.value(.gradient) == layer.value(.gradient))
        #expect(store.document.graph.node(patch.id)?.inputs["value"] == patch.inputs["value"])
        undo.beginUndoGrouping()
        #expect(view.apply("{}"))
        undo.endUndoGrouping()
        #expect(store.document.layer(layer.id)?.value(.gradient) == .object([:]))
    }
}
