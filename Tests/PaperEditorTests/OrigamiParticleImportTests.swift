import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiParticleImportTests {
    typealias Port = OrigamiGraph.SourcePort

    private func source(_ values: [String: Value]) -> (OrigamiGraph, UInt64, [String: UInt64]) {
        let names = [
            "Enable", "Position", "Size Range", "Size Delta", "Image", "Color Start", "Color End",
            "Opacity", "Lifetime", "Birthrate", "Velocity", "Velocity Variance", "Angle", "Angle Range",
            "Acceleration", "Random Seed", "Scale", "Blend Mode", "Effects",
        ]
        var ports: [Port] = []
        var ids: [String: UInt64] = [:]
        for (index, name) in names.enumerated() {
            let id = UInt64(100 + index)
            ids[name] = id
            ports.append(Port(id: id, name: name, defaultValue: values[name] ?? .number(0)))
        }
        var graph = OrigamiGraph(data: Data(), assets: [:])
        let patchID: UInt64 = 10
        let layer = Layer(name: "Particle System", kind: .view)
        graph.patches[patchID] = .init(builtin: 7005, prototype: "builtin.layer.particle", name: "Particle System", inputs: ports, outputs: [], position: nil)
        graph.patchOrder = [patchID]
        graph.layers[patchID] = layer
        var node = PatchNode.view(of: layer.id)
        node.position = Point2(x: 200, y: 100)
        graph.nodes[patchID] = node
        for (name, value) in values { if let id = ids[name] { graph.values[id] = value } }
        return (graph, patchID, ids)
    }

    @Test func particleInputsBecomeEditableSettingsAndKeepRoutes() throws {
        let values: [String: Value] = [
            "Enable": .bool(true), "Position": .point(Point2(x: 10, y: 20)),
            "Size Range": .number(0.25), "Size Delta": .number(0.05),
            "Color Start": .color(ColorValue(red: 1, green: 0, blue: 0, alpha: 1)),
            "Color End": .color(ColorValue(red: 0, green: 0, blue: 1, alpha: 0)),
            "Opacity": .number(0.5), "Lifetime": .number(4), "Birthrate": .number(30),
            "Velocity": .number(120), "Velocity Variance": .number(10),
            "Angle": .number(0), "Angle Range": .number(5),
            "Acceleration": .point(Point2(x: 2, y: 50)), "Random Seed": .number(-1),
            "Scale": .number(2), "Blend Mode": .number(0),
        ]
        var (graph, patchID, ids) = source(values)
        try graph.prepareMedia()

        let controls = try #require(graph.generated.first { $0.kind == "origamiParticleSettings" })
        #expect(controls.inputs["birthrate"] == .number(30))
        #expect(controls.inputs["lifetime"] == .number(4))
        #expect(controls.inputs["velocity"] == .number(120))
        #expect(controls.inputs["velocityVariance"] == .number(10))
        #expect(controls.inputs["angle"] == .number(0))
        #expect(controls.inputs["angleRange"] == .number(5))
        #expect(controls.inputs["acceleration"] == .point(Point2(x: 2, y: 50)))
        #expect(controls.inputs["sizeRange"] == .number(0.25))
        #expect(controls.inputs["sizeDelta"] == .number(0.05))
        #expect(controls.inputs["colorStart"] == .color(ColorValue(red: 1, green: 0, blue: 0, alpha: 1)))
        #expect(controls.inputs["colorEnd"] == .color(ColorValue(red: 0, green: 0, blue: 1, alpha: 0)))
        #expect(controls.inputs["randomSeed"] == .number(-1))
        #expect(controls.inputs["scale"] == .number(2))

        let layer = try #require(graph.layers[patchID])
        let emitter = try #require(layer.scene?.origamiParticle)
        #expect(emitter.settings.lifetime == 4)
        #expect(emitter.settings.birthrate == 30)
        #expect(emitter.settings.velocityVariance == 10)
        #expect(emitter.settings.accelerationY == 50)
        #expect(emitter.settings.sizeRange == 0.25)
        #expect(emitter.settings.sizeDelta == 0.05)
        #expect(emitter.settings.colorEnd.blue == 1 && emitter.settings.colorEnd.alpha == 0)
        #expect(emitter.settings.randomSeed == -1)
        #expect(graph.warnings.contains { $0.contains("editable particle emitter") })
        #expect(!graph.warnings.contains { $0.contains("3D particle emitter") })

        let routes: [(String, String)] = [
            ("Birthrate", "birthrate"), ("Lifetime", "lifetime"), ("Velocity", "velocity"),
            ("Velocity Variance", "velocityVariance"), ("Angle", "angle"), ("Angle Range", "angleRange"),
            ("Acceleration", "acceleration"), ("Size Range", "sizeRange"), ("Size Delta", "sizeDelta"),
            ("Color Start", "colorStart"), ("Color End", "colorEnd"), ("Random Seed", "randomSeed"), ("Scale", "scale"),
        ]
        for (name, port) in routes {
            let id = try #require(ids[name])
            let route = try #require(graph.routedInputs[patchID]?[id])
            #expect(route.node == controls.id && route.port == port, "\(name)")
        }

        let clock = try #require(graph.generated.first { $0.kind == "time" })
        #expect(clock.name == "Particle clock \(emitter.object.id)")
        let node = try #require(graph.nodes[patchID])
        var cables: [Connection] = []
        try graph.connectMedia(screen: Layer(kind: .screen), cables: &cables)
        let scatter = SceneUse.portID(object: emitter.object.id, "scatterMask")
        let time = SceneUse.portID(object: emitter.object.id, "time")
        #expect(cables.contains { $0.from == PortRef(node: controls.id, port: "settings") && $0.to == PortRef(node: node.id, port: scatter) })
        #expect(cables.contains { $0.from == PortRef(node: clock.id, port: "time") && $0.to == PortRef(node: node.id, port: time) })
    }

    @Test func particleSceneKeepsItsLayerBlendMode() throws {
        var (graph, id, ports) = source(["Blend Mode": .number(16)])
        try graph.createNodes()
        try graph.prepareMedia()
        let layer = try #require(graph.layers[id])
        #expect(layer.value(.blendMode) == .number(16))
        #expect(layer.applicable.contains(.blendMode))
        let blend = try #require(ports["Blend Mode"])
        #expect(graph.ports[id]?[blend] == "blendMode")
        #expect(!graph.warnings.contains { $0.contains("Blend Mode") })
    }

    @Test func runtimeDrivesTimeAndEditedSettingsIntoTheResolvedScene() throws {
        var (graph, patchID, _) = source([
            "Lifetime": .number(4), "Birthrate": .number(30), "Velocity": .number(120),
        ])
        try graph.prepareMedia()
        let controls = try #require(graph.generated.first { $0.kind == "origamiParticleSettings" })
        let clock = try #require(graph.generated.first { $0.kind == "time" })
        var cables: [Connection] = []
        try graph.connectMedia(screen: Layer(kind: .screen), cables: &cables)
        let layer = try #require(graph.layers[patchID])
        let document = Document(
            screen: Layer(kind: .screen, children: [layer]),
            graph: Graph(nodes: Array(graph.nodes.values) + [controls, clock], connections: cables)
        )
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1)
        let resolved = try #require(runtime.resolved.find(layer.id))
        #expect(resolved.size == .zero)
        let emitter = try #require(resolved.scene?.origamiParticle)
        #expect(emitter.time > 0)
        #expect(emitter.settings.lifetime == 4)
        #expect(emitter.settings.birthrate == 30)
        #expect(emitter.settings.velocity == 120)

        var edited = document
        edited.graph.update(controls.id) { $0.inputs["velocity"] = .number(300) }
        runtime.update(document: edited)
        runtime.tick(dt: 0)
        let updated = try #require(runtime.resolved.find(layer.id)?.scene?.origamiParticle)
        #expect(updated.settings.velocity == 300)
    }

    // Point TANGO_ORIGAMI_EXAMPLES at Origami's WelcomeWindowExternal directory.
    @Test(.enabled(if: Foundation.ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"] != nil))
    func componentParticlesImportsWithItsLifetimeAndControls() throws {
        let path = try #require(Foundation.ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"])
        let url = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("Component_Particles.origami")
        let result = try OrigamiImport.load(Data(contentsOf: url))
        func find(_ layer: Layer) -> Layer? {
            if layer.name == "Particle System" { return layer }
            for child in layer.children { if let found = find(child) { return found } }
            return nil
        }
        let layer = try #require(find(result.package.document.screen))
        #expect(layer.value(.size) == .size(.zero))
        let emitter = try #require(layer.scene?.origamiParticle)
        #expect(emitter.settings.lifetime == 4)
        #expect(emitter.settings.birthrate == 50)
        #expect(emitter.settings.velocity == 150)
        #expect(emitter.settings.angle == 275)
        #expect(emitter.settings.angleRange == 30)
        #expect(emitter.settings.accelerationY == 150)
        #expect(emitter.settings.sizeRange == 2)
        #expect(emitter.settings.sizeDelta == -0.2)
        #expect(result.warnings.contains { $0.contains("editable particle emitter") })
        #expect(!result.warnings.contains { $0.contains("3D particle emitter") })
        let controls = try #require(result.package.document.graph.nodes.first { $0.kind == "origamiParticleSettings" })
        #expect(controls.inputs["lifetime"] == .number(4))
        let connections = result.package.document.graph.connections
        #expect(connections.contains { $0.to.port == SceneUse.portID(object: emitter.object.id, "scatterMask") })
        #expect(connections.contains { $0.to.port == SceneUse.portID(object: emitter.object.id, "time") })
    }
}
