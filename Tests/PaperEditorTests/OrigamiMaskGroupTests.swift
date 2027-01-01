import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"] != nil))
struct OrigamiMaskGroupTests {
    private func maskGroup(in layer: ResolvedLayer, stencil: String? = nil) -> ResolvedLayer? {
        if layer.isMaskGroup, stencil == nil || layer.children.first?.name == stencil { return layer }
        for child in layer.children {
            if let group = maskGroup(in: child, stencil: stencil) { return group }
        }
        return nil
    }

    @Test(arguments: ["Logic_Options", "Navigation_Grid"])
    func maskedColorFillCoversTheMasksParent(_ name: String) throws {
        let path = try #require(ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"])
        let file = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(name + ".origami")
        let runtime = Runtime(document: try OrigamiImport.load(Data(contentsOf: file)).package.document)
        runtime.tick(dt: 1 / 60)

        let side = name == "Logic_Options" ? 100.0 : 140.0
        let maskSide = name == "Logic_Options" ? 40.0 : 70.0
        let inset = (side - maskSide) / 2
        let group = try #require(maskGroup(in: runtime.resolved, stencil: "Heart"))
        let mask = try #require(group.children.first)
        let fill = try #require(group.children.first { $0.name == "Color Fill" })
        #expect(group.origin == .zero)
        #expect(mask.origin == Point2(x: inset, y: inset))
        #expect(mask.size == Size2(width: maskSide, height: maskSide))
        #expect(fill.origin == .zero)
        #expect(fill.size == Size2(width: side, height: side))
    }

    @Test func fixedMaskAndContentUseTheirParentsCoordinatesAfterReopening() throws {
        let path = try #require(ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"])
        let file = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("Layer_Dial.origami")
        let document = try OrigamiImport.load(Data(contentsOf: file)).package.document
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 1 / 60)
        let group = try #require(maskGroup(in: runtime.resolved, stencil: "Dial"))
        let mask = try #require(group.children.first)
        let dial = try #require(group.children.first { $0.name == "InnerDial" })
        #expect(mask.origin == Point2(x: 62.5, y: 188.5))
        #expect(abs(dial.origin.x - 57.5) < 1e-10)
        #expect(abs(dial.origin.y - 183.5) < 1e-10)
    }

    @Test func absoluteAutoMaskKeepsItsOffsetWithoutMovingTheMaskedShape() throws {
        let path = try #require(ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"])
        let file = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("Component_Shimmer.origami")
        let runtime = Runtime(document: try OrigamiImport.load(Data(contentsOf: file)).package.document)
        runtime.advance(seconds: 0.1)

        let group = try #require(maskGroup(in: runtime.resolved))
        let mask = try #require(group.children.first)
        let heart = try #require(group.children.first { $0.name == "Heart" })
        // Origami positions the shimmer mask and the heart independently in Frame.
        #expect(group.origin == .zero)
        #expect(mask.origin == Point2(x: -40, y: -238.245361328125))
        #expect(heart.origin == Point2(x: 119.96630859375, y: 200.754638671875))
    }
}
