import AppKit
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiTrackpadTests {
    @Test func reopenedTrackpadFeedsOneArrayIntoEditableReaders() throws {
        let data = OrigamiStructureImportTests.file([
            .init(id: 1, builtin: 5003, name: "Pad", inputs: [], outputs: [.init(id: 11, tag: 1, type: 13)]),
            .init(id: 2, builtin: 9002, name: "Finger", inputs: [
                .init(id: 21, tag: 1, type: 13), .init(id: 22, tag: 2, type: 6, literal: .integer(0)),
            ], outputs: [.init(id: 23, tag: 10, type: 13)]),
            .init(id: 3, builtin: 9003, name: "Location", inputs: [
                .init(id: 31, tag: 1, type: 13), .init(id: 32, tag: 2, type: 11, literal: .text("point")),
            ], outputs: [.init(id: 33, tag: 10, type: 1)]),
        ], cables: [((1, 11), (2, 21)), ((2, 23), (3, 31))])
        let result = try OrigamiImport.load(data)
        var document = result.package.document
        let index = try #require(document.graph.nodes.firstIndex { $0.name == "Finger" })
        document.graph.nodes[index].inputs["index"] = .number(1)
        document = try PaperModel.Document.decode(from: document.encoded())
        let pad = try #require(document.graph.nodes.first { $0.kind == "origamiTrackpad" })
        let location = try #require(document.graph.nodes.first { $0.name == "Location" })
        let runtime = Runtime(document: document)
        let output = PortRef(node: pad.id, port: "touches")
        let point = PortRef(node: location.id, port: "value")
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(output) == .array([]))
        let identity = NSObject(), other = NSObject()
        let a = TrackpadFinger(identity: identity, position: CGPoint(x: 0.125, y: 0.75))
        let b = TrackpadFinger(identity: other, position: CGPoint(x: 0.875, y: 0.25))
        let snapshot = TrackpadFinger.snapshot([a, b], pressure: 3.5, buttons: [.right, .left])
        let ordered = [a, b].sorted { $0.id > $1.id }
        #expect(snapshot == .array(ordered.map { finger in
            .object(["id": .number(Double(finger.id)), "force": .number(3.5), "button": .text("Left"),
                     "point": .object(["x": .number(finger.position.x), "y": .number(-finger.position.y)])])
        }))
        runtime.setDevice("trackpad.touches", snapshot)
        for _ in 0..<2 {
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValue(output) == snapshot)
            #expect(runtime.outputValue(point) == .point(Point2(x: ordered[1].position.x, y: -ordered[1].position.y)))
            #expect(runtime.needsAnotherFrame)
        }
        let moved = TrackpadFinger(identity: identity, position: CGPoint(x: 0.5, y: 1))
        runtime.setDevice("trackpad.touches", TrackpadFinger.snapshot([moved], pressure: 0, buttons: []))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(point) == .point(.zero))
        #expect(runtime.outputValue(output) == .array([.object([
            "id": .number(Double(a.id)), "force": .number(0), "button": .text("None"),
            "point": .object(["x": .number(0.5), "y": .number(-1)]),
        ])]))
        runtime.setDevice("trackpad.touches", .array([]))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(output) == .array([]))
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func trackpadLeavesScreenTouchesScrollAndPinchAlone() throws {
        let pad = PatchNode(kind: "origamiTrackpad"), screen = PatchNode(kind: "origamiTouches")
        let mouse = PatchNode(kind: "origamiMouse"), pinch = PatchNode(kind: "origamiTwoFinger")
        let document = PaperModel.Document(graph: Graph(nodes: [pad, screen, mouse, pinch]))
        let viewer = ViewerView(store: DocumentStore(package: DocumentPackage(document: document)))
        defer { viewer.stop() }
        let runtime = viewer.runtime
        let finger = TrackpadFinger(identity: NSObject(), position: CGPoint(x: 0.75, y: 0.25))
        func value(_ node: PatchNode, _ port: String) -> Value? { runtime.outputValue(.init(node: node.id, port: port)) }
        viewer.reportTrackpad([finger])
        runtime.tick(dt: 1 / 60)
        #expect(value(screen, "touches") == .array([]))
        #expect(value(pinch, "active") == .bool(false))
        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -6, wheel2: 3, wheel3: 0))
        let scroll = try #require(NSEvent(cgEvent: wheel))
        viewer.scrollWheel(with: scroll)
        runtime.send(.pinchBegan(Point2(x: 50, y: 50)))
        runtime.tick(dt: 1 / 60)
        #expect(value(mouse, "scrollVelocity") == .point(Point2(x: scroll.scrollingDeltaX, y: scroll.scrollingDeltaY)))
        runtime.send(.pinchChanged(scale: 1.25, rotation: 0))
        viewer.reportTrackpad([])
        runtime.tick(dt: 1 / 60)
        #expect(value(pinch, "scale") == .number(1.25))
        #expect(value(pad, "touches") == .array([]))
        runtime.send(.pinchEnded)
        runtime.send(.touchDown(Point2(x: 10, y: 20)))
        runtime.tick(dt: 1 / 60)
        #expect(value(screen, "touches")?.arrayValue.count == 1)
        #expect(value(pad, "touches") == .array([]))
    }

    @Test func captureIsLocalAndClearsOnBlurDetachAndRemoval() {
        let node = PatchNode(kind: "origamiTrackpad")
        let document = PaperModel.Document(graph: Graph(nodes: [node]))
        let viewer = ViewerView(store: DocumentStore(package: DocumentPackage(document: document)))
        let other = ViewerView(store: DocumentStore())
        defer { viewer.stop(); other.stop() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = viewer
        viewer.addSubview(other)
        // Drive the visibility boundary without bringing a real window to the front.
        viewer.syncTrackpad(active: true)
        other.syncTrackpad(active: true)
        #expect(viewer.allowedTouchTypes.contains(.indirect))
        #expect(!other.allowedTouchTypes.contains(.indirect))
        let finger = TrackpadFinger(identity: NSObject(), position: .zero)
        func count() -> Int? {
            viewer.runtime.tick(dt: 1 / 60)
            return viewer.runtime.outputValue(.init(node: node.id, port: "touches"))?.arrayValue.count
        }
        viewer.reportTrackpad([finger])
        #expect(count() == 1)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(count() == 0)
        viewer.reportTrackpad([finger])
        #expect(count() == 1)
        window.contentView = nil
        #expect(!viewer.allowedTouchTypes.contains(.indirect))
        #expect(count() == 0)
        viewer.reportTrackpad([finger])
        viewer.runtime.update(document: PaperModel.Document())
        viewer.runtime.update(document: document)
        #expect(count() == 0)
    }
}
