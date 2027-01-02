import AppKit
import Foundation
import ModelIO
import PaperEngine
import PaperHost
import PaperModel
import PaperRender
import Testing
import simd
@testable import PaperEditor

/// Model files in scene views: read through Model I/O from the document's assets, fitted
/// to one unit, and never able to stop the app.
@Suite struct SceneModelTests {
    static var cube: Data {
        get throws {
            try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/models/cube.obj"))
        }
    }

    static func document(model: String, values: [String: Value] = [:]) -> PaperModel.Document {
        var all = values
        all["rotationY"] = all["rotationY"] ?? .number(0)
        return SceneViewTests.document([SceneObject(id: "thing", name: "Thing", shape: .model, model: model, values: all)])
    }

    @Test func repeatedModelsResolveOncePerFrameAndRetryMissingFiles() throws {
        try #require(LayerRenderer.drawsScenes)
        let objects = (0..<48).map { SceneObject(id: "Tree\($0)", shape: .model, model: "tree.obj") }
        let runtime = Runtime(document: SceneViewTests.document(objects))
        runtime.tick(dt: 0)
        let renderer = LayerRenderer()
        let cube = try Self.cube
        var lookups = 0
        renderer.modelURL = { name in
            lookups += 1
            return lookups == 1 ? nil : VideoFiles.assetURL(for: name, assets: [name: cube])
        }
        renderer.render(runtime.resolved)
        #expect(lookups == 1)
        #expect(renderer.sceneModels["tree.obj"] === SceneSpace.Model.empty)
        renderer.render(runtime.resolved)
        #expect(lookups == 2)
        let loaded = try #require(renderer.sceneModels["tree.obj"])
        #expect(loaded !== SceneSpace.Model.empty)
    }

    /// How many of the view's pixels are not the white behind it.
    static func drawn(_ picture: NSBitmapImageRep?) -> Int {
        var count = 0
        for x in stride(from: 21, to: 119, by: 2) {
            for y in stride(from: 31, to: 149, by: 2) where !ShaderViewTests.near(ShaderViewTests.color(picture, x, y), [255, 255, 255]) { count += 1 }
        }
        return count
    }

    @Test func aModelFromTheAssetsIsDrawnFittedToOneUnit() throws {
        try #require(LayerRenderer.drawsScenes)
        let document = Self.document(model: "cube.obj", values: ["color": .color(SceneViewTests.red)])
        let picture = ViewerSnapshot.bitmap(of: document, assets: ["cube.obj": try Self.cube])
        SceneViewTests.keep(picture, "model-obj")
        // The file's cube is four units across and a hundred away: it shows as one unit, in the middle.
        #expect(SceneViewTests.isMostly(0, try SceneViewTests.color(picture, at: SIMD3(0, 0, 0.5), in: document)))
        #expect(SceneViewTests.isMostly(0, try SceneViewTests.color(picture, at: SIMD3(0.42, 0.42, 0.5), in: document)))
        #expect(ShaderViewTests.near(try SceneViewTests.color(picture, at: SIMD3(0.62, 0, 0.5), in: document), [255, 255, 255]))
        // It had no normals of its own: its front is lit, not black.
        #expect(try SceneViewTests.color(picture, at: SIMD3(0, 0, 0.5), in: document)[0] > 120)
    }

    /// One read of a file draws both ways: fitted into one unit for an ordinary model, and
    /// at the file's own size and origin for one that keeps its units, whichever file it is
    /// switched to.
    @Test func aModelThatKeepsFileUnitsShowsEachFileAtItsOwnSizeAndOrigin() throws {
        try #require(LayerRenderer.drawsScenes)
        // The cube fixture halved toward its lowest corner: 98–100, 48–50, -1–1.
        let cubeText = String(decoding: try Self.cube, as: UTF8.self)
        let half = cubeText.split(separator: "\n").map { line -> String in
            let parts = line.split(separator: " ")
            guard parts.first == "v", parts.count == 4, let x = Double(parts[1]), let y = Double(parts[2]), let z = Double(parts[3])
            else { return String(line) }
            return "v \(98 + (x - 98) / 2) \(48 + (y - 48) / 2) \(z / 2)"
        }.joined(separator: "\n")
        let assets = ["cube.obj": try Self.cube, "half.obj": Data(half.utf8)]
        let red: [String: Value] = ["color": .color(SceneViewTests.red), "rotationY": .number(0)]
        let fitted = SceneObject(id: "fitted", shape: .model, model: "cube.obj", values: red.merging(["x": .number(-0.75)]) { $1 })
        // A quarter of the file's units: the cube's center (100, 50, 0) lands on (0.75, 0, 0).
        func own(_ file: String) -> SceneObject {
            SceneObject(id: "own", shape: .model, model: file, values: red.merging([
                "x": .number(-24.25), "y": .number(-12.5), "scale": .number(0.25),
            ]) { $1 }, fileUnits: true)
        }
        func picture(_ file: String) throws -> (NSBitmapImageRep?, PaperModel.Document) {
            let document = SceneViewTests.document([fitted, own(file)], values: ["cameraDistance": .number(6)])
            let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
            #expect(reopened.screen.children.first?.scene?.object("own")?.keepsFileUnits == true)
            return (ViewerSnapshot.bitmap(of: reopened, assets: assets), reopened)
        }
        func color(_ point: SIMD3<Float>, _ shot: (NSBitmapImageRep?, PaperModel.Document)) throws -> [Int] {
            try SceneViewTests.color(shot.0, at: point, in: shot.1)
        }
        let cube = try picture("cube.obj")
        SceneViewTests.keep(cube.0, "model-file-units")
        // The ordinary one is still fitted: one unit round (-0.75, 0, 0).
        #expect(SceneViewTests.isMostly(0, try color(SIMD3(-0.75, 0, 0.5), cube)))
        // The other is the file's four units, quartered: one unit round (0.75, 0, 0).
        #expect(SceneViewTests.isMostly(0, try color(SIMD3(0.75, 0, 0.5), cube)))
        #expect(SceneViewTests.isMostly(0, try color(SIMD3(1.15, 0.4, 0.5), cube)))
        #expect(ShaderViewTests.near(try color(SIMD3(0, 0, 0.5), cube), SceneViewTests.white))
        #expect(ShaderViewTests.near(try color(SIMD3(1.5, 0, 0.5), cube), SceneViewTests.white))

        // Another file, half as large and off center, stands where its own units put it.
        let other = try picture("half.obj")
        #expect(SceneViewTests.isMostly(0, try color(SIMD3(0.5, -0.25, 0.25), other)))
        #expect(ShaderViewTests.near(try color(SIMD3(1, 0.3, 0.25), other), SceneViewTests.white))
        #expect(SceneViewTests.isMostly(0, try color(SIMD3(-0.75, 0, 0.5), other)))
    }

    @Test func framingUsesTheImportedFilesCenterWithoutMovingNativeModels() throws {
        let model = SceneObject(id: "cube", shape: .model, model: "cube.obj", values: ["rotationY": .number(0)], fileUnits: true)
        let document = SceneViewTests.document([model])
        let layer = try #require(document.screen.children.first)
        var scene = try #require(layer.scene)
        let store = DocumentStore(package: DocumentPackage(document: document, assets: ["cube.obj": try Self.cube]))
        let tools = AssistantToolbox(store: store)
        try tools.frameScene(&scene, target: "cube", layer: layer)
        #expect(scene.number("cameraTargetX") == 100 && scene.number("cameraTargetY") == 50)
        let distance = scene.number("cameraDistance")
        scene.objects[0].fileUnits = nil
        try tools.frameScene(&scene, target: "cube", layer: layer)
        #expect(scene.number("cameraTargetX") == 0 && scene.number("cameraTargetY") == 0)
        #expect(distance > 3 * scene.number("cameraDistance"))
    }

    @Test func aUSDFileKeepsTheColorItsMaterialGives() throws {
        try #require(LayerRenderer.drawsScenes)
        let kind = ["usdz", "usdc", "usda"].first { MDLAsset.canExportFileExtension($0) }
        let type = try #require(kind, "Model I/O writes no USD here")
        let mesh = MDLMesh(sphereWithExtent: SIMD3(2, 2, 2), segments: SIMD2(24, 24), inwardNormals: false, geometryType: .triangles, allocator: nil)
        let material = MDLMaterial(name: "green", scatteringFunction: MDLPhysicallyPlausibleScatteringFunction())
        material.setProperty(MDLMaterialProperty(name: "baseColor", semantic: .baseColor, float3: SIMD3(0, 1, 0)))
        for case let submesh as MDLSubmesh in mesh.submeshes ?? [] { submesh.material = material }
        let asset = MDLAsset()
        asset.add(mesh)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tango-scene-test-\(UUID().uuidString).\(type)")
        defer { try? FileManager.default.removeItem(at: url) }
        try asset.export(to: url)
        let name = "ball.\(type)"
        let document = Self.document(model: name)
        let picture = ViewerSnapshot.bitmap(of: document, assets: [name: try Data(contentsOf: url)])
        SceneViewTests.keep(picture, "model-usd")
        #expect(Self.drawn(picture) > 300)
        // Nothing is set on the object, so the file's own green shows; set, the object's wins.
        #expect(SceneViewTests.isMostly(1, try SceneViewTests.color(picture, at: SIMD3(0, 0, 0.5), in: document)))
        let painted = Self.document(model: name, values: ["color": .color(SceneViewTests.blue)])
        let again = ViewerSnapshot.bitmap(of: painted, assets: [name: try Data(contentsOf: url)])
        #expect(SceneViewTests.isMostly(2, try SceneViewTests.color(again, at: SIMD3(0, 0, 0.5), in: painted)))
    }

    @Test func aFileThatIsNotAModelDrawsNothingAndStopsNothing() throws {
        try #require(LayerRenderer.drawsScenes)
        let whole = try Self.cube
        let files: [String: Data] = [
            "cut.obj": whole.prefix(whole.count / 3), "empty.obj": Data(), "words.obj": Data("f 1 2 3\nf 9 9 9\nv nan inf 1e400\n".utf8),
            "noise.usdz": Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 131) }), "picture.png": Data([0x89, 0x50, 0x4E, 0x47]),
            "faces.obj": Data("v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\nf 1 2 400000000\nf -9 0 2\n".utf8),
        ]
        for name in files.keys.sorted() + ["missing.usdz"] {
            let picture = ViewerSnapshot.bitmap(of: Self.document(model: name), assets: files)
            #expect(picture != nil, "\(name)")
        }
        // What cannot be drawn says why.
        let renderer = LayerRenderer()
        renderer.modelURL = { VideoFiles.assetURL(for: $0, assets: files) }
        #expect(renderer.modelProblem("missing.usdz")?.contains("no file") == true)
        #expect(renderer.modelProblem("picture.png") != nil)
        #expect(renderer.modelProblem("empty.obj") != nil)
        renderer.modelURL = { VideoFiles.assetURL(for: $0, assets: ["cube.obj": whole]) }
        #expect(renderer.modelProblem("cube.obj") == nil)
    }

    @Test(.enabled("this GPU traces no rays") { await LayerRenderer.tracesRays }) func aModelIsFoundByRaysLikeAShape() throws {
        let floor = SceneObject(id: "floor", shape: .plane, values: ["scale": .number(3), "y": .number(-0.5), "color": .color(.white), "roughness": .number(1)])
        let cube = SceneObject(id: "cube", shape: .model, model: "cube.obj", values: ["scale": .number(0.5), "x": .number(0.6), "color": .color(SceneViewTests.red)])
        let document = SceneViewTests.document([floor, cube], values: [
            "cameraPitch": .number(60), "lightPitch": .number(89), "exposure": .number(0.5),
        ])
        let picture = ViewerSnapshot.bitmap(of: document, assets: ["cube.obj": try Self.cube])
        SceneViewTests.keep(picture, "model-shadow")
        // Just in front of the cube, where it stands on nothing: its shadow on the floor.
        let shaded = try SceneViewTests.color(picture, at: SIMD3(0.6, -0.5, 0.2), in: document)
        let open = try SceneViewTests.color(picture, at: SIMD3(-0.6, -0.5, 0.2), in: document)
        #expect(shaded[0] + 20 < open[0], "\(shaded) against \(open)")
    }

    @Test func aModelsPictureIsTheRightWayUpOnIt() throws {
        try #require(LayerRenderer.drawsScenes)
        // A card facing the camera whose picture is red above (blue in its top left corner) and green below.
        let data = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/models/label.usdz"))
        let document = Self.document(model: "label.usdz")
        let picture = ViewerSnapshot.bitmap(of: document, assets: ["label.usdz": data])
        SceneViewTests.keep(picture, "model-picture")
        #expect(SceneViewTests.isMostly(0, try SceneViewTests.color(picture, at: SIMD3(0.25, 0.3, 0), in: document)))
        #expect(SceneViewTests.isMostly(2, try SceneViewTests.color(picture, at: SIMD3(-0.4, 0.3, 0), in: document)))
        #expect(SceneViewTests.isMostly(1, try SceneViewTests.color(picture, at: SIMD3(0, -0.3, 0), in: document)))

        // A color set on the object replaces the picture, rather than tinting it.
        let painted = Self.document(model: "label.usdz", values: ["color": .color(SceneViewTests.blue)])
        let again = ViewerSnapshot.bitmap(of: painted, assets: ["label.usdz": data])
        #expect(SceneViewTests.isMostly(2, try SceneViewTests.color(again, at: SIMD3(0.25, 0.3, 0), in: painted)))
        #expect(SceneViewTests.isMostly(2, try SceneViewTests.color(again, at: SIMD3(0, -0.3, 0), in: painted)))
    }

    @Test func aPolyHavenModelDrawsFromTheDocumentsCopyWithNothingFetched() throws {
        try #require(LayerRenderer.drawsScenes)
        let data = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/models/label.usdz"))
        // The Model input names it, as a Poly Haven Model patch's cable would; no file is chosen.
        let document = SceneViewTests.document([SceneObject(id: "thing", name: "Thing", shape: .model, values: [
            "rotationY": .number(0), "model": .text("polyhaven:label@1k"),
        ])])
        let picture = ViewerSnapshot.bitmap(of: document, assets: ["web.polyhaven.label.1k.usdz": data])
        #expect(SceneViewTests.isMostly(0, try SceneViewTests.color(picture, at: SIMD3(0.25, 0.3, 0), in: document)))
        #expect(SceneViewTests.isMostly(1, try SceneViewTests.color(picture, at: SIMD3(0, -0.3, 0), in: document)))
    }

    @Test func aMeshCutIntoPartsIsNotCopiedWholeIntoEach() throws {
        try #require(LayerRenderer.drawsScenes)
        // Two hundred separate triangles, each its own group: every part should hold three points.
        var text = ""
        for index in 0..<200 {
            let x = Double(index % 20), y = Double(index / 20)
            text += "v \(x) \(y) 0\nv \(x + 0.8) \(y) 0\nv \(x) \(y + 0.8) 0\ng part\(index)\nusemtl m\(index)\nf \(index * 3 + 1) \(index * 3 + 2) \(index * 3 + 3)\n"
        }
        let document = Self.document(model: "parts.obj", values: ["color": .color(SceneViewTests.red)])
        let picture = ViewerSnapshot.bitmap(of: document, assets: ["parts.obj": Data(text.utf8)])
        #expect(Self.drawn(picture) > 100)
    }

    @Test func anEmittersCopyOfAModelIsFittedAndStandsWhereItsBoxIs() throws {
        try #require(ShaderCompiler.shared != nil)
        // One copy of a cube whose file is four units across and far from the origin: it is
        // the size asked for, in the middle of the emitter, not thrown off by the file.
        let one = SceneObject(id: "bits", name: "Bits", shape: .particles, model: "cube.obj", values: [
            "count": .number(1), "spreadX": .number(0), "spreadY": .number(0.0001), "spreadZ": .number(0),
            "size": .number(0.4), "sizeRange": .number(0), "color": .color(SceneViewTests.red),
        ])
        let document = SceneViewTests.document([one], values: ["rayTracing": .bool(false)])
        let picture = ViewerSnapshot.bitmap(of: document, assets: ["cube.obj": try Self.cube])
        #expect(SceneViewTests.isMostly(0, try SceneViewTests.color(picture, at: SIMD3(0, 0, 0.2), in: document)))
        #expect(ShaderViewTests.near(try SceneViewTests.color(picture, at: SIMD3(0.4, 0, 0), in: document), SceneViewTests.white))
    }
}
