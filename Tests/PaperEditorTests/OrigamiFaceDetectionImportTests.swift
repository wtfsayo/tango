import Foundation
@testable import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@Suite struct OrigamiFaceDetectionImportTests {
    private static let inputs = ["enable", OrigamiLayerTarget.port, "maxFaces", "quality", "positioning"]
    // FaceDetectionPatch::Ports 100–110 with their Origami types and subtypes.
    private static let outputs: [(String, UInt64, UInt64)] = [
        ("detected", 5, 0), ("position", 1, 1), ("size", 1, 2), ("angle", 0, 8),
        ("leftEyeDetected", 5, 0), ("leftEye", 1, 1), ("rightEyeDetected", 5, 0), ("rightEye", 1, 1),
        ("mouthDetected", 5, 0), ("mouth", 1, 1), ("trackingID", 6, 0)]

    @Test func tagsLayerCablesEditsAndReopen() throws {
        typealias Fixture = OrigamiStructureImportTests
        var b = OrigamiFixture.Builder()
        let file = b.file([3, 4])
        let values = b.table(1, [0])
        b.link(b.slot(file, 3), values)
        let entries = b.vector(2)
        b.link(b.slot(values, 0), entries)
        // The detector stores its own Layer; a Value cable overrides it until removed.
        for (i, port) in [UInt64(21), 52].enumerated() {
            let entry = b.table(2, [0, 1])
            b.link(entries + 4 + 4 * i, entry)
            b.number(b.slot(entry, 0), port, 8)
            let layer = Fixture.Literal.json(.int(i == 0 ? 1 : 4)).write(&b)
            b.link(b.slot(entry, 1), layer)
        }
        var patches: [Fixture.SourcePatch] = [
            .init(id: 1, builtin: 7019, name: "Poster", inputs: [], outputs: []),
            .init(id: 4, builtin: 7019, name: "Label", inputs: [], outputs: []),
            .init(id: 2, builtin: 4001, name: "Target", inputs: [.init(id: 21, tag: 1, type: 13, subtype: 1)],
                  outputs: [.init(id: 22, tag: 2, type: 13, subtype: 1)]),
            // Ports out of order and unnamed: only their tags say what they are.
            .init(id: 5, builtin: 7106, name: "Faces", inputs: [
                .init(id: 55, tag: 5, type: 6, literal: .integer(1), subtype: 2),
                .init(id: 53, tag: 3, type: 6, literal: .integer(2)),
                .init(id: 54, tag: 4, type: 6, literal: .integer(1), subtype: 2),
                .init(id: 51, tag: 1, type: 5, literal: .bool(true)), .init(id: 52, tag: 2, type: 13, subtype: 1)
            ], outputs: Self.outputs.indices.reversed().map { i in
                .init(id: UInt64(500 + i), tag: UInt64(100 + i), type: Self.outputs[i].1, subtype: Self.outputs[i].2)
            })
        ]
        var cables: [((UInt64, UInt64), (UInt64, UInt64))] = [((2, 22), (5, 52))]
        for (i, output) in Self.outputs.enumerated() {
            let id = UInt64(10 + i)
            patches.append(.init(id: id, builtin: 4001, name: output.0,
                inputs: [.init(id: id * 10, tag: 1, type: output.1, subtype: output.2)],
                outputs: [.init(id: id * 10 + 1, tag: 2, type: output.1, subtype: output.2)]))
            cables.append(((5, UInt64(500 + i)), (id, id * 10)))
        }
        let body = Fixture.body(&b, patches, cables: cables)
        b.link(b.slot(file, 4), body)
        let imported = try OrigamiImport.load(b.data)
        var doc = try PaperModel.Document.decode(from: imported.package.document.encoded())
        let scan = try #require(doc.graph.nodes.first { $0.kind == "origamiFaceDetection" })
        let poster = try #require(doc.screen.flattened.first { $0.name == "Poster" })
        let label = try #require(doc.screen.flattened.first { $0.name == "Label" })
        #expect(scan.inputs[OrigamiLayerTarget.port] == .text(label.id.uuidString))
        #expect(scan.inputs["maxFaces"] == .number(2))
        #expect(scan.inputs["quality"] == .number(1))
        #expect(scan.inputs["positioning"] == .number(1))
        #expect(doc.graph.connection(into: .init(node: scan.id, port: OrigamiLayerTarget.port)) != nil)
        for (name, _, _) in Self.outputs {
            let reader = try #require(doc.graph.nodes.first { $0.name == name })
            #expect(doc.graph.connection(into: .init(node: reader.id, port: "value"))?.from == .init(node: scan.id, port: name))
        }

        let faces = [
            OrigamiFaceDetection.Feature(identifier: 1, position: Point2(x: 10, y: 20), size: Size2(width: 30, height: 40),
                                         angle: 5, leftEye: Point2(x: 15, y: 30), rightEye: nil, mouth: Point2(x: 25, y: 50)),
            OrigamiFaceDetection.Feature(identifier: 2, position: Point2(x: 60, y: 20), size: Size2(width: 30, height: 40),
                                         angle: nil, leftEye: nil, rightEye: nil, mouth: nil),
            OrigamiFaceDetection.Feature(identifier: 3, position: Point2(x: 110, y: 20), size: Size2(width: 30, height: 40),
                                         angle: nil, leftEye: nil, rightEye: nil, mouth: nil)
        ]
        let projection = OrigamiImageProjection(origin: Point2(x: 7, y: 9), scale: Point2(x: 2, y: 2))
        let runtime = Runtime(document: doc)
        func scanInputs() -> [[Value]] {
            Self.inputs.map { runtime.inputValues(.init(node: scan.id, port: $0)) }
        }
        runtime.tick(dt: 0)
        var read = scanInputs()
        // The cable from Target carries Poster, as the Value entry stored for its input says.
        #expect(read[1] == [.text(poster.id.uuidString)])
        #expect(OrigamiFaceDetection.settings(read) == 1)
        var rows = OrigamiFaceDetection.rows(faces, inputs: read, projection: projection)
        #expect(rows.map { $0[10] } == [.number(1), .number(2)])
        #expect(rows[0] == [.bool(true), .point(Point2(x: 10, y: 20)), .size(Size2(width: 30, height: 40)), .number(5),
                            .bool(true), .point(Point2(x: 15, y: 30)), .bool(false), .point(.zero),
                            .bool(true), .point(Point2(x: 25, y: 50)), .number(1)])

        // Removing the cable brings back the stored Layer; inspector edits reach the patch.
        doc.graph.disconnect(input: .init(node: scan.id, port: OrigamiLayerTarget.port))
        doc.graph.update(scan.id) {
            $0.inputs["quality"] = .number(0)
            $0.inputs["maxFaces"] = .number(10)
        }
        runtime.update(document: try PaperModel.Document.decode(from: doc.encoded()))
        runtime.tick(dt: 0)
        read = scanInputs()
        #expect(read[1] == [.text(label.id.uuidString)])
        #expect(OrigamiFaceDetection.settings(read) == 0)
        rows = OrigamiFaceDetection.rows(faces, inputs: read, projection: projection)
        #expect(rows.map { $0[10] } == [.number(1), .number(2), .number(3)])

        // Reopening keeps every edit, the stored Layer and the output cables.
        let reopened = try PaperModel.Document.decode(from: doc.encoded())
        let again = try #require(reopened.graph.node(scan.id))
        #expect(again.inputs == doc.graph.node(scan.id)?.inputs)
        #expect(reopened.graph.connection(into: .init(node: scan.id, port: OrigamiLayerTarget.port)) == nil)
        for (name, _, _) in Self.outputs {
            let reader = try #require(reopened.graph.nodes.first { $0.name == name })
            #expect(reopened.graph.connection(into: .init(node: reader.id, port: "value"))?.from == .init(node: scan.id, port: name))
        }
    }
}
