import Foundation
import Testing
import PaperEngine
import PaperGallery
import PaperFixtures
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct AssistantToolboxTests {
    /// The batch the system prompt teaches: a card that grows when tapped.
    nonisolated(unsafe) static let cardBatch: [[String: Any]] = [
        ["op": "add_view", "kind": "view", "name": "Card", "ref": "card", "properties": [
            "position": ["x": 40, "y": 300], "size": ["width": 310, "height": 180],
            "fill": "#3D7BF7", "cornerRadius": 28,
        ]],
        ["op": "add_patch", "kind": "interaction", "view": "card", "ref": "touch"],
        ["op": "add_patch", "kind": "switch", "ref": "open", "name": "Open"],
        ["op": "add_patch", "kind": "spring", "ref": "spring"],
        ["op": "add_patch", "kind": "transition", "type": "size", "ref": "size", "inputs": [
            "start": ["width": 310, "height": 180], "end": ["width": 350, "height": 520],
        ]],
        ["op": "connect", "from": "touch", "output": "tap", "to": "open", "input": "flip"],
        ["op": "connect", "from": "open", "output": "on", "to": "spring", "input": "target"],
        ["op": "connect", "from": "spring", "output": "value", "to": "size", "input": "progress"],
        ["op": "connect", "from": "size", "output": "value", "to": "card", "input": "size"],
    ]

    private func parsed(_ result: AssistantToolResult) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(result.text.utf8))) as? [String: Any] ?? [:]
    }

    @Test func getDocumentGradientsRemainEditableAcrossSaving() throws {
        let wide = OrigamiColorSpace.displayP3.color(fromSource: .init(red: 1, green: 0.2, blue: 0, alpha: 0.6))
        let exact = ColorValue(red: -0.125, green: 1.0625, blue: 0.12345678901234567, alpha: 0.375)
        var gradient = LayerGradient(shape: .radial, stops: [.init(position: 0.85, color: wide), .init(position: 0.15, color: exact)],
                                     start: .init(x: 0.12345678901234567, y: -0.125), end: .init(x: 1.25, y: 0.625), ratio: 1.5)
        var outline = gradient
        outline.stops.reverse()
        let card = Layer(name: "Card", kind: .view, properties: [.gradient: gradient.value, .strokeGradient: outline.value])
        let transition = PatchNode(kind: LayerGradient.transitionKind, inputs: ["start": gradient.value, "end": .color(wide)])
        let builder = PatchNode(kind: LayerGradient.builderKind, inputs: ["stop0": LayerGradient.stopDefault(0)])
        let document = PaperModel.Document(screen: Layer(kind: .screen, children: [card]), graph: Graph(nodes: [transition, builder]))
        let store = DocumentStore(package: DocumentPackage(document: document))
        let tools = AssistantToolbox(store: store)
        _ = tools.call("mark_baseline", input: ["source": "Gradient.swift"])
        let read = parsed(tools.call("get_document", input: [:]))
        let root = try #require(read["views"] as? [String: Any])
        let views = try #require(root["children"] as? [[String: Any]])
        let properties = try #require(views.first?["properties"] as? [String: Any])
        var paint = try #require(properties["gradient"] as? [String: Any])
        var border = try #require(properties["strokeGradient"] as? [String: Any])
        border["ratio"] = 0.375
        let patches = try #require(read["patches"] as? [[String: Any]])
        func inputs(_ kind: String) throws -> [String: Any] {
            try #require(patches.first { $0["kind"] as? String == kind }?["inputs"] as? [String: Any])
        }
        let values = try inputs(transition.kind)
        var start = try #require(values["start"] as? [String: Any])
        var end = try #require(values["end"] as? [NSNumber])
        paint["ratio"] = 0.75
        start["end"] = [0.375, 1.125]
        end[3] = 0.25
        let result = tools.call("edit_document", input: ["operations": [
            ["op": "set_properties", "view": "Card", "properties": ["gradient": paint, "strokeGradient": border]],
            ["op": "set_inputs", "patch": AssistantToolbox.short(transition.id), "inputs": ["start": start, "end": end]],
            ["op": "set_inputs", "patch": AssistantToolbox.short(builder.id), "inputs": try inputs(builder.kind)],
        ] as [[String: Any]]])
        #expect(!result.isError && parsed(result)["errors"] == nil, "\(result.text)")

        let changes = parsed(tools.call("get_changes", input: [:]))
        func reported(_ group: String, _ field: String, _ key: String) throws -> Any {
            let section = try #require(changes[group] as? [String: Any])
            let changed = try #require(section["changed"] as? [[String: Any]])
            let fields = try #require(changed.first?[field] as? [String: Any])
            let delta = try #require(fields[key] as? [String: Any])
            return try #require(delta["to"])
        }
        #expect(try reported("views", "properties", "gradient") as? NSDictionary == paint as NSDictionary)
        #expect(try reported("views", "properties", "strokeGradient") as? NSDictionary == border as NSDictionary)
        #expect(try reported("patches", "inputs", "start") as? NSDictionary == start as NSDictionary)
        #expect(try reported("patches", "inputs", "end") as? [NSNumber] == end)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).tango")
        defer { try? FileManager.default.removeItem(at: url) }
        try store.package.write(to: url)
        let reopened = try DocumentPackage(contentsOf: url).document
        var viewGradient = gradient
        viewGradient.ratio = 0.75
        #expect(reopened.layer(card.id)?.value(.gradient) == viewGradient.value)
        outline.ratio = 0.375
        #expect(reopened.layer(card.id)?.value(.strokeGradient) == outline.value)
        gradient.end = .init(x: 0.375, y: 1.125)
        let edited = try #require(reopened.graph.node(transition.id))
        #expect(edited.inputs["start"] == gradient.value)
        var solid = wide
        solid.alpha = 0.25
        #expect(edited.inputs["end"] == .color(solid))
        #expect(reopened.graph.node(builder.id)?.inputs["stop0"] == LayerGradient.stopDefault(0))
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: transition.id, port: "gradient")) == gradient.value)
    }

    @Test func wiredGesturesPublishEditableHelpersAndRollBackFailedRefs() throws {
        let store = DocumentStore()
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_view", "kind": "view", "ref": "card"],
            ["op": "add_patch", "kind": "origamiPopSwitch", "view": "card", "gesture_ref": "card"],
            ["op": "add_patch", "kind": "origamiPopSwitch", "view": "card", "gesture_ref": "same", "interaction_ref": "same"],
            ["op": "add_patch", "kind": "origamiPopSwitch", "view": "card", "ref": "bad",
             "gesture_ref": "mode", "interaction_ref": "touch", "inputs": ["unknown": 1]],
            ["op": "add_patch", "kind": "origamiPopSwitch", "view": "card", "ref": "pop",
             "gesture_ref": "mode", "interaction_ref": "touch", "inputs": ["end": 42]],
            ["op": "set_inputs", "patch": "mode", "inputs": ["value": "Swipe Y"]],
            ["op": "set_inputs", "patch": "touch", "inputs": ["enabled": false]],
            ["op": "add_patch", "kind": "origamiDragPosition", "view": "card", "ref": "drag", "interaction_ref": "pan"],
            ["op": "set_inputs", "patch": "pan", "inputs": ["enabled": false]],
            ["op": "add_patch", "kind": "origamiPopSwitch", "gesture_ref": "standalone"],
            ["op": "connect", "from": "pop", "output": "progress", "to": "card", "input": "opacity"],
        ] as [[String: Any]]])
        let reply = parsed(result)
        let errors = try #require(reply["errors"] as? [[String: Any]], "\(result.text)")
        #expect(errors.compactMap { $0["index"] as? Int } == [1, 2, 3, 9], "\(result.text)")
        let refs = try #require(reply["created"] as? [String: String])
        #expect(Set(refs.keys) == ["card", "pop", "mode", "touch", "drag", "pan"])
        let document = try PaperModel.Document.decode(from: store.document.encoded())
        func patch(_ ref: String) throws -> PatchNode {
            try #require(document.graph.nodes.first { AssistantToolbox.short($0.id) == refs[ref] })
        }
        let pop = try patch("pop"), mode = try patch("mode")
        #expect(pop.inputs["end"] == .number(42))
        #expect(mode.inputs["value"] == .number(2))
        let card = try #require(document.screen.children.first)
        let view = try #require(document.graph.viewNode(layer: card.id))
        #expect(document.graph.connection(into: .init(node: view.id, port: "opacity"))?.from == .init(node: pop.id, port: "progress"))
        for ref in ["touch", "pan"] {
            let interaction = try patch(ref)
            #expect(interaction.layerID == card.id && interaction.inputs["enabled"] == .bool(false))
        }
        #expect(document.graph.nodes.filter { $0.kind == "origamiPopSwitch" }.count == 1)
    }

    @Test func aBatchBuildsAWorkingInteraction() throws {
        let store = DocumentStore()
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": Self.cardBatch])
        #expect(!result.isError)
        #expect(parsed(result)["errors"] == nil)
        #expect(result.summary == "Added 1 view, 4 patches, and 4 cables")

        let card = try #require(store.document.screen.children.first)
        #expect(card.name == "Card")
        #expect(card.value(.fill).colorValue.hex == "#3D7BF7")

        let runtime = Runtime(document: store.document)
        runtime.tick(dt: 0)
        #expect(runtime.resolved.children[0].size.height == 180)
        runtime.send(.touchDown(Point2(x: 100, y: 350)))
        runtime.send(.touchUp(Point2(x: 100, y: 350)))
        runtime.advance(seconds: 3)
        #expect(abs(runtime.resolved.children[0].size.height - 520) < 1)
    }

    @Test func numericMenuLabelsAndUnknownCodesSurviveAgentEdits() throws {
        let store = DocumentStore()
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_patch", "kind": "origamiPhotoLibrary", "inputs": ["sortBy": "duration", "mediaType": "Videos", "order": 255]],
            ["op": "add_patch", "kind": "origamiFaceDetection", "inputs": ["quality": "High", "positioning": "1"]],
            ["op": "add_patch", "kind": "origamiSpeechSynthesis", "inputs": ["language": "French (Canada)"]]
        ]])
        #expect(parsed(result)["errors"] == nil)
        let graph = try Document.decode(from: store.document.encoded()).graph
        let library = try #require(graph.nodes.first { $0.kind == "origamiPhotoLibrary" })
        #expect(library.inputs["sortBy"] == .number(3))
        #expect(library.inputs["mediaType"] == .number(2))
        #expect(library.inputs["order"] == .number(255))
        let face = try #require(graph.nodes.first { $0.kind == "origamiFaceDetection" })
        #expect(face.inputs["quality"] == .number(1))
        #expect(face.inputs["positioning"] == .number(1))
        #expect(graph.nodes.first { $0.kind == "origamiSpeechSynthesis" }?.inputs["language"] == .number(7))
    }

    @Test func newPatchesAreLaidOutLeftToRightWithoutOverlap() {
        let store = DocumentStore()
        _ = AssistantToolbox(store: store).call("edit_document", input: ["operations": Self.cardBatch])
        let nodes = store.document.graph.nodes
        func x(_ kind: String) -> Double { nodes.first { $0.kind == kind }?.position.x ?? -1 }
        #expect(x("interaction") < x("switch"))
        #expect(x("switch") < x("spring"))
        #expect(x("spring") < x("transition"))
        // The card's own patch is at the end, where the cable into it arrives.
        let card = store.document.screen.children[0].id
        #expect(x("transition") < (store.viewNode(for: card)?.position.x ?? -1))
        #expect(Set(nodes.map(\.position)).count == nodes.count)
    }

    @Test func aBatchIsOneUndoStep() {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let empty = store.document
        undo.beginUndoGrouping()
        _ = AssistantToolbox(store: store).call("edit_document", input: ["operations": Self.cardBatch])
        undo.endUndoGrouping()
        #expect(store.document != empty)
        undo.undo()
        #expect(store.document == empty)
        #expect(!undo.canUndo)
    }

    @Test func failedCreationsDoNotReplaceEarlierRefs() throws {
        let store = DocumentStore()
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_view", "kind": "view", "ref": "card"],
            ["op": "add_patch", "kind": "spring", "ref": "motion"],
            ["op": "add_patch", "kind": "spring", "ref": "motion", "inputs": ["unknown": 1]],
            ["op": "add_design_tool", "ref": "bad", "controls": [
                ["kind": "slider", "ref": "motion"], ["kind": "slider", "ref": "motion", "inputs": ["min": 5, "max": 1]],
            ]],
            ["op": "connect", "from": "motion", "output": "value", "to": "card", "input": "opacity"],
        ] as [[String: Any]]])
        let reply = parsed(result)
        let errors = try #require(reply["errors"] as? [[String: Any]])
        #expect(errors.compactMap { $0["index"] as? Int } == [2, 3])
        let made = try #require(reply["created"] as? [String: String])
        let spring = try #require(store.document.graph.patches.first { $0.kind == "spring" })
        #expect(made["motion"] == AssistantToolbox.short(spring.id))
        #expect(made["bad"] == nil)
        #expect(store.document.graph.connections.first?.from == PortRef(node: spring.id, port: "value"))
    }

    @Test func aFailedStepIsReportedAndTheRestStillRun() throws {
        let store = DocumentStore()
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_view", "kind": "ellipse", "ref": "dot"],
            ["op": "add_patch", "kind": "no-such-patch"],
            ["op": "add_patch", "kind": "time", "ref": "time"],
            ["op": "connect", "from": "time", "output": "nope", "to": "dot", "input": "opacity"],
            ["op": "set_properties", "view": "dot", "properties": ["fill": "not a color"]],
            ["op": "set_properties", "view": "dot", "properties": ["opacity": 0.5]],
        ]])
        #expect(!result.isError)
        let errors = try #require(parsed(result)["errors"] as? [[String: Any]])
        #expect(errors.map { $0["index"] as? Int } == [1, 3, 4])
        // The model is told what it could have used.
        #expect((errors[1]["error"] as? String)?.contains("Its outputs:") == true)
        #expect(store.document.screen.children.first?.value(.opacity).numberValue == 0.5)
        #expect(store.document.graph.patches.map(\.kind) == ["time"])
    }

    @Test func thingsAreFoundByShortIDNameAndPortName() throws {
        let store = DocumentStore(package: DocumentPackage(document: SampleDocuments.card().document))
        let toolbox = AssistantToolbox(store: store)
        let description = toolbox.describe()
        let patches = try #require(description["patches"] as? [[String: Any]])
        let spring = try #require(patches.first { $0["kind"] as? String == "spring" }?["id"] as? String)
        #expect(spring.count == 8)

        let result = toolbox.call("edit_document", input: ["operations": [
            ["op": "set_inputs", "patch": spring, "inputs": ["Response": 0.9]],
            ["op": "set_properties", "view": "Card", "properties": ["Corner Radius": 40]],
            ["op": "connect", "from": "\(spring).value", "to": "Close", "input": "scale"],
        ]])
        #expect(parsed(result)["errors"] == nil)
        let node = try #require(store.document.graph.nodes.first { $0.kind == "spring" })
        #expect(node.inputs["response"] == .number(0.9))
        let card = try #require(store.document.screen.flattened.first { $0.name == "Card" })
        #expect(card.value(.cornerRadius) == .number(40))
        let close = try #require(store.document.screen.flattened.first { $0.name == "Close" })
        let patch = try #require(store.viewNode(for: close.id))
        #expect(store.document.graph.connection(into: PortRef(node: patch.id, port: "scale"))?.from.node == node.id)
    }

    @Test func componentsAreInsertedConfiguredAndWired() throws {
        let store = DocumentStore()
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "insert_component", "component": "toggle", "ref": "toggle", "inputs": ["On": true]],
            ["op": "add_view", "kind": "ellipse", "ref": "lamp"],
            // The instance is a view, and a view is a patch: its outputs are wired from it.
            ["op": "connect", "from": "toggle", "output": "On", "to": "lamp", "input": "opacity"],
        ]])
        #expect(parsed(result)["errors"] == nil)
        let toggle = try #require(store.document.screen.children.first { $0.kind == .component })
        let use = try #require(toggle.component)
        let definition = try #require(store.fullDocument.component(use.id))
        let port = try #require(definition.input(named: "On"))
        #expect(use.inputs[port] == .bool(true))
        #expect(store.document.graph.connections.count == 1)
    }

    @Test func valuesAreReadLoosely() throws {
        #expect(try AssistantToolbox.value(["x": 1, "y": 2], as: .point) == .point(Point2(x: 1, y: 2)))
        #expect(try AssistantToolbox.value([3, 4], as: .size) == .size(Size2(width: 3, height: 4)))
        #expect(try AssistantToolbox.value("#FF0000", as: .color) == .color(ColorValue(hex: "#FF0000")!))
        #expect(try AssistantToolbox.value(12, as: .point) == .point(Point2(x: 12, y: 12)))
        #expect(try AssistantToolbox.value(true, as: .bool) == .bool(true))
        #expect(try AssistantToolbox.value("vertical", as: .text, options: ["None", "Vertical"]) == .text("Vertical"))
        #expect(try AssistantToolbox.value(["a", "b"], as: .array) == .array([.text("a"), .text("b")]))
        #expect(throws: AssistantToolbox.Problem.self) { try AssistantToolbox.value("red-ish", as: .color) }
        #expect(throws: AssistantToolbox.Problem.self) { try AssistantToolbox.value("Diagonal", as: .text, options: ["None"]) }
    }

    @Test func viewingReturnsAPictureOfTheRunningPrototype() throws {
        let store = DocumentStore(package: DocumentPackage(document: SampleDocuments.card().document))
        let result = AssistantToolbox(store: store).call("view_prototype", input: ["tap": ["x": 195, "y": 400], "seconds": 1])
        let image = try #require(result.image)
        #expect(image.starts(with: [0xFF, 0xD8, 0xFF]))
        #expect(result.text.contains("402 × 874"))
        // Looking must not take the document's runtime away from the real Viewer.
        #expect(store.runtime == nil)
    }

    @Test func thePromptListsEveryPatchAndComponent() {
        let prompt = AssistantPrompt.system(registry: .standard, components: [])
        for definition in PatchRegistry.standard.library where definition.kind != PatchKind.layerProperty {
            #expect(prompt.contains("`\(definition.kind)`"), "missing \(definition.kind)")
        }
        for component in ComponentLibrary.iOS { #expect(prompt.contains("- \(component.name) (")) }
        #expect(prompt.contains("cornerRadius: number"))
    }
}
