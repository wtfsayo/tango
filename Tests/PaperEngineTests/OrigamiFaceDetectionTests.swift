import Foundation
import PaperModel
import Testing
@testable import PaperEngine

@Suite struct OrigamiFaceDetectionTests {
    private typealias Face = OrigamiFaceDetection.Feature
    // An unscaled scan in a view that is moved, anchored and scaled: Origami's patch
    // never applies a layout adjustment, so none of it may reach the outputs.
    private let projection = OrigamiImageProjection(origin: Point2(x: 40, y: 25), scale: Point2(x: 0.5, y: 2))
    private let faces = [
        Face(identifier: 4, position: Point2(x: 120, y: 80), size: Size2(width: 90, height: 100), angle: -12,
             leftEye: Point2(x: 140, y: 110), rightEye: Point2(x: 185, y: 112), mouth: Point2(x: 165, y: 150)),
        Face(identifier: 2, position: Point2(x: 300, y: 60), size: Size2(width: 50, height: 55), angle: nil,
             leftEye: nil, rightEye: Point2(x: 330, y: 75), mouth: nil),
        Face(identifier: 3, position: Point2(x: 10, y: 5), size: Size2(width: 20, height: 20), angle: 0,
             leftEye: nil, rightEye: nil, mouth: nil)
    ]

    private func inputs(enable: Bool = true, maxFaces: Double = 10, quality: Double = 0, positioning: Double = 0) -> [[Value]] {
        [[.bool(enable)], [.text(UUID().uuidString)], [.number(maxFaces)], [.number(quality)], [.number(positioning)]]
    }

    private let empty: [Value] = [.bool(false), .point(.zero), .size(.zero), .number(0), .bool(false), .point(.zero),
                                  .bool(false), .point(.zero), .bool(false), .point(.zero), .number(0)]

    @Test func portsFollowThePinnedPrototype() {
        let patch = StandardPatches.origamiFaceDetection
        #expect(patch.inputs.map(\.id) == ["enable", OrigamiLayerTarget.port, "maxFaces", "quality", "positioning"])
        #expect(patch.inputs.map(\.defaultValue) == [.bool(true), nil, .number(10), nil, nil])
        #expect(patch.outputs.map(\.id) == ["detected", "position", "size", "angle", "leftEyeDetected", "leftEye",
                                            "rightEyeDetected", "rightEye", "mouthDetected", "mouth", "trackingID"])
    }

    @Test func qualityPicksTheDetector() {
        #expect(OrigamiFaceDetection.settings(inputs(quality: 0)) == 0)
        #expect(OrigamiFaceDetection.settings(inputs(quality: 1)) == 1)
        #expect(OrigamiFaceDetection.settings(inputs(quality: 2)) == 0)
    }

    @Test func rowsAreRawImagePixelsInEitherPositioning() {
        let expected: [[Value]] = [
            [.bool(true), .point(Point2(x: 120, y: 80)), .size(Size2(width: 90, height: 100)), .number(-12),
             .bool(true), .point(Point2(x: 140, y: 110)), .bool(true), .point(Point2(x: 185, y: 112)),
             .bool(true), .point(Point2(x: 165, y: 150)), .number(4)],
            [.bool(true), .point(Point2(x: 300, y: 60)), .size(Size2(width: 50, height: 55)), .number(0),
             .bool(false), .point(.zero), .bool(true), .point(Point2(x: 330, y: 75)),
             .bool(false), .point(.zero), .number(2)],
            [.bool(true), .point(Point2(x: 10, y: 5)), .size(Size2(width: 20, height: 20)), .number(0),
             .bool(false), .point(.zero), .bool(false), .point(.zero), .bool(false), .point(.zero), .number(3)]
        ]
        for positioning in [0.0, 1] {
            #expect(OrigamiFaceDetection.rows(faces, inputs: inputs(positioning: positioning), projection: projection) == expected)
        }
    }

    @Test func maxFacesTrimsInDetectorOrderWithoutALowerGuard() {
        func ids(_ maxFaces: Double) -> [Value] {
            OrigamiFaceDetection.rows(faces, inputs: inputs(maxFaces: maxFaces), projection: projection).map { $0[10] }
        }
        #expect(ids(2) == [.number(4), .number(2)])
        #expect(ids(1) == [.number(4)])
        // numFacesDetected 0 keeps the faces and the count's floor of 1 reports the first.
        #expect(ids(0) == [.number(4)])
        // A negative count clears the faces.
        #expect(OrigamiFaceDetection.rows(faces, inputs: inputs(maxFaces: -1), projection: projection) == [empty])
    }

    @Test func noFaceIsOneEmptyRow() {
        #expect(OrigamiFaceDetection.rows([], inputs: inputs(), projection: projection) == [empty])
        #expect(OrigamiFaceDetection.rows(faces, inputs: inputs(enable: false), projection: projection) == [empty])
        let invalid = Face(identifier: 0, position: Point2(x: 1, y: 2), size: Size2(width: 3, height: 4), angle: nil,
                           leftEye: nil, rightEye: nil, mouth: nil)
        let row = OrigamiFaceDetection.rows([invalid], inputs: inputs(), projection: projection)
        #expect(row.map { $0[0] } == [.bool(false)])
        #expect(row.map { $0[1] } == [.point(Point2(x: 1, y: 2))])
    }
}
