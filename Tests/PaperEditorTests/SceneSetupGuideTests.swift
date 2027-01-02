import AppKit
import Foundation
import PaperEngine
import PaperModel
import Testing
import simd
@testable import PaperEditor

/// A scene group's Setup guide (`SceneSetupGuide`, from DRView3DLayer.mm): X, Y and Z
/// arrows at the group's world origin and turn, 56 points long on screen however near, in
/// flat colors over everything the scene draws, never picked, and the same after a reopen.
@Suite struct SceneSetupGuideTests {
    private static let size = SceneViewTests.size
    /// How far from the guide's middle, in points, a sample lands on an arrow's head.
    private static let reach = Double(SceneSetupGuide.screenLength) * 8.5 / Double(SceneSetupGuide.length)
    private static let red = [255, 38, 38], green = [38, 255, 64], white = [255, 255, 255]

    private static func rig(_ values: [String: Value] = [:]) -> SceneObject {
        var all: [String: Value] = ["setup": .bool(true)]
        all.merge(values) { $1 }
        return SceneObject(id: "rig", name: "Rig", shape: .group, values: all)
    }

    private static func screen(_ scene: SceneUse, _ point: SIMD3<Float>) throws -> SIMD2<Double> {
        let spot = try #require(SceneMath.screenPoint(point, in: scene, size: size))
        return SIMD2(spot.x, spot.y)
    }

    @Test func arrowsKeepTheirLengthOnScreenAndTheGroupsTurn() throws {
        #expect(SceneObject.inputs(for: .group).contains { $0.id == "setup" && $0.defaultValue == .bool(false) })
        #expect(SceneObject.Shape.allCases.filter { shape in SceneObject.inputs(for: shape).contains { $0.id == "setup" } } == [.group])
        let cases: [(distance: Double, orthographic: Bool, points: Double)] = [(3, false, 56), (9, false, 56), (3, true, 28), (9, true, 28)]
        for (distance, orthographic, points) in cases {
            var lengths: [Float] = []
            for scale in [1.0, 5.0] {
                let rig = Self.rig(["x": .number(0.3), "y": .number(-0.2), "z": .number(-1), "rotationY": .number(40), "scale": .number(scale)])
                let scene = SceneUse(objects: [rig], values: [
                    "cameraPitch": .number(0), "cameraYaw": .number(20), "cameraDistance": .number(distance),
                    "cameraOrthographic": .bool(orthographic),
                ])
                let guide = try #require(SceneSetupGuide.guides(in: scene, size: Self.size).first)
                #expect(simd_length(guide.position - SIMD3(0.3, -0.2, -1)) < 1e-5)
                #expect(simd_length(guide.orientation.act(SIMD3(1, 0, 0)) - SIMD3(cos(40 * .pi / 180), 0, -sin(40 * .pi / 180))) < 1e-5)
                // The camera looks level, so the Y arrow's tip is as deep as its foot.
                let tip = guide.position + guide.orientation.act(SIMD3(0, 1, 0)) * guide.scale * SceneSetupGuide.length
                let drawn = simd_length(try Self.screen(scene, tip) - Self.screen(scene, guide.position))
                #expect(abs(drawn - points) < 0.01, "\(distance) \(orthographic ? "orthographic" : "perspective"): \(drawn)")
                lengths.append(guide.scale)
            }
            // The group's own Scale never reaches its guide.
            #expect(lengths[0] == lengths[1])
        }
    }

    /// Only Visible hides a guide, with every group above it, as a disabled Origami layer
    /// has none; a parent scaled to nothing hides what it holds but keeps its child's guide
    /// where SceneKit keeps it.
    @Test func visibilityAloneHidesAGuide() throws {
        let parent = SceneObject(id: "parent", shape: .group, values: ["x": .number(1), "scale": .number(0)])
        let child = SceneObject(id: "child", shape: .group, parentID: "parent", values: ["setup": .bool(true), "x": .number(2)])
        let box = SceneObject(id: "box", shape: .box, values: ["setup": .bool(true)])
        var scene = SceneUse(objects: [parent, child, box])
        let guides = SceneSetupGuide.guides(in: scene, size: Self.size)
        #expect(guides.map(\.id) == ["child"])
        #expect(simd_length(try #require(guides.first).position - SIMD3(1, 0, 0)) < 1e-6)
        scene.objects[0].values["visible"] = .bool(false)
        #expect(SceneSetupGuide.guides(in: scene, size: Self.size).isEmpty)
        scene.objects[0].values["visible"] = nil
        scene.objects[1].values["setup"] = .bool(false)
        #expect(SceneSetupGuide.guides(in: scene, size: Self.size).isEmpty)
    }

    private static func sample(_ bitmap: NSBitmapImageRep?, _ dx: Double, _ dy: Double) -> [Int] {
        let middle = SIMD2(SceneViewTests.origin.x + size.width / 2, SceneViewTests.origin.y + size.height / 2)
        return ShaderViewTests.color(bitmap, Int((middle.x + dx).rounded(.down)), Int((middle.y + dy).rounded(.down)))
    }

    /// The pixels that differ between two pictures of the same size.
    private static func changed(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) throws -> [SIMD2<Double>] {
        let left = try #require(a.bitmapData), right = try #require(b.bitmapData)
        try #require(a.pixelsWide == b.pixelsWide && a.pixelsHigh == b.pixelsHigh && a.bytesPerRow == b.bytesPerRow
            && a.bitsPerPixel == b.bitsPerPixel)
        let bytes = a.bitsPerPixel / 8
        var result: [SIMD2<Double>] = []
        for y in 0..<a.pixelsHigh {
            for x in 0..<a.pixelsWide {
                let offset = y * a.bytesPerRow + x * bytes
                if memcmp(left + offset, right + offset, bytes) != 0 { result.append(SIMD2(Double(x) + 0.5, Double(y) + 0.5)) }
            }
        }
        return result
    }

    /// Drawn over a box that holds it, in the reference's flat colors, 56 points long at two
    /// distances and turned with its group, changing no pixel but its own, never picked, and
    /// the same once saved and reopened.
    @Test func guidesDrawOverTheSceneAndReopen() throws {
        let box = SceneObject(id: "box", shape: .box, values: ["scale": .number(3), "color": .color(SceneViewTests.blue)])
        func document(_ rig: SceneObject, distance: Double = 3) -> PaperModel.Document {
            SceneViewTests.document([box, rig], values: ["rayTracing": .bool(false), "cameraDistance": .number(distance)])
        }
        let shown = document(Self.rig())
        let on = try #require(ViewerSnapshot.bitmap(of: shown))
        let off = try #require(ViewerSnapshot.bitmap(of: document(Self.rig(["setup": .bool(false)]))))
        SceneViewTests.keep(on, "setup-guide")
        #expect(ShaderViewTests.near(Self.sample(on, Self.reach, 0), Self.red), "\(Self.sample(on, Self.reach, 0))")
        #expect(ShaderViewTests.near(Self.sample(on, 0, -Self.reach), Self.green), "\(Self.sample(on, 0, -Self.reach))")
        #expect(ShaderViewTests.near(Self.sample(on, 0, 0), Self.white), "\(Self.sample(on, 0, 0))")
        for (dx, dy, color) in [(Self.reach, 0.0, Self.red), (0, -Self.reach, Self.green), (0, 0, Self.white)] {
            let below = Self.sample(off, dx, dy)
            #expect(!below.isEmpty && !ShaderViewTests.near(below, color), "the box, not a guide: \(below)")
        }
        let middle = SIMD2(SceneViewTests.origin.x + Self.size.width / 2, SceneViewTests.origin.y + Self.size.height / 2)
        let differences = try Self.changed(on, off)
        #expect(!differences.isEmpty)
        #expect(differences.allSatisfy { simd_length($0 - middle) <= Double(SceneSetupGuide.screenLength) + 2 })

        // Nothing picks a guide: the box is hit through it.
        let scene = try #require(shown.screen.children.first?.scene)
        let hit = SceneSpace(scene).pick(Point2(x: Self.size.width / 2 + Self.reach, y: Self.size.height / 2), size: Self.size)
        #expect(hit?.id == "box")

        // Twice as far, the box is smaller and the arrows are not.
        let far = try #require(ViewerSnapshot.bitmap(of: document(Self.rig(), distance: 6)))
        #expect(ShaderViewTests.near(Self.sample(far, Self.reach, 0), Self.red))
        #expect(ShaderViewTests.near(Self.sample(far, 0, -Self.reach), Self.green))
        #expect(!ShaderViewTests.near(Self.sample(far, Self.reach + 8, 0), Self.red))

        // Turned a quarter round Z, X points up and Y left.
        let turned = try #require(ViewerSnapshot.bitmap(of: document(Self.rig(["rotationZ": .number(90)]))))
        #expect(ShaderViewTests.near(Self.sample(turned, 0, -Self.reach), Self.red))
        #expect(ShaderViewTests.near(Self.sample(turned, -Self.reach, 0), Self.green))

        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(shown))
        #expect(reopened.screen.children.first?.scene?.object("rig")?.values["setup"] == .bool(true))
        #expect(try Self.changed(on, try #require(ViewerSnapshot.bitmap(of: reopened))).isEmpty)
    }
}
