import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiScrollAuthoringTests {
    private let frame = 1.0 / 60

    private func fixture(start: Point2 = .zero) -> (DocumentStore, LayerID, LayerID) {
        let body = Layer(name: "Content", kind: .view, properties: [
            .size: .size(Size2(width: 600, height: 1000)), .position: .point(start),
        ])
        let port = Layer(name: "Viewport", kind: .view, properties: [
            .size: .size(Size2(width: 200, height: 300)),
        ], children: [body])
        let document = PaperModel.Document(screen: Layer(kind: .screen, children: [port]))
        return (DocumentStore(package: DocumentPackage(document: document)), body.id, port.id)
    }

    private func drag(_ runtime: Runtime, dx: Double = 0, dy: Double = -15) {
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        var point = Point2(x: 160, y: 250)
        runtime.send(.touchDown(point))
        runtime.tick(dt: frame)
        for _ in 0..<8 {
            point.x += dx
            point.y += dy
            runtime.send(.touchMoved(point))
            runtime.tick(dt: frame)
        }
    }

    @Test func oneUndoRestoresTheViewportAndRedoReopensWithLiveBoundsAndEditableSettings() throws {
        let (store, content, viewport) = fixture()
        let before = store.document
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        undo.beginUndoGrouping()
        let made = try store.makeOrigamiScroll(content: content)
        undo.endUndoGrouping()
        let authored = store.document
        #expect(made.viewport == viewport && made.warnings.isEmpty)
        #expect(authored.layer(viewport)?.value(.clips) == .bool(true))
        #expect(authored.layer(viewport)?.arrangement == .view)
        #expect(authored.levelGraph(of: viewport).node(made.settings) != nil)
        #expect(authored.levelGraph(of: viewport).node(made.scroll)?.layerID == content)
        undo.undo()
        #expect(store.document == before)
        undo.redo()
        #expect(store.document == authored)
        store.undoManager = nil
        store.setLiteral(.bool(false), node: made.settings, port: "directionLocking")
        let reopened = try PaperModel.Document.decode(from: store.document.encoded())
        let runtime = Runtime(document: reopened)
        drag(runtime)
        let offset = try #require(runtime.outputValue(.init(node: made.scroll, port: "offsetY"))?.numberValue)
        #expect(offset < -50)
        #expect(runtime.resolved.find(content)?.origin == Point2(x: 0, y: offset))
        #expect(runtime.resolved.find(viewport)?.origin == .zero)
        #expect(runtime.outputValue(.init(node: made.scroll, port: "dragging")) == .bool(true))
        guard case let .object(options)? = runtime.inputValue(.init(node: made.scroll, port: "settings")) else {
            Issue.record("The edited Scroll Settings did not reach Scroll")
            return
        }
        #expect(options["DirectionalLockEnabled"] == .bool(false))
        runtime.send(.touchUp(Point2(x: 160, y: 130)))
        runtime.tick(dt: frame)
        store.setProperty(.size, of: viewport, to: .size(Size2(width: 240, height: 360)))
        store.setProperty(.size, of: content, to: .size(Size2(width: 500, height: 880)))
        runtime.update(document: store.document)
        for _ in 0..<4 { runtime.tick(dt: frame) }
        for (key, value) in [("viewportWidth", 240.0), ("viewportHeight", 360), ("contentWidth", 500),
                             ("contentHeight", 880), ("min", -520)] {
            #expect(runtime.inputValue(.init(node: made.scroll, port: key)) == .number(value))
        }
    }

    @Test func horizontalPagingKeepsTheVerticalDriverAndTheRestingInset() throws {
        let (store, content, _) = fixture(start: Point2(x: 12, y: 0))
        let driver = store.addPatch("add")
        store.setLiteral(.number(25), node: driver, port: "b")
        try #require(store.connect(from: .init(node: driver, port: "result"), to: ViewInput(.y), of: content))
        let made = try store.makeOrigamiScroll(content: content, horizontal: .paging, vertical: .off)
        let document = try PaperModel.Document.decode(from: store.document.encoded())
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        #expect(runtime.resolved.find(content)?.origin == Point2(x: 12, y: 25))
        drag(runtime, dx: -15, dy: 0)
        let x = try #require(runtime.outputValue(.init(node: made.scroll, port: "offsetX"))?.numberValue)
        #expect(x < -50)
        #expect(runtime.resolved.find(content)?.origin == Point2(x: 12 + x, y: 25))
        #expect(runtime.inputValue(.init(node: made.scroll, port: "page")) == .number(200))
        runtime.send(.touchUp(Point2(x: 40, y: 250)))
        runtime.advance(seconds: 2)
        let page = try #require(runtime.outputValue(.init(node: made.scroll, port: "pageX"))?.numberValue)
        #expect(page >= 1)
        #expect(runtime.resolved.find(content)?.origin.x == 12 - 200 * page)
    }

    @Test func unlockedScrollDrivesBothAxesAndPreservesTheContentSizeCable() throws {
        let (store, content, _) = fixture()
        let driver = store.addPatch("add")
        store.setLiteral(.number(720), node: driver, port: "b")
        try #require(store.connect(from: .init(node: driver, port: "result"), to: ViewInput(.width), of: content))
        let made = try store.makeOrigamiScroll(content: content, horizontal: .free)
        store.setLiteral(.bool(false), node: made.settings, port: "directionLocking")
        let runtime = Runtime(document: store.document)
        drag(runtime, dx: -10, dy: -15)
        let position = try #require(runtime.resolved.find(content)?.origin)
        #expect(position.x < -40 && position.y < -60)
        #expect(runtime.inputValue(.init(node: made.scroll, port: "contentWidth")) == .number(720))
    }

    @Test func clippedViewportAndAttachedScrollCannotBeTakenFromAnotherDriver() throws {
        let (store, content, viewport) = fixture()
        let input = try #require(store.document.graph.viewNode(layer: viewport))
        let clip = PortRef(node: input.id, port: "clips")
        let driver = store.addPatch("not")
        try #require(store.connect(from: .init(node: driver, port: "result"), to: clip))
        let before = store.document
        #expect(throws: (any Error).self) { try store.makeOrigamiScroll(content: content) }
        #expect(store.document == before)
        store.disconnect(input: clip)
        let existing = store.attachPatch("scroll", to: store.document.screen.id)
        store.setLiteral(.text(content.uuidString), node: existing, port: "layer")
        let withScroll = store.document
        #expect(throws: (any Error).self) { try store.makeOrigamiScroll(content: content) }
        #expect(store.document == withScroll)
    }

    @Test func existingPlacementCablesAndPublishedInputsAreNeverTakenOver() throws {
        for port in ["position", "x", "y"] {
            let (store, content, _) = fixture()
            let view = try #require(store.document.graph.viewNode(layer: content))
            let ref = PortRef(node: view.id, port: port)
            let driver = store.addPatch("add")
            if port == "position" { store.setValueType(.point, node: driver) }
            try #require(store.connect(from: .init(node: driver, port: "result"), to: ref))
            let wired = store.document
            #expect(throws: (any Error).self) { try store.makeOrigamiScroll(content: content, horizontal: .free) }
            #expect(store.document == wired)
            store.disconnect(input: ref)
            _ = try #require(store.publish(ref, output: false))
            let published = store.document
            #expect(throws: (any Error).self) { try store.makeOrigamiScroll(content: content, horizontal: .free) }
            #expect(store.document == published)
        }
    }

    @Test func rejectsCompetingScrollsLayoutAndMissingTargetsWithoutEditing() throws {
        let (store, content, viewport) = fixture()
        func refused(_ id: LayerID) {
            let before = store.document
            #expect(throws: (any Error).self) { try store.makeOrigamiScroll(content: id) }
            #expect(store.document == before)
        }
        refused(store.document.screen.id)
        refused(LayerID())
        #expect(throws: (any Error).self) { try store.makeOrigamiScroll(content: content, vertical: .off) }
        store.setProperty(.layout, of: viewport, to: .text("Stack"))
        refused(content)
        store.setProperty(.absolute, of: content, to: .bool(true))
        store.setProperty(.scrolls, of: viewport, to: .bool(true))
        refused(content)
        store.setProperty(.scrolls, of: viewport, to: .bool(false))
        store.setProperty(.layout, of: content, to: .text("Stack"))
        store.setProperty(.scrolls, of: content, to: .bool(true))
        refused(content)
        store.setProperty(.scrolls, of: content, to: .bool(false))
        try store.makeOrigamiScroll(content: content)
        refused(content)
    }

    @Test func aDynamicScrollKeepsItsCableAndWarnsRatherThanBlockingAnIndependentList() throws {
        let (store, content, _) = fixture()
        let other = store.addLayer(.view, frame: CGRect(x: 220, y: 0, width: 120, height: 900))
        let scroll = store.attachPatch("scroll", to: other)
        let source = store.addPatch("broadcast")
        store.setValueType(.text, node: source)
        store.setLiteral(.text(other.uuidString), node: source, port: "value")
        let receiver = store.addPatch("receive")
        store.setValueType(.text, node: receiver)
        let input = PortRef(node: scroll, port: "layer")
        let output = PortRef(node: receiver, port: "value")
        try #require(store.connect(from: output, to: input))
        let made = try store.makeOrigamiScroll(content: content)
        #expect(!made.warnings.isEmpty)
        #expect(store.document.graph.connection(into: input)?.from == output)
    }

    @Test func componentRootIsTheViewportAndOnlyTheTouchedInstanceMoves() throws {
        let body = Layer(kind: .view, properties: [.size: .size(Size2(width: 180, height: 900))])
        let size = Value.size(Size2(width: 180, height: 300))
        let root = Layer(kind: .view, properties: [.size: size], children: [body])
        let component = ComponentDefinition(name: "Feed", root: root)
        let left = Layer(kind: .component, properties: [.size: size], component: ComponentUse(id: component.id))
        let right = Layer(kind: .component, properties: [.size: size, .position: .point(Point2(x: 200, y: 0))],
                          component: ComponentUse(id: component.id))
        var document = PaperModel.Document(screen: Layer(kind: .screen, children: [left, right]))
        document.components = [component]
        let store = DocumentStore(package: DocumentPackage(document: document))
        let outside = store.document.graph
        store.enterComponent(component.id)
        let made = try store.makeOrigamiScroll(content: body.id)
        #expect(made.viewport == root.id)
        let reopened = try PaperModel.Document.decode(from: store.snapshot.wholeDocument.encoded())
        #expect(reopened.graph == outside)
        #expect(reopened.component(component.id)?.root.value(.clips) == .bool(true))
        let runtime = Runtime(document: reopened)
        drag(runtime)
        let first = ComponentExpansion.derive(left.id, body.id)
        let second = ComponentExpansion.derive(right.id, body.id)
        let moved = try #require(runtime.resolved.find(first)?.origin.y)
        #expect(moved < -50)
        #expect(runtime.resolved.find(second)?.origin.y == 0)
    }
}
