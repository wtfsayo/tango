import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperHost

@MainActor
@Suite struct OrigamiQRScannerTests {
    /// Include a white quiet zone outside the generator’s modules.
    private func picture() throws -> CGImage {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data("tango:offline-7116".utf8)
        let modules = try #require(generator.outputImage)
        let image = modules.composited(over: CIImage(color: .white)).cropped(to: modules.extent.insetBy(dx: -4, dy: -4))
        let enlarged = image.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        return try #require(CIContext().createCGImage(enlarged, from: enlarged.extent))
    }

    private func fixture(movie: Bool = false) -> (PaperModel.Document, NodeID) {
        let view = Layer(kind: movie ? .video : .image, properties: [
            .size: .size(Size2(width: 200, height: 200)), .anchor: .point(.zero), .position: .point(.zero),
            (movie ? .video : .image): .text("offline"), .contentMode: .text("Fit")
        ])
        let scan = PatchNode(kind: "origamiQRDetection", inputs: ["layer": .text(view.id.uuidString), "quality": .number(1)])
        return (PaperModel.Document(screen: Layer(kind: .screen, children: [view]), graph: Graph(nodes: [scan])), scan.id)
    }

    @Test func actualCodeDecodesOnceAndLosingThePictureClearsIt() async throws {
        let (document, node) = fixture()
        let image = try picture(), scanner = OrigamiImageScanner()
        let runtime = Runtime(document: document)
        func output(_ port: String) -> Value? { runtime.outputValue(.init(node: node, port: port)) }
        runtime.tick(dt: 0)
        var wakes = 0
        runtime.onWake = { wakes += 1 }
        scanner.sync(runtime: runtime, scale: 2) { $0 == "offline" ? image : nil }
        let job = try #require(scanner.work)
        for _ in 0..<20 { scanner.sync(runtime: runtime, scale: 2) { _ in image } }
        #expect(scanner.work == job)
        await job.value
        #expect(wakes == 1)
        runtime.tick(dt: 0)
        #expect(output("detected") == .bool(true))
        #expect(output("message") == .text("tango:offline-7116"))
        let tl = try #require(output("topLeft")?.pointValue), br = try #require(output("bottomRight")?.pointValue)
        #expect(tl.x > 0 && tl.y > 0 && tl.x < 60 && tl.y < 60)
        #expect(br.x < 200 && br.y < 200 && br.x > 140 && br.y > 140)
        scanner.sync(runtime: runtime, scale: 2) { _ in image }
        #expect(scanner.work == nil)
        scanner.sync(runtime: runtime, scale: 2) { _ in nil }
        runtime.tick(dt: 0)
        #expect(output("detected") == .bool(false))
        #expect(output("message") == .text(""))
        #expect(runtime.hardwareRequests.isEmpty)
    }

    @Test(arguments: ["origamiQRDetection", "origamiFaceDetection", "origamiHandDetection", "origamiSaliencyDetection"])
    func inFlightVideoResultCannotReviveRemovedDisabledOrStoppedDetector(kind: String) async throws {
        let image = try picture()
        for change in ["remove", "disable", "stop", "restart"] {
            let (document, node) = fixture(movie: true)
            var doc = document
            doc.graph.update(node) { $0.kind = kind }
            let runtime = Runtime(document: doc), scanner = OrigamiImageScanner()
            runtime.tick(dt: 0)
            var wakes = 0
            runtime.onWake = { wakes += 1 }
            scanner.sync(runtime: runtime, scale: 1, video: { id, name in
                id == document.screen.children[0].id && name == "offline" ? image : nil
            }) { _ in nil }
            let job = try #require(scanner.work)
            // No suspension until the selection changes: the answer is always late.
            switch change {
            case "remove": doc.graph.remove(node)
            case "disable": doc.graph.update(node) { $0.inputs["enable"] = .bool(false) }
            case "restart": runtime.restart()
            default: scanner.stop(runtime: runtime)
            }
            runtime.update(document: doc)
            runtime.tick(dt: 0)
            await job.value
            #expect(wakes == 0)
            runtime.tick(dt: 0)
            if change == "remove" {
                #expect(runtime.imageDetection.requests.isEmpty)
            } else if kind == "origamiHandDetection" {
                #expect(runtime.outputValue(.init(node: node, port: "hands")) == .array([]))
            } else {
                #expect(runtime.outputValue(.init(node: node, port: "detected")) == .bool(false))
            }
        }
    }
}
