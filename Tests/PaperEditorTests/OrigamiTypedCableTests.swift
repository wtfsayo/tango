import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@Suite struct OrigamiTypedCableTests {
    private typealias Port = OrigamiGraph.SourcePort
    private typealias Patch = OrigamiGraph.SourcePatch

    // Supply decoded ports inside an empty ORGM envelope so the importer still
    // runs its normal node creation, routing and document normalization passes.
    private func source(_ patches: [UInt64: Patch], _ connections: [(UInt64, UInt64, UInt64, UInt64)],
                        profile: OrigamiImport.SourceProfile = .sRGB) -> OrigamiGraph {
        var b = OrigamiFixture.Builder()
        let file = b.file(), root = b.table(11, [])
        b.link(b.slot(file, 4), root)
        var graph = OrigamiGraph(data: b.data, assets: [:], sourceProfile: profile)
        graph.patchOrder = patches.keys.sorted()
        graph.patches = patches
        graph.connections = connections
        return graph
    }

    private func reopen(_ graph: inout OrigamiGraph) throws -> PaperModel.Document {
        let document = try graph.load()
        #expect(!graph.warnings.contains { $0.contains("omitted") || $0.contains("replaced") }, "\(graph.warnings)")
        return try PaperModel.Document.decode(from: document.encoded())
    }

    @Test(arguments: [OrigamiImport.SourceProfile.sRGB, .displayP3])
    func legacyColorReadsSourceRedForBothFractionAndOption(profile: OrigamiImport.SourceProfile) throws {
        let space: OrigamiColorSpace = profile == .displayP3 ? .displayP3 : .sRGB
        func color(_ red: Double) -> Value { .color(space.color(fromSource: .init(red: red, green: 0, blue: 0.5, alpha: 0.1))) }
        var graph = source([
            1: Patch(builtin: 10008, prototype: "", name: "Colors", inputs: [
                Port(id: 11, name: "", defaultValue: color(0.75), type: 3, subtype: 4),
                Port(id: 12, name: "", defaultValue: color(1), type: 3, subtype: 4)],
                outputs: [Port(id: 13, name: "", type: 3, subtype: 4)]),
            2: Patch(builtin: 4001, prototype: "", name: "Opacity", inputs: [Port(id: 21, name: "Shadow Opacity", type: 0, subtype: 6)],
                     outputs: [Port(id: 22, name: "", type: 0)], valueBounds: 0...1),
            3: Patch(builtin: 4000, prototype: "", name: "Selection", inputs: [Port(id: 31, name: "Option", type: 6),
                Port(id: 32, name: "", defaultValue: .number(7), type: 0), Port(id: 33, name: "", defaultValue: .number(9), type: 0)],
                outputs: [Port(id: 34, name: "", type: 0)]),
        ], [(1, 13, 2, 21), (1, 13, 3, 31)], profile: profile)
        let runtime = Runtime(document: try reopen(&graph))
        let opacity = try #require(graph.nodes[2]), selection = try #require(graph.nodes[3])
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: opacity.id, port: "result")) == [.number(0.75), .number(1)])
        #expect(runtime.outputValues(.init(node: selection.id, port: "value")) == [.number(7), .number(9)])
    }

    @Test func gradientPresenceIsNotMistakenForLegacyRed() throws {
        var graph = source([
            1: Patch(builtin: 4001, prototype: "", name: "Gradient", inputs: [Port(id: 11, name: "", type: 30)],
                     outputs: [Port(id: 12, name: "", type: 30)]),
            2: Patch(builtin: 4001, prototype: "", name: "Amount", inputs: [Port(id: 21, name: "", type: 0)],
                     outputs: [Port(id: 22, name: "", type: 0)]),
        ], [(1, 12, 2, 21)])
        _ = try graph.load()
        #expect(graph.warnings.contains { $0.contains("requires color to number conversion") })
    }

    @Test func imagePresenceUsesTheResourceNameNotItsNumericValue() throws {
        var graph = source([
            1: Patch(builtin: 10008, prototype: "", name: "Images", inputs: [
                Port(id: 11, name: "", defaultValue: .text(""), type: 7), Port(id: 12, name: "", defaultValue: .text("0.png"), type: 7)],
                outputs: [Port(id: 13, name: "", type: 7)]),
            2: Patch(builtin: 2000, prototype: "", name: "Present", inputs: [Port(id: 21, name: "", type: 5), Port(id: 22, name: "", type: 5)],
                     outputs: [Port(id: 23, name: "", type: 5)]),
        ], [(1, 13, 2, 21)])
        let runtime = Runtime(document: try reopen(&graph))
        let present = try #require(graph.nodes[2])
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(.init(node: present.id, port: "result")) == [.bool(false), .bool(true)])
    }

    @Test func positionPulsesOnlyOnEachRowsRiseFromZero() throws {
        var graph = source([
            1: Patch(builtin: 10008, prototype: "", name: "Positions", inputs: [
                Port(id: 11, name: "", defaultValue: .point(.init(x: 0, y: -2)), type: 1, subtype: 1),
                Port(id: 12, name: "", defaultValue: .point(.zero), type: 1, subtype: 1)],
                outputs: [Port(id: 13, name: "Position", type: 1, subtype: 1)]),
            2: Patch(builtin: 4001, prototype: "builtin.group.output", name: "Event", inputs: [Port(id: 21, name: "", type: 5, subtype: 1)],
                     outputs: [Port(id: 22, name: "", type: 5, subtype: 1)]),
        ], [(1, 13, 2, 21)])
        var document = try reopen(&graph)
        let positions = try #require(graph.nodes[1]), event = try #require(graph.nodes[2])
        let runtime = Runtime(document: document)
        let result = PortRef(node: event.id, port: "value")
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(result) == [.pulse(true), .pulse(false)])
        document.graph.update(positions.id) { $0.inputs = ["value0": .point(.init(x: 3, y: 0)), "value1": .point(.init(x: 0, y: 1))] }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(result) == [.pulse(false), .pulse(true)])
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(result) == [.pulse(false), .pulse(false)])
    }

    @Test(arguments: [false, true])
    func alignmentDrivesBothAxesAndRespectsDistributedSpacing(liveDirection: Bool) throws {
        var graph = source([
            1: Patch(builtin: 4001, prototype: "", name: "Anchor", inputs: [Port(id: 11, name: "", defaultValue: .point(.init(x: 1, y: 0.5)), type: 1, subtype: 5)],
                     outputs: [Port(id: 12, name: "Alignment", type: 1, subtype: 5)]),
            2: Patch(builtin: 7000, prototype: "builtin.layer.layer", name: "Stack", inputs: [
                Port(id: 21, name: "Alignment", type: 1, subtype: 5, tag: 403),
                Port(id: 22, name: "Direction", defaultValue: .number(1), type: 6, tag: 401),
                Port(id: 23, name: "Spacing", defaultValue: .array([OrigamiSpacing.zero, OrigamiSpacing.axis(mode: 1)]), type: 20, tag: 407)], outputs: []),
            3: Patch(builtin: 4001, prototype: "", name: "Direction", inputs: [Port(id: 31, name: "", defaultValue: .number(0), type: 6)],
                     outputs: [Port(id: 32, name: "", type: 6)]),
        ], [(1, 12, 2, 21)])
        if liveDirection { graph.connections.append((3, 32, 2, 22)) }
        let runtime = Runtime(document: try reopen(&graph))
        let view = try #require(graph.nodes[2])
        runtime.tick(dt: 0)
        #expect(runtime.inputValue(.init(node: view.id, port: "alignment")) == .text(liveDirection ? "End" : "Center"))
        #expect(runtime.inputValue(.init(node: view.id, port: "distribution")) == .text(liveDirection ? "Space Between" : "End"))
    }
}
