import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

/// One instance given a component of its own (`fork_component`), or moved to another
/// component in the document (`relink_component`), keeping its input values and cables.
@MainActor @Suite struct ComponentForkRelinkTests {
    /// A component with a Backdrop view, published inputs and outputs, each a new patch, so
    /// two made alike have ports of the same names and types under different ids.
    nonisolated static func component(
        _ name: String, inputs: [(String, PortType)] = [("Title", .text), ("Count", .number)],
        outputs: [(String, PortType)] = [("Echo", .number)], children: [Layer]? = nil
    ) -> ComponentDefinition {
        var nodes: [PatchNode] = []
        for (index, (port, type)) in inputs.enumerated() {
            nodes.append(PatchNode(
                kind: PatchKind.componentInput, position: Point2(x: 0, y: Double(index) * 130), name: port,
                inputs: ["value": Value.defaultValue(for: type)], valueType: type
            ))
        }
        for (index, (port, type)) in outputs.enumerated() {
            nodes.append(PatchNode(
                kind: PatchKind.componentOutput, position: Point2(x: 300, y: Double(index) * 110), name: port, valueType: type
            ))
        }
        let root = Layer(
            name: name, kind: .view, properties: [.size: .size(Size2(width: 200, height: 100))],
            children: children ?? [Layer(name: "Backdrop", kind: .view)]
        )
        return ComponentDefinition(name: name, root: root, graph: Graph(nodes: nodes))
    }

    /// Two uses of Card, First (inside Holder) and Second, and components to relink to.
    /// First has a value given to Title, a cable into Count, a cable from Echo into Meter's
    /// opacity, Count shown on its patch, and Title published on Holder.
    final class Bench {
        let store: DocumentStore
        let undo = UndoManager()
        let toolbox: AssistantToolbox
        let card: ComponentDefinition, twin: ComponentDefinition
        let first: LayerID, second: LayerID, holder: LayerID
        let firstPatch: NodeID, meterPatch: NodeID, value: NodeID
        let shell: ComponentDefinition, wrapper: ComponentDefinition
        var backdrop: LayerID { card.root.children[0].id }

        init() {
            let card = ComponentForkRelinkTests.component("Card")
            let twin = ComponentForkRelinkTests.component("Twin")
            var first = card.instance(name: "First")
            first.component?.inputs[card.input(named: "Title")!] = .text("Hello")
            let second = card.instance(name: "Second")
            let meter = Layer(name: "Meter", kind: .view)
            let holder = Layer(name: "Holder", kind: .view, children: [first])
            var firstPatch = PatchNode.component(card.id, on: first.id)
            firstPatch.shownPorts = ["opacity", card.input(named: "Count")!]
            let meterPatch = PatchNode.view(of: meter.id)
            var holderPatch = PatchNode.view(of: holder.id)
            holderPatch.published = [PublishedPort(
                name: "Title", inner: PortRef(node: firstPatch.id, port: card.input(named: "Title")!), isOutput: false, type: .text
            )]
            let value = PatchNode(kind: "value", inputs: ["value": .number(3)], valueType: .number)
            let graph = Graph(nodes: [firstPatch, meterPatch, holderPatch, value], connections: [
                Connection(from: PortRef(node: value.id, port: "value"), to: PortRef(node: firstPatch.id, port: card.input(named: "Count")!)),
                Connection(from: PortRef(node: firstPatch.id, port: card.output(named: "Echo")!), to: PortRef(node: meterPatch.id, port: "opacity")),
            ])
            let shell = ComponentForkRelinkTests.component("Shell", inputs: [], outputs: [], children: [card.instance(name: "Inner")])
            let wrapper = ComponentForkRelinkTests.component("Wrapper", inputs: [], outputs: [], children: [shell.instance(name: "Wrapped")])
            var document = PaperModel.Document(screen: Layer(kind: .screen, children: [holder, second, meter]), graph: graph)
            document.components = [
                card, twin, shell, wrapper,
                ComponentForkRelinkTests.component("Lonely", inputs: [("Title", .text)]),
                ComponentForkRelinkTests.component("Mistyped", inputs: [("Title", .text), ("Count", .text)]),
                ComponentForkRelinkTests.component("Doubled", inputs: [("Title", .text), ("Count", .number), ("Count", .number)]),
            ]
            let store = DocumentStore(package: DocumentPackage(document: document))
            self.store = store
            toolbox = AssistantToolbox(store: store)
            self.first = first.id
            self.second = second.id
            self.holder = holder.id
            self.firstPatch = firstPatch.id
            self.meterPatch = meterPatch.id
            self.value = value.id
            self.card = card
            self.twin = twin
            self.shell = shell
            self.wrapper = wrapper
            undo.groupsByEvent = false
            store.undoManager = undo
        }

        /// One edit_document call as one undo step, and its answer.
        @discardableResult
        func edit(_ operations: [[String: Any]]) throws -> [String: Any] {
            undo.beginUndoGrouping()
            defer { undo.endUndoGrouping() }
            let result = toolbox.call("edit_document", input: ["operations": operations])
            return try #require(JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
        }

        func errors(_ answer: [String: Any]) -> [String] {
            (answer["errors"] as? [[String: Any]] ?? []).compactMap { $0["error"] as? String }
        }

        func layer(_ id: LayerID, in document: PaperModel.Document? = nil) -> Layer? {
            (document ?? store.fullDocument).screen.find(id)
        }

        func reopened() throws -> PaperModel.Document {
            DocumentStore(package: try DocumentPackage(fileWrapper: store.package.fileWrapper())).fullDocument
        }

        /// Opens the component called `name`, makes its Backdrop see-through, and leaves it.
        func editBackdrop(of name: String) throws {
            let answer = try edit([
                ["op": "enter_component", "component": name],
                ["op": "set_properties", "view": "Backdrop", "properties": ["opacity": 0.25]],
                ["op": "exit_component"],
            ])
            #expect(errors(answer).isEmpty)
            #expect(store.scopePath.isEmpty)
        }
    }

    @Test func aForkIsAnEditableComponentOfTheSelectedInstanceAlone() throws {
        let bench = Bench()
        let store = bench.store
        let original = store.fullDocument
        store.selectedLayers = [bench.first]
        let answer = try bench.edit([["op": "fork_component", "ref": "mine"]])
        #expect(bench.errors(answer).isEmpty)
        #expect((answer["created"] as? [String: String])?["mine_component"] == "Card 2")

        let fork = try #require(store.fullDocument.components.first { $0.name == "Card 2" })
        #expect(fork.id != bench.card.id && fork.library == nil && fork.origin == nil)
        #expect(fork.inputs.map(\.id) == bench.card.inputs.map(\.id), "the copy's ports keep their ids")
        #expect(bench.layer(bench.first)?.component == ComponentUse(id: fork.id, inputs: [bench.card.input(named: "Title")!: .text("Hello")]))
        #expect(bench.layer(bench.second)?.component?.id == bench.card.id, "the other use keeps the original")
        #expect(store.viewNode(for: bench.first)?.componentID == fork.id)
        #expect(store.document.graph.connections.contains {
            $0.from.node == bench.firstPatch && $0.from.port == bench.card.output(named: "Echo") && $0.to.node == bench.meterPatch
        })
        #expect(store.viewNode(for: bench.holder)?.published?.first?.inner.port == bench.card.input(named: "Title"))

        // Editing the copy changes only what uses it.
        try bench.editBackdrop(of: "Card 2")
        let edited = try #require(store.fullDocument.component(fork.id))
        #expect(edited.root.find(bench.backdrop)?.value(.opacity) == .number(0.25))
        #expect(store.fullDocument.component(bench.card.id)?.root.find(bench.backdrop)?.properties[.opacity] == nil)
        let expanded = ComponentExpansion.expand(store.fullDocument)
        #expect(expanded.screen.find(ComponentExpansion.derive(bench.first, bench.backdrop))?.value(.opacity) == .number(0.25))
        #expect(expanded.screen.find(ComponentExpansion.derive(bench.second, bench.backdrop))?.properties[.opacity] == nil)

        // Saved and opened again, the copy and its use are there.
        let saved = store.fullDocument
        let read = try bench.reopened()
        #expect(read.component(fork.id)?.root.find(bench.backdrop)?.value(.opacity) == .number(0.25))
        #expect(bench.layer(bench.first, in: read)?.component == bench.layer(bench.first, in: saved)?.component)
        #expect(bench.layer(bench.second, in: read)?.component?.id == bench.card.id)
        #expect(read.graph.connections.count == saved.graph.connections.count)

        // One undo step each, back to the start.
        bench.undo.undo()
        bench.undo.undo()
        #expect(store.fullDocument == original)
        bench.undo.redo()
        #expect(bench.layer(bench.first)?.component?.id == fork.id)
    }

    /// Relinking through the instance's patch, as the graph shows it: Twin's ports have the
    /// same names and types under other ids, and every use of First's moves to them.
    @Test func aRelinkMovesValuesCablesAndPublishedPortsToTheSamePorts() throws {
        let bench = Bench()
        let store = bench.store
        let original = store.fullDocument
        let twin = bench.twin
        let answer = try bench.edit([["op": "relink_component", "view": AssistantToolbox.short(bench.firstPatch), "component": "Twin"]])
        #expect(bench.errors(answer).isEmpty)

        let title = try #require(twin.input(named: "Title")), count = try #require(twin.input(named: "Count"))
        let echo = try #require(twin.output(named: "Echo"))
        #expect(bench.layer(bench.first)?.component == ComponentUse(id: twin.id, inputs: [title: .text("Hello")]))
        #expect(bench.layer(bench.first)?.name == "First")
        #expect(bench.layer(bench.second)?.component?.id == bench.card.id)
        let patch = try #require(store.viewNode(for: bench.first))
        #expect(patch.componentID == twin.id && patch.shownPorts == ["opacity", count])
        let cables = store.document.graph.connections
        #expect(cables.contains(Connection(from: PortRef(node: bench.value, port: "value"), to: PortRef(node: bench.firstPatch, port: count))))
        #expect(cables.contains(Connection(from: PortRef(node: bench.firstPatch, port: echo), to: PortRef(node: bench.meterPatch, port: "opacity"))))
        #expect(store.viewNode(for: bench.holder)?.published?.map(\.inner) == [PortRef(node: bench.firstPatch, port: title)])

        // What runs: Twin's inside, given First's value and cables.
        let expanded = ComponentExpansion.expand(store.fullDocument)
        #expect(expanded.graph.node(ComponentExpansion.derive(bench.first, UUID(uuidString: title)!))?.inputs["value"] == .text("Hello"))
        #expect(expanded.graph.connections.contains(Connection(
            from: PortRef(node: bench.value, port: "value"), to: PortRef(node: ComponentExpansion.derive(bench.first, UUID(uuidString: count)!), port: "value")
        )))
        #expect(expanded.graph.connections.contains(Connection(
            from: PortRef(node: ComponentExpansion.derive(bench.first, UUID(uuidString: echo)!), port: "value"), to: PortRef(node: bench.meterPatch, port: "opacity")
        )))

        let read = try bench.reopened()
        #expect(bench.layer(bench.first, in: read)?.component == ComponentUse(id: twin.id, inputs: [title: .text("Hello")]))
        #expect(read.graph.connections.contains(Connection(from: PortRef(node: bench.firstPatch, port: echo), to: PortRef(node: bench.meterPatch, port: "opacity"))))
        #expect(read.graph.viewNode(layer: bench.holder)?.published?.map(\.inner.port) == [title])

        bench.undo.undo()
        #expect(store.fullDocument == original)
    }

    /// A port keeps its id in a fork, so an instance relinks back by id even after the
    /// fork's port was renamed.
    @Test func aForkRelinksBackByPortIDs() throws {
        let bench = Bench()
        let store = bench.store
        try bench.edit([["op": "fork_component", "view": "First", "name": "Mine"]])
        let fork = try #require(store.fullDocument.components.first { $0.name == "Mine" })
        let title = try #require(bench.card.input(named: "Title"))
        store.enterComponent(fork.id, restoring: false)
        bench.undo.beginUndoGrouping()
        store.apply("Rename Input") { $0.graph.update(UUID(uuidString: title)!) { $0.name = "Heading" } }
        bench.undo.endUndoGrouping()
        store.exitComponent(restoring: false)
        #expect(store.fullDocument.component(fork.id)?.input(named: "Heading") == title)

        let answer = try bench.edit([["op": "relink_component", "view": "First", "component": "This Document/Card"]])
        #expect(bench.errors(answer).isEmpty)
        #expect(bench.layer(bench.first)?.component == ComponentUse(id: bench.card.id, inputs: [title: .text("Hello")]))
        #expect(store.fullDocument.component(fork.id) != nil, "the fork stays for its other uses")
    }

    @Test func refusedForksAndRelinksChangeNothing() throws {
        let bench = Bench()
        let store = bench.store
        let before = store.fullDocument
        let refusals: [([String: Any], String)] = [
            (["op": "relink_component", "view": "First", "component": "Card"], "already uses Card"),
            (["op": "relink_component", "view": "First", "component": "Lonely"], "Lonely has no input \"Count\""),
            (["op": "relink_component", "view": "First", "component": "Mistyped"], "is number, but \"Count\" of Mistyped is text"),
            (["op": "relink_component", "view": "First", "component": "Doubled"], "2 inputs called \"Count\""),
            (["op": "relink_component", "view": "First", "component": "Nowhere"], "No component \"Nowhere\""),
            (["op": "relink_component", "view": "First"], "Missing \"component\""),
            (["op": "relink_component", "view": "Meter", "component": "Twin"], "Meter is not a component instance"),
            (["op": "fork_component", "view": "Meter"], "Meter is not a component instance"),
            (["op": "fork_component", "view": "screen"], "is not a component instance"),
            (["op": "fork_component"], "Missing \"view\""),
        ]
        for (operation, message) in refusals {
            let answer = try bench.edit([operation])
            let errors = bench.errors(answer)
            #expect(errors.count == 1 && errors[0].contains(message), "\(operation): \(errors)")
            #expect(store.fullDocument == before)
        }
        #expect(!store.fullDocument.components.contains { $0.name == "Card 2" })

        // All or nothing: a batch whose relink is refused leaves its fork out too.
        let revision = store.documentRevision
        #expect(throws: AssistantToolbox.Problem.self) {
            try bench.toolbox.editTransaction(["documentRevision": revision, "operations": [
                ["op": "fork_component", "view": "First"],
                ["op": "relink_component", "view": "First", "component": "Lonely"],
            ]])
        }
        #expect(store.fullDocument == before)
        #expect(store.documentRevision == revision)
    }

    /// Inside a component: an instance there may be forked or relinked, never to a component
    /// that holds the one being edited, and the views outside it cannot be named.
    @Test func insideAComponentOnlyItsOwnInstancesChangeAndNeverIntoThemselves() throws {
        let bench = Bench()
        let store = bench.store
        try bench.edit([["op": "enter_component", "component": "Shell"]])
        let before = store.fullDocument
        for (operation, message) in [
            (["op": "relink_component", "view": "Inner", "component": "Shell"], "contains the component being edited"),
            (["op": "relink_component", "view": "Inner", "component": "Wrapper"], "contains the component being edited"),
            (["op": "fork_component", "view": "First"], "No view \"First\""),
        ] as [([String: Any], String)] {
            let errors = bench.errors(try bench.edit([operation]))
            #expect(errors.count == 1 && errors[0].contains(message), "\(operation): \(errors)")
            #expect(store.fullDocument == before)
        }

        let inner = try #require(bench.shell.root.children.first).id
        #expect(bench.errors(try bench.edit([["op": "relink_component", "view": "Inner", "component": "Twin"]])).isEmpty)
        #expect(store.fullDocument.component(bench.shell.id)?.root.find(inner)?.component?.id == bench.twin.id)
        #expect(bench.errors(try bench.edit([["op": "fork_component", "view": "Inner", "name": "Inner Card"]])).isEmpty)
        let fork = try #require(store.fullDocument.components.first { $0.name == "Inner Card" })
        #expect(fork.inputs.map(\.id) == bench.twin.inputs.map(\.id))
        #expect(store.fullDocument.component(bench.shell.id)?.root.find(inner)?.component?.id == fork.id)
        #expect(bench.layer(bench.first)?.component?.id == bench.card.id)
        #expect(bench.layer(bench.second)?.component?.id == bench.card.id)
        let wrapped = try #require(bench.wrapper.root.children.first).id
        #expect(store.fullDocument.component(bench.wrapper.id)?.root.find(wrapped)?.component?.id == bench.shell.id)
    }
}
