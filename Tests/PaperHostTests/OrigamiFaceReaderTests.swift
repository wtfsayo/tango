import CoreGraphics
import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperHost

@Suite struct OrigamiFaceReaderTests {
    /// A flat drawn face (hair, skin, brows, eyes, nose, mouth) that Core Image's Low
    /// detector finds. `center` is y down from the top left; `turn` is in degrees,
    /// counterclockwise as the picture is seen.
    private func picture(width: Int = 400, height: Int = 300, center: Point2 = Point2(x: 200, y: 150),
                         radius r: Double = 80, turn: Double = 0) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let cx = center.x, y = Double(height) - center.y
        func fill(_ red: Double, _ green: Double, _ blue: Double) {
            context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
        }
        fill(0.35, 0.4, 0.45)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: cx, y: y)
        context.rotate(by: turn * .pi / 180)
        context.translateBy(x: -cx, y: -y)
        fill(0.2, 0.12, 0.08)
        context.fillEllipse(in: CGRect(x: cx - r * 0.85, y: y - r * 0.2, width: r * 1.7, height: r * 1.45))
        fill(0.93, 0.76, 0.64)
        context.fillEllipse(in: CGRect(x: cx - r * 0.7, y: y - r, width: r * 1.4, height: r * 1.9))
        for dx in [-0.3, 0.3] {
            fill(0.15, 0.1, 0.08)
            context.fill(CGRect(x: cx + dx * r - r * 0.17, y: y + r * 0.33, width: r * 0.34, height: r * 0.06))
            fill(1, 1, 1)
            context.fillEllipse(in: CGRect(x: cx + dx * r - r * 0.13, y: y + r * 0.12, width: r * 0.26, height: r * 0.13))
            fill(0.1, 0.07, 0.05)
            context.fillEllipse(in: CGRect(x: cx + dx * r - r * 0.06, y: y + r * 0.12, width: r * 0.12, height: r * 0.13))
        }
        fill(0.8, 0.6, 0.5)
        context.fill(CGRect(x: cx - r * 0.07, y: y - r * 0.25, width: r * 0.14, height: r * 0.3))
        fill(0.6, 0.2, 0.2)
        context.fillEllipse(in: CGRect(x: cx - r * 0.25, y: y - r * 0.55, width: r * 0.5, height: r * 0.14))
        return try #require(context.makeImage())
    }

    private func contains(_ face: OrigamiFaceDetection.Feature, _ p: Point2?) -> Bool {
        guard let p else { return false }
        return p.x >= face.position.x && p.x <= face.position.x + face.size.width
            && p.y >= face.position.y && p.y <= face.position.y + face.size.height
    }

    @Test(arguments: [(Point2(x: 200, y: 150), 300), (Point2(x: 130, y: 110), 400), (Point2(x: 270, y: 290), 400)])
    func boxAndFeaturesAreImagePixelsFromTheTopLeft(center: Point2, height: Int) throws {
        let faces = OrigamiFaceReader().read(try picture(height: height, center: center), settings: 0)
        try #require(faces.count == 1)
        let face = faces[0]
        // Low doesn't track, so the ID is the face's index + 1.
        #expect(face.identifier == 1)
        #expect(face.size.width > 100 && face.size.width < 220 && face.size.height > 100 && face.size.height < 220)
        // Position is the box's top-left corner, not its center.
        #expect(abs(face.position.x + face.size.width / 2 - center.x) < 30)
        #expect(abs(face.position.y + face.size.height / 2 - center.y) < 30)
        #expect(contains(face, face.leftEye) && contains(face, face.rightEye) && contains(face, face.mouth))
        let left = try #require(face.leftEye), right = try #require(face.rightEye), mouth = try #require(face.mouth)
        // The drawn eyes sit about 15 px above the center and the mouth about 40 px below it.
        #expect(abs(left.y - (center.y - 15)) < 20 && abs(right.y - (center.y - 15)) < 20)
        #expect(abs(mouth.y - (center.y + 40)) < 20 && abs(mouth.x - center.x) < 20)
        #expect(left.x < center.x && right.x > center.x)
        let angle = try #require(face.angle)
        #expect(abs(angle) < 10)
    }

    @Test func macAngleIsTheDetectorsWithItsSignFlipped() throws {
        // Core Image reports a positive angle for a face turned clockwise; DRImageDetector
        // negates it on the Mac (only iOS passes it through unchanged).
        let reader = OrigamiFaceReader()
        let clockwise = reader.read(try picture(turn: -30), settings: 0)
        let counterclockwise = reader.read(try picture(turn: 30), settings: 0)
        try #require(clockwise.count == 1 && counterclockwise.count == 1)
        let turnedRight = try #require(clockwise[0].angle), turnedLeft = try #require(counterclockwise[0].angle)
        #if os(macOS)
        #expect(turnedRight < 0 && turnedLeft > 0)
        #else
        #expect(turnedRight > 0 && turnedLeft < 0)
        #endif
    }

    @Test func blankPictureHasNoFaces() throws {
        let context = try #require(CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        let image = try #require(context.makeImage())
        let reader = OrigamiFaceReader()
        #expect(reader.read(image, settings: 0).isEmpty)
        #expect(reader.read(image, settings: 1).isEmpty)
    }
}
