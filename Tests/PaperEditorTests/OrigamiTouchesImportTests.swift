import AppKit
import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Origami's Touches (`builtin.touches`, builtin 5005; `TouchesPatch.h`) imports as
/// `origamiTouches`, keeps its cables through saving and reopening, and lists the touches
/// the Viewer sends.
@MainActor
@Suite struct OrigamiTouchesImportTests {
    private typealias Structure = OrigamiStructureImportTests
    private typealias Port = OrigamiGraph.SourcePort

    /// Touches into Value at Index 1, whose object feeds Value for Key `point` and `id`; a
    /// cable into the hidden Layer ID of old files.
    static func file() -> Data {
        Structure.file([
            .init(id: 1, builtin: 5005, name: "Touches",
                  inputs: [.init(id: 11, tag: 100, type: 13)], outputs: [.init(id: 12, tag: 1000, type: 13)]),
            .init(id: 2, builtin: 9002, name: "Second Finger", inputs: [
                .init(id: 21, tag: 1, type: 13), .init(id: 22, tag: 2, type: 6, literal: .integer(1)),
            ], outputs: [.init(id: 23, tag: 10, type: 13)]),
            .init(id: 3, builtin: 9003, name: "Point", inputs: [
                .init(id: 31, tag: 1, type: 13), .init(id: 32, tag: 2, type: 11, literal: .text("point")),
            ], outputs: [.init(id: 33, tag: 10, type: 1)]),
            .init(id: 4, builtin: 9003, name: "ID", inputs: [
                .init(id: 41, tag: 1, type: 13), .init(id: 42, tag: 2, type: 11, literal: .text("id")),
            ], outputs: [.init(id: 43, tag: 10, type: 0)]),
            .init(id: 5, builtin: 9003, name: "Layer", inputs: [
                .init(id: 51, tag: 1, type: 13), .init(id: 52, tag: 2, type: 11, literal: .text("layer")),
            ], outputs: [.init(id: 53, tag: 10, type: 13)]),
        ], cables: [
            ((1, 12), (2, 21)), ((2, 23), (3, 31)), ((2, 23), (4, 41)), ((5, 53), (1, 11)),
        ])
    }

    private func node(_ document: PaperModel.Document, _ name: String) throws -> PatchNode {
        try #require(document.graph.nodes.first { $0.name == name })
    }

    @Test func twoFingersReachTheCabledPatchesAfterSavingAndReopening() throws {
        let result = try OrigamiImport.load(Self.file())
        #expect(!result.warnings.contains { $0.contains("could not be represented") || $0.contains("not supported") || $0.contains("was omitted") })
        var document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let touches = try node(document, "Touches"), second = try node(document, "Second Finger")
        let point = try node(document, "Point"), id = try node(document, "ID")
        #expect(touches.kind == "origamiTouches" && point.valueType == .point && id.valueType == .number)
        #expect(document.graph.connections.contains { $0.from == PortRef(node: touches.id, port: "touches") && $0.to == PortRef(node: second.id, port: "array") })
        // The Layer ID is never read, so its cable is not carried over.
        #expect(!document.graph.connections.contains { $0.to.node == touches.id })

        func run(_ document: PaperModel.Document) -> Runtime {
            let runtime = Runtime(document: document)
            runtime.tick(dt: 1 / 60)
            return runtime
        }
        var runtime = run(document)
        let center = Point2(x: runtime.resolved.size.width / 2, y: runtime.resolved.size.height / 2)
        func value(_ node: PatchNode, _ port: String) -> Value? { runtime.outputValue(.init(node: node.id, port: port)) }
        #expect(value(touches, "touches") == .array([]))
        #expect(value(point, "value") == .point(.zero))

        let a = Point2(x: 40, y: 60), b = Point2(x: 200, y: 300)
        runtime.send(.touchBegan(id: 5, a))
        runtime.send(.touchBegan(id: 9, b))
        runtime.tick(dt: 1 / 60)
        #expect(value(point, "value") == .point(b - center))
        #expect(value(id, "value") == .number(9))

        let moved = Point2(x: 220, y: 280)
        runtime.send(.touchChanged(id: 9, moved))
        runtime.tick(dt: 1 / 60)
        #expect(value(point, "value") == .point(moved - center))

        // The first finger lifts: there is no second entry, and the readers read nothing.
        runtime.send(.touchEnded(id: 5, a))
        runtime.tick(dt: 1 / 60)
        #expect(value(second, "value") == OrigamiJSON.undefined)
        #expect(value(point, "value") == .point(.zero) && value(id, "value") == .number(0))

        // Edited to read the first entry, saved and reopened, it follows the finger still down.
        let index = try #require(document.graph.nodes.firstIndex { $0.id == second.id })
        document.graph.nodes[index].inputs["index"] = .number(0)
        document = try PaperModel.Document.decode(from: document.encoded())
        runtime = run(document)
        runtime.send(.touchBegan(id: 9, moved))
        runtime.tick(dt: 1 / 60)
        #expect(value(point, "value") == .point(moved - center) && value(id, "value") == .number(9))
        runtime.send(.touchCancelled(id: 9))
        runtime.tick(dt: 1 / 60)
        #expect(value(touches, "touches") == .array([]) && value(point, "value") == .point(.zero))
    }

    /// Very old files saved Touches with Trackpad's prototype and no port tags; Origami
    /// upgrades them to Touches by their builtin. Trackpad itself (5003) is not Touches.
    @Test func legacyTrackpadPrototypeIsTouchesByItsBuiltin() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [
            1: .init(builtin: 5005, prototype: "builtin.trackpad", name: "Touches", inputs: [], outputs: [Port(id: 11, name: "Touches", type: 13)]),
            2: .init(builtin: 5003, prototype: "builtin.trackpad", name: "Trackpad", inputs: [], outputs: [Port(id: 21, name: "Touches", type: 13, tag: 1)]),
            3: .init(builtin: 0, prototype: "builtin.trackpad", name: "Pad", inputs: [], outputs: [Port(id: 31, name: "Touches", type: 13)]),
        ]
        graph.patchOrder = [1, 2, 3]
        graph.prepareTouches()
        #expect(graph.nodes[1]?.kind == "origamiTouches" && graph.ports[1] == [11: "touches"])
        #expect(graph.nodes[2]?.kind == "origamiTrackpad" && graph.ports[2] == [21: "touches"])
        #expect(graph.nodes[3]?.kind == "origamiTrackpad" && graph.ports[3] == [31: "touches"])
        #expect(graph.hasDedicatedImporter(graph.patches[1]!) && graph.hasDedicatedImporter(graph.patches[2]!))
    }

    private func event(
        _ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ flags: NSEvent.ModifierFlags = [], pressure: Float = 1
    ) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: y), modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: pressure
        )!
    }

    /// The Viewer's pointer is finger 0 where the Mouse patch says it is; with Option, its
    /// mirror is finger 1; the right button is listed as Right; all of it lifts.
    @Test func viewerFingersAndButtonsAreListed() throws {
        let touches = PatchNode(kind: "origamiTouches"), mouse = PatchNode(kind: "origamiMouse")
        let view = ViewerView(store: DocumentStore(package: DocumentPackage(document: PaperModel.Document(graph: Graph(nodes: [touches, mouse])))))
        view.fillsWindow = true
        view.frame = NSRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutSubtreeIfNeeded()
        func value(_ node: PatchNode, _ port: String) -> Value? { view.runtime.outputValue(.init(node: node.id, port: port)) }
        func listed() -> [[String: Value]] {
            guard case let .array(items)? = value(touches, "touches") else { return [] }
            return items.compactMap { if case let .object(fields) = $0 { fields } else { nil } }
        }
        func frame() { view.advance(by: 1 / 60) }
        var held = 0
        view.pressedMouseButtons = { held }

        held = 1
        view.mouseDown(with: event(.leftMouseDown, 100, 300))
        frame()
        let position = try #require(value(mouse, "position")?.pointValue)
        #expect(listed().count == 1)
        #expect(listed().first?["id"] == .number(0) && listed().first?["button"] == .text("Left"))
        #expect(listed().first?["point"] == .object(["x": .number(position.x), "y": .number(position.y)]))
        view.mouseUp(with: event(.leftMouseUp, 100, 300))
        held = 0
        frame()
        #expect(listed().isEmpty)

        held = 1
        view.mouseDown(with: event(.leftMouseDown, 120, 320, .option))
        frame()
        #expect(listed().map { $0["id"] } == [.number(0), .number(1)])
        #expect(listed().allSatisfy { $0["button"] == .text("Left") })
        view.mouseUp(with: event(.leftMouseUp, 120, 320, .option))
        held = 0
        frame()
        #expect(listed().isEmpty)

        held = 2
        view.rightMouseDown(with: event(.rightMouseDown, 100, 300))
        frame()
        #expect(listed().map { $0["button"] } == [.text("Right")])
        view.rightMouseUp(with: event(.rightMouseUp, 100, 300))
        held = 0
        frame()
        #expect(listed().isEmpty)
    }

    /// Origami's Viewer measures a press as `DEViewerController.mm` does: what AppKit reads
    /// as a button goes down, one pressure for every button and the fingers the left one
    /// makes, and 0 for what is still held once a button lifts.
    @Test func viewerPressesCarryTheMousePressure() throws {
        let touches = PatchNode(kind: "origamiTouches")
        let view = ViewerView(store: DocumentStore(package: DocumentPackage(document: PaperModel.Document(graph: Graph(nodes: [touches])))))
        view.fillsWindow = true
        view.frame = NSRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutSubtreeIfNeeded()
        func listed() -> [[String: Value]] {
            guard case let .array(items)? = view.runtime.outputValue(.init(node: touches.id, port: "touches")) else { return [] }
            return items.compactMap { if case let .object(fields) = $0 { fields } else { nil } }
        }
        func frame() { view.advance(by: 1 / 60) }
        var held = 0
        view.pressedMouseButtons = { held }

        // A pen pressing lightly, with Option: the pointer's finger and its mirror.
        held = 1
        view.mouseDown(with: event(.leftMouseDown, 100, 300, .option, pressure: 0.5))
        frame()
        #expect(listed().map { $0["id"] } == [.number(0), .number(1)])
        #expect(listed().map { $0["force"] } == [.number(0.5), .number(0.5)])

        // The right button goes down too: its press is the one pressure now.
        held = 3
        view.rightMouseDown(with: event(.rightMouseDown, 100, 300))
        frame()
        #expect(listed().map { $0["button"] } == [.text("Left"), .text("Left"), .text("Right")])
        #expect(listed().map { $0["force"] } == [.number(1), .number(1), .number(1)])

        // The left lifts: the right, still held, reads 0.
        view.mouseUp(with: event(.leftMouseUp, 100, 300, .option))
        held = 2
        frame()
        #expect(listed().map { $0["button"] } == [.text("Right")])
        #expect(listed().map { $0["force"] } == [.number(0)])
        #expect(view.mousePressure == 0)

        view.rightMouseUp(with: event(.rightMouseUp, 100, 300))
        held = 0
        frame()
        #expect(listed().isEmpty)
    }

    /// A Force Touch trackpad's pressure within a stage, and a tablet's, scaled as
    /// `DEViewerController.mm` scales them.
    @Test func viewerPressureScalesAsOrigamisViewerDoes() {
        typealias Pressure = ViewerView.Pressure
        func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }
        // Resting on the trackpad before the click: the pressure as it is.
        #expect(close(Pressure.forceTouch(pressure: 0.4, stage: 0), 0.4))
        // Through the click, 1 to 3; through the force click, 3 to 6.667.
        #expect(close(Pressure.forceTouch(pressure: 0, stage: 1), 1))
        #expect(close(Pressure.forceTouch(pressure: 0.5, stage: 1), 2))
        #expect(close(Pressure.forceTouch(pressure: 1, stage: 1), 3))
        #expect(close(Pressure.forceTouch(pressure: 0.5, stage: 2), 3 + 0.5 * (6.667 - 3)))
        #expect(close(Pressure.forceTouch(pressure: 1, stage: 2), 6.667))
        // A pen's 0 to 1 is the whole range.
        #expect(close(Pressure.tablet(0), 0))
        #expect(close(Pressure.tablet(0.5), 6.667 / 2))
        #expect(close(Pressure.tablet(1), 6.667))
    }
}
