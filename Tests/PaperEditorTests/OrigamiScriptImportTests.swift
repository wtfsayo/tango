import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@Suite struct OrigamiScriptImportTests {
    private typealias Fixture = OrigamiStructureImportTests
    private let resource: UInt64 = 15_512_132_751_707_973_254
    private let javascript = """
    const patch = new Patch();
    patch.inputs = [new PatchInput('Data', types.JSON), new PatchInput('Mode', types.ENUM, 0, ['A','B']),
                    new PatchInput('Offset', types.POSITION), new PatchInput('Reset', types.PULSE)];
    patch.outputs = [new PatchOutput('Data', types.JSON), new PatchOutput('Value', types.NUMBER)];
    patch.evaluate = () => {
      patch.outputs[0].value = patch.inputs[0].value;
      patch.outputs[1].value = patch.inputs[2].value.x;
    };
    return patch;
    """
    private let expression = """
    const patch = new Patch();
    patch.inputs = [new PatchInput('x', types.NUMBER), new PatchInput('y', types.NUMBER)];
    patch.outputs = [new PatchOutput('', types.NUMBER), new PatchOutput('', types.NUMBER)];
    patch.evaluate = () => {
      patch.outputs[0].value = patch.inputs[0].value + patch.inputs[1].value;
      patch.outputs[1].value = patch.inputs[0].value * patch.inputs[1].value;
    };
    return patch;
    """

    /// A saved ORGM graph, including the private SCRIPT value in the port-value map,
    /// the expression's reference in its default and an older name-addressed resource.
    private func archive(bytes: Data? = nil, directory: String = "resources", resourceType: UInt64 = 15,
                         inputType: UInt64 = 1, component: Bool = false, sidecars: [(String, Data)] = []) -> Data {
        var b = OrigamiFixture.Builder()
        let root = b.file(component ? [4, 11] : [2, 3, 4])
        func entry(_ owner: Int, _ slot: Int) -> Int {
            let map = b.table(1, [0])
            b.link(b.slot(owner, slot), map)
            return map
        }
        let container: Int
        if component {
            let outer = b.table(10, [9])
            b.link(b.slot(root, 4), outer)
            let instances = b.vector(1)
            b.link(b.slot(outer, 9), instances)
            let instance = b.table(12, [0, 2, 11])
            b.link(instances + 4, instance)
            b.number(b.slot(instance, 0), 70, 8)
            b.number(b.slot(instance, 11), 5, 2)
            let name = b.string("test.Scripts")
            b.link(b.slot(instance, 2), name)
            let definitions = entry(root, 11)
            let list = b.vector(1)
            b.link(b.slot(definitions, 0), list)
            let pair = b.table(2, [0, 1])
            b.link(list + 4, pair)
            let key = b.string("test.Scripts")
            b.link(b.slot(pair, 0), key)
            container = b.table(3, [0, 1, 2])
            b.link(b.slot(pair, 1), container)
        } else {
            container = root
        }
        let resourceMap = component ? entry(container, 2) : root
        let files = b.vector(2)
        b.link(b.slot(resourceMap, component ? 0 : 2), files)
        for (index, id) in [resource, 42].enumerated() {
            var address = files + 4 + index * 4
            if component {
                let pair = b.table(2, [0, 1])
                b.link(address, pair)
                b.number(b.slot(pair, 0), id, 8)
                address = b.slot(pair, 1)
            }
            let info = b.table(9, [0, 1, 8])
            b.link(address, info)
            b.number(b.slot(info, 0), id, 8)
            b.number(b.slot(info, 1), index == 0 ? resourceType : 15, 1)
            let name = b.string(index == 0 ? "Logic.js" : "Expression.js")
            b.link(b.slot(info, 8), name)
        }
        func script(_ id: UInt64) -> Int {
            let value = b.table(8, [0, 7])
            b.number(b.slot(value, 0), 15, 1)
            b.number(b.slot(value, 7), id, 8)
            return value
        }
        let values = entry(container, component ? 1 : 3)
        let pairs = b.vector(3)
        b.link(b.slot(values, 0), pairs)
        for (index, port) in [UInt64(10), 11, 12].enumerated() {
            let pair = b.table(2, [0, 1])
            b.link(pairs + 4 + 4 * index, pair)
            b.number(b.slot(pair, 0), port, 8)
            let value: Int
            switch port {
            case 10: value = script(resource)
            case 11: value = Fixture.Literal.json(.map([("count", .int(9))])).write(&b)
            default: value = Fixture.Literal.integer(1).write(&b)
            }
            b.link(b.slot(pair, 1), value)
        }
        let graph = b.table(11, [9, 10])
        b.link(b.slot(container, component ? 0 : 4), graph)
        let nodes = b.vector(2)
        b.link(b.slot(graph, 9), nodes)
        for index in 0...1 {
            let node = b.table(7, [0, 1, 4, 5, 6])
            b.link(nodes + 4 + 4 * index, node)
            b.number(b.slot(node, 0), UInt64(index + 1), 8)
            b.number(b.slot(node, 1), UInt64(12000 + index), 2)
            let name = b.string(index == 0 ? "Logic" : "x + y; x * y")
            b.link(b.slot(node, 4), name)
            let inputs = b.vector(index == 0 ? 5 : 3), outputs = b.vector(2)
            b.link(b.slot(node, 5), inputs)
            b.link(b.slot(node, 6), outputs)
            func port(_ list: Int, _ offset: Int, _ id: UInt64, _ tag: UInt64, _ name: String, _ type: UInt64,
                      subtype: UInt64 = 0, literal: Fixture.Literal? = nil) {
                let fields = [0, 1, 2, 3] + (literal != nil || id == 20 ? [4] : []) + (id == 12 ? [5] : [])
                let port = b.table(6, fields)
                b.link(list + 4 + 4 * offset, port)
                b.number(b.slot(port, 0), id, 8)
                b.number(b.slot(port, 1), tag, 8)
                let label = b.string(name)
                b.link(b.slot(port, 2), label)
                let info = Fixture.SourcePort(id: id, tag: tag, type: type, subtype: subtype,
                                              minimum: id == 22 ? .number(-0.25) : nil,
                                              maximum: id == 21 || id == 16 ? .number(2) : nil).typeInfo(&b)
                b.link(b.slot(port, 3), info)
                if id == 20 {
                    let value = script(42)
                    b.link(b.slot(port, 4), value)
                } else if let literal {
                    let value = literal.write(&b)
                    b.link(b.slot(port, 4), value)
                }
                if id == 12 {
                    let editor = Fixture.write(&b, .map([("enumOptions", .array([.string("A"), .string("B")]))]))
                    b.link(b.slot(port, 5), editor)
                }
            }
            if index == 0 {
                port(inputs, 0, 10, 0, "", 15, literal: .integer(0))
                port(inputs, 1, 11, 1000, "Data", 13, literal: .json(.array([.int(4)])))
                port(inputs, 2, 12, 1001, "Mode", 6, subtype: 2, literal: .integer(0))
                port(inputs, 3, 13, 1002, "Offset", inputType, literal: .point(3, 5))
                port(inputs, 4, 14, 1003, "Reset", 5, subtype: 1, literal: .bool(true))
                port(outputs, 0, 15, 1004, "Data", 13)
                port(outputs, 1, 16, 1005, "Value", 0)
            } else {
                port(inputs, 0, 20, 0, "", 15)
                port(inputs, 1, 21, 1000, "x", 0)
                port(inputs, 2, 22, 1001, "y", 0)
                port(outputs, 0, 23, 1002, "", 0)
                port(outputs, 1, 24, 1003, "", 0)
            }
        }
        let cables = b.vector(2)
        b.link(b.slot(graph, 10), cables)
        OrigamiFixture.cable(&b, vector: cables, index: 0, from: (1, 16), to: (2, 21))
        OrigamiFixture.cable(&b, vector: cables, index: 1, from: (1, 15), to: (2, 22))
        return OrigamiFixture.zip([
            ("Test.diamond/graph", b.data),
            ("Test.diamond/\(directory)/\(resource).js", bytes ?? Data(javascript.utf8)),
            ("Test.diamond/resources/Expression.js", Data(expression.utf8)),
        ] + sidecars)
    }

    @Test(arguments: [false, true])
    func archivedSourcesAndCablesSurviveReopening(component: Bool) throws {
        let imported = try OrigamiImport.load(archive(component: component))
        #expect(!imported.warnings.contains { $0.contains("omitted") })
        let graph = try PaperModel.Document.decode(from: imported.package.document.encoded()).graph
        let js = try #require(graph.nodes.first { $0.name == "Logic" })
        let math = try #require(graph.nodes.first { $0.name == "x + y; x * y" })
        #expect(js.kind == PatchKind.javascript && js.script == javascript)
        #expect(math.kind == PatchKind.javascript && math.script == expression)
        #expect(js.origamiScript?.expression == false)
        #expect(math.origamiScript?.expression == true)
        let ports = PatchRegistry.standard.ports(for: js)
        #expect(ports.inputs.map(\.id) == ["1000", "1001", "1002", "1003"])
        #expect(ports.inputs.map(\.name) == ["Data", "Mode", "Offset", "Reset"])
        #expect(ports.inputs.map(\.type) == [.json, .number, .point, .pulse])
        #expect(ports.input("1000")?.defaultValue == .array([.number(4)]))
        #expect(ports.input("1001")?.options == ["A", "B"])
        #expect(ports.input("1001")?.defaultValue == .number(0))
        #expect(ports.input("1002")?.defaultValue == .point(.init(x: 3, y: 5)))
        #expect(ports.input("1003")?.defaultValue == .pulse(false))
        #expect(js.inputs["1000"] == .object(["count": .number(9)]))
        #expect(js.inputs["1001"] == .number(1))
        #expect(ports.outputs.map(\.type) == [.json, .number])
        let outputs = PatchRegistry.standard.ports(for: math).outputs
        #expect(outputs.map(\.name) == ["", ""])
        #expect(outputs.map(\.id) == ["1002", "1003"])
        let reader = try #require(graph.nodes.first { $0.kind == "origamiReadJSON" })
        #expect(reader.valueType == .number)
        #expect(graph.connection(into: .init(node: math.id, port: "1000"))?.from == .init(node: js.id, port: "1005"))
        #expect(graph.connection(into: .init(node: reader.id, port: "json"))?.from == .init(node: js.id, port: "1004"))
        #expect(graph.connection(into: .init(node: math.id, port: "1001"))?.from == .init(node: reader.id, port: "value"))
        let runtime = Runtime(document: PaperModel.Document(graph: graph))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: js.id, port: "1004")) == .object(["count": .number(9)]))
        #expect(runtime.outputValue(.init(node: js.id, port: "1005")) == .number(3))
        #expect(runtime.outputValue(.init(node: math.id, port: "1002")) == .number(3))
        #expect(runtime.outputValue(.init(node: math.id, port: "1003")) == .number(0))
    }

    @MainActor @Test func scriptMenusAndExpressionLimitsSurviveEditingAndReopening() throws {
        let store = DocumentStore(package: try OrigamiImport.load(archive()).package)
        let math = try #require(store.document.graph.nodes.first { $0.origamiScript?.expression == true })
        let y = PortRef(node: math.id, port: "1001")
        store.disconnect(input: y)
        store.setLiteral(.number(-1), node: math.id, port: y.port, limitingEdits: true)
        let document = try PaperModel.Document.decode(from: store.document.encoded())
        let reopened = DocumentStore(package: .init(document: document))
        let patches = try #require(AssistantToolbox(store: reopened).describe()["patches"] as? [[String: Any]])
        let logic = try #require(patches.first { $0["title"] as? String == "Logic" }?["input_metadata"] as? [String: [String: Any]])
        #expect(logic["1001"]?["options"] as? [String] == ["A", "B"])
        #expect(logic["1005"] == nil)
        let limits = try #require(patches.first { $0["title"] as? String == math.name }?["input_metadata"] as? [String: [String: Double]])
        #expect(limits == ["1000": ["max": 2], "1001": ["min": -0.25]])
        #expect(document.graph.node(math.id)?.inputs[y.port] == .number(-0.25))
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        // The cabled x stays 3, outside its manual editing range.
        #expect(runtime.outputValue(.init(node: math.id, port: "1002")) == .number(2.75))
    }

    @Test func scriptAndPackagedSourceAgreeDespiteSameNameSidecars() throws {
        let sidecar = "Test.diamond/previews/\(resource).js"
        let result = try OrigamiImport.load(archive(sidecars: [(sidecar, Data(expression.utf8))]))
        let reopened = try DocumentPackage(archive: result.package.archived())
        let node = try #require(reopened.document.graph.nodes.first { $0.name == "Logic" })
        #expect(node.script == javascript)
        #expect(reopened.assets["\(resource).js"] == Data(javascript.utf8))
        #expect(result.warnings.contains("Asset \(sidecar) was omitted because another asset has the same filename."))
    }

    @Test func invalidSourceKeepsTheLastSavedInterface() throws {
        let text = "const patch = new Patch(  // unfinished edit"
        let result = try OrigamiImport.load(archive(bytes: Data(text.utf8)))
        let node = try #require(result.package.document.graph.nodes.first { $0.name == "Logic" })
        #expect(node.script == text)
        #expect(PatchRegistry.standard.ports(for: node).outputs.map(\.id) == ["1004", "1005"])
        #expect(!result.warnings.contains { $0.contains("omitted") })
    }

    @Test func noSubstituteForAnUnreadableScriptOrUnsupportedPort() throws {
        for data in [archive(directory: "previews"), archive(resourceType: 7), archive(bytes: Data()),
                     archive(bytes: Data([0xff])), archive(inputType: 28)] {
            let result = try OrigamiImport.load(data)
            #expect(result.warnings.contains { $0.contains("Logic") && $0.contains("omitted") })
            #expect(!result.package.document.graph.nodes.contains { $0.name == "Logic" })
            #expect(result.package.document.graph.nodes.contains { $0.script == expression })
        }
    }
}
