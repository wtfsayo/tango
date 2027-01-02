import Foundation
import Testing
@testable import PaperModel
@testable import PaperEngine

/// An imported Scroll whose Content Layer is cabled: each frame it scrolls the layer the cable
/// names, follows touches on that layer only, and measures that layer and its parent, as
/// Origami's Scroll reads the layer path its Content Layer holds (ScrollPatch.cpp:
/// `layerPatchIndexPathFromLoop`, `filter_touches`, `layerInfo.size` and the parent's size).
@Suite struct OrigamiCabledScrollTests {
    let frame = 1.0 / 60.0

    struct Scene {
        var runtime: Runtime
        var document: Document
        var scroll: NodeID
        var name: NodeID
        var a: LayerID
        var b: LayerID
    }

    /// Two clipping viewports side by side, 200 × 300 each: A holds content 1000 tall (it
    /// scrolls 700), B content 600 tall (it scrolls 300). A text Value names the content the
    /// Scroll's Content Layer follows; the Scroll is attached to nothing. Saved and reopened.
    func make(naming target: (LayerID, LayerID) -> String) throws -> Scene {
        func box(_ name: String, x: Double = 0, width: Double = 200, height: Double) -> Layer {
            Layer(name: name, kind: .view, properties: [
                .position: .point(Point2(x: x, y: 0)), .size: .size(Size2(width: width, height: height)),
            ])
        }
        let contentA = box("A", height: 1000), contentB = box("B", height: 600)
        var viewportA = box("Viewport A", height: 300), viewportB = box("Viewport B", x: 200, height: 300)
        viewportA.set(.clips, .bool(true))
        viewportB.set(.clips, .bool(true))
        viewportA.children = [contentA]
        viewportB.children = [contentB]
        let screen = Layer(kind: .screen, properties: [.size: .size(Size2(width: 400, height: 400))],
                           children: [viewportA, viewportB])
        let name = PatchNode(kind: "value", position: .zero,
                             inputs: ["value": .text(target(contentA.id, contentB.id))], valueType: .text)
        let scroll = PatchNode(kind: "scroll", position: .zero, inputs: [
            "axis": .text("Vertical"), "modeX": .number(0), "modeY": .number(1),
        ])
        var document = Document(screen: screen, graph: Graph(nodes: [name, scroll]))
        document.graph.connect(from: PortRef(node: name.id, port: "value"), to: PortRef(node: scroll.id, port: OrigamiLayerTarget.port))
        let reopened = try PaperModel.Document.decode(from: document.encoded())
        #expect(reopened.graph.connection(into: PortRef(node: scroll.id, port: OrigamiLayerTarget.port))?.from
            == PortRef(node: name.id, port: "value"))
        #expect(reopened.graph.node(scroll.id)?.layerID == nil)
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        return Scene(runtime: runtime, document: reopened, scroll: scroll.id, name: name.id, a: contentA.id, b: contentB.id)
    }

    func y(_ scene: Scene) -> Double {
        scene.runtime.outputValue(PortRef(node: scene.scroll, port: "offsetY"))?.numberValue ?? .nan
    }

    func dragging(_ scene: Scene) -> Bool {
        scene.runtime.outputValue(PortRef(node: scene.scroll, port: "dragging"))?.boolValue ?? false
    }

    /// Names another layer, as an edit to the Value in the editor does.
    func name(_ scene: inout Scene, _ text: String) {
        scene.document.graph.update(scene.name) { $0.inputs["value"] = .text(text) }
        scene.runtime.update(document: scene.document)
        scene.runtime.tick(dt: frame)
    }

    /// A finger down at `x` near the far end of the viewports from where it is going, that
    /// moves `step` a frame, `frames` times, and lifts unless told not to; after lifting,
    /// motion settles.
    func fling(_ scene: Scene, x: Double, step: Double = -30, frames: Int = 8, lift: Bool = true, settle: Bool = true) {
        var point = Point2(x: x, y: step < 0 ? 290 : 20)
        scene.runtime.send(.touchDown(point))
        scene.runtime.tick(dt: frame)
        for _ in 0..<frames {
            point.y += step
            scene.runtime.send(.touchMoved(point))
            scene.runtime.tick(dt: frame)
        }
        guard lift else { return }
        scene.runtime.send(.touchUp(point))
        scene.runtime.tick(dt: frame)
        if settle { scene.runtime.advance(seconds: 4) }
    }

    @Test func switchingTheContentLayerMovesTouchesAndGeometryToTheLayerItNames() throws {
        var scene = try make { a, _ in a.uuidString }
        #expect(scene.runtime.cabledLayers(of: scene.scroll) == [scene.a])

        // A hard flick on A comes to rest at A's own end: 1000 of content in a 300 viewport.
        fling(scene, x: 100)
        #expect(abs(y(scene) + 700) <= 0.5)
        // B is not what the Scroll follows.
        fling(scene, x: 300)
        #expect(abs(y(scene) + 700) <= 0.5)

        // Naming B hands it the touches and B's geometry. The offset stays where it was.
        name(&scene, scene.b.uuidString)
        #expect(scene.runtime.cabledLayers(of: scene.scroll) == [scene.b])
        #expect(abs(y(scene) + 700) <= 0.5)
        fling(scene, x: 100)
        #expect(abs(y(scene) + 700) <= 0.5)
        // Past B's end, a short drag on B springs back to B's end: 600 in a 300 viewport.
        fling(scene, x: 300, step: -10, frames: 4)
        #expect(abs(y(scene) + 300) <= 0.5)
        #expect(!dragging(scene))

        // And back to A: A's touches scroll again, within A's bounds.
        name(&scene, scene.a.uuidString)
        fling(scene, x: 100, step: 30)
        #expect(y(scene) <= 0 && y(scene) >= -700)
        #expect(y(scene) > -300)
        scene.runtime.advance(seconds: 0.5)
        #expect(!scene.runtime.needsAnotherFrame)
    }

    @Test func switchingMidDragOrMidCoastLetsGoOfTheFingerAndTheMotion() throws {
        var scene = try make { a, _ in a.uuidString }

        // A finger still down on A when the Scroll moves to B stops dragging there.
        fling(scene, x: 100, step: -20, frames: 5, lift: false)
        #expect(dragging(scene))
        #expect(y(scene) < -20)
        name(&scene, scene.b.uuidString)
        #expect(!dragging(scene))
        let held = y(scene)
        var point = Point2(x: 100, y: 190)
        for _ in 0..<3 {
            point.y -= 20
            scene.runtime.send(.touchMoved(point))
            scene.runtime.tick(dt: frame)
        }
        #expect(y(scene) == held)
        scene.runtime.send(.touchUp(point))
        scene.runtime.tick(dt: frame)
        scene.runtime.advance(seconds: 2)
        #expect(y(scene) == held)
        #expect(!dragging(scene))
        #expect(!scene.runtime.needsAnotherFrame)

        // A flick on A still coasting when the Scroll moves to B stops where it is.
        name(&scene, scene.a.uuidString)
        fling(scene, x: 100, step: 30, frames: 4, settle: false)
        scene.runtime.tick(dt: frame)
        #expect(scene.runtime.needsAnotherFrame)
        name(&scene, scene.b.uuidString)
        let coasted = y(scene)
        scene.runtime.advance(seconds: 2)
        #expect(y(scene) == coasted)
        #expect(!scene.runtime.needsAnotherFrame)
    }

    @Test(arguments: ["missing", "", UUID().uuidString])
    func aContentLayerThatNamesNoViewScrollsNothingAndKeepsItsOffset(invalid: String) throws {
        var scene = try make { a, _ in a.uuidString }
        fling(scene, x: 100, step: -20, frames: 4)
        let rest = y(scene)
        #expect(rest < -20)

        // Coasting into an invalid name stops; the outputs hold, and no touch moves them.
        fling(scene, x: 100, step: -30, frames: 4, settle: false)
        scene.runtime.tick(dt: frame)
        name(&scene, invalid)
        #expect(scene.runtime.cabledLayers(of: scene.scroll) == [nil])
        let held = y(scene)
        #expect(held < rest)
        fling(scene, x: 100)
        fling(scene, x: 300)
        #expect(y(scene) == held)
        #expect(!dragging(scene))
        scene.runtime.advance(seconds: 0.5)
        #expect(!scene.runtime.needsAnotherFrame)

        // Named again, A scrolls from where the offset was held, at rest until touched.
        name(&scene, scene.a.uuidString)
        #expect(y(scene) == held)
        fling(scene, x: 100, step: 20, frames: 4, lift: false)
        #expect(dragging(scene))
        #expect(y(scene) > held)
    }
}
