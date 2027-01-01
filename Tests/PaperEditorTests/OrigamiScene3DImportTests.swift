import Foundation
import Testing
import simd
import PaperModel
import PaperEngine
import PaperHost
@testable import PaperEditor

/// Origami's 3D Scene, 3D Model and 3D Group (view_3d_layer.cpp) imported as a Tango scene
/// view whose objects land where Origami's SceneKit renderer (DRView3DLayer.mm) puts them.
@Suite struct OrigamiScene3DImportTests {
    private typealias Port = OrigamiGraph.SourcePort
    private typealias Builder = OrigamiFixture.Builder
    private static let scene: UInt64 = 1, group: UInt64 = 2, model: UInt64 = 3, holder: UInt64 = 4, text: UInt64 = 6

    private static var cube: Data {
        get throws {
            try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/models/cube.obj"))
        }
    }

    /// The cube fixture's bounds: four units across, centered at (100, 50, 0).
    private static let cubeFit = SceneMesh.fitting(low: SIMD3(98, 48, -2), high: SIMD3(102, 52, 2))

    // MARK: Fixture

    private indirect enum Tree { case node(UInt64, [Tree]) }

    private static func hierarchy(_ b: inout Builder, _ tree: Tree) -> Int {
        guard case let .node(id, children) = tree else { return 0 }
        let table = b.table(3, children.isEmpty ? [0] : [0, 1])
        b.number(b.slot(table, 0), id, 8)
        if !children.isEmpty {
            let vector = b.vector(children.count)
            b.link(b.slot(table, 1), vector)
            for (index, child) in children.enumerated() {
                let entry = hierarchy(&b, child)
                b.link(vector + 4 * (index + 1), entry)
            }
        }
        return table
    }

    /// A VEC3 ValueF: type 2, its FloatVec3F inline in field 3.
    private static func vector(_ b: inout Builder, _ v: SIMD3<Double>) -> Int {
        let table = b.table(9, [0, 3])
        b.number(b.slot(table, 0), 2, 1)
        for (index, component) in [v.x, v.y, v.z].enumerated() {
            b.number(b.slot(table, 3) + index * 8, component.bitPattern, 8)
        }
        return table
    }

    /// A MODEL_3D ValueF: type 29, the resource ID in intVal (field 7).
    private static func modelValue(_ b: inout Builder, _ id: UInt64) -> Int {
        let table = b.table(9, [0, 7])
        b.number(b.slot(table, 0), 29, 1)
        b.number(b.slot(table, 7), id, 8)
        return table
    }

    private static func vectorPort(_ b: inout Builder, _ id: UInt64, _ name: String, tag: UInt64, _ v: SIMD3<Double>) -> Port {
        Port(id: id, name: name, defaultTable: vector(&b, v), type: 2, tag: tag)
    }

    private static func sceneLayer(_ graph: inout OrigamiGraph, size: Size2 = Size2(width: 300, height: 200)) {
        var layer = Layer(name: "Scene", kind: .view)
        layer.set(.size, .size(size))
        graph.layers[scene] = layer
        graph.nodes[scene] = .view(of: layer.id, position: Point2(x: 800, y: 0))
    }

    private static func scenePatch(_ b: inout Builder, position: SIMD3<Double>, rotation: SIMD3<Double>,
                                   fieldOfView: Double = 60) -> OrigamiGraph.SourcePatch {
        .init(builtin: 14000, prototype: "builtin.layer.view3d", name: "Scene", inputs: [
            Port(id: 10, name: "Enable", defaultValue: .bool(true), type: 5, tag: 1),
            Port(id: 11, name: "Projection", defaultValue: .number(0), type: 6, subtype: 2, tag: 14212),
            vectorPort(&b, 12, "Position", tag: 14213, position),
            vectorPort(&b, 13, "Rotation", tag: 14214, rotation),
            Port(id: 14, name: "Field of View", defaultValue: .number(fieldOfView), type: 0, tag: 14209),
        ], outputs: [])
    }

    private static func modelPatch(_ b: inout Builder, position: SIMD3<Double>, rotation: SIMD3<Double>) -> OrigamiGraph.SourcePatch {
        .init(builtin: 14001, prototype: "builtin.layer.model3d", name: "Cube", inputs: [
            Port(id: 30, name: "Enable", defaultValue: .bool(true), type: 5, tag: 1),
            Port(id: 31, name: "Model", defaultTable: modelValue(&b, 5), type: 29, tag: 15086),
            vectorPort(&b, 32, "Position", tag: 2, position),
            vectorPort(&b, 33, "Rotation", tag: 4, rotation),
            vectorPort(&b, 34, "Scale", tag: 13, SIMD3(3, -10_000, -10_000)),
            Port(id: 35, name: "Opacity", defaultValue: .number(1), type: 0, subtype: 6, tag: 7),
            vectorPort(&b, 36, "Offset", tag: 14254, SIMD3(1, 2, 3)),
            vectorPort(&b, 37, "Orientation", tag: 14255, .zero),
            Port(id: 38, name: "Scale Factor", defaultValue: .number(2), type: 0, tag: 14256),
            Port(id: 39, name: "Up Axis", defaultValue: .number(4), type: 6, subtype: 2, tag: 14257),
        ], outputs: [])
    }

    // MARK: Origami's own transforms, from DRView3DLayer.mm

    private static func origamiTurn(_ r: SIMD3<Float>) -> simd_quatf {
        let k = Float.pi / 180
        return simd_quatf(angle: -r.x * k, axis: [1, 0, 0]) * simd_quatf(angle: r.y * k, axis: [0, 1, 0])
            * simd_quatf(angle: -r.z * k, axis: [0, 0, 1])
    }

    private static func move(_ v: SIMD3<Float>) -> simd_float4x4 {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4(v, 1)
        return m
    }

    private static func origamiNode(_ p: SIMD3<Float>, _ r: SIMD3<Float>, _ s: SIMD3<Float>) -> simd_float4x4 {
        move(SIMD3(p.x, -p.y, p.z)) * simd_float4x4(origamiTurn(r)) * simd_float4x4(diagonal: SIMD4(s, 1))
    }

    /// The cube model's contents node: Up Axis +Z, Offset (1, 2, 3), Scale Factor 2.
    private static let cubeContents: simd_float4x4 = simd_float4x4(simd_quatf(angle: .pi / 2, axis: [-1, 0, 0]))
        * move(SIMD3(1, -2, 3)) * simd_float4x4(diagonal: SIMD4(2, 2, 2, 1))

    private static func close(_ a: simd_float4x4, _ b: simd_float4x4, _ tolerance: Float = 2e-3) -> Bool {
        (0..<4).allSatisfy { c in (0..<4).allSatisfy { r in abs(a[c][r] - b[c][r]) <= tolerance * max(1, abs(b[c][r])) } }
    }

    private static func close(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ tolerance: Float = 2e-3) -> Bool {
        simd_length(a - b) <= tolerance * max(1, simd_length(b))
    }

    /// Runs the import's 3D passes in its order: prepare, walk the hierarchy, wire.
    private static func importedLayers(_ graph: inout OrigamiGraph, _ trees: [Tree], _ b: inout Builder) throws -> ([Layer], [Connection]) {
        let root = hierarchy(&b, .node(0, trees))
        graph = OrigamiGraph(copying: graph, data: b.data)
        try graph.prepareScene3D()
        let children = try graph.hierarchyChildren(root, depth: 0)
        var cables: [Connection] = []
        try graph.connectScene3D(cables: &cables)
        return (children, cables)
    }

    private static func imported(_ graph: inout OrigamiGraph, _ tree: Tree, _ b: inout Builder) throws -> (Layer, [Connection]) {
        let (children, cables) = try importedLayers(&graph, [tree], &b)
        return (try #require(children.first), cables)
    }

    private static func document(_ graph: OrigamiGraph, view: Layer, extra: [PatchNode], cables: [Connection]) throws -> PaperModel.Document {
        let nodes = [try #require(graph.nodes[scene])] + graph.generated + extra
        let document = PaperModel.Document(screen: Layer(name: "Screen", kind: .screen, children: [view]),
                                           graph: Graph(nodes: nodes, connections: cables))
        // What is saved reopens to the same scene.
        return try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
    }

    // MARK: Tests

    @Test func measuresModelsAsTangoFitsThem() throws {
        let extent = try #require(OrigamiModelExtent.measure(try Self.cube, fileExtension: "obj"))
        #expect(extent.low == SIMD3(98, 48, -2) && extent.high == SIMD3(102, 52, 2) && extent.duration == 0)
        #expect(OrigamiModelExtent.measure(try Self.cube, fileExtension: "dae") == nil)
        #expect(OrigamiModelExtent.measure(Data("not a model".utf8), fileExtension: "obj") == nil)
    }

    /// A group scaled unevenly and turned, holding a model with a setup stage: every literal
    /// folds into the scene's group and model objects, and Tango's placement times its fit
    /// is Origami's node chain in the file's own units.
    @Test func literalHierarchyLandsWhereSceneKitPutsIt() throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: ["5.obj": try Self.cube])
        graph.resourceNames[5] = "5.obj"
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        graph.patches[Self.group] = .init(builtin: 14002, prototype: "builtin.layer.group3d", name: "Rig", inputs: [
            Self.vectorPort(&b, 20, "Position", tag: 2, SIMD3(10, 20, -5)),
            Self.vectorPort(&b, 21, "Rotation", tag: 4, SIMD3(30, 45, 0)),
            Self.vectorPort(&b, 22, "Scale", tag: 13, SIMD3(2, 1, 1)),
            Port(id: 23, name: "Opacity", defaultValue: .number(0.5), type: 0, subtype: 6, tag: 7),
        ], outputs: [])
        graph.patches[Self.model] = Self.modelPatch(&b, position: SIMD3(4, 6, -2), rotation: SIMD3(0, 90, 0))
        graph.patches[Self.text] = .init(builtin: 7002, prototype: "builtin.layer.text", name: "Label", inputs: [], outputs: [])
        graph.layers[Self.text] = Layer(name: "Label", kind: .text)
        graph.patchOrder = [Self.scene, Self.group, Self.model, Self.text]
        Self.sceneLayer(&graph)
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, [.node(Self.group, [.node(Self.model, [])]), .node(Self.text, [])]), &b)
        #expect(cables.isEmpty && graph.generated.isEmpty)

        let scene = try #require(view.scene)
        #expect(scene.objects.map(\.shape) == [.group, .model])
        let model = try #require(scene.objects.last)
        #expect(model.model == "5.obj" && model.parentID == scene.objects[0].id)
        // The group's opacity reaches what it holds.
        #expect(model.value("opacity") == .number(0.5))
        let expected = Self.origamiNode(SIMD3(10, 20, -5), SIMD3(30, 45, 0), SIMD3(2, 1, 1))
            * Self.origamiNode(SIMD3(4, 6, -2), SIMD3(0, 90, 0), SIMD3(repeating: 3)) * Self.cubeContents
        let world = try #require(SceneSpace(scene)[model.id]).world
        #expect(Self.close(world * Self.cubeFit, expected))
        #expect(!graph.warnings.contains { $0.contains("approximated") || $0.contains("fitted to one unit") })
        // The 2D layer Origami skips inside a 3D Scene is kept, hidden.
        let hidden = try #require(view.children.first)
        #expect(hidden.value(.visible) == .bool(false) && hidden.children.map(\.name) == ["Label"])
        #expect(graph.warnings.contains { $0.contains("inside the 3D Scene “Scene” were kept hidden") })
    }

    /// Cabled Position and Rotation keep Origami's X·Y·Z turn order through a pitch group and
    /// a turn group, live, and reopen the same.
    @Test func cabledTransformDrivesTheSceneLive() throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: ["5.obj": try Self.cube])
        graph.resourceNames[5] = "5.obj"
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        graph.patches[Self.model] = Self.modelPatch(&b, position: .zero, rotation: .zero)
        graph.patchOrder = [Self.scene, Self.model]
        graph.connections = [(8, 80, Self.model, 32), (9, 90, Self.model, 33), (7, 70, Self.model, 35)]
        Self.sceneLayer(&graph)
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, [.node(Self.model, [])]), &b)
        #expect(view.scene?.objects.map(\.shape) == [.group, .group, .model])

        let position = try #require(graph.routedInputs[Self.model]?[32])
        let rotation = try #require(graph.routedInputs[Self.model]?[33])
        let opacity = try #require(graph.routedInputs[Self.model]?[35])
        let place = PatchNode(kind: "vector3D", inputs: ["x": .number(-7), "y": .number(12), "z": .number(4)])
        let turn = PatchNode(kind: "vector3D", inputs: ["x": .number(25), "y": .number(-40), "z": .number(15)])
        let fade = PatchNode(kind: "value", inputs: ["value": .number(0.25)])
        let document = try Self.document(graph, view: view, extra: [place, turn, fade], cables: cables + [
            Connection(from: .init(node: place.id, port: "vector"), to: position),
            Connection(from: .init(node: turn.id, port: "vector"), to: rotation),
            Connection(from: .init(node: fade.id, port: "value"), to: opacity),
        ])
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        let scene = try #require(runtime.resolved.find(view.id)?.scene)
        let contents = try #require(scene.objects.last)
        #expect(contents.value("opacity") == .number(0.25))
        let expected = Self.origamiNode(SIMD3(-7, 12, 4), SIMD3(25, -40, 15), SIMD3(repeating: 3)) * Self.cubeContents
        #expect(Self.close(try #require(SceneSpace(scene)[contents.id]).world * Self.cubeFit, expected))
    }

    @Test func cabledScrubMovesOnlyItsOwnMeshAfterReopening() throws {
        let usd = Data("""
        #usda 1.0
        (
            startTimeCode = 0
            endTimeCode = 48
            timeCodesPerSecond = 24
            upAxis = "Y"
        )
        def Xform "Slide" {
            double3 xformOp:translate.timeSamples = {
                0: (0, 0, 0),
                48: (16, 0, 0),
            }
            uniform token[] xformOpOrder = ["xformOp:translate"]
            def Mesh "Triangle" {
                int[] faceVertexCounts = [3]
                int[] faceVertexIndices = [0, 1, 2]
                point3f[] points = [(-1,-1,0), (1,-1,0), (0,1,0)]
                uniform token subdivisionScheme = "none"
            }
        }
        """.utf8)
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: ["5.usda": usd])
        graph.resourceNames[5] = "5.usda"
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        let other: UInt64 = 7
        for (id, x) in [(Self.model, -20.0), (other, 10.0)] {
            let base = 10 * id
            graph.patches[id] = .init(builtin: 14001, prototype: "builtin.layer.model3d", name: "Slider", inputs: [
                Port(id: base, name: "Model", defaultTable: Self.modelValue(&b, 5), type: 29, tag: 15086),
                Self.vectorPort(&b, base + 1, "Position", tag: 2, SIMD3(x, 0, 0)),
                Port(id: base + 2, name: "Scrub", defaultValue: .bool(id == other), type: 5, tag: 142),
                Port(id: base + 3, name: "Scrub Time", defaultValue: .number(1.5), type: 0, subtype: 7, tag: 143),
                Port(id: base + 4, name: "Play", defaultValue: .bool(true), type: 5, tag: 141),
                Port(id: base + 5, name: "Rate", defaultValue: .number(1), type: 0, subtype: 6, tag: 144),
                Port(id: base + 6, name: "Loop", defaultValue: .bool(true), type: 5, tag: 145),
            ], outputs: [])
        }
        graph.patchOrder = [Self.scene, Self.model, other]
        graph.connections = (32...36).map { (UInt64($0), UInt64($0 + 100), Self.model, UInt64($0)) }
        Self.sceneLayer(&graph)
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, [.node(Self.model, []), .node(other, [])]), &b)
        let scrub = PatchNode(kind: "value", inputs: ["value": .bool(true)], valueType: .bool)
        let time = PatchNode(kind: "value", inputs: ["value": .number(0.5)])
        let play = PatchNode(kind: "value", inputs: ["value": .bool(false)], valueType: .bool)
        let rate = PatchNode(kind: "value", inputs: ["value": .number(2)])
        let loop = PatchNode(kind: "value", inputs: ["value": .bool(false)], valueType: .bool)
        let controls = [scrub, time, play, rate, loop]
        let inputs = try controls.enumerated().map { index, patch in
            let target = try #require(graph.routedInputs[Self.model]?[32 + UInt64(index)])
            return Connection(from: .init(node: patch.id, port: "value"), to: target)
        }
        var doc = try Self.document(graph, view: view, extra: controls, cables: cables + inputs)
        func open() throws -> PrototypeHost {
            let data = try DocumentPackage(document: doc, assets: graph.assets).archived()
            return try PrototypeHost(package: DocumentPackage(archive: data), sendsRequests: false)
        }
        let host = try open()
        func picked(_ x: Float, in host: PrototypeHost) throws -> String? {
            let scene = try #require(host.runtime.resolved.find(view.id)?.scene)
            let size = Size2(width: 300, height: 200)
            let point = try #require(SceneMath.screenPoint(SIMD3(x, 0, 0), in: scene, size: size))
            return SceneSpace(scene).pick(point, size: size, models: host.runtime.sceneModels)?.id
        }
        let first = try #require(graph.scene3D.placed[Self.model]?.model)
        let second = try #require(graph.scene3D.placed[other]?.model)
        #expect(try picked(-16, in: host) == first)
        #expect(try picked(-20, in: host) == nil)
        #expect(try picked(22, in: host) == second)
        func edit(_ patch: PatchNode, _ value: Value, dt: Double = 0) {
            doc.graph.update(patch.id) { $0.inputs["value"] = value }
            host.runtime.update(document: doc)
            host.runtime.tick(dt: dt)
        }
        edit(time, .number(1))
        #expect(try picked(-12, in: host) == first)
        let reopened = try open()
        #expect(try picked(-12, in: reopened) == first)
        edit(scrub, .bool(false))
        edit(time, .number(0), dt: 0.125)
        #expect(try picked(-12, in: host) == first)
        edit(play, .bool(true), dt: 0.125)
        #expect(try picked(-10, in: host) == first)
        for _ in 0..<4 { host.runtime.tick(dt: 0.125) }
        #expect(try picked(-4, in: host) == first)
        #expect(try picked(22, in: host) == second)
    }

    @Test func staticModelDoesNotAcquireAClockFromScrubCables() throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: ["5.obj": try Self.cube])
        graph.resourceNames[5] = "5.obj"
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        graph.patches[Self.model] = Self.modelPatch(&b, position: .zero, rotation: .zero)
        graph.patches[Self.model]?.inputs.append(Port(id: 40, name: "Scrub", type: 5, tag: 142))
        graph.patchOrder = [Self.scene, Self.model]
        graph.connections = [(8, 80, Self.model, 40)]
        Self.sceneLayer(&graph)
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, [.node(Self.model, [])]), &b)
        let runtime = Runtime(document: try Self.document(graph, view: view, extra: [], cables: cables))
        #expect(runtime.settle(within: 0.2))
        #expect(graph.warnings.contains { $0.contains("no playable rigid timeline") })
    }

    /// The free camera becomes an orbit camera standing at the same point, looking the same
    /// way, with the field of view moved from the longer side to the shorter.
    @Test func cameraStandsAndLooksWhereOrigamisDoes() throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(30, 40, 120), rotation: SIMD3(-15, 20, 0))
        graph.patchOrder = [Self.scene]
        Self.sceneLayer(&graph)
        let (view, _) = try Self.imported(&graph, .node(Self.scene, []), &b)
        let scene = try #require(view.scene)
        let turn = simd_quatf(angle: -15 * .pi / 180, axis: [1, 0, 0]) * simd_quatf(angle: 20 * .pi / 180, axis: [0, 1, 0])
        #expect(Self.close(SceneMath.cameraPosition(of: scene), SIMD3(30, 40, 120)))
        #expect(Self.close(SceneMath.cameraDirection(of: scene), -turn.act(SIMD3(0, 0, -1)), 1e-4))
        let field = 2 * atan(tan(30 * Double.pi / 180) * 200 / 300) * 180 / .pi
        #expect(abs(scene.number("fieldOfView") - field) < 1e-6)
        #expect(scene.value("lightIntensity") == .number(0) && scene.value("environmentIntensity") == .number(1))
        // Pitching after yawing tilts Origami's horizon, which Tango's level camera can't.
        #expect(graph.warnings.contains { $0.contains("is rolled") })
    }

    @Test func cabledCameraFollowsLive() throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        graph.patchOrder = [Self.scene]
        graph.connections = [(8, 80, Self.scene, 12), (9, 90, Self.scene, 13)]
        Self.sceneLayer(&graph, size: Size2(width: 200, height: 200))
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, []), &b)
        let place = PatchNode(kind: "vector3D", inputs: ["x": .number(-20), "y": .number(15), "z": .number(60)])
        let aim = PatchNode(kind: "vector3D", inputs: ["x": .number(-10), "y": .number(-35), "z": .number(0)])
        let document = try Self.document(graph, view: view, extra: [place, aim], cables: cables + [
            Connection(from: .init(node: place.id, port: "vector"), to: try #require(graph.routedInputs[Self.scene]?[12])),
            Connection(from: .init(node: aim.id, port: "vector"), to: try #require(graph.routedInputs[Self.scene]?[13])),
        ])
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        let scene = try #require(runtime.resolved.find(view.id)?.scene)
        let turn = simd_quatf(angle: -10 * .pi / 180, axis: [1, 0, 0]) * simd_quatf(angle: -35 * .pi / 180, axis: [0, 1, 0])
        #expect(Self.close(SceneMath.cameraPosition(of: scene), SIMD3(-20, 15, 60)))
        #expect(Self.close(SceneMath.cameraDirection(of: scene), -turn.act(SIMD3(0, 0, -1)), 1e-4))
    }

    /// A model dragged in as a holder patch keeps its file live by cable; a Collada file and a
    /// model outside any 3D Scene say why nothing is drawn.
    @Test func holdersColladaAndStrayModelsExplainThemselves() throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: ["5.dae": Data("collada".utf8)])
        graph.resourceNames[5] = "5.dae"
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        graph.patches[Self.holder] = .init(builtin: 4001, prototype: "builtin.model3d", name: "robot",
                                           inputs: [Port(id: 40, name: "", defaultTable: Self.modelValue(&b, 5), type: 29, tag: 1)],
                                           outputs: [Port(id: 41, name: "", type: 29, tag: 2)])
        graph.patches[Self.model] = Self.modelPatch(&b, position: .zero, rotation: .zero)
        graph.patches[Self.group] = .init(builtin: 14002, prototype: "builtin.layer.group3d", name: "Stray", inputs: [], outputs: [])
        graph.patchOrder = [Self.scene, Self.holder, Self.model, Self.group]
        graph.connections = [(Self.holder, 41, Self.model, 31)]
        #expect(graph.hasDedicatedImporter(graph.patches[Self.holder]!) && graph.hasDedicatedImporter(graph.patches[Self.model]!))
        Self.sceneLayer(&graph)
        let (children, _) = try Self.importedLayers(&graph, [.node(Self.scene, [.node(Self.model, [])]), .node(Self.group, [])], &b)

        #expect(children.count == 1)
        let holder = try #require(graph.nodes[Self.holder])
        #expect(holder.kind == "value" && holder.inputs["value"] == .text("5.dae") && graph.ports[Self.holder] == [40: "value", 41: "value"])
        let object = try #require(children[0].scene?.objects.first)
        #expect(object.model == "5.dae")
        #expect(graph.routedInputs[Self.model]?[31] == PortRef(node: graph.nodes[Self.scene]!.id, port: SceneUse.portID(object: object.id, "model")))
        #expect(graph.warnings.contains { $0.contains("Collada") })
        #expect(graph.warnings.contains { $0.contains("“Stray” is not inside a 3D Scene") })
    }
}

extension OrigamiGraph {
    /// The same patches, values and layers over another buffer: the hierarchy is written after them.
    init(copying other: OrigamiGraph, data: Data) {
        self = OrigamiGraph(data: data, assets: other.assets, sourceProfile: other.sourceProfile)
        patches = other.patches
        patchOrder = other.patchOrder
        values = other.values
        valueTables = other.valueTables
        connections = other.connections
        resourceNames = other.resourceNames
        layers = other.layers
        nodes = other.nodes
    }
}
