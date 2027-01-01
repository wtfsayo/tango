import AppKit
import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's Mouse (`builtin.mouse`, builtin 5001) keeps every output: its buttons and
/// scrolling as well as its position (ports and tags as in `MousePatch.h`).
@Suite struct OrigamiMouseImportTests {
    private typealias Port = OrigamiGraph.SourcePort

    @Test func everyMouseOutputIsMappedAndRunsAfterReopening() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [1: .init(builtin: 5001, prototype: "builtin.mouse", name: "Mouse", inputs: [], outputs: [
            Port(id: 11, name: "Left", type: 2, tag: 100), Port(id: 12, name: "Right", type: 2, tag: 101),
            Port(id: 13, name: "Middle", type: 2, tag: 102), Port(id: 14, name: "Position", type: 1, tag: 200),
            Port(id: 15, name: "Scroll Velocity", type: 1, tag: 300),
        ])]
        graph.patchOrder = [1]
        try graph.prepareSignals()
        #expect(graph.ports[1] == [11: "left", 12: "right", 13: "middle", 14: "position", 15: "scrollVelocity"])
        let mouse = try #require(graph.nodes[1])
        #expect(mouse.kind == "origamiMouse")

        let document = PaperModel.Document(screen: Layer(name: "Screen", kind: .screen), graph: Graph(nodes: [mouse]))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        let center = Point2(x: runtime.resolved.size.width / 2, y: runtime.resolved.size.height / 2)
        func value(_ port: String) -> Value? { runtime.outputValue(.init(node: mouse.id, port: port)) }
        let press = Point2(x: 40, y: 70)
        runtime.send(.mouseButtons(.right, press))
        runtime.send(.scrollWheel(dx: 2, dy: -6))
        runtime.tick(dt: 1 / 60)
        #expect(value("left") == .bool(false) && value("right") == .bool(true) && value("middle") == .bool(false))
        #expect(value("position") == .point(press - center))
        #expect(value("scrollVelocity") == .point(Point2(x: 2, y: -6)))
        runtime.send(.mouseButtons([], press))
        runtime.tick(dt: 1 / 60)
        #expect(value("right") == .bool(false) && value("scrollVelocity") == .point(.zero))
    }

    @Test func portsWithoutTagsAreFoundByName() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [1: .init(builtin: 5001, prototype: "builtin.mouse", name: "Mouse", inputs: [], outputs: [
            Port(id: 21, name: "Scroll Velocity", type: 1), Port(id: 22, name: "Middle", type: 2),
        ])]
        graph.patchOrder = [1]
        try graph.prepareSignals()
        #expect(graph.ports[1] == [21: "scrollVelocity", 22: "middle"])
    }

    private func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!
    }

    /// The Viewer's right and middle buttons reach a Mouse patch without touching, are let
    /// go on release, when AppKit no longer holds them, and when the Viewer goes away.
    @Test func viewerButtonsAndScrollReachTheMousePatch() throws {
        let mouse = PatchNode(kind: "origamiMouse")
        let view = ViewerView(store: DocumentStore(package: DocumentPackage(document: PaperModel.Document(graph: Graph(nodes: [mouse])))))
        view.fillsWindow = true
        view.frame = NSRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutSubtreeIfNeeded()
        func value(_ port: String) -> Value? { view.runtime.outputValue(.init(node: mouse.id, port: port)) }
        func frame() { view.advance(by: 1 / 60) }
        var held = 2
        view.pressedMouseButtons = { held }

        view.rightMouseDown(with: event(.rightMouseDown, 100, 300))
        frame()
        #expect(value("right") == .bool(true) && value("left") == .bool(false))
        view.rightMouseUp(with: event(.rightMouseUp, 100, 300))
        frame()
        #expect(value("right") == .bool(false))

        // A release taken by an orbit drag: AppKit no longer holds it once the press returns.
        held = 0
        view.rightMouseDown(with: event(.rightMouseDown, 120, 300))
        frame()
        #expect(value("right") == .bool(true))
        frame()
        #expect(value("right") == .bool(false) && view.heldMouseButtons.isEmpty)

        // The left button is finger 0 and a button.
        view.mouseDown(with: event(.leftMouseDown, 100, 300))
        frame()
        #expect(value("left") == .bool(true))
        view.mouseUp(with: event(.leftMouseUp, 100, 300))
        frame()
        #expect(value("left") == .bool(false))

        held = 4
        view.otherMouseDown(with: event(.otherMouseDown, 100, 300))
        frame()
        #expect(value("middle") == .bool(true))
        view.cancelTouches()
        frame()
        #expect(value("middle") == .bool(false) && view.heldMouseButtons.isEmpty)

        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -6, wheel2: 3, wheel3: 0))
        let scroll = try #require(NSEvent(cgEvent: wheel))
        view.scrollWheel(with: scroll)
        frame()
        #expect(value("scrollVelocity") == .point(Point2(x: Double(scroll.scrollingDeltaX), y: Double(scroll.scrollingDeltaY))))
        #expect(value("scrollVelocity") != .point(.zero))
        frame()
        #expect(value("scrollVelocity") == .point(.zero))
    }
}
