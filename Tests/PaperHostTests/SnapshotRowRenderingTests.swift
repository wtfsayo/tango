import CoreGraphics
import Foundation
import PaperEngine
import PaperHost
import PaperModel
import Testing

/// What a Snapshot keeps, rendered offline: each row captures its own repetition of a view
/// (SnapshotPatch.cpp's `layerPatchIndexPathFromLoop` at the row's loop index), an empty
/// Layer captures the root, one that cannot be captured empties its Image, and a second
/// Sample replaces the pictures without touching the first. Image changes only once the host
/// has completed the capture (SnapshotPatch.cpp's COMPLETED and ERROR).
@Suite struct SnapshotRowRenderingTests {
    private enum Color { case red, yellow, green, blue, other }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> Color {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: -y, width: image.width, height: image.height))
        let bytes = context.data!.bindMemory(to: UInt8.self, capacity: 4)
        switch (bytes[0], bytes[1], bytes[2]) {
        case (200..., 200..., ...60): return .yellow
        case (200..., ...60, ...60): return .red
        case (...60, 200..., ...60): return .green
        case (...60, ...60, 200...): return .blue
        default: return .other
        }
    }

    private static let red = Value.color(ColorValue(red: 1, green: 0, blue: 0))
    private static let green = Value.color(ColorValue(red: 0, green: 1, blue: 0))
    private static let yellow = Value.color(ColorValue(red: 1, green: 1, blue: 0))

    @Test func eachRowCapturesItsOwnCopyAndASecondSampleReplacesIt() throws {
        let card = Layer(kind: .view, properties: [.size: .size(Size2(width: 20, height: 20))])
        let screen = Layer(kind: .screen, properties: [.size: .size(Size2(width: 40, height: 20)),
                                                       .fill: .color(ColorValue(red: 0, green: 0, blue: 1))], children: [card])
        var document = PaperModel.Document(screen: screen)
        let view = try #require(document.graph.viewNode(layer: card.id))
        let xs = document.graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .number(0), "value1": .number(20)],
                                              valueType: .number, inputCount: 2))
        let fills = document.graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": Self.red, "value1": Self.green],
                                                 valueType: .color, inputCount: 2))
        let targets = document.graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .text(card.id.uuidString),
                                                                                "value1": .text(card.id.uuidString)],
                                                   valueType: .text, inputCount: 2))
        let key = document.graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("s")]))
        let rows = document.graph.add(PatchNode(kind: "origamiSnapshot", inputs: ["identity": .text("shared")]))
        let root = document.graph.add(PatchNode(kind: "origamiSnapshot", inputs: ["identity": .text("shared")]))
        let missing = document.graph.add(PatchNode(kind: "origamiSnapshot", inputs: ["layer": .text("missing"), "identity": .text("shared")]))
        document.graph.connect(from: .init(node: xs, port: "loop"), to: .init(node: view.id, port: "x"))
        document.graph.connect(from: .init(node: fills, port: "loop"), to: .init(node: view.id, port: LayerProperty.fill.rawValue))
        document.graph.connect(from: .init(node: targets, port: "loop"), to: .init(node: rows, port: "layer"))
        for snapshot in [rows, root, missing] {
            document.graph.connect(from: .init(node: key, port: "pressed"), to: .init(node: snapshot, port: "sample"))
        }
        let host = PrototypeHost(package: DocumentPackage(document: document), sendsRequests: false, startsAtOnce: false)
        host.layout(in: CGRect(x: 0, y: 0, width: 40, height: 20), fills: true, backingScale: 1)
        host.step(frames: 1, of: 0)

        func images() -> [Value] {
            host.runtime.outputValues(.init(node: rows, port: "image")) + host.runtime.outputValues(.init(node: root, port: "image"))
        }
        func sample() throws -> (rows: [CGImage], root: CGImage, names: [String]) {
            let before = images()
            host.runtime.send(.keyDown("s"))
            host.step(frames: 1, of: 1 / 60)
            // The host captured and answered after the frame; Image still holds the last capture.
            #expect(images() == before)
            host.runtime.send(.keyUp("s"))
            host.step(frames: 1, of: 1 / 60)
            let names = host.runtime.outputValues(.init(node: rows, port: "image")).map(\.textValue)
            let whole = try #require(host.runtime.outputValue(.init(node: root, port: "image"))?.textValue)
            #expect(host.runtime.outputValue(.init(node: missing, port: "image")) == .text(""))
            try #require(names.count == 2)
            let pictures = try names.map { try #require(host.pictures.kept(named: $0)) }
            return (pictures, try #require(host.pictures.kept(named: whole)), names + [whole])
        }

        let first = try sample()
        #expect(Set(first.names).count == 3)
        #expect(first.rows.allSatisfy { $0.width == 20 && $0.height == 20 })
        #expect(pixel(first.rows[0], 10, 10) == .red && pixel(first.rows[1], 10, 10) == .green)
        #expect(first.root.width == 40 && first.root.height == 20)
        #expect(pixel(first.root, 10, 10) == .red && pixel(first.root, 30, 10) == .green)

        document.graph.update(fills) { $0.inputs = ["value0": Self.yellow, "value1": Self.red] }
        host.update(document: document)
        host.step(frames: 1, of: 1 / 60)
        let second = try sample()
        #expect(Set(first.names + second.names).count == 6)
        #expect(pixel(second.rows[0], 10, 10) == .yellow && pixel(second.rows[1], 10, 10) == .red)
        #expect(pixel(second.root, 10, 10) == .yellow && pixel(second.root, 30, 10) == .red)
        // The earlier captures keep their own pixels while the bounded store still holds them.
        #expect(pixel(try #require(host.pictures.kept(named: first.names[1])), 10, 10) == .green)
    }
}
