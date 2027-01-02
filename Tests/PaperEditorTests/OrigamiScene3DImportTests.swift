import Foundation
import Testing
import simd
import PaperModel
import PaperEngine
import PaperHost
import PaperRender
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

    private static func groupPatch(_ b: inout Builder, _ name: String, ports base: UInt64, position: SIMD3<Double>,
                                   rotation: SIMD3<Double>, scale: SIMD3<Double>) -> OrigamiGraph.SourcePatch {
        .init(builtin: 14002, prototype: "builtin.layer.group3d", name: name, inputs: [
            vectorPort(&b, base, "Position", tag: 2, position),
            vectorPort(&b, base + 1, "Rotation", tag: 4, rotation),
            vectorPort(&b, base + 2, "Scale", tag: 13, scale),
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

    /// A 3D Model of the cube fixture with only Position and Scale, so its contents are the
    /// file as it is: at Position (-100, 50, 0) the file's cube, round (100, 50, 0), is
    /// round the origin.
    private static func plainCube(_ b: inout Builder, position: SIMD3<Double>, scale: SIMD3<Double>) -> OrigamiGraph.SourcePatch {
        .init(builtin: 14001, prototype: "builtin.layer.model3d", name: "Cube", inputs: [
            Port(id: 30, name: "Model", defaultTable: modelValue(&b, 5), type: 29, tag: 15086),
            vectorPort(&b, 32, "Position", tag: 2, position),
            vectorPort(&b, 34, "Scale", tag: 13, scale),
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

    /// Origami's camera node (DRView3DLayer `_applyCameraTransformSettings`): raw SceneKit
    /// position and DRQuaternionForCameraRotation's X·Y·Z turn, unreflected; the view is
    /// its inverse.
    private static func origamiCameraView(_ p: SIMD3<Float>, _ r: SIMD3<Float>) -> simd_float4x4 {
        let k = Float.pi / 180
        let turn = simd_quatf(angle: r.x * k, axis: [1, 0, 0]) * simd_quatf(angle: r.y * k, axis: [0, 1, 0])
            * simd_quatf(angle: r.z * k, axis: [0, 0, 1])
        return (move(p) * simd_float4x4(turn)).inverse
    }

    /// SceneKit's roll off the level for DRQuaternionForCameraRotation's X·Y·Z angles.
    private static func origamiRoll(_ r: SIMD3<Double>) -> Double {
        r.z + atan2(sin(r.x * .pi / 180) * sin(r.y * .pi / 180), cos(r.x * .pi / 180)) * 180 / .pi
    }

    /// The cube model's contents node: Up Axis +Z, Offset (1, 2, 3), Scale Factor 2.
    private static let cubeContents: simd_float4x4 = simd_float4x4(simd_quatf(angle: .pi / 2, axis: [-1, 0, 0]))
        * move(SIMD3(1, -2, 3)) * simd_float4x4(diagonal: SIMD4(2, 2, 2, 1))

    /// DRApplyModelDescriptorToNode's contents node: Orientation after Up Axis, then Offset
    /// with Y negated, then Scale Factor.
    private static func origamiContents(offset: SIMD3<Float>, orientation: SIMD3<Float>, factor: Float, up: Int) -> simd_float4x4 {
        let axis: simd_quatf = switch up {
        case 0: simd_quatf(angle: .pi / 2, axis: [0, 0, 1])
        case 1: simd_quatf(angle: .pi / 2, axis: [0, 0, -1])
        case 3: simd_quatf(angle: .pi, axis: [0, 0, 1])
        case 4: simd_quatf(angle: .pi / 2, axis: [-1, 0, 0])
        case 5: simd_quatf(angle: .pi / 2, axis: [1, 0, 0])
        default: simd_quatf(angle: 0, axis: [0, 1, 0])
        }
        return simd_float4x4(origamiTurn(orientation) * axis) * move(SIMD3(offset.x, -offset.y, offset.z))
            * simd_float4x4(diagonal: SIMD4(factor, factor, factor, 1))
    }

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

    @Test func readsAModelsTimelineOnly() throws {
        let motion = try #require(OrigamiModelMotion.measure(try Self.cube, fileExtension: "obj"))
        #expect(motion == OrigamiModelMotion(duration: 0))
        #expect(OrigamiModelMotion.measure(try Self.cube, fileExtension: "dae") == nil)
        #expect(OrigamiModelMotion.measure(Data("not a model".utf8), fileExtension: "obj") == nil)
    }

    /// A group scaled unevenly and turned, holding a model with a setup stage: every literal
    /// folds into the scene's group and model objects, and Tango's placement, with the file
    /// in its own units, is Origami's node chain.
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
        // The group keeps its own uneven scale, so editing it later reaches what it holds.
        #expect(scene.objects[0].values["scaleX"] == .number(2) && scene.objects[0].values["scale"] == nil)
        let model = try #require(scene.objects.last)
        #expect(model.model == "5.obj" && model.parentID == scene.objects[0].id)
        // The group's opacity reaches what it holds.
        #expect(model.value("opacity") == .number(0.5))
        let expected = Self.origamiNode(SIMD3(10, 20, -5), SIMD3(30, 45, 0), SIMD3(2, 1, 1))
            * Self.origamiNode(SIMD3(4, 6, -2), SIMD3(0, 90, 0), SIMD3(repeating: 3)) * Self.cubeContents
        let world = try #require(SceneSpace(scene)[model.id]).world
        #expect(model.keepsFileUnits && Self.close(world, expected))
        #expect(!graph.warnings.contains { $0.contains("approximated") || $0.contains("couldn’t be read") })
        // The 2D layer Origami skips inside a 3D Scene is kept, hidden.
        let hidden = try #require(view.children.first)
        #expect(hidden.value(.visible) == .bool(false) && hidden.children.map(\.name) == ["Label"])
        #expect(graph.warnings.contains { $0.contains("inside the 3D Scene “Scene” were kept hidden") })
    }

    @Test func generatedContentsCannotTakeAnotherObjectsID() throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: ["5.obj": try Self.cube])
        graph.resourceNames[5] = "5.obj"
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        graph.patches[Self.model] = Self.modelPatch(&b, position: .zero, rotation: .zero)
        // 120 is 3c in base 36, once used for model 3's contents.
        graph.patches[120] = Self.groupPatch(&b, "Sibling", ports: 200, position: .zero, rotation: .zero, scale: .one)
        graph.patchOrder = [Self.scene, Self.model, 120]
        graph.connections = [(8, 80, Self.model, 38)]
        Self.sceneLayer(&graph)
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, [.node(Self.model, []), .node(120, [])]), &b)
        let document = try Self.document(graph, view: view, extra: [], cables: cables)
        let scene = try #require(document.screen.flattened.first { $0.id == view.id }?.scene)
        let contents = try #require(graph.scene3D.placed[Self.model]?.model)
        let sibling = try #require(graph.scene3D.placed[120]?.top)
        #expect(scene.object(contents)?.shape == .model)
        #expect(scene.object(sibling)?.name == "Sibling")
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
        #expect(Self.close(try #require(SceneSpace(scene)[contents.id]).world, expected))
    }

    /// A stored ancestor, a live group, a stored group and a second live group.
    /// The first live group also has a sibling model whose own opacity is stored.
    @Test func nestedGroupOpacityFollowsEditsAndReopens() throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: ["5.obj": try Self.cube])
        graph.resourceNames[5] = "5.obj"
        let outer: UInt64 = 7, middle: UInt64 = 8, inner: UInt64 = 9, sibling: UInt64 = 10
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        let groups: [(UInt64, String, UInt64, Double)] = [
            (Self.group, "Rig", 23, 0.5), (outer, "Outer", 73, 0),
            (middle, "Middle", 83, 0.5), (inner, "Inner", 93, 0.125),
        ]
        for (id, name, port, value) in groups {
            graph.patches[id] = .init(builtin: 14002, prototype: "builtin.layer.group3d", name: name, inputs: [
                Port(id: port, name: "Opacity", defaultValue: .number(value), type: 0, subtype: 6, tag: 7),
            ], outputs: [])
        }
        graph.patches[Self.model] = Self.modelPatch(&b, position: .zero, rotation: .zero)
        graph.values[35] = .number(0.125)
        graph.patches[sibling] = .init(builtin: 14001, prototype: "builtin.layer.model3d", name: "Sibling", inputs: [
            Port(id: 101, name: "Model", defaultTable: Self.modelValue(&b, 5), type: 29, tag: 15086),
            Port(id: 105, name: "Opacity", defaultValue: .number(0.25), type: 0, subtype: 6, tag: 7),
        ], outputs: [])
        graph.patchOrder = [Self.scene, Self.group, outer, middle, inner, Self.model, sibling]
        graph.connections = [(11, 110, outer, 73), (12, 120, inner, 93), (13, 130, Self.model, 35)]
        Self.sceneLayer(&graph)
        let branch = Tree.node(middle, [.node(inner, [.node(Self.model, [])])])
        let rig = Tree.node(Self.group, [.node(outer, [branch, .node(sibling, [])])])
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, [rig]), &b)
        let first = PatchNode(kind: "value", inputs: ["value": .number(0.5)])
        let last = PatchNode(kind: "value", inputs: ["value": .number(0.25)])
        let child = PatchNode(kind: "value", inputs: ["value": .number(2)])
        var document = try Self.document(graph, view: view, extra: [first, last, child], cables: cables + [
            Connection(from: .init(node: first.id, port: "value"), to: try #require(graph.routedInputs[outer]?[73])),
            Connection(from: .init(node: last.id, port: "value"), to: try #require(graph.routedInputs[inner]?[93])),
            Connection(from: .init(node: child.id, port: "value"), to: try #require(graph.routedInputs[Self.model]?[35])),
        ])
        func opacities(_ document: PaperModel.Document) throws -> [Value] {
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let scene = try #require(runtime.resolved.find(view.id)?.scene)
            return scene.objects.filter { $0.shape == .model }.map { $0.value("opacity") }
        }
        // Clamp the child's 2 to 1 before multiplying. The outer cable replaces a stored zero.
        #expect(try opacities(document) == [.number(0.03125), .number(0.0625)])
        document.graph.update(first.id) { $0.inputs["value"] = .number(2) }
        document.graph.update(last.id) { $0.inputs["value"] = .number(0.5) }
        document.graph.update(child.id) { $0.inputs["value"] = .number(0.5) }
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        #expect(try opacities(reopened) == [.number(0.0625), .number(0.125)])
    }

    /// Existing Tango groups do not acquire a new opacity input or attenuate a model twice.
    @Test func nativeSceneGroupKeepsModelOpacity() throws {
        let group = SceneObject(id: "rig", name: "Rig", shape: .group, values: ["opacity": .number(0.5)])
        let model = SceneObject(id: "cube", name: "Cube", shape: .model, parentID: group.id, values: ["opacity": .number(0.25)])
        var view = Layer(name: "Scene", kind: .view)
        view.scene = SceneUse(objects: [group, model], values: [:])
        let document = PaperModel.Document(screen: Layer(name: "Screen", kind: .screen, children: [view]),
                                           graph: Graph(nodes: [], connections: []))
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        let scene = try #require(runtime.resolved.find(view.id)?.scene)
        let port = SceneUse.portID(object: group.id, "opacity")
        #expect(PatchRegistry.scenePorts(scene.entries, selecting: [port]).isEmpty)
        #expect(scene.objects.last?.value("opacity") == .number(0.25))
    }

    /// A cabled Scale stretches each axis on its own, Auto following X as Origami resolves
    /// it, on ports of the scene view's patch, and an edited cable reopens the same.
    @Test func cabledScaleStretchesEachAxisAndReopens() throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: ["5.obj": try Self.cube])
        graph.resourceNames[5] = "5.obj"
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        graph.patches[Self.model] = Self.modelPatch(&b, position: SIMD3(5, -3, 0), rotation: SIMD3(0, 30, 0))
        graph.patchOrder = [Self.scene, Self.model]
        graph.connections = [(8, 80, Self.model, 34)]
        Self.sceneLayer(&graph)
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, [.node(Self.model, [])]), &b)
        #expect(!graph.warnings.contains { $0.contains("three axes") })
        let record = try #require(graph.scene3D.placed[Self.model])
        let contents = try #require(record.model)
        let axes = ["scaleX", "scaleY", "scaleZ"].map { SceneUse.portID(object: record.scale, $0) }
        #expect(PatchRegistry.scenePorts(try #require(view.scene).entries, selecting: Set(axes)).map(\.id) == axes)

        let stretch = PatchNode(kind: "vector3D", inputs: ["x": .number(2), "y": .number(0.5), "z": .number(-10_000)])
        var document = try Self.document(graph, view: view, extra: [stretch], cables: cables + [
            Connection(from: .init(node: stretch.id, port: "vector"), to: try #require(graph.routedInputs[Self.model]?[34])),
        ])
        func world(_ document: PaperModel.Document) throws -> simd_float4x4 {
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let scene = try #require(runtime.resolved.find(view.id)?.scene)
            return try #require(SceneSpace(scene)[contents]).world
        }
        func origami(_ scale: SIMD3<Float>) -> simd_float4x4 {
            Self.origamiNode(SIMD3(5, -3, 0), SIMD3(0, 30, 0), scale) * Self.cubeContents
        }
        #expect(Self.close(try world(document), origami(SIMD3(2, 0.5, 2))))
        document.graph.update(stretch.id) { $0.inputs["z"] = .number(3) }
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        #expect(Self.close(try world(reopened), origami(SIMD3(2, 0.5, 3))))
    }

    /// A 3D Group's cabled Scale reaches what it holds along each axis, so a child turned
    /// inside it shears as SceneKit's does; a number cabled into Scale is that number on
    /// every axis.
    @Test func cabledGroupScaleStretchesWhatItHolds() throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: ["5.obj": try Self.cube])
        graph.resourceNames[5] = "5.obj"
        let dial: UInt64 = 7, number: UInt64 = 9
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        graph.patches[Self.group] = Self.groupPatch(&b, "Rig", ports: 20, position: SIMD3(1, 2, 3), rotation: SIMD3(0, 20, 0),
                                                    scale: SIMD3(1, -10_000, -10_000))
        graph.patches[Self.model] = Self.modelPatch(&b, position: SIMD3(4, 6, -2), rotation: SIMD3(30, 45, 0))
        graph.patches[dial] = Self.groupPatch(&b, "Dial", ports: 70, position: SIMD3(-8, 0, 0), rotation: SIMD3(10, 0, 0),
                                              scale: SIMD3(1, 1, 1))
        graph.patches[number] = .init(builtin: 0, prototype: "builtin.value", name: "Amount", inputs: [],
                                      outputs: [Port(id: 90, name: "", type: 0, tag: 0)])
        graph.patchOrder = [Self.scene, Self.group, Self.model, dial]
        graph.connections = [(8, 80, Self.group, 22), (number, 90, dial, 72)]
        Self.sceneLayer(&graph)
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, [.node(Self.group, [.node(Self.model, [])]), .node(dial, [])]), &b)

        let stretch = PatchNode(kind: "vector3D", inputs: ["x": .number(2), "y": .number(0.5), "z": .number(1.5)])
        let amount = PatchNode(kind: "value", inputs: ["value": .number(1.5)])
        let document = try Self.document(graph, view: view, extra: [stretch, amount], cables: cables + [
            Connection(from: .init(node: stretch.id, port: "vector"), to: try #require(graph.routedInputs[Self.group]?[22])),
            Connection(from: .init(node: amount.id, port: "value"), to: try #require(graph.routedInputs[dial]?[72])),
        ])
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        let space = SceneSpace(try #require(runtime.resolved.find(view.id)?.scene))
        let model = try #require(graph.scene3D.placed[Self.model]?.model)
        let expected = Self.origamiNode(SIMD3(1, 2, 3), SIMD3(0, 20, 0), SIMD3(2, 0.5, 1.5))
            * Self.origamiNode(SIMD3(4, 6, -2), SIMD3(30, 45, 0), SIMD3(repeating: 3)) * Self.cubeContents
        #expect(Self.close(try #require(space[model]).world, expected))
        let dialID = try #require(graph.scene3D.placed[dial]?.top)
        let turned = try #require(space[dialID]).world
        #expect(Self.close(turned, Self.origamiNode(SIMD3(-8, 0, 0), SIMD3(10, 0, 0), SIMD3(repeating: 1.5))))
    }

    /// A literal uneven Scale on a group that a cable moves stays on that group, where a
    /// cabled child inside it feels it, and editing one axis's scene port after reopening
    /// changes only that axis.
    @Test func literalUnevenScaleOfALiveGroupStaysEditable() throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: ["5.obj": try Self.cube])
        graph.resourceNames[5] = "5.obj"
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        graph.patches[Self.group] = Self.groupPatch(&b, "Rig", ports: 20, position: .zero, rotation: SIMD3(0, 0, 20),
                                                    scale: SIMD3(2, 1, 0.5))
        graph.patches[Self.model] = Self.modelPatch(&b, position: SIMD3(4, 6, -2), rotation: .zero)
        graph.patchOrder = [Self.scene, Self.group, Self.model]
        graph.connections = [(8, 80, Self.group, 20), (9, 90, Self.model, 33)]
        Self.sceneLayer(&graph)
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, [.node(Self.group, [.node(Self.model, [])])]), &b)
        #expect(!graph.warnings.contains { $0.contains("isn’t applied") })
        let rig = try #require(graph.scene3D.placed[Self.group]?.scale)
        let stored = try #require(view.scene?.object(rig))
        #expect(stored.values["scaleX"] == .number(2) && stored.values["scaleZ"] == .number(0.5) && stored.values["scaleY"] == nil)

        let place = PatchNode(kind: "vector3D", inputs: ["x": .number(-3), "y": .number(1), "z": .number(2)])
        let turn = PatchNode(kind: "vector3D", inputs: ["x": .number(15), "y": .number(-30), "z": .number(5)])
        let links = [
            Connection(from: .init(node: place.id, port: "vector"), to: try #require(graph.routedInputs[Self.group]?[20])),
            Connection(from: .init(node: turn.id, port: "vector"), to: try #require(graph.routedInputs[Self.model]?[33])),
        ]
        let model = try #require(graph.scene3D.placed[Self.model]?.model)
        func world(_ document: PaperModel.Document) throws -> simd_float4x4 {
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let scene = try #require(runtime.resolved.find(view.id)?.scene)
            return try #require(SceneSpace(scene)[model]).world
        }
        func origami(_ scale: SIMD3<Float>) -> simd_float4x4 {
            Self.origamiNode(SIMD3(-3, 1, 2), SIMD3(0, 0, 20), scale)
                * Self.origamiNode(SIMD3(4, 6, -2), SIMD3(15, -30, 5), SIMD3(repeating: 3)) * Self.cubeContents
        }
        let document = try Self.document(graph, view: view, extra: [place, turn], cables: cables + links)
        #expect(Self.close(try world(document), origami(SIMD3(2, 1, 0.5))))

        var edited = document
        edited.screen.children[0].scene?.set(.number(3), for: SceneUse.Key(object: rig, input: "scaleY"))
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(edited))
        #expect(Self.close(try world(reopened), origami(SIMD3(2, 3, 0.5))))
    }

    /// An uneven literal Scale round a file turned off its axes becomes a group holding the
    /// model, as SceneKit nests them, instead of an approximated single object.
    @Test func unevenScaleRoundATurnedFileStaysExact() throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: ["5.obj": try Self.cube])
        graph.resourceNames[5] = "5.obj"
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        var patch = Self.modelPatch(&b, position: SIMD3(2, 1, 0), rotation: SIMD3(0, 40, 0))
        patch.inputs[4] = Self.vectorPort(&b, 34, "Scale", tag: 13, SIMD3(2, 1, 0.5))
        patch.inputs[7] = Self.vectorPort(&b, 37, "Orientation", tag: 14255, SIMD3(0, 0, 30))
        graph.patches[Self.model] = patch
        graph.patchOrder = [Self.scene, Self.model]
        Self.sceneLayer(&graph)
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, [.node(Self.model, [])]), &b)
        #expect(cables.isEmpty && !graph.warnings.contains { $0.contains("approximated") })
        let scene = try #require(view.scene)
        #expect(scene.objects.map(\.shape) == [.group, .model])
        let model = try #require(graph.scene3D.placed[Self.model]?.model)
        let expected = Self.origamiNode(SIMD3(2, 1, 0), SIMD3(0, 40, 0), SIMD3(2, 1, 0.5))
            * simd_float4x4(Self.origamiTurn(SIMD3(0, 0, 30))) * Self.cubeContents
        #expect(Self.close(try #require(SceneSpace(scene)[model]).world, expected))
    }

    /// Negative literal Scales mirror as SceneKit's nodes do (DRApplyNodeDescriptorToNode
    /// keeps their sign), each on its own axis: a group mirrored along Y holding a model
    /// mirrored along X lands where Origami's node chain puts it, is picked there after a
    /// reopen, and keeps its mirror through a scale drag. A Tango object that doesn't
    /// mirror still takes a negative scale as nothing.
    @Test func literalNegativeScalesMirrorAndPickAfterReopening() throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: ["5.obj": try Self.cube])
        graph.resourceNames[5] = "5.obj"
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        graph.patches[Self.group] = Self.groupPatch(&b, "Rig", ports: 20, position: .zero, rotation: SIMD3(0, 0, 10),
                                                    scale: SIMD3(1, -1, 1))
        graph.patches[Self.model] = Self.plainCube(&b, position: SIMD3(105, 46, 0), scale: SIMD3(-1, 1, 1))
        graph.patchOrder = [Self.scene, Self.group, Self.model]
        Self.sceneLayer(&graph)
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, [.node(Self.group, [.node(Self.model, [])])]), &b)
        #expect(cables.isEmpty)
        #expect(!graph.warnings.contains { $0.contains("negative scale") || $0.contains("approximated") })
        let scene = try #require(view.scene)
        #expect(scene.objects.map(\.shape) == [.group, .model] && scene.objects.allSatisfy { $0.mirrors == true })
        let rig = scene.objects[0], cube = scene.objects[1]
        // Each mirror stays on the axis it was on, under the node's own turn.
        #expect(rig.values["scaleY"] == .number(-1) && rig.values["scaleX"] == nil && rig.values["scale"] == nil)
        #expect(abs(rig.number("rotationZ") + 10) < 1e-6 && rig.values["rotationX"] == nil && rig.values["rotationY"] == nil)
        #expect(cube.values["scaleX"] == .number(-1) && cube.values["scaleY"] == nil && cube.values["rotationZ"] == nil)

        let expected = Self.origamiNode(.zero, SIMD3(0, 0, 10), SIMD3(1, -1, 1))
            * Self.origamiNode(SIMD3(105, 46, 0), .zero, SIMD3(-1, 1, 1))
        let space = SceneSpace(scene)
        let rigPlaced = try #require(space[rig.id]), cubePlaced = try #require(space[cube.id])
        #expect(rigPlaced.visible && rigPlaced.world.determinant < 0)
        #expect(cubePlaced.visible && Self.close(cubePlaced.world, expected))

        let document = try Self.document(graph, view: view, extra: [], cables: cables)
        let data = try DocumentPackage(document: document, assets: graph.assets).archived()
        let host = try PrototypeHost(package: DocumentPackage(archive: data), sendsRequests: false)
        func picked(_ point: SIMD4<Float>) throws -> String? {
            let scene = try #require(host.runtime.resolved.find(view.id)?.scene)
            let size = Size2(width: 300, height: 200)
            // On the cube's front face, four units across round its center.
            let spot = try #require(SceneMath.screenPoint(SIMD3(point.x, point.y, 2), in: scene, size: size))
            return SceneSpace(scene).pick(spot, size: size, models: host.runtime.sceneModels)?.id
        }
        let center = SIMD4<Float>(100, 50, 0, 1)
        #expect(try picked(expected * center) == cube.id)
        // Where it would stand if the group didn't mirror: eight units away, nothing.
        let unmirrored = Self.origamiNode(.zero, SIMD3(0, 0, 10), .one) * Self.origamiNode(SIMD3(105, 46, 0), .zero, SIMD3(-1, 1, 1))
        #expect(try picked(unmirrored * center) == nil)

        // Dragging its scale grows it and keeps it mirrored, snapped too.
        let size = Size2(width: 300, height: 200)
        let grown = SceneDrag(scene: scene, object: cube, mode: .scale, size: size, axis: nil).changes(CGSize(width: 160, height: 0))
        #expect(abs((grown["scaleX"] ?? 0) + exp(1)) < 1e-9 && abs((grown["scale"] ?? 0) - exp(1)) < 1e-9)
        let snapped = SceneDrag(scene: scene, object: cube, mode: .scale, size: size, axis: 0, snap: true).changes(CGSize(width: 160, height: 0))
        #expect(abs((snapped["scaleX"] ?? 0) + 2.7) < 1e-9)

        // Tango's own objects are unchanged: a negative scale leaves nothing to draw or pick.
        var native = scene
        for index in native.objects.indices { native.objects[index].mirrors = nil }
        #expect(SceneMath.size(of: native.objects[1]).x == 0 && SceneSpace(native)[cube.id]?.visible == false)
        let nativeGrown = SceneDrag(scene: native, object: native.objects[1], mode: .scale, size: size, axis: 0)
            .changes(CGSize(width: 160, height: 0))
        #expect(nativeGrown["scaleX"] == 0.0001)
    }

    /// A cable that turns Scale X negative mirrors the model live, where SceneKit does, and
    /// it is drawn as the same cube unmirrored is: lit on the side that faces the light, and
    /// with its front kept when it is half clear. What is saved reopens the same.
    @Test func cabledScaleSignFlipMirrorsWhatIsDrawnAndReopens() throws {
        try #require(LayerRenderer.drawsScenes)
        let size = Size2(width: 300, height: 200)
        /// The cube fixture with the camera twelve away: at Position (-100, 50, 0) the file's
        /// cube is round the origin, and at (100, 50, 0) mirrored along X too.
        func importCube(_ position: SIMD3<Double>, cabled: Bool) throws -> (graph: OrigamiGraph, view: Layer, cables: [Connection]) {
            var b = Builder()
            var graph = OrigamiGraph(data: Data(), assets: ["5.obj": try Self.cube])
            graph.resourceNames[5] = "5.obj"
            graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 12), rotation: .zero)
            graph.patches[Self.model] = Self.plainCube(&b, position: position, scale: .one)
            graph.patchOrder = [Self.scene, Self.model]
            if cabled { graph.connections = [(8, 80, Self.model, 34)] }
            Self.sceneLayer(&graph, size: size)
            let (view, cables) = try Self.imported(&graph, .node(Self.scene, [.node(Self.model, [])]), &b)
            return (graph, view, cables)
        }
        /// Seen from above and aside, lit only from straight above: its top bright, its sides dark.
        func staged(_ document: PaperModel.Document, _ view: LayerID, contents: String, opacity: Double) -> PaperModel.Document {
            var document = document
            document.screen.set(.size, .size(size))
            document.screen.update(view) { layer in
                layer.set(.position, .point(.zero))
                layer.scene?.values["cameraYaw"] = .number(30)
                layer.scene?.values["cameraPitch"] = .number(30)
                layer.scene?.values["lightIntensity"] = .number(60)
                layer.scene?.values["lightPitch"] = .number(90)
                layer.scene?.values["environmentIntensity"] = .number(0)
                layer.scene?.values["rayTracing"] = .bool(false)
                if let index = layer.scene?.objects.firstIndex(where: { $0.id == contents }) {
                    layer.scene?.objects[index].values["opacity"] = .number(opacity)
                }
            }
            return document
        }
        /// The middles of the three faces the eye sees, the top first: whichever way the
        /// faces are cut into triangles, a middle is shaded the same.
        func colors(_ document: PaperModel.Document, _ view: LayerID) throws -> [[Int]] {
            let picture = ViewerSnapshot.bitmap(of: document, assets: ["5.obj": try Self.cube])
            let scene = try #require(document.screen.flattened.first { $0.id == view }?.scene)
            let eye = SceneMath.cameraPosition(of: scene)
            #expect(eye.y > 2)
            let samples: [SIMD3<Float>] = [SIMD3(0, 2, 0), SIMD3(0, 0, eye.z < 0 ? -2 : 2), SIMD3(eye.x < 0 ? -2 : 2, 0, 0)]
            return try samples.map { point in
                let spot = try #require(SceneMath.screenPoint(point, in: scene, size: size))
                return ShaderViewTests.color(picture, Int(spot.x.rounded()), Int(spot.y.rounded()))
            }
        }

        let reference = try importCube(SIMD3(-100, 50, 0), cabled: false)
        let referenceModel = try #require(reference.graph.scene3D.placed[Self.model]?.model)
        let referenceDocument = try Self.document(reference.graph, view: reference.view, extra: [], cables: reference.cables)

        let (graph, view, cables) = try importCube(SIMD3(100, 50, 0), cabled: true)
        #expect(view.scene?.objects.allSatisfy { $0.mirrors == true } == true)
        let contents = try #require(graph.scene3D.placed[Self.model]?.model)
        let stretch = PatchNode(kind: "vector3D", inputs: ["x": .number(1), "y": .number(1), "z": .number(1)])
        var document = try Self.document(graph, view: view, extra: [stretch], cables: cables + [
            Connection(from: .init(node: stretch.id, port: "vector"), to: try #require(graph.routedInputs[Self.model]?[34])),
        ])
        func world(_ document: PaperModel.Document) throws -> simd_float4x4 {
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let scene = try #require(runtime.resolved.find(view.id)?.scene)
            let placed = try #require(SceneSpace(scene)[contents])
            #expect(placed.visible)
            return placed.world
        }
        #expect(Self.close(try world(document), Self.origamiNode(SIMD3(100, 50, 0), .zero, .one)))
        document.graph.update(stretch.id) { $0.inputs["x"] = .number(-1) }
        let mirrored = Self.origamiNode(SIMD3(100, 50, 0), .zero, SIMD3(-1, 1, 1))
        #expect(mirrored.determinant < 0)
        #expect(Self.close(try world(document), mirrored))
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        #expect(Self.close(try world(reopened), mirrored))

        for opacity in [1.0, 0.5] {
            let expected = try colors(staged(referenceDocument, reference.view.id, contents: referenceModel, opacity: opacity),
                                      reference.view.id)
            // The top is far brighter than the sides, so a face shaded from inside shows.
            #expect(SceneViewTests.brightness(expected[0]) > SceneViewTests.brightness(expected[1]) + 90, "\(expected)")
            for shown in [document, reopened] {
                let drawn = try colors(staged(shown, view.id, contents: contents, opacity: opacity), view.id)
                #expect(zip(drawn, expected).allSatisfy { a, b in a.count == 3 && zip(a, b).allSatisfy { abs($0 - $1) <= 16 } },
                        "opacity \(opacity): \(drawn) against \(expected)")
            }
        }
    }

    /// Cabled Offset, Orientation, Scale Factor and Up Axis keep the setup stage live as
    /// Origami reapplies it on every update, through edits and a reopen; Up Axis truncates
    /// like the engine and turns nothing outside 0–5. A cabled Setup drives the node
    /// group's Setup, whose guide stands at the node without the setup stage.
    @Test func cabledSetupStageFollowsEditsAndReopens() throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: ["5.obj": try Self.cube])
        graph.resourceNames[5] = "5.obj"
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        var patch = Self.modelPatch(&b, position: SIMD3(5, -3, 2), rotation: SIMD3(10, 30, 0))
        patch.inputs.append(Port(id: 40, name: "Setup", defaultValue: .bool(true), type: 5, tag: 14258))
        graph.patches[Self.model] = patch
        graph.patchOrder = [Self.scene, Self.model]
        graph.connections = [(8, 80, Self.model, 36), (9, 90, Self.model, 37), (11, 110, Self.model, 38),
                             (12, 120, Self.model, 39), (13, 130, Self.model, 40)]
        Self.sceneLayer(&graph)
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, [.node(Self.model, [])]), &b)
        #expect(view.scene?.objects.map(\.shape) == [.group, .group, .group, .group, .group, .model])
        #expect(!graph.warnings.contains { $0.contains("applied once at import") })
        #expect(!graph.warnings.contains { $0.contains("Setup") })
        let guide = try #require(graph.scene3D.placed[Self.model]?.guide)
        #expect(view.scene?.object(guide)?.shape == .group && view.scene?.object(guide)?.values["setup"] == .bool(true))
        let sceneNode = try #require(graph.nodes[Self.scene]).id
        let setupPort = PortRef(node: sceneNode, port: SceneUse.portID(object: guide, "setup"))
        #expect(graph.routedInputs[Self.model]?[40] == setupPort)

        func routed(_ port: UInt64) throws -> PortRef { try #require(graph.routedInputs[Self.model]?[port]) }
        let offset = PatchNode(kind: "vector3D", inputs: ["x": .number(-4), "y": .number(3), "z": .number(1.5)])
        let orientation = PatchNode(kind: "vector3D", inputs: ["x": .number(20), "y": .number(-35), "z": .number(50)])
        let factor = PatchNode(kind: "value", inputs: ["value": .number(0.5)])
        let up = PatchNode(kind: "value", inputs: ["value": .number(0)])
        let mode = PatchNode(kind: "value", inputs: ["value": .bool(false)], valueType: .bool)
        var document = try Self.document(graph, view: view, extra: [offset, orientation, factor, up, mode], cables: cables + [
            Connection(from: .init(node: offset.id, port: "vector"), to: try routed(36)),
            Connection(from: .init(node: orientation.id, port: "vector"), to: try routed(37)),
            Connection(from: .init(node: factor.id, port: "value"), to: try routed(38)),
            Connection(from: .init(node: up.id, port: "value"), to: try routed(39)),
            Connection(from: .init(node: mode.id, port: "value"), to: try routed(40)),
        ])
        let model = try #require(graph.scene3D.placed[Self.model]?.model)
        let runtime = Runtime(document: document)
        func world(_ runtime: Runtime) throws -> simd_float4x4 {
            runtime.tick(dt: 0)
            let scene = try #require(runtime.resolved.find(view.id)?.scene)
            return try #require(SceneSpace(scene)[model]).world
        }
        func origami(_ offset: SIMD3<Float>, _ orientation: SIMD3<Float>, _ factor: Float, _ up: Int) -> simd_float4x4 {
            Self.origamiNode(SIMD3(5, -3, 2), SIMD3(10, 30, 0), SIMD3(repeating: 3))
                * Self.origamiContents(offset: offset, orientation: orientation, factor: factor, up: up)
        }
        #expect(Self.close(try world(runtime), origami(SIMD3(-4, 3, 1.5), SIMD3(20, -35, 50), 0.5, 0)))
        func guides(_ runtime: Runtime) throws -> [SceneSetupGuide.Placed] {
            runtime.tick(dt: 0)
            let scene = try #require(runtime.resolved.find(view.id)?.scene)
            return SceneSetupGuide.guides(in: scene, size: Size2(width: 300, height: 200))
        }
        // The cable's off beats the stored on; turned on, the guide stands at the node,
        // turned as it is, whatever the setup stage does to the file.
        #expect(try guides(runtime).isEmpty)
        document.graph.update(mode.id) { $0.inputs["value"] = .bool(true) }
        runtime.update(document: document)
        func expectGuideAtNode(_ runtime: Runtime) throws {
            let shown = try guides(runtime)
            #expect(shown.map(\.id) == [guide])
            let node = Self.origamiNode(SIMD3(5, -3, 2), SIMD3(10, 30, 0), SIMD3(repeating: 3))
            #expect(Self.close(try #require(shown.first).position, SIMD3(node.columns.3.x, node.columns.3.y, node.columns.3.z)))
            #expect(Self.close(simd_float4x4(try #require(shown.first).orientation), simd_float4x4(Self.origamiTurn(SIMD3(10, 30, 0)))))
        }
        try expectGuideAtNode(runtime)

        document.graph.update(offset.id) { $0.inputs = ["x": .number(2), "y": .number(-6), "z": .number(0)] }
        document.graph.update(orientation.id) { $0.inputs = ["x": .number(0), "y": .number(90), "z": .number(-15)] }
        document.graph.update(factor.id) { $0.inputs["value"] = .number(1.5) }
        for (value, axis) in [(5.0, 5), (3.7, 3), (-0.5, 0), (-1, 2), (7, 2), (1, 1), (5.999999, 2), (-0.999999, 2)] {
            document.graph.update(up.id) { $0.inputs["value"] = .number(value) }
            runtime.update(document: document)
            #expect(Self.close(try world(runtime), origami(SIMD3(2, -6, 0), SIMD3(0, 90, -15), 1.5, axis)), "Up Axis \(value)")
        }

        document.graph.update(up.id) { $0.inputs["value"] = .number(4) }
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        #expect(Self.close(try world(Runtime(document: reopened)), origami(SIMD3(2, -6, 0), SIMD3(0, 90, -15), 1.5, 4)))
        // The Setup switch and the cable into it come back editable, and so does the guide.
        #expect(reopened.graph.connections.contains { $0.from == PortRef(node: mode.id, port: "value") && $0.to == setupPort })
        let stored = try #require(reopened.screen.flattened.first { $0.id == view.id }?.scene?.object(guide))
        #expect(stored.values["setup"] == .bool(true))
        try expectGuideAtNode(Runtime(document: reopened))
    }

    /// A literal Setup on a 3D Group and on the 3D Model inside it: each guide stands at its
    /// SceneKit node, turned as the node is in the world and not scaled by it, while the
    /// file lands where it did; a disabled group shows no guide for itself or what it holds,
    /// and the switch reopens editable.
    @Test func literalSetupShowsAGuideAtEachEnabledNode() throws {
        func imported(enabled: Bool) throws -> (PaperModel.Document, Layer, OrigamiGraph) {
            var b = Builder()
            var graph = OrigamiGraph(data: Data(), assets: ["5.obj": try Self.cube])
            graph.resourceNames[5] = "5.obj"
            graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
            var rig = Self.groupPatch(&b, "Rig", ports: 20, position: SIMD3(10, 20, -5), rotation: SIMD3(30, 45, 0),
                                      scale: SIMD3(2, 2, 2))
            rig.inputs += [Port(id: 24, name: "Enable", defaultValue: .bool(enabled), type: 5, tag: 1),
                           Port(id: 25, name: "Setup", defaultValue: .bool(true), type: 5, tag: 14258)]
            graph.patches[Self.group] = rig
            var model = Self.modelPatch(&b, position: SIMD3(4, 6, -2), rotation: SIMD3(0, 90, 0))
            model.inputs.append(Port(id: 40, name: "Setup", defaultValue: .bool(true), type: 5, tag: 14258))
            graph.patches[Self.model] = model
            graph.patchOrder = [Self.scene, Self.group, Self.model]
            Self.sceneLayer(&graph)
            let (view, cables) = try Self.imported(&graph, .node(Self.scene, [.node(Self.group, [.node(Self.model, [])])]), &b)
            #expect(cables.isEmpty && graph.generated.isEmpty && !graph.warnings.contains { $0.contains("Setup") })
            return (try Self.document(graph, view: view, extra: [], cables: cables), view, graph)
        }
        let (document, view, graph) = try imported(enabled: true)
        let rig = try #require(graph.scene3D.placed[Self.group]?.guide)
        let node = try #require(graph.scene3D.placed[Self.model]?.guide)
        let contents = try #require(graph.scene3D.placed[Self.model]?.model)
        let scene = try #require(document.screen.flattened.first { $0.id == view.id }?.scene)
        // The model's node is a group of its own so its guide leaves out the setup stage.
        #expect(scene.objects.map(\.shape) == [.group, .group, .model])
        #expect(scene.object(rig)?.values["setup"] == .bool(true) && scene.object(node)?.values["setup"] == .bool(true))
        #expect(scene.object(contents)?.values["setup"] == nil && scene.object(contents)?.parentID == node)
        let rigNode = Self.origamiNode(SIMD3(10, 20, -5), SIMD3(30, 45, 0), SIMD3(2, 2, 2))
        let modelNode = rigNode * Self.origamiNode(SIMD3(4, 6, -2), SIMD3(0, 90, 0), SIMD3(repeating: 3))
        #expect(Self.close(try #require(SceneSpace(scene)[contents]).world, modelNode * Self.cubeContents))

        let guides = SceneSetupGuide.guides(in: scene, size: Size2(width: 300, height: 200))
        #expect(guides.map(\.id) == [rig, node])
        let turns = [Self.origamiTurn(SIMD3(30, 45, 0)), Self.origamiTurn(SIMD3(30, 45, 0)) * Self.origamiTurn(SIMD3(0, 90, 0))]
        for (guide, (place, turn)) in zip(guides, zip([rigNode, modelNode], turns)) {
            #expect(Self.close(guide.position, SIMD3(place.columns.3.x, place.columns.3.y, place.columns.3.z)))
            #expect(Self.close(simd_float4x4(guide.orientation), simd_float4x4(turn)))
        }

        // Switched off in the Inspector, saved and reopened: only the model's guide is left.
        var edited = document
        edited.screen.children[0].scene?.set(.bool(false), for: SceneUse.Key(object: rig, input: "setup"))
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(edited))
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        let resolved = try #require(runtime.resolved.find(view.id)?.scene)
        #expect(SceneSetupGuide.guides(in: resolved, size: Size2(width: 300, height: 200)).map(\.id) == [node])

        let (disabled, hiddenView, _) = try imported(enabled: false)
        let hidden = try #require(disabled.screen.flattened.first { $0.id == hiddenView.id }?.scene)
        #expect(SceneSetupGuide.guides(in: hidden, size: Size2(width: 300, height: 200)).isEmpty)
    }

    /// A cabled Scale Factor under a live Rotation: the literal Up Axis folds into one
    /// turn, Offset stays on the group the factor scales, and the model keeps its size.
    @Test func cabledScaleFactorInsideALiveNode() throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: ["5.obj": try Self.cube])
        graph.resourceNames[5] = "5.obj"
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        graph.patches[Self.model] = Self.modelPatch(&b, position: SIMD3(1, 1, 1), rotation: .zero)
        graph.patchOrder = [Self.scene, Self.model]
        graph.connections = [(9, 90, Self.model, 33), (11, 110, Self.model, 38)]
        Self.sceneLayer(&graph)
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, [.node(Self.model, [])]), &b)
        let record = try #require(graph.scene3D.placed[Self.model])
        let group = try #require(record.setupOffset)
        #expect(record.setupPitch == nil && record.setupUp == nil)
        #expect(view.scene?.object(group)?.values["scale"] == .number(2))
        #expect(PatchRegistry.scenePorts(try #require(view.scene).entries, selecting: [SceneUse.portID(object: group, "scale")]).count == 1)

        let turn = PatchNode(kind: "vector3D", inputs: ["x": .number(-25), "y": .number(60), "z": .number(10)])
        let factor = PatchNode(kind: "value", inputs: ["value": .number(0.25)])
        var document = try Self.document(graph, view: view, extra: [turn, factor], cables: cables + [
            Connection(from: .init(node: turn.id, port: "vector"), to: try #require(graph.routedInputs[Self.model]?[33])),
            Connection(from: .init(node: factor.id, port: "value"), to: try #require(graph.routedInputs[Self.model]?[38])),
        ])
        let model = try #require(record.model)
        func world(_ document: PaperModel.Document) throws -> simd_float4x4 {
            let runtime = Runtime(document: document)
            runtime.tick(dt: 0)
            let scene = try #require(runtime.resolved.find(view.id)?.scene)
            return try #require(SceneSpace(scene)[model]).world
        }
        func origami(_ factor: Float) -> simd_float4x4 {
            Self.origamiNode(SIMD3(1, 1, 1), SIMD3(-25, 60, 10), SIMD3(repeating: 3))
                * Self.origamiContents(offset: SIMD3(1, 2, 3), orientation: .zero, factor: factor, up: 4)
        }
        #expect(Self.close(try world(document), origami(0.25)))
        document.graph.update(factor.id) { $0.inputs["value"] = .number(3) }
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        #expect(Self.close(try world(reopened), origami(3)))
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

    /// A model whose file comes from a holder keeps whichever file's own size and origin:
    /// the one it was imported with, and another switched to live, after a reopen, and back.
    @Test func cabledModelFileKeepsEachFilesOwnSizeThroughSwitchesAndReopens() throws {
        // The cube fixture halved toward its lowest corner: two units across, 98–100, 48–50, -1–1.
        let half = String(decoding: try Self.cube, as: UTF8.self).split(separator: "\n").map { line -> String in
            let parts = line.split(separator: " ")
            guard parts.first == "v", parts.count == 4, let x = Double(parts[1]), let y = Double(parts[2]), let z = Double(parts[3])
            else { return String(line) }
            return "v \(98 + (x - 98) / 2) \(48 + (y - 48) / 2) \(z / 2)"
        }.joined(separator: "\n")
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: ["5.obj": try Self.cube, "6.obj": Data(half.utf8)])
        graph.resourceNames[5] = "5.obj"
        graph.resourceNames[6] = "6.obj"
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        graph.patches[Self.holder] = .init(builtin: 4001, prototype: "builtin.model3d", name: "robot",
                                           inputs: [Port(id: 40, name: "", defaultTable: Self.modelValue(&b, 5), type: 29, tag: 1)],
                                           outputs: [Port(id: 41, name: "", type: 29, tag: 2)])
        // Origami's Y is down: the node stands at (-100, -50, 0), so the cube's file center is the origin.
        graph.patches[Self.model] = .init(builtin: 14001, prototype: "builtin.layer.model3d", name: "Robot", inputs: [
            Port(id: 31, name: "Model", defaultTable: Self.modelValue(&b, 0), type: 29, tag: 15086),
            Self.vectorPort(&b, 32, "Position", tag: 2, SIMD3(-100, 50, 0)),
        ], outputs: [])
        graph.patchOrder = [Self.scene, Self.holder, Self.model]
        graph.connections = [(Self.holder, 41, Self.model, 31)]
        Self.sceneLayer(&graph)
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, [.node(Self.model, [])]), &b)
        #expect(!graph.warnings.contains { $0.contains("couldn’t be read") || $0.contains("comes from a cable") })
        let contents = try #require(graph.scene3D.placed[Self.model]?.model)
        let object = try #require(view.scene?.object(contents))
        #expect(object.model == "5.obj" && object.keepsFileUnits)
        #expect(object.values["x"] == .number(-100) && object.values["y"] == .number(-50) && object.values["scale"] == nil)

        let holder = try #require(graph.nodes[Self.holder])
        var doc = try Self.document(graph, view: view, extra: [holder], cables: cables + [
            Connection(from: .init(node: holder.id, port: "value"), to: try #require(graph.routedInputs[Self.model]?[31])),
        ])
        func open() throws -> PrototypeHost {
            let data = try DocumentPackage(document: doc, assets: graph.assets).archived()
            return try PrototypeHost(package: DocumentPackage(archive: data), sendsRequests: false)
        }
        func picked(_ point: SIMD3<Float>, in host: PrototypeHost) throws -> String? {
            let scene = try #require(host.runtime.resolved.find(view.id)?.scene)
            let size = Size2(width: 300, height: 200)
            let spot = try #require(SceneMath.screenPoint(point, in: scene, size: size))
            return SceneSpace(scene).pick(spot, size: size, models: host.runtime.sceneModels)?.id
        }
        /// The cube: four units round the origin. The half: two units, from (-2, -2, -1) to (0, 0, 1).
        func showsCube(_ host: PrototypeHost) throws {
            #expect(try picked(SIMD3(0, 0, 2), in: host) == contents)
            #expect(try picked(SIMD3(1.6, 1.6, 2), in: host) == contents)
            #expect(try picked(SIMD3(3, 0, 0), in: host) == nil)
        }
        func showsHalf(_ host: PrototypeHost) throws {
            #expect(try picked(SIMD3(-1, -1, 1), in: host) == contents)
            #expect(try picked(SIMD3(1, 1, 2), in: host) == nil)
            #expect(try picked(SIMD3(-1.6, 0.6, 1), in: host) == nil)
        }
        func choose(_ file: String, in host: PrototypeHost) {
            doc.graph.update(holder.id) { $0.inputs["value"] = .text(file) }
            host.update(document: doc)
            host.step(dt: 0)
        }
        let host = try open()
        try showsCube(host)
        choose("6.obj", in: host)
        try showsHalf(host)
        try showsHalf(try open())
        choose("5.obj", in: host)
        try showsCube(host)
        try showsCube(try open())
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
        // Pitching after yawing tilts Origami's horizon; Camera Roll carries the tilt.
        let roll = Self.origamiRoll(SIMD3(-15, 20, 0))
        #expect(abs(roll) > 1 && abs(scene.number("cameraRoll") - roll) < 1e-6)
        #expect(Self.close(SceneMath.view(of: scene), Self.origamiCameraView(SIMD3(30, 40, 120), SIMD3(-15, 20, 0))))
        #expect(!graph.warnings.contains { $0.contains("rolled") || $0.contains("level") })
    }

    /// A rolled literal camera, upright or upside down, is SceneKit's: the render's view,
    /// the projection and the picking ray all turn with it. Editing Camera Roll turns it as
    /// Origami's Z would, and what is saved reopens the same.
    @Test(arguments: [[-15.0, 20, 35], [120, 30, 10], [0, 0, -90]])
    func rolledCameraMatchesSceneKitAndReopens(rotation: [Double]) throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: [:])
        let turn = SIMD3(rotation[0], rotation[1], rotation[2]), place = SIMD3<Double>(30, 40, 120)
        graph.patches[Self.scene] = Self.scenePatch(&b, position: place, rotation: turn)
        graph.patchOrder = [Self.scene]
        Self.sceneLayer(&graph)
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, []), &b)
        let scene = try #require(view.scene)
        let eye = SIMD3<Float>(place), size = Size2(width: 300, height: 200)
        #expect(abs(scene.number("cameraRoll") - Self.origamiRoll(turn)) < 1e-6)
        #expect(Self.close(SceneMath.view(of: scene), Self.origamiCameraView(eye, SIMD3<Float>(turn))))
        #expect(!graph.warnings.contains { $0.contains("rolled") || $0.contains("level") || $0.contains("straight up") })
        // A point up and to the right of Origami's view shows up and to the right, and the
        // picking ray through it reaches it.
        let camera = Self.origamiCameraView(eye, SIMD3<Float>(turn)).inverse
        let point = (camera * SIMD4(20, 10, -100, 1))
        let spot = try #require(SceneMath.screenPoint(SIMD3(point.x, point.y, point.z), in: scene, size: size))
        #expect(spot.x > 150 && spot.y < 100)
        let ray = try #require(SceneSpace(scene).direction(at: spot, size: size))
        #expect(Self.close(ray, simd_normalize(SIMD3(point.x, point.y, point.z) - eye), 1e-4))

        var document = try Self.document(graph, view: view, extra: [], cables: cables)
        document.screen.update(view.id) { $0.scene?.values["cameraRoll"] = .number(scene.number("cameraRoll") + 15) }
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        let runtime = Runtime(document: reopened)
        runtime.tick(dt: 0)
        let edited = try #require(runtime.resolved.find(view.id)?.scene)
        let rolled = SIMD3<Float>(Float(turn.x), Float(turn.y), Float(turn.z) + 15)
        #expect(Self.close(SceneMath.view(of: edited), Self.origamiCameraView(eye, rolled)))
    }

    /// Exercise the actual resource map and importer cable pass. Image IDs can be
    /// stored as IMAGE or INTEGER, and need not fit exactly in a Double.
    private static func environmentArchive() -> Data {
        var b = Builder()
        let root = b.file([2, 4])
        let sky: UInt64 = 9_007_199_254_740_993
        let resources = b.vector(2)
        b.link(b.slot(root, 2), resources)
        for (index, item) in [(sky, "Sky.hdr"), (UInt64(42), "Studio.exr")].enumerated() {
            let resource = b.table(9, [0, 1, 8])
            b.link(resources + 4 * (index + 1), resource)
            b.number(b.slot(resource, 0), item.0, 8)
            b.number(b.slot(resource, 1), 7, 1)
            let name = b.string(item.1)
            b.link(b.slot(resource, 8), name)
        }
        let graph = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), graph)
        let tree = hierarchy(&b, .node(0, [.node(scene, [])]))
        b.link(b.slot(graph, 3), tree)
        let patches = b.vector(3)
        b.link(b.slot(graph, 9), patches)
        func patch(_ id: UInt64, _ name: String, _ inputs: Int) -> Int {
            let node = b.table(7, id == scene ? [0, 1, 4, 5] : [0, 1, 4, 5, 6])
            b.link(patches + 4 * Int(id), node)
            b.number(b.slot(node, 0), id, 8)
            b.number(b.slot(node, 1), id == scene ? 14000 : 4001, 2)
            let label = b.string(name)
            b.link(b.slot(node, 4), label)
            let ports = b.vector(inputs)
            b.link(b.slot(node, 5), ports)
            if id != scene {
                let outputs = b.vector(1)
                b.link(b.slot(node, 6), outputs)
                port(outputs + 4, id * 10 + 1, id == 2 ? 7 : 5)
            }
            return ports
        }
        func port(_ offset: Int, _ id: UInt64, _ type: UInt64, tag: UInt64 = 0, literal: (UInt64, UInt64)? = nil) {
            let entry = b.table(5, literal == nil ? [0, 1, 3] : [0, 1, 3, 4])
            b.link(offset, entry)
            b.number(b.slot(entry, 0), id, 8)
            b.number(b.slot(entry, 1), tag, 8)
            let info = OrigamiFixture.typeInfo(&b, type: type)
            b.link(b.slot(entry, 3), info)
            if let (kind, value) = literal {
                let field = kind == 5 ? 6 : 7
                let table = b.table(8, [0, field])
                b.link(b.slot(entry, 4), table)
                b.number(b.slot(table, 0), kind, 1)
                b.number(b.slot(table, field), value, kind == 5 ? 1 : 8)
            }
        }
        let inputs = patch(scene, "Scene", 3)
        port(inputs + 4, 10, 7, tag: 14202, literal: (7, 42))
        port(inputs + 8, 11, 5, tag: 14201)
        port(inputs + 12, 12, 5, tag: 14204, literal: (5, 1))
        port(patch(2, "Sky", 1) + 4, 20, 7, literal: (6, sky))
        port(patch(3, "Lights", 1) + 4, 30, 5, literal: (5, 1))
        let cables = b.vector(2)
        b.link(b.slot(graph, 10), cables)
        OrigamiFixture.cable(&b, vector: cables, index: 0, from: (2, 21), to: (scene, 10))
        OrigamiFixture.cable(&b, vector: cables, index: 1, from: (3, 31), to: (scene, 11))
        return OrigamiFixture.zip([
            ("Sky.diamond/graph", b.data),
            ("Sky.diamond/resources/\(sky).hdr", SceneEnvironmentTests.redOverBlue),
            ("Sky.diamond/resources/\(sky).png", SceneTextureTests.redOverBlue),
            ("Sky.diamond/resources/42.exr", Data("unreadable".utf8)),
        ])
    }

    @Test func environmentImageTracksEditsAcrossLightingChangesAndReopen() throws {
        let imported = try OrigamiImport.load(Self.environmentArchive())
        var package = imported.package
        let view = try #require(package.document.screen.children.first { $0.scene != nil })
        let sky = try #require(package.document.graph.nodes.first { $0.name == "Sky" })
        let lights = try #require(package.document.graph.nodes.first { $0.name == "Lights" })
        let runtime = Runtime(document: package.document)
        func resolved(_ runtime: Runtime) throws -> SceneUse {
            runtime.update(document: package.document)
            runtime.tick(dt: 0)
            return try #require(runtime.resolved.find(view.id)?.scene)
        }
        let initial = try resolved(runtime)
        #expect(initial.environmentFile == "9007199254740993.hdr")
        #expect(initial.value("backdrop") == .bool(true))
        #expect(initial.number("environmentIntensity") == 1)
        package.document.graph.update(lights.id) { $0.inputs["value"] = .bool(false) }
        let dark = try resolved(runtime)
        #expect(dark.number("environmentIntensity") == 0)
        #expect(dark.value("backdrop") == .bool(false))
        package.document.graph.update(sky.id) { $0.inputs["value"] = .text("9007199254740993.png") }
        package = try DocumentPackage(archive: package.archived())
        let reopened = Runtime(document: package.document)
        #expect(try resolved(reopened).value("backdrop") == .bool(false))
        package.document.graph.update(lights.id) { $0.inputs["value"] = .bool(true) }
        let bright = try resolved(reopened)
        #expect(bright.environmentFile == "9007199254740993.png")
        #expect(bright.value("backdrop") == .bool(true))
        #expect(bright.number("environmentIntensity") == 1)
        package.document.graph.update(sky.id) { $0.inputs["value"] = .text("") }
        #expect(try resolved(reopened).environmentFile == nil)
        let node = try #require(package.document.graph.viewNode(layer: view.id))
        package.document.graph.disconnect(input: .init(node: node.id, port: SceneUse.portID("environment")))
        #expect(try resolved(reopened).environmentFile == "42.exr")
        #expect(package.assets["42.exr"] == Data("unreadable".utf8))
    }

    @Test func liveLensFollowsProjectionAndResizedViewport() throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        graph.patchOrder = [Self.scene]
        graph.connections = [(8, 80, Self.scene, 14), (9, 90, Self.scene, 11)]
        Self.sceneLayer(&graph)
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, []), &b)
        let field = PatchNode(kind: "value", inputs: ["value": .number(90)])
        let mode = PatchNode(kind: "value", inputs: ["value": .number(0)])
        var document = try Self.document(graph, view: view, extra: [field, mode], cables: cables + [
            Connection(from: .init(node: field.id, port: "value"), to: try #require(graph.routedInputs[Self.scene]?[14])),
            Connection(from: .init(node: mode.id, port: "value"), to: try #require(graph.routedInputs[Self.scene]?[11])),
        ])
        func projectedX(_ runtime: Runtime, z: Float) throws -> Double {
            runtime.tick(dt: 0)
            let layer = try #require(runtime.resolved.find(view.id))
            let scene = try #require(layer.scene)
            #expect(Self.close(SceneMath.cameraPosition(of: scene), SIMD3(0, 0, 100)))
            let point = try #require(SceneMath.screenPoint(SIMD3(25, 0, z), in: scene, size: layer.size))
            return point.x
        }
        let runtime = Runtime(document: document)
        // 90° across 300 points, at depths 100 and 50.
        #expect(try abs(projectedX(runtime, z: 0) - 187.5) < 0.001)
        #expect(try abs(projectedX(runtime, z: 50) - 225) < 0.001)
        document.graph.update(mode.id) { $0.inputs["value"] = .number(1) }
        runtime.update(document: document)
        // Now the same 90 means a 180-unit width, irrespective of depth.
        #expect(try abs(projectedX(runtime, z: 50) - (150 + 300 * 25.0 / 180)) < 0.001)
        document.graph.update(field.id) { $0.inputs["value"] = .number(100) }
        document.screen.update(view.id) { $0.set(.size, .size(Size2(width: 200, height: 400))) }
        runtime.update(document: document)
        #expect(try abs(projectedX(runtime, z: 0) - 150) < 0.001)
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        #expect(try abs(projectedX(Runtime(document: reopened), z: 50) - 150) < 0.001)
        document.graph.update(mode.id) { $0.inputs["value"] = .number(0.5) }
        document.graph.update(field.id) { $0.inputs["value"] = .number(90) }
        runtime.update(document: document)
        #expect(try abs(projectedX(runtime, z: 50) - 200) < 0.001)
    }

    @Test(arguments: [true, false])
    func orthographicLensWithOnlyOneCable(fieldCabled: Bool) throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches[Self.scene] = Self.scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero, fieldOfView: 15)
        graph.patchOrder = [Self.scene]
        let port: UInt64 = fieldCabled ? 14 : 11
        if fieldCabled { graph.values[11] = .number(1) }
        graph.connections = [(8, 80, Self.scene, port)]
        Self.sceneLayer(&graph)
        let (view, cables) = try Self.imported(&graph, .node(Self.scene, []), &b)
        let source = PatchNode(kind: "value", inputs: ["value": .number(fieldCabled ? 30 : 1)])
        let document = try Self.document(graph, view: view, extra: [source], cables: cables + [
            Connection(from: .init(node: source.id, port: "value"), to: try #require(graph.routedInputs[Self.scene]?[port])),
        ])
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        let layer = try #require(runtime.resolved.find(view.id))
        let scene = try #require(layer.scene)
        let point = try #require(SceneMath.screenPoint(SIMD3(10, 0, 0), in: scene, size: layer.size))
        #expect(abs(point.x - (fieldCabled ? 200 : 250)) < 0.001)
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
        var document = try Self.document(graph, view: view, extra: [place, aim], cables: cables + [
            Connection(from: .init(node: place.id, port: "vector"), to: try #require(graph.routedInputs[Self.scene]?[12])),
            Connection(from: .init(node: aim.id, port: "vector"), to: try #require(graph.routedInputs[Self.scene]?[13])),
        ])
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        let scene = try #require(runtime.resolved.find(view.id)?.scene)
        let turn = simd_quatf(angle: -10 * .pi / 180, axis: [1, 0, 0]) * simd_quatf(angle: -35 * .pi / 180, axis: [0, 1, 0])
        #expect(Self.close(SceneMath.cameraPosition(of: scene), SIMD3(-20, 15, 60)))
        #expect(Self.close(SceneMath.cameraDirection(of: scene), -turn.act(SIMD3(0, 0, -1)), 1e-4))
        // The horizon tilts with the live Rotation, Z and all, as SceneKit's camera node.
        #expect(Self.close(SceneMath.view(of: scene), Self.origamiCameraView(SIMD3(-20, 15, 60), SIMD3(-10, -35, 0))))
        #expect(!graph.warnings.contains { $0.contains("level") })
        func follows(_ aim: SIMD3<Float>, _ runtime: Runtime) throws {
            runtime.tick(dt: 0)
            let scene = try #require(runtime.resolved.find(view.id)?.scene)
            #expect(Self.close(SceneMath.view(of: scene), Self.origamiCameraView(SIMD3(-20, 15, 60), aim)), "\(aim)")
        }
        for next in [SIMD3<Float>(-10, -35, 25), SIMD3(130, 40, -20), SIMD3(0, 0, 90)] {
            document.graph.update(aim.id) { $0.inputs = ["x": .number(Double(next.x)), "y": .number(Double(next.y)), "z": .number(Double(next.z))] }
            runtime.update(document: document)
            try follows(next, runtime)
        }
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        try follows(SIMD3(0, 0, 90), Runtime(document: reopened))
    }

    /// The 3D Scene's Clipping ports (view_3d_layer.cpp: Near 14210 and Far 14211, both 0.0).
    private static func clippingPatch(_ b: inout Builder, near: Double, far: Double) -> OrigamiGraph.SourcePatch {
        var patch = scenePatch(&b, position: SIMD3(0, 0, 100), rotation: .zero)
        patch.inputs += [Port(id: 15, name: "Near", defaultValue: .number(near), type: 0, tag: 14210),
                         Port(id: 16, name: "Far", defaultValue: .number(far), type: 0, tag: 14211)]
        return patch
    }

    /// A ball of radius 10 at the origin: seen from Origami's default camera at (0, 0, 100),
    /// a ray through the middle meets its front 90 units away and its back 110.
    private static let clippedBall = SceneObject(id: "Ball", name: "Ball", shape: .sphere, values: ["scale": .number(20)])

    /// Literal Near and Far land on Camera Near and Camera Far, and the imported scene clips
    /// and picks as DRView3DLayer's zNear and zFar do: [Near, Far, the distance of the first
    /// hit through the middle, or -1 for none].
    @Test(arguments: [
        [0.0, 0, 90], [80, 0, 90], [95, 0, -1], [0, 85, -1], [0, 105, 90], [120, 0, -1], [-5, 150, 90], [.infinity, 0, 90],
    ])
    func clippingLiteralsClipAndPickLikeSceneKit(_ c: [Double]) throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches[Self.scene] = Self.clippingPatch(&b, near: c[0], far: c[1])
        graph.patchOrder = [Self.scene]
        Self.sceneLayer(&graph)
        let (imported, cables) = try Self.imported(&graph, .node(Self.scene, []), &b)
        let scene = try #require(imported.scene)
        // A non-finite literal is 0, as DRFiniteOrDefault reads it; 0 is left unstored.
        let storedNear: Value? = c[0].isFinite && c[0] != 0 ? .number(c[0]) : nil
        let storedFar: Value? = c[1] != 0 ? .number(c[1]) : nil
        #expect(scene.values["cameraNear"] == storedNear && scene.values["cameraFar"] == storedFar)
        #expect(!graph.warnings.contains { $0.contains("Near") || $0.contains("clips") })
        var view = imported
        view.scene?.objects.append(Self.clippedBall)
        let runtime = Runtime(document: try Self.document(graph, view: view, extra: [], cables: cables))
        runtime.tick(dt: 0)
        let layer = try #require(runtime.resolved.find(view.id))
        let hit = SceneSpace(try #require(layer.scene)).pick(Point2(x: 150, y: 100), size: layer.size)
        if c[2] < 0 {
            #expect(hit == nil, "\(c)")
        } else {
            #expect(hit.map { abs($0.distance - Float(c[2])) < 1e-3 } == true, "\(c)")
        }
    }

    /// Cables into Near and Far drive Camera Near and Camera Far live, through edits of the
    /// cabled values, a negative Near, reopening, and back to the stored Far, still editable,
    /// once its cable is gone. Picking and Project to Screen's In Frame follow every change.
    @Test func cabledNearAndFarFollowLiveAndReopen() throws {
        var b = Builder()
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches[Self.scene] = Self.clippingPatch(&b, near: 0, far: 130)
        graph.patchOrder = [Self.scene]
        graph.connections = [(8, 80, Self.scene, 15), (9, 90, Self.scene, 16)]
        Self.sceneLayer(&graph)
        let (imported, cables) = try Self.imported(&graph, .node(Self.scene, []), &b)
        let node = try #require(graph.nodes[Self.scene])
        let nearPort = try #require(graph.routedInputs[Self.scene]?[15])
        let farPort = try #require(graph.routedInputs[Self.scene]?[16])
        #expect(nearPort == PortRef(node: node.id, port: SceneUse.portID("cameraNear")))
        #expect(farPort == PortRef(node: node.id, port: SceneUse.portID("cameraFar")))
        // The stored Far stays under its cable, as any input's literal does.
        #expect(imported.scene?.values["cameraFar"] == .number(130) && imported.scene?.values["cameraNear"] == nil)
        #expect(!graph.warnings.contains { $0.contains("Near") || $0.contains("clips") })
        var view = imported
        view.scene?.objects.append(Self.clippedBall)
        let near = PatchNode(kind: "value", inputs: ["value": .number(80)])
        let far = PatchNode(kind: "value", inputs: ["value": .number(95)])
        // A world point 115 units ahead of the camera, behind the ball.
        let project = PatchNode(kind: "project3D", inputs: ["target": .text(""), "point": .array([.number(0), .number(0), .number(-15)])],
                                layerID: view.id)
        var document = try Self.document(graph, view: view, extra: [near, far, project], cables: cables + [
            Connection(from: .init(node: near.id, port: "value"), to: nearPort),
            Connection(from: .init(node: far.id, port: "value"), to: farPort),
        ])
        func seen(_ runtime: Runtime) throws -> (hit: Float?, inFrame: Value?) {
            #expect(runtime.settle(within: 0.2))
            let layer = try #require(runtime.resolved.find(view.id))
            return (SceneSpace(try #require(layer.scene)).pick(Point2(x: 150, y: 100), size: layer.size)?.distance,
                    runtime.outputValue(.init(node: project.id, port: "inside")))
        }
        func expect(_ runtime: Runtime, hit: Float?, inFrame: Bool, _ note: String) throws {
            let now = try seen(runtime)
            if let hit {
                #expect(now.hit.map { abs($0 - hit) < 1e-3 } == true, "\(note)")
            } else {
                #expect(now.hit == nil, "\(note)")
            }
            #expect(now.inFrame == .bool(inFrame), "\(note)")
        }
        func send(_ node: PatchNode, _ value: Double) {
            document.graph.update(node.id) { $0.inputs["value"] = .number(value) }
        }
        let runtime = Runtime(document: document)
        try expect(runtime, hit: 90, inFrame: false, "80 to 95")
        send(far, 120)
        runtime.update(document: document)
        try expect(runtime, hit: 90, inFrame: true, "80 to 120")
        send(near, 112)
        runtime.update(document: document)
        try expect(runtime, hit: nil, inFrame: true, "112 to 120")
        send(near, -5)
        send(far, 85)
        runtime.update(document: document)
        try expect(runtime, hit: nil, inFrame: false, "a negative Near is 1: 1 to 85")
        send(near, 0)
        send(far, 0)
        runtime.update(document: document)
        try expect(runtime, hit: 90, inFrame: true, "both 0: Tango's own range")
        send(near, 112)
        send(far, 120)
        let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        try expect(Runtime(document: reopened), hit: nil, inFrame: true, "reopened, 112 to 120")
        // Without its cable, Far is the stored 130 again (not SceneKit's 100 for an unset
        // Far, which would leave the point out of frame), and editing it acts at once.
        send(near, 80)
        document.graph.disconnect(input: farPort)
        runtime.update(document: document)
        try expect(runtime, hit: 90, inFrame: true, "80 to the stored 130")
        document.screen.update(view.id) { $0.scene?.values["cameraFar"] = .number(50) }
        runtime.update(document: document)
        try expect(runtime, hit: nil, inFrame: false, "Far 50 is not past Near 80: 80 to 81")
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
