import AppKit
import CoreImage
import Foundation
import Testing
import PaperEngine
import PaperHost
import PaperModel
@testable import PaperEditor
@testable import PaperRender

@MainActor
@Suite struct DiamondLUTTests {
    // R → G, G → B, B → R in red-fastest order.
    private let rotate = Value.array([
        0, 0, 0,  0, 1, 0,  0, 0, 1,  0, 1, 1,
        1, 0, 0,  1, 1, 0,  1, 0, 1,  1, 1, 1,
    ].map { .number(Double($0)) })

    @Test func reopenedInspectorAndCablesUseTheCurrentCube() throws {
        // Only the red and blue corners change. This checks the position of
        // the slices in both directions, not just a constant color wash.
        let grid = try LayerEffectsRenderingTests.colorMap(width: 8, height: 8) { x, y in
            switch (x, y) {
            case (3, 0): [0, 0, 255]
            case (4, 4): [0, 255, 0]
            default: .zero
            }
        }
        let strip = try LayerEffectsRenderingTests.colorMap(width: 4, height: 2) { x, y in
            x == 1 && y == 0 ? [255, 255, 255] : .zero
        }
        let files = ["42": grid, "strip.png": strip, "broken.png": Data([0])]
        var stored = LayerEffectsEdit.addDiamond("DiamondLUT").applied(to: .array([]))
        stored = LayerEffectsEdit.parameter(0, "values", rotate).applied(to: stored)
        stored = LayerEffectsEdit.parameter(0, "scale", .number(0.5)).applied(to: stored)
        let fixture = LayerEffectsRenderingTests().document(LayerEffect.chain(stored))
        var made = fixture.document
        let view = try #require(made.graph.viewNode(layer: fixture.card.id)).id
        let lut = made.graph.add(PatchNode(kind: "origamiLUTEffect"))
        let values = made.graph.add(PatchNode(kind: "origamiJSONValue", inputs: ["value": rotate]))
        let map = made.graph.add(PatchNode(kind: "value", inputs: ["value": .text("42")], valueType: .text))
        let scale = made.graph.add(PatchNode(kind: "value", inputs: ["value": .number(1)], valueType: .number))
        for (source, port) in [(values, "values"), (map, "colorMap"), (scale, "scale")] {
            made.graph.connect(from: .init(node: source, port: "value"), to: .init(node: lut, port: port))
        }
        let input = PortRef(node: view, port: "effects")
        made.graph.connect(from: .init(node: lut, port: "effect"), to: input)
        let package = try DocumentPackage(archive: DocumentPackage(document: made, assets: files).archived())
        made = package.document
        let host = PrototypeHost(package: package, sendsRequests: false)
        defer { host.stop() }
        host.layout(in: CGRect(origin: .zero, size: host.screenSize), fills: true, backingScale: 1)
        func check(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, y: Int = 25) throws {
            host.update(document: made)
            host.step(dt: 0)
            let image = try #require(host.picture())
            let color = try #require(NSBitmapImageRep(cgImage: image).sRGBColorAt(x: 50, y: y))
            #expect(abs(color.redComponent - r) < 0.06)
            #expect(abs(color.greenComponent - g) < 0.06)
            #expect(abs(color.blueComponent - b) < 0.06)
        }
        try check(0, 0, 1)
        try check(0, 1, 0, y: 75)
        made.graph.update(scale) { $0.inputs["value"] = .number(0) }
        try check(1, 0, 0)
        made.graph.update(scale) { $0.inputs["value"] = .number(1) }
        made.graph.update(map) { $0.inputs["value"] = .text("strip.png") }
        try check(1, 1, 1)
        for file in ["broken.png", "missing.png", "https://example.invalid/map.png"] {
            made.graph.update(map) { $0.inputs["value"] = .text(file) }
            try check(1, 0, 0)
        }
        made.graph.update(map) { $0.inputs["value"] = .text("") }
        try check(0, 1, 0)
        try check(1, 0, 0, y: 75)
        made.graph.update(values) { $0.inputs["value"] = .array(Array(repeating: .number(0.25), count: 24)) }
        try check(0.25, 0.25, 0.25)
        made.graph.update(scale) { $0.inputs["value"] = .number(2) }
        try check(0, 0.5, 0.5)
        made.graph.disconnect(input: input)
        try check(0.5, 0.5, 0)
    }

    @Test func interpolatesStraightRGBAndPreservesCoverage() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let image = CIImage(bitmapData: Data([64, 32, 0, 128, 0, 0, 0, 0]), bytesPerRow: 8,
                            size: CGSize(width: 2, height: 1), format: .RGBA8, colorSpace: space)
        let context = CIContext()
        func pixels(_ parameters: [String: Value], map: CGImage? = nil) -> [UInt8] {
            let effect = LayerEffect(filter: "DiamondLUT", input: "", amount: 0, parameters: parameters)
            let result = LayerEffectsHost.apply([effect], to: image, pixelsPerPoint: 1, maskProvider: { _ in map })
            var bytes = [UInt8](repeating: 0, count: 8)
            context.render(result, toBitmap: &bytes, rowBytes: 8, bounds: image.extent, format: .RGBA8, colorSpace: space)
            return bytes
        }
        let rotated = pixels(["inputValues": rotate])
        #expect(rotated[0] < 2 && abs(Int(rotated[1]) - 64) <= 2 && abs(Int(rotated[2]) - 32) <= 2)
        #expect(rotated[3] == 128)
        let white = pixels(["inputValues": .array(Array(repeating: .number(1), count: 24))])
        #expect(white[3...] == [128, 0, 0, 0, 0])
        let original = pixels([:])
        for invalid in [Value.number(.infinity), .number(-1), .number(2), .bool(false)] {
            var array = rotate.arrayValue
            array[0] = invalid
            #expect(pixels(["inputValues": .array(array)]) == original)
        }
        #expect(pixels(["inputValues": .array(Array(rotate.arrayValue.dropLast()))]) == original)
        #expect(pixels(["inputValues": rotate, "inputScale": .number(.nan)]) == original)
        let reference: Value = .object(["type": .number(7), "id": .text("map.png")])
        for (width, height) in [(3, 3), (8, 1), (65 * 65, 65), (4, 2)] {
            let map = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            map.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            map.fill(CGRect(x: 0, y: 0, width: width, height: height))
            // Even a valid 4 × 2 layout is rejected if it has a clear sample.
            if width == 4 { map.clear(CGRect(x: 0, y: 0, width: 1, height: 1)) }
            let cg = try #require(map.makeImage())
            #expect(pixels(["inputColorMap": reference, "inputValues": rotate], map: cg) == original)
        }
    }
}
