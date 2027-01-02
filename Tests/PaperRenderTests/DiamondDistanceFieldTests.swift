import CoreImage
import PaperEngine
import PaperModel
import Testing
@testable import PaperRender

@Suite struct DiamondDistanceFieldTests {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private let area = CGRect(x: -4, y: 3, width: 40, height: 30)
    private let box = CGRect(x: 6, y: 8, width: 20, height: 16)

    private func draw(_ parameters: [String: Value], scale: CGFloat = 1, bounds: CGRect? = nil,
                      enabled: Bool = true) -> CIImage {
        let source = CIImage(color: .red).cropped(to: box)
            .composited(over: CIImage(color: .clear).cropped(to: area))
        let effect = LayerEffect(filter: "DiamondDistanceField", input: "", amount: 0,
                                 parameters: parameters, enabled: enabled)
        return LayerEffectsHost.apply([effect], to: source, pixelsPerPoint: scale, maskBounds: bounds)
    }

    private func pixel(_ image: CIImage, _ x: Int, _ y: Int = 16) -> [UInt8] {
        var rgba = [UInt8](repeating: 0, count: 4)
        Self.context.render(image, toBitmap: &rgba, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                            format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return rgba
    }

    @Test func fillStrokeAndInversionRespectAlphaAndViewBounds() {
        let blue: Value = .object(["X": .number(0), "Y": .number(0), "Z": .number(1), "W": .number(0.5)])
        var settings: [String: Value] = ["foregroundColor": blue, "lineWidth": .number(2)]
        let fill = draw(settings)
        let ink = pixel(fill, 14)
        // Check premultiplication before the sRGB byte conversion rounds blue and alpha separately.
        var linear = [Float](repeating: 0, count: 4)
        Self.context.render(fill, toBitmap: &linear, rowBytes: 16, bounds: CGRect(x: 14, y: 16, width: 1, height: 1),
                            format: .RGBAf, colorSpace: nil)
        #expect(linear == [0, 0, 0.5, 0.5])
        #expect(pixel(fill, 5)[3] == 0)
        settings["renderMode"] = .number(1)
        let stroke = draw(settings, scale: 2)
        #expect(stroke.extent == area)
        for x in 4...7 { #expect(pixel(stroke, x) == ink) }
        for x in [3, 8, 14] { #expect(pixel(stroke, x)[3] == 0) }
        settings["renderMode"] = .number(2)
        let both = draw(settings, scale: 2)
        #expect(pixel(both, 4) == ink && pixel(both, 14) == ink)
        #expect(pixel(both, 14, 6) == ink && pixel(both, 14, 26)[3] == 0)
        settings["invertsShape"] = .bool(true)
        let inverse = draw(settings, bounds: area.insetBy(dx: 3, dy: 3))
        #expect(pixel(inverse, 1) == ink && pixel(inverse, 6) == ink)
        #expect(pixel(inverse, 14)[3] == 0 && pixel(inverse, -3)[3] == 0)
    }

    @Test func offsetSharpnessAndInvalidSettings() {
        let translucent = CIImage(color: CIColor(red: 0, green: 0, blue: 1, alpha: 0.25)).cropped(to: area)
        let inverse = LayerEffect(filter: "DiamondDistanceField", input: "", amount: 0,
                                  parameters: ["invertsShape": .bool(true)])
        let inverted = LayerEffectsHost.apply([inverse], to: translucent, pixelsPerPoint: 1)
        #expect((190...192).contains(pixel(inverted, 14)[3]))
        let expanded = draw(["offset": .number(1.5)], scale: 2)
        #expect(pixel(expanded, 3)[3] == 255 && pixel(expanded, 2)[3] == 0)
        let soft = draw(["sharpness": .number(0.5)])
        #expect((62...66).contains(pixel(soft, 5)[3]) && (189...193).contains(pixel(soft, 6)[3]))
        let invalid = draw(["renderMode": .number(-1), "offset": .number(.nan), "sharpness": .text("bad"),
                            "lineWidth": .number(.infinity)])
        #expect(pixel(invalid, 14) == [255, 255, 255, 255] && pixel(invalid, 5)[3] == 0)
        let negative = draw(["renderMode": .number(1), "lineWidth": .number(-1)])
        #expect(pixel(negative, 6)[3] == 0)
        let wide = draw(["renderMode": .number(1), "lineWidth": .number(.greatestFiniteMagnitude)], scale: 3)
        #expect(wide.extent == area && pixel(wide, 14)[3] == 255)
        #expect(pixel(draw([:], enabled: false), 14) == [255, 0, 0, 255])
    }
}
