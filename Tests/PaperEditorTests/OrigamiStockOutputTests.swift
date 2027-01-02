import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

extension OrigamiFixture {
    static func stockFolders() throws -> [String: URL] {
        let path = try #require(ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"])
        let root = URL(fileURLWithPath: path, isDirectory: true)
        var folders: [String: URL] = [:]
        let files = FileManager.default
        for library in try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where library.pathExtension == "origami-system" {
            let patches = library.appendingPathComponent("patches")
            for folder in try files.contentsOfDirectory(at: patches, includingPropertiesForKeys: nil)
                where folder.pathExtension == "diamond" {
                let name = folder.deletingPathExtension().lastPathComponent
                try #require(folders[name] == nil, "Duplicate component: \(name)")
                folders[name] = folder
            }
        }
        folders["origami.LiquidGlass"] = root.appendingPathComponent("origami.origami-system/LiquidGlass.diamond")
        return folders
    }

    static func stock(_ name: String) throws -> (OrigamiGraph, PaperModel.Document) {
        let folders = try stockFolders()
        let folder = try #require(folders[name], "Missing stock component: \(name)")
        return try stock(in: folder)
    }

    /// The root Value patch `stock(in:drivingInputs:)` cables into the published input at
    /// `index`, in the order the definition declares them, and its two ports.
    static func stockDriver(_ index: Int) -> (patch: UInt64, input: UInt64, output: UInt64) {
        (1_000_000 + UInt64(index), 2_000_000 + 2 * UInt64(index), 2_000_001 + 2 * UInt64(index))
    }

    // Importing the definition as the root misses the instance's published ports.
    // Link a one-instance document to the original tables, including its dependencies,
    // so the component body, values, resources and port IDs stay exactly as shipped.
    // `drivingInputs` also cables a root Value patch into every published input, typed and
    // valued as that input's own TypeInfo and default, as a person wiring the instance would.
    static func stock(in folder: URL, drivingInputs: Bool = false) throws -> (OrigamiGraph, PaperModel.Document) {
        let input = OrigamiFlatbuffer(data: try Data(contentsOf: folder.appendingPathComponent("graph")))
        let file = try input.reference(0)
        let definition = try #require(try input.table(file, 4))
        let builtin = try input.scalar(definition, 1, 2)
        var b = Builder()
        var links: [(Int, Int)] = []
        func references(_ parent: Int, _ fields: [Int]) throws -> [Int: Int] {
            var result: [Int: Int] = [:]
            for field in fields { result[field] = try input.table(parent, field) }
            return result
        }
        let resources = try references(file, [2, 5, 6, 9, 10, 11, 12, 13, 15])
        let root = b.file([4, 14] + resources.keys,
                          version: Int32(truncatingIfNeeded: try input.scalar(file, 1, 4)),
                          compatibility: Int32(truncatingIfNeeded: try input.scalar(file, 0, 4)))
        for (field, target) in resources { links.append((b.slot(root, field), target)) }
        let graph = b.table(12, drivingInputs ? [0, 3, 9, 10, 11] : [0, 3, 9, 11])
        b.link(b.slot(root, 4), graph)
        b.number(b.slot(graph, 0), 1, 8)
        b.number(b.slot(graph, 11), 1, 2) // ROOT
        let hierarchy = b.table(3, [1])
        b.link(b.slot(graph, 3), hierarchy)
        let children = b.vector(builtin == 7000 ? 1 : 0)
        b.link(b.slot(hierarchy, 1), children)
        if builtin == 7000 {
            let layer = b.table(3, [0])
            b.link(children + 4, layer)
            b.number(b.slot(layer, 0), 42, 8)
        }
        let published = drivingInputs ? try input.vector(definition, 5) : []
        let patches = b.vector(1 + published.count)
        b.link(b.slot(graph, 9), patches)
        let ports = try references(definition, [2, 4, 5, 6, 13])
        let instance = b.table(14, [0, 1, 11] + ports.keys)
        b.link(patches + 4, instance)
        b.number(b.slot(instance, 0), 42, 8)
        b.number(b.slot(instance, 1), builtin, 2)
        b.number(b.slot(instance, 11), 5, 2) // COMPONENT_INSTANCE
        for (field, target) in ports { links.append((b.slot(instance, field), target)) }
        if drivingInputs {
            let cables = b.vector(published.count)
            b.link(b.slot(graph, 10), cables)
            let instancePorts = try Set((published + input.vector(definition, 6)).map { try input.scalar($0, 0, 8) })
            for (index, port) in published.enumerated() {
                let driver = stockDriver(index)
                try #require(instancePorts.isDisjoint(with: [driver.input, driver.output]), "Driver port IDs collide in \(folder.lastPathComponent)")
                let patch = b.table(7, [0, 1, 5, 6])
                b.link(patches + 8 + index * 4, patch)
                b.number(b.slot(patch, 0), driver.patch, 8)
                b.number(b.slot(patch, 1), 4001, 2)
                let info = try input.table(port, 3), value = try input.table(port, 4)
                let sides: [(slot: Int, id: UInt64, stored: Int?)] = [(5, driver.input, value), (6, driver.output, nil)]
                for (slot, id, stored) in sides {
                    let vector = b.vector(1)
                    b.link(b.slot(patch, slot), vector)
                    let copy = b.table(5, [0] + (info == nil ? [] : [3]) + (stored == nil ? [] : [4]))
                    b.link(vector + 4, copy)
                    b.number(b.slot(copy, 0), id, 8)
                    if let info { links.append((b.slot(copy, 3), info)) }
                    if let stored { links.append((b.slot(copy, 4), stored)) }
                }
                OrigamiFixture.cable(&b, vector: cables, index: index, from: (driver.patch, driver.output),
                                     to: (42, try input.scalar(port, 0, 8)))
            }
        }

        let dependencies = try input.vector(file, 14)
        let external = b.vector(1 + dependencies.count)
        b.link(b.slot(root, 14), external)
        let component = b.table(3, [0])
        b.link(external + 4, component)
        let values = try input.table(file, 3)
        let container = b.table(3, values == nil ? [0] : [0, 1])
        b.link(b.slot(component, 0), container)
        links.append((b.slot(container, 0), definition))
        if let values { links.append((b.slot(container, 1), values)) }
        for (index, dependency) in dependencies.enumerated() {
            links.append((external + 8 + index * 4, dependency))
        }
        let base = b.data.count
        b.data.append(input.data)
        for (slot, target) in links { b.link(slot, base + target) }

        let directory = folder.appendingPathComponent("resources")
        var assets: [String: Data] = [:]
        if FileManager.default.fileExists(atPath: directory.path) {
            for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                where file.pathExtension.lowercased() != "bookmark" {
                assets[file.lastPathComponent] = try Data(contentsOf: file)
            }
        }
        var source = OrigamiGraph(data: b.data, assets: assets, sourceProfile: .sRGB)
        let document = try source.load(retainSource: true)
        return (source, document)
    }
}

@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
struct OrigamiStockOutputTests {
    private struct Fixture {
        var document: PaperModel.Document
        let outputs: [String: PortRef]

        init(_ prototype: String) throws {
            let (graph, imported) = try OrigamiFixture.stock(prototype)
            let instance = try #require(graph.rootPatches.first { $0.value.prototype == prototype })
            let routes = try #require(graph.routedOutputs[instance.key])
            outputs = try Dictionary(uniqueKeysWithValues: instance.value.outputs.map { port in
                (port.name, try #require(routes[port.id]))
            })
            document = imported
        }

        func reopen() throws -> Runtime {
            let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
            for _ in 0..<3 { runtime.tick(dt: 1 / 60) }
            return runtime
        }

        mutating func setInputs(_ name: String, to value: Value) {
            for index in document.graph.nodes.indices {
                let node = document.graph.nodes[index]
                if node.kind == PatchKind.componentInput && node.name == name {
                    document.graph.nodes[index].inputs["value"] = value
                }
            }
        }

        // Move only the Interaction's hit target to a visible row of four buttons. This
        // exercises the imported tap loop and its downstream graph without presenting
        // the modal or depending on the stock component's layout and transition timing.
        mutating func exposeButtons(_ name: String, y: Double) throws {
            let interaction = try #require(document.graph.nodes.first { node in
                guard node.kind == PatchKind.interaction, let id = node.layerID else { return false }
                return document.screen.find(id)?.name == name
            })
            let hit = Layer(name: name, kind: .view, properties: [
                .anchor: .point(.zero), .size: .size(Size2(width: 40, height: 40)),
            ])
            document.screen.children.append(hit)
            document.graph.update(interaction.id) { $0.layerID = hit.id }
            let view = document.graph.add(.view(of: hit.id))
            var positions = PatchNode(kind: "loopBuilder", valueType: .point, inputCount: 4)
            for row in 0..<4 { positions.inputs["value\(row)"] = .point(Point2(x: Double(row * 50), y: y)) }
            let loop = document.graph.add(positions)
            document.graph.connect(from: .init(node: loop, port: "loop"), to: .init(node: view, port: "position"))
        }
    }

    private func tap(_ runtime: Runtime, row: Int, y: Double) {
        let point = Point2(x: Double(row * 50 + 20), y: y + 20)
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1 / 60)
        runtime.send(.touchUp(point))
        runtime.tick(dt: 1 / 60)
    }

    @Test func allStockOutputsSurviveReopeningAndProduceFiniteValues() async throws {
        let folders = try OrigamiFixture.stockFolders()
        try #require(folders.count == 67)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        var checked = 0
        for (name, folder) in folders.sorted(by: { $0.key < $1.key }) {
            await Task.yield()
            var trace: OrigamiGraph?
            let imported = try PrototypeImport.load(folder, sourceProfile: .sRGB) { trace = $0 }
            let source = try #require(trace)
            let instance = try #require(source.rootPatches.first { $0.value.prototype == name }, "\(name)")
            let copy = root.appendingPathComponent("\(name).tango")
            try imported.package.write(to: copy)
            let reopened = try DocumentPackage(contentsOf: copy)
            let document = reopened.document
            #expect(reopened.assets == imported.package.assets, "\(name)")
            #expect(document.graph.connections == imported.package.document.graph.connections, "\(name)")
            let losses = source.warnings.filter { $0.contains("connection") || $0.contains("no supported target") }
            #expect(losses.isEmpty, "\(name): \(losses)")
            try OrigamiExampleTests.checkRoutes(source, in: document.graph, name: name)
            let runtime = Runtime(document: document)
            for _ in 0..<3 { runtime.tick(dt: 1 / 60) }
            for output in instance.value.outputs {
                let direct = source.nodes[instance.key].flatMap { node in
                    source.ports[instance.key]?[output.id].map { PortRef(node: node.id, port: $0) }
                }
                let route = try #require(source.routedOutputs[instance.key]?[output.id] ?? direct, "\(name): \(output.name)")
                let node = try #require(document.graph.node(route.node), "\(name): \(output.name)")
                try #require(PatchRegistry.standard.ports(for: node).output(route.port) != nil, "\(name): \(output.name)")
                let values = runtime.outputValues(route)
                #expect(!values.isEmpty && values.allSatisfy(\.isFinite), "\(name): \(output.name)")
                checked += 1
            }
        }
        #expect(checked == 171)
    }

    @Test func dragWithoutALayerFollowsThePointerAnywhereOnScreen() throws {
        let fixture = try Fixture("origami.Drag")
        let position = try #require(fixture.outputs["Position"])
        let velocity = try #require(fixture.outputs["Velocity"])
        let translation = try #require(fixture.outputs["Translation"])
        let runtime = try fixture.reopen()
        runtime.send(.touchBegan(id: 1, Point2(x: 80, y: 100)))
        runtime.tick(dt: 1 / 60)
        runtime.send(.touchChanged(id: 1, Point2(x: 100, y: 110)))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(position) == .point(Point2(x: 20, y: 10)))
        #expect(runtime.outputValue(translation) == .size(Size2(width: 20, height: 10)))
        #expect(runtime.outputValue(velocity) == .size(Size2(width: 1200, height: -600)))
        runtime.send(.touchEnded(id: 1, Point2(x: 100, y: 110)))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(position) == .point(Point2(x: 20, y: 10)))
        #expect(runtime.outputValue(translation) == .size(.zero))
        #expect(runtime.outputValue(velocity) == .size(.zero))
    }

    @Test func alertPublishesOnePulsePerActionEvenWhenSomeLabelsAreEmpty() throws {
        var fixture = try Fixture("ios.AlertView")
        let actions = try (1...4).map { try #require(fixture.outputs["Action \($0) Tap"]) }
        let stock = try fixture.reopen()
        for action in actions { #expect(stock.outputValues(action) == [.pulse(false)]) }

        try fixture.exposeButtons("Button", y: 20)
        let twoLabels = try fixture.reopen()
        tap(twoLabels, row: 1, y: 20)
        #expect(twoLabels.outputValues(actions[1]) == [.pulse(true)])
        tap(twoLabels, row: 2, y: 20)
        for action in actions { #expect(twoLabels.outputValues(action) == [.pulse(false)]) }

        fixture.setInputs("Action", to: .text("Choose"))
        let runtime = try fixture.reopen()
        for row in actions.indices {
            tap(runtime, row: row, y: 20)
            for (index, action) in actions.enumerated() {
                #expect(runtime.outputValues(action) == [.pulse(index == row)])
            }
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValues(actions[row]) == [.pulse(false)])
        }
    }

    @Test func drawerPublishesZeroThenHoldsEachTappedIndexBetweenSelections() throws {
        var fixture = try Fixture("material.NavigationDrawer")
        let items = try (1...3).map { try #require(fixture.outputs["Section \($0) Item"]) }
        let stock = try fixture.reopen()
        for item in items { #expect(stock.outputValues(item) == [.number(0)]) }

        fixture.setInputs("Categories", to: .number(4))
        for section in 1...3 { try fixture.exposeButtons("ND Cell \(section)", y: Double(section * 50)) }
        let runtime = try fixture.reopen()
        var selected = [0, 0, 0]
        for (section, row) in [(1, 1), (2, 3), (3, 2), (1, 3)] {
            tap(runtime, row: row, y: Double(section * 50))
            selected[section - 1] = row
            #expect(runtime.outputValues(items[section - 1]) == [.number(Double(row))])
            runtime.tick(dt: 1 / 60)
            for (item, index) in zip(items, selected) {
                #expect(runtime.outputValues(item) == [.number(Double(index))])
            }
        }
    }
}
