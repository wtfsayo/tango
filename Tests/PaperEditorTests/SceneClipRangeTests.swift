import AppKit
import Foundation
import PaperEngine
import PaperModel
import PaperRender
import Testing
import simd
@testable import PaperEditor

/// Camera Near and Camera Far: both zero keep Tango's own 0.05 to 2,000; either set, they are
/// a SceneKit camera's explicit zNear and zFar (DRView3DLayer `_applyCameraProjectionSettings`),
/// and the render, picking and Project to Screen's In Frame all end at the same distances.
@Suite struct SceneClipRangeTests {
    private static let centre = Point2(x: 50, y: 60)

    /// A ball of radius 0.5 at the origin, seen level from 3 units away: its front is 2.5
    /// units from the eye and its back 3.5.
    private static func document(_ values: [String: Value] = [:]) -> PaperModel.Document {
        SceneViewTests.document([SceneViewTests.ball("Ball", SceneViewTests.red)], values: values)
    }

    private static func scene(_ values: [String: Value]) throws -> SceneUse {
        try #require(document(values).screen.children.first?.scene)
    }

    @Test func nativeDefaultKeepsTangosOwnRange() throws {
        let scene = try Self.scene([:])
        #expect(scene.value("cameraNear") == .number(0) && scene.value("cameraFar") == .number(0))
        let range = SceneMath.clipRange(of: scene)
        #expect(range.near == 0.05 && range.far == 2000)
        let near: Float = 0.05, far: Float = 2000
        let projection = SceneMath.projection(of: scene, aspect: 1)
        #expect(projection[2].z == far / (near - far) && projection[3].z == near * far / (near - far))
        #expect(SceneUse.input("cameraNear")?.defaultValue == .number(0) && SceneUse.input("cameraFar")?.defaultValue == .number(0))
    }

    /// [Near, Far, the near and far SceneKit would use]: 0 on both is automatic, otherwise a
    /// Near that isn't positive is 1, a Far that isn't positive is 100, and a Far not past
    /// Near is Near + 1. Not finite reads as 0; the extremes are kept invertible.
    nonisolated private static let ranges: [[Double]] = [
        [0.0, 0, 0.05, 2000], [0, 50, 1, 50], [-3, 0, 1, 100], [0, -7, 1, 100], [10, 5, 10, 11], [10, 10, 10, 11],
        [150, 0, 150, 151], [2, 30, 2, 30], [.infinity, 0, 0.05, 2000], [.nan, 30, 1, 30], [-.infinity, .nan, 0.05, 2000],
        [1e-12, 0, 1e-6, 100], [5e9, 0, 1e6, 1e6 + 1], [2, 1e12, 2, 1e6 + 1],
        [2, 2.000000001, 2, 3],
    ]

    @Test(arguments: Self.ranges)
    func rangeFollowsSceneKitsRule(_ c: [Double]) throws {
        let scene = SceneUse(values: ["cameraNear": .number(c[0]), "cameraFar": .number(c[1])])
        let range = SceneMath.clipRange(of: scene)
        #expect(range.near == Float(c[2]) && range.far == Float(c[3]), "\(c)")
        for orthographic in [false, true] {
            var lens = scene
            lens.values["cameraOrthographic"] = .bool(orthographic)
            let projection = SceneMath.projection(of: lens, aspect: 1.5)
            let inverse = projection.inverse
            #expect((0..<4).allSatisfy { column in (0..<4).allSatisfy { inverse[column][$0].isFinite } }, "\(c)")
            guard range.far < 1e5 else { continue }
            // The near distance lands on depth 0 and the far one on depth 1.
            func depth(_ distance: Float) -> Float {
                let clip = projection * SIMD4(0, 0, -distance, 1)
                return clip.z / clip.w
            }
            #expect(abs(depth(range.near)) < 1e-4 && abs(depth(range.far) - 1) < 1e-4, "\(c) \(orthographic)")
        }
    }

    /// What the render draws: the ball between Near and Far, nothing once it is nearer than
    /// Near or farther than Far.
    @Test func renderShowsOnlyWhatLiesInRange() throws {
        func centre(_ values: [String: Value]) throws -> [Int] {
            let document = Self.document(values)
            let bitmap = try #require(ViewerSnapshot.bitmap(of: document))
            return try SceneViewTests.color(bitmap, at: .zero, in: document)
        }
        #expect(SceneViewTests.isMostly(0, try centre([:])))
        #expect(SceneViewTests.isMostly(0, try centre(["cameraNear": .number(2), "cameraFar": .number(4)])))
        #expect(!SceneViewTests.isMostly(0, try centre(["cameraNear": .number(4)])))
        #expect(!SceneViewTests.isMostly(0, try centre(["cameraFar": .number(2)])))
        #expect(!SceneViewTests.isMostly(0, try centre(["cameraNear": .number(4), "cameraOrthographic": .bool(true)])))
        #expect(SceneViewTests.isMostly(0, try centre(["cameraNear": .number(2), "cameraOrthographic": .bool(true)])))
    }

    /// Picking reaches exactly as far as the render shows, in perspective and orthographic,
    /// through the middle and off to one side, where the ray is longer than the depth.
    @Test(arguments: [false, true])
    func pickingEndsWhereTheRenderDoes(orthographic: Bool) throws {
        func hit(_ values: [String: Value], at point: Point2 = Self.centre) throws -> Float? {
            var all = values
            all["cameraOrthographic"] = .bool(orthographic)
            return SceneSpace(try Self.scene(all)).pick(point, size: SceneViewTests.size)?.distance
        }
        let native = try #require(try hit([:]))
        #expect(abs(native - 2.5) < 1e-3)
        let inRange = try #require(try hit(["cameraNear": .number(2), "cameraFar": .number(3)]))
        #expect(abs(inRange - 2.5) < 1e-3)
        #expect(try hit(["cameraNear": .number(3.6)]) == nil)
        #expect(try hit(["cameraFar": .number(2.4)]) == nil)
        #expect(try hit(["cameraNear": .number(-1), "cameraFar": .number(2.4)]) == nil)
        // Off centre the surface is farther along the ray than its depth: a Far just past
        // that depth still reaches it, one just short of it doesn't.
        let scene = try Self.scene(["cameraOrthographic": .bool(orthographic)])
        let side = try #require(SceneMath.screenPoint(SIMD3(0.3, 0, 0.3), in: scene, size: SceneViewTests.size))
        let seen = try #require(SceneSpace(scene).pick(side, size: SceneViewTests.size))
        let depth = -(SceneMath.view(of: scene) * SIMD4(seen.position, 1)).z
        #expect(try hit(["cameraFar": .number(Double(depth) + 0.01)], at: side) != nil)
        #expect(try hit(["cameraFar": .number(Double(depth) - 0.01)], at: side) == nil)
    }

    /// Project to Screen's In Frame follows the range while the point keeps its place on
    /// the screen; the editor's value is saved and read back.
    @Test func inFrameFollowsEditedRangeAndReopens() throws {
        let store = DocumentStore(package: DocumentPackage(document: Self.document()))
        let layer = store.document.screen.children[0].id
        let project = try #require(store.addScenePatch("project3D", targeting: "Ball", in: layer))
        func frame(_ document: PaperModel.Document) throws -> (inside: Value?, x: Double?) {
            let runtime = Runtime(document: document)
            #expect(runtime.settle(within: 0.2))
            return (runtime.outputValue(.init(node: project, port: "inside")),
                    runtime.outputValue(.init(node: project, port: "x"))?.numberValue)
        }
        #expect(try frame(store.document).inside == .bool(true))
        store.setSceneInput(.init(input: "cameraNear"), of: layer, to: .number(3.5))
        let near = try frame(store.document)
        #expect(near.inside == .bool(false) && near.x.map { abs($0 - 50) < 1e-3 } == true)
        store.setSceneInput(.init(input: "cameraNear"), of: layer, to: .number(2))
        store.setSceneInput(.init(input: "cameraFar"), of: layer, to: .number(2.9))
        #expect(try frame(store.document).inside == .bool(false))
        let reopened = try DocumentPackage(archive: store.package.archived())
        let scene = try #require(reopened.document.screen.children.first?.scene)
        #expect(scene.value("cameraNear") == .number(2) && scene.value("cameraFar") == .number(2.9))
        #expect(try frame(reopened.document).inside == .bool(false))
        // The ball's middle, 3 units off, is past Far; its front, 2.5 off, is still hit.
        let front = try #require(SceneSpace(scene).pick(Self.centre, size: SceneViewTests.size))
        #expect(abs(front.distance - 2.5) < 1e-3)
    }
}
