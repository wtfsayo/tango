import CoreGraphics
import Foundation
import PaperModel
import Testing
@testable import PaperEngine

@Suite struct OrigamiSpatialTests {
    @Test func pivotAndTiltMoveTheHitRegion() {
        var layer = Layer(name: "Card", kind: .view)
        layer.set(.size, .size(Size2(width: 100, height: 100)))
        layer.set(.pivot, .point(Point2(x: 0, y: 0)))
        layer.set(.rotationY, .number(60))
        let resolved = ResolvedLayer(layer)
        let edge = CGPoint(x: 100, y: 0).applying(resolved.transformToParent)
        #expect(abs(edge.x - 50) < 0.0001)
        #expect(resolved.hitTest(Point2(x: 40, y: 50)).contains(layer.id))
        #expect(!resolved.hitTest(Point2(x: 75, y: 50)).contains(layer.id))
    }

    @Test func conversionUsesBothViewsAndPreservesDepth() {
        var a = Layer(name: "A", kind: .view)
        a.set(.position, .point(Point2(x: 40, y: 20)))
        a.set(.rotationY, .number(90))
        a.set(.pivot, .point(.zero))
        var b = Layer(name: "B", kind: .view)
        b.set(.position, .point(Point2(x: 10, y: 0)))
        let root = ResolvedLayer(Layer(name: "Screen", kind: .screen, children: [a, b])).laidOut()
        let result = OrigamiSpatialConversion.convert([
            .text(a.id.uuidString), .array([.number(2), .number(3), .number(4)]), .point(.zero),
            .text(b.id.uuidString), .point(.zero),
        ], in: root)
        let xyz = result[0].arrayValue.map(\.numberValue)
        #expect(abs(xyz[0] - 34) < 0.0001)
        #expect(abs(xyz[1] - 23) < 0.0001)
        #expect(abs(xyz[2] + 2) < 0.0001)
        #expect(result[1] == .bool(false))
    }

    @Test func conversionPreservesExactDepthWithNonzeroPivotZ() {
        var view = Layer(name: "Card", kind: .view)
        view.set(.positionZ, .number(0.1))
        view.set(.pivotZ, .number(0.3))
        let root = ResolvedLayer(Layer(name: "Screen", kind: .screen, children: [view])).laidOut()
        let result = OrigamiSpatialConversion.convert([
            .text(view.id.uuidString), .array([.number(0), .number(0), .number(0)]), .point(.zero),
            .text(""), .point(.zero),
        ], in: root)
        #expect(result[0].arrayValue[2] == .number(0.1))
    }

    @Test func conversionTracksDrivenViewPosition() {
        var view = Layer(name: "Moving", kind: .view)
        view.set(.size, .size(Size2(width: 100, height: 100)))
        let screen = Layer(name: "Screen", kind: .screen, children: [view])
        var document = PaperModel.Document(screen: screen)
        let viewNode = document.graph.nodes.first { $0.layerID == view.id }!
        let value = document.graph.add(PatchNode(kind: "value", inputs: ["value": .number(10)], valueType: .number))
        let convert = document.graph.add(PatchNode(kind: "origamiConvertPosition", inputs: [
            "from": .text(view.id.uuidString),
            "position": .array([.number(0), .number(0), .number(0)]),
        ]))
        document.graph.connect(from: .init(node: value, port: "value"), to: .init(node: viewNode.id, port: "x"))
        let runtime = Runtime(document: document)
        #expect(runtime.settle(within: 1))
        #expect(runtime.outputValue(.init(node: convert, port: "position"))?.arrayValue.first == .number(10))
        document.graph.update(value) { $0.inputs["value"] = .number(35) }
        runtime.update(document: document)
        #expect(runtime.settle(within: 1))
        #expect(runtime.outputValue(.init(node: convert, port: "position"))?.arrayValue.first == .number(35))
    }

    @Test func conversionReportsMissingView() {
        let root = ResolvedLayer(Layer(name: "Screen", kind: .screen))
        let result = OrigamiSpatialConversion.convert([
            .text(UUID().uuidString), .array([.number(0), .number(0), .number(0)]), .point(.zero), .text(""), .point(.zero),
        ], in: root)
        #expect(result[1] == .bool(true))
    }

    @Test func conversionLoopsOverEachInstanceOfFromLayer() {
        var frame = Layer(name: "Frame", kind: .view)
        frame.set(.size, .size(Size2(width: 62, height: 40)))
        frame.set(.anchor, .point(.zero))
        let screen = Layer(name: "Screen", kind: .screen, children: [frame])
        let positions: [Value] = [40, 102, 164, 226, 288].map { .point(Point2(x: $0, y: 0)) }
        let root = ResolvedLayer(screen, loops: [frame.id: [.position: positions]])
        let inputs: [[Value]] = [
            [.text(frame.id.uuidString)], [.array([.number(0), .number(0), .number(0)])],
            [.point(.zero)], [.text("")], [.point(.zero)],
        ]
        let rows = OrigamiSpatialConversion.rows(inputs, in: root)
        #expect(rows.count == 5)
        #expect(rows.map { $0[1] } == Array(repeating: .bool(false), count: 5))
        #expect(rows.map { $0[0].arrayValue[0].numberValue } == [40, 102, 164, 226, 288])
        // The first frame has no laid-out tree yet, so it reports one error row.
        let first = OrigamiSpatialConversion.rows(inputs, in: root, firstFrame: true)
        #expect(first == [[.array([.number(0), .number(0), .number(0)]), .bool(true)]])
    }

    @Test func conversionUsesFirstInstanceOfRepeatedDestination() {
        var source = Layer(name: "Source", kind: .view)
        source.set(.size, .size(Size2(width: 10, height: 10)))
        var destination = Layer(name: "Destination", kind: .view)
        destination.set(.size, .size(Size2(width: 10, height: 10)))
        let screen = Layer(name: "Screen", kind: .screen, children: [source, destination])
        let sourcePositions: [Value] = [100, 200, 300].map { .point(Point2(x: $0, y: 0)) }
        let destinationPositions: [Value] = [10, 20, 30].map { .point(Point2(x: $0, y: 0)) }
        let root = ResolvedLayer(screen, loops: [
            source.id: [.position: sourcePositions],
            destination.id: [.position: destinationPositions],
        ])
        let inputs: [[Value]] = [
            [.text(source.id.uuidString)], [.array([.number(0), .number(0), .number(0)])],
            [.point(.zero)], [.text(destination.id.uuidString)], [.point(.zero)],
        ]
        let rows = OrigamiSpatialConversion.rows(inputs, in: root)
        #expect(rows.count == 3)
        #expect(rows.map { $0[0].arrayValue[0].numberValue } == [90, 190, 290])
    }
}
