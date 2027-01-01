import Foundation
import PaperModel
import Testing
@testable import PaperEngine

@Suite struct OrigamiQRDetectionTests {
    private let pixels = Size2(width: 200, height: 100)
    private func code(_ text: String, x: Double = 0) -> OrigamiQRDetection.Code {
        .init(message: text, topLeft: Point2(x: x, y: 0), topRight: Point2(x: x + 100, y: 0),
              bottomLeft: Point2(x: x, y: 100), bottomRight: Point2(x: x + 100, y: 100))
    }

    @Test func firstInputsOnlyAndOneRowPerCode() throws {
        let view = Layer(kind: .image, properties: [.position: .point(Point2(x: 10, y: 15)),
            .anchor: .point(Point2(x: 0.5, y: 0.5)), .size: .size(Size2(width: 100, height: 100)), .contentMode: .text("Fit")])
        let screen = Layer(kind: .screen, properties: [.size: .size(Size2(width: 300, height: 400))], children: [view])
        let scan = PatchNode(kind: "origamiQRDetection")
        var doc = PaperModel.Document(screen: screen, graph: Graph(nodes: [scan]))
        func loop(_ port: String, _ first: Value, _ second: Value) -> NodeID {
            let values = doc.graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": first, "value1": second],
                                                valueType: first.type, inputCount: 2))
            doc.graph.connect(from: .init(node: values, port: "loop"), to: .init(node: scan.id, port: port))
            return values
        }
        let enabled = loop("enable", .bool(true), .bool(false))
        _ = loop("quality", .number(0), .number(1))
        _ = loop("layer", .text(view.id.uuidString), .text(screen.id.uuidString))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: doc.encoded()))
        func values(_ port: String) -> [Value] { runtime.outputValues(.init(node: scan.id, port: port)) }
        func expectEmpty() {
            #expect(values("detected") == [.bool(false)])
            #expect(values("message") == [.text("")])
            for port in ["topLeft", "topRight", "bottomLeft", "bottomRight"] { #expect(values(port) == [.point(.zero)]) }
        }
        runtime.tick(dt: 0)
        expectEmpty()
        let request = try #require(runtime.imageDetection.requests[scan.id])
        #expect(request.layer == view.id && request.settings == 0)
        request.apply(.qr([code("first"), code("second", x: 100)]), pixels: pixels, scanned: pixels, screenScale: 2)
        runtime.tick(dt: 0)
        #expect(values("detected") == [.bool(true), .bool(true)])
        #expect(values("message") == [.text("first"), .text("second")])
        #expect(values("topLeft") == [.point(Point2(x: 110, y: 190)), .point(Point2(x: 160, y: 190))])
        #expect(values("topRight") == [.point(Point2(x: 160, y: 190)), .point(Point2(x: 210, y: 190))])
        #expect(values("bottomLeft") == [.point(Point2(x: 110, y: 240)), .point(Point2(x: 160, y: 240))])
        #expect(values("bottomRight") == [.point(Point2(x: 160, y: 240)), .point(Point2(x: 210, y: 240))])
        doc.graph.update(enabled) { $0.inputs = ["value0": .bool(false), "value1": .bool(true)] }
        runtime.update(document: doc)
        runtime.tick(dt: 0)
        expectEmpty()
        #expect(!runtime.imageDetection.isEnabled)
        request.apply(.qr([code("late")]), pixels: pixels, scanned: pixels, screenScale: 1)
        doc.graph.update(enabled) { $0.inputs["value0"] = .bool(true) }
        runtime.update(document: doc)
        runtime.tick(dt: 0)
        expectEmpty()
        #expect(runtime.imageDetection.requests[scan.id] !== request)
    }

    @Test func fitFillStretchAndAutoSizeUseCurrentGeometry() throws {
        let detector = OrigamiImageDetection(), node = UUID()
        var view = Layer(kind: .image, properties: [.scale: .number(2), .anchor: .point(.zero), .position: .point(.zero)])
        let inputs: [[Value]] = [[.bool(true)], [.text(view.id.uuidString)], [.number(1)]]
        _ = detector.evaluate(.qr, node: node, inputs: inputs, in: ResolvedLayer(view))
        let request = try #require(detector.requests[node])
        request.apply(.qr([code("qr")]), pixels: pixels, scanned: pixels, screenScale: 2)
        func check(_ mode: String, _ width: Double, _ height: Double, _ start: Point2, _ end: Point2) {
            view.set(.size, .size(Size2(width: width, height: height)))
            view.set(.contentMode, .text(mode))
            detector.beginFrame()
            let row = detector.evaluate(.qr, node: node, inputs: inputs, in: ResolvedLayer(view))[0]
            #expect(row[2] == .point(start))
            #expect(row[5] == .point(end))
        }
        check("Fit", 100, 100, Point2(x: -50, y: 0), Point2(x: 50, y: 100))
        check("Fill", 100, 100, Point2(x: -150, y: -50), Point2(x: 50, y: 150))
        check("Stretch", 100, 100, .zero, Point2(x: 50, y: 100))
        check("Stretch", 0, 0, .zero, Point2(x: 50, y: 50))
        check("Stretch", 0, 80, .zero, Point2(x: 80, y: 80))
        check("Stretch", 120, 0, .zero, Point2(x: 60, y: 60))
    }
}
