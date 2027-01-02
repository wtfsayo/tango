import Foundation
import Testing
import PaperModel
import PaperEngine
import PaperHost
@testable import PaperEditor

@Suite struct OrigamiImageImportTests {
    private typealias Port = OrigamiGraph.SourcePort

    /// A minimal ORGM buffer: root and component ResourceInfoF entries and one ValueF
    /// that references the root picture, the way Origami stores an Image port's value.
    private struct Fixture {
        var data = Data([0, 0, 0, 0, 79, 82, 71, 77])
        var pictureValue = 0

        mutating func number(_ offset: Int, _ value: UInt64, _ size: Int) {
            for index in 0..<size { data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
        }
        mutating func table(_ fields: Int, _ present: [Int]) -> Int {
            let vtable = data.count
            data.append(Data(count: 4 + fields * 2))
            let object = data.count
            data.append(Data(count: 8 + fields * 8))
            number(vtable, UInt64(4 + fields * 2), 2)
            number(vtable + 2, UInt64(8 + fields * 8), 2)
            number(object, UInt64(object - vtable), 4)
            for index in present { number(vtable + 4 + index * 2, UInt64(8 + index * 8), 2) }
            return object
        }
        func slot(_ object: Int, _ index: Int) -> Int { object + 8 + index * 8 }
        mutating func link(_ location: Int, _ target: Int) { number(location, UInt64(target - location), 4) }
        mutating func vector(_ count: Int) -> Int {
            let start = data.count
            data.append(Data(count: 4 + count * 4))
            number(start, UInt64(count), 4)
            return start
        }
        mutating func string(_ text: String) -> Int {
            let start = data.count, bytes = Array(text.utf8)
            data.append(Data(count: 4))
            number(start, UInt64(bytes.count), 4)
            data.append(contentsOf: bytes)
            data.append(0)
            return start
        }
        mutating func info(id: UInt64, type: UInt64, width: UInt64, height: UInt64, scale: Double) -> Int {
            let info = table(9, [0, 1, 4, 5, 6, 8])
            let name = string("Photo \(id).png")
            link(slot(info, 8), name)
            number(slot(info, 0), id, 8)
            number(slot(info, 1), type, 1)
            number(slot(info, 4), width, 8)
            number(slot(info, 5), height, 8)
            number(slot(info, 6), scale.bitPattern, 8)
            return info
        }

        init() {
            let root = table(15, [2, 11])
            number(0, UInt64(root), 4)
            let resources = vector(2)
            link(slot(root, 2), resources)
            let picture = info(id: 11, type: 7, width: 750, height: 750, scale: 2)
            link(resources + 4, picture)
            let clip = info(id: 13, type: 8, width: 1920, height: 1080, scale: 1)
            link(resources + 8, clip)
            let components = table(1, [0])
            link(slot(root, 11), components)
            let entries = vector(1)
            link(slot(components, 0), entries)
            let entry = table(2, [0, 1])
            link(entries + 4, entry)
            let key = string("component.Card")
            link(slot(entry, 0), key)
            let container = table(3, [2])
            link(slot(entry, 1), container)
            let map = table(1, [0])
            link(slot(container, 2), map)
            let pairs = vector(1)
            link(slot(map, 0), pairs)
            let pair = table(2, [0, 1])
            link(pairs + 4, pair)
            number(slot(pair, 0), 12, 8)
            let component = info(id: 12, type: 7, width: 23, height: 37, scale: 2)
            link(slot(pair, 1), component)
            pictureValue = value(referencing: 11)
        }

        mutating func value(referencing resource: UInt64) -> Int {
            let value = table(8, [0, 7])
            number(slot(value, 0), 7, 1)
            number(slot(value, 7), resource, 8)
            return value
        }
    }

    private static let imageID: UInt64 = 7019

    private func imageGraph(_ data: Data = Data(), url: Value? = nil) -> OrigamiGraph {
        var graph = OrigamiGraph(data: data, assets: [:])
        let layer = Layer(name: "Photo", kind: .image)
        graph.patches = [
            Self.imageID: .init(
                builtin: 7019, prototype: "builtin.layer.image", name: "Photo",
                inputs: [Port(id: 90, name: "URL", defaultValue: url ?? .text(""), type: 11, tag: 36),
                         Port(id: 91, name: "Image", type: 7, tag: 9)],
                outputs: [Port(id: 92, name: "", type: 7, tag: 37),
                          Port(id: 93, name: "Natural Size", type: 1, subtype: 2, tag: 1004),
                          Port(id: 94, name: "Scale", type: 0, tag: 1003),
                          Port(id: 95, name: "Loading", type: 5, tag: 2001)]
            ),
        ]
        graph.patchOrder = [Self.imageID]
        graph.layers[Self.imageID] = layer
        graph.nodes[Self.imageID] = PatchNode(kind: PatchKind.view, position: .zero, layerID: layer.id)
        return graph
    }

    private func outputs(_ graph: OrigamiGraph) throws -> [UInt64: Value] {
        let layer = try #require(graph.layers[Self.imageID])
        let document = Document(screen: Layer(kind: .screen, children: [layer]), graph: Graph(nodes: graph.generated))
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 0)
        var result: [UInt64: Value] = [:]
        for (port, ref) in graph.routedOutputs[Self.imageID] ?? [:] {
            result[port] = runtime.outputValues(ref).first
        }
        return result
    }

    private func pictures(_ data: Data) throws -> [UInt64: OrigamiImageResource] {
        var graph = OrigamiGraph(data: data, assets: [:])
        let root = Int(try graph.buffer.uint(0, 4))
        let definitions = try graph.componentDefinitions(root)
        return try graph.readResources(root, definitions: definitions)
    }

    @Test func resourceTablesKeepTheSizeOriginStoredForEachPicture() throws {
        let fixture = Fixture()
        let resources = try pictures(fixture.data)
        #expect(resources[11] == OrigamiImageResource(type: 7, size: Size2(width: 750, height: 750), scale: 2, name: "Photo 11.png"))
        #expect(resources[12] == OrigamiImageResource(type: 7, size: Size2(width: 23, height: 37), scale: 2, name: "Photo 12.png"))
        #expect(resources[13]?.type == 8)
    }

    @Test func imageInfoReportsPointsAndOriginalNamesAfterEditingAndReopening() throws {
        let fixture = Fixture()
        var graph = OrigamiGraph(data: fixture.data, assets: [:])
        graph.resourceNames = [11: "11.png", 12: "12.png", 13: "13.mov"]
        graph.patchOrder = [1]
        graph.patches[1] = .init(builtin: 7105, prototype: "builtin.layer.imageInfo", name: "Measure",
            inputs: [Port(id: 1, name: "", type: 7, tag: 100)],
            outputs: [Port(id: 2, name: "", type: 11, tag: 1003), Port(id: 3, name: "", type: 1, subtype: 2, tag: 1001),
                      Port(id: 4, name: "", type: 0, tag: 1002)])
        graph.values[1] = .text("11.png")
        try graph.createNodes()
        try graph.prepareMedia(pictures: pictures(fixture.data))
        #expect(graph.warnings.isEmpty)
        let info = try #require(graph.nodes[1])
        let ports = try #require(graph.ports[1])
        func ref(_ id: UInt64) throws -> PortRef { .init(node: info.id, port: try #require(ports[id])) }
        let name = try ref(2), size = try ref(3), scale = try ref(4)
        let runtime = Runtime(document: Document(graph: Graph(nodes: [info], connections: [])))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(size) == .size(.init(width: 375, height: 375)))
        let names = PatchNode(kind: "loopOverArray", inputs: ["array": .array(["12.png", "13.mov", "", "capture:1"].map(Value.text))], valueType: .text)
        let wired = Graph(nodes: [names, info], connections: [Connection(from: .init(node: names.id, port: "value"), to: try ref(1))])
        runtime.update(document: try PaperModel.Document.decode(from: Document(graph: wired).encoded()))
        runtime.pictureMetadata = { $0 == "capture:1" ? PictureMetadata(size: .init(width: 640, height: 480), scale: 1) : nil }
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(size) == [.size(.init(width: 11.5, height: 18.5)), .size(.zero), .size(.zero), .size(.init(width: 640, height: 480))])
        #expect(runtime.outputValues(scale) == [2, 1, 1, 1].map(Value.number))
        #expect(runtime.outputValues(name) == ["Photo 12.png", "", "", ""].map(Value.text))
    }

    @Test func authoredImageInfoFollowsDocumentPicturesAcrossPasteAndReplacement() throws {
        let first = ImageImportTests.png(width: 30, height: 18)
        let next = ImageImportTests.png(width: 11, height: 9)
        var source = OrigamiGraph(data: Data(), assets: ["11.png": first])
        source.resourceNames[11] = "11.png"
        var screen = Layer(kind: .screen)
        source.storeImageMetadata([11: .init(type: 7, size: .zero, scale: 3, name: "Portrait.png")], on: &screen)
        let store = DocumentStore(package: .init(document: .init(screen: screen), assets: source.assets))
        let definition = try #require(store.registry.library.first { $0.name == "Image Info" })
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_patch", "kind": definition.kind, "inputs": ["image": "11.png"]]
        ]])
        #expect(!result.isError, "\(result.text)")
        let reader = try #require(store.document.graph.nodes.first { $0.kind == definition.kind })
        let image = try #require(store.registry.ports(for: reader).input("image"))
        #expect(store.options(for: image, of: reader).contains("11.png"))
        store.selectedNodes = [reader.id]
        let target = DocumentStore()
        target.addAsset(next, named: "11.png")
        target.addAsset(Data([1]), named: "tone.wav")
        let fragment = try JSONDecoder().decode(DocumentFragment.self, from: JSONEncoder().encode(store.fragmentOfSelectedPatches()))
        #expect(target.insert(fragment))
        let reopened = try DocumentPackage(archive: target.package.archived())
        let pasted = try #require(reopened.document.graph.nodes.first { $0.kind == definition.kind })
        let file = try #require(pasted.inputs["image"]?.textValue)
        #expect(file != "11.png")
        #expect(reopened.assets[file] == first)
        let host = PrototypeHost(package: reopened, sendsRequests: false)
        defer { host.stop() }
        func check(_ name: String, _ scale: Double, _ size: Size2) {
            host.tick(of: 0)
            #expect(host.runtime.outputValue(.init(node: pasted.id, port: "name")) == .text(name))
            #expect(host.runtime.outputValue(.init(node: pasted.id, port: "scale")) == .number(scale))
            #expect(host.runtime.outputValue(.init(node: pasted.id, port: "size")) == .size(size))
        }
        check("Portrait.png", 3, .init(width: 10, height: 6))
        let toolbox = AssistantToolbox(store: target)
        #expect(throws: AssistantToolbox.Problem.self) { try toolbox.replaceAsset(file, with: "tone.wav") }
        try toolbox.replaceAsset(file, with: "11.png")
        host.update(document: try PaperModel.Document.decode(from: target.document.encoded()))
        check("11.png", 1, .init(width: 11, height: 9))
        target.setLiteral(.text("missing.png"), node: pasted.id, port: "image")
        host.update(document: target.document)
        check("", 1, .zero)
    }

    @Test func pastingInsideAComponentKeepsDistinctScalesForTheSamePixels() throws {
        let data = ImageImportTests.png(width: 40, height: 18)
        let component = ComponentDefinition(name: "Card", root: Layer(kind: .view), graph: Graph())
        var document = PaperModel.Document()
        document.components = [component]
        let store = DocumentStore(package: .init(document: document, assets: ["41.png": data]))
        store.enterComponent(component.id)
        var fragment = DocumentFragment()
        fragment.nodes = [PatchNode(kind: "origamiResourceInfo", inputs: ["image": .text("41.png")])]
        fragment.assets = ["41.png": data]
        fragment.imageNames = ["41.png": "Sky.png"]
        fragment.imageScales = ["41.png": 2]
        #expect(store.insert(fragment))
        let reopened = try DocumentPackage(archive: store.package.archived())
        let inside = try #require(reopened.document.inside(of: component.id))
        let reader = try #require(inside.graph.nodes.first { $0.kind == "origamiResourceInfo" })
        let file = try #require(reader.inputs["image"]?.textValue)
        #expect(file != "41.png")
        #expect(reopened.document.screen.origamiImageScales == [file: 2])
        #expect(reopened.document.screen.origamiImageNames == [file: "Sky.png"])
        let host = PrototypeHost(package: .init(document: inside, assets: reopened.assets), sendsRequests: false)
        defer { host.stop() }
        host.tick(of: 0)
        #expect(host.runtime.outputValue(.init(node: reader.id, port: "size")) == .size(.init(width: 20, height: 9)))
        #expect(store.insert(fragment))
        #expect(store.assets.count == 2)
    }

    @Test func cabledImageInfoKeepsOriginalNamesAndScaleWhenAFileCollides() throws {
        let data = ImageImportTests.png(width: 40, height: 18)
        let source = PatchNode(kind: "value", inputs: ["value": .text("41.png")], valueType: .text)
        let reader = PatchNode(kind: "origamiResourceInfo", inputs: [
            "pictures": .object(["41.png": .array([.number(100), .number(90), .number(2), .text("Sky.png")])])
        ])
        var graph = Graph(nodes: [source, reader])
        graph.connect(from: .init(node: source.id, port: "value"), to: .init(node: reader.id, port: "image"))
        let store = DocumentStore(package: .init(document: .init(graph: graph), assets: ["41.png": data]))
        store.selectedNodes = [source.id, reader.id]
        let target = DocumentStore()
        target.addAsset(ImageImportTests.png(width: 8, height: 7), named: "41.png")
        #expect(target.insert(store.fragmentOfSelectedPatches()))
        let reopened = try DocumentPackage(archive: target.package.archived())
        let pasted = try #require(reopened.document.graph.nodes.first { $0.kind == reader.kind })
        let host = PrototypeHost(package: reopened, sendsRequests: false)
        defer { host.stop() }
        host.tick(of: 0)
        #expect(host.runtime.outputValue(.init(node: pasted.id, port: "size")) == .size(.init(width: 20, height: 9)))
        #expect(host.runtime.outputValue(.init(node: pasted.id, port: "name")) == .text("Sky.png"))
        try AssistantToolbox(store: target).replaceAsset(try #require(reopened.assets.first { $0.value == data }?.key), with: "41.png")
        host.update(document: target.document)
        host.tick(of: 0)
        #expect(host.runtime.outputValue(.init(node: pasted.id, port: "size")) == .size(.init(width: 8, height: 7)))
        #expect(host.runtime.outputValue(.init(node: pasted.id, port: "name")) == .text("41.png"))
    }

    @Test func storedPictureReportsItsNaturalSizeScaleAndLoading() throws {
        let fixture = Fixture()
        var graph = imageGraph(fixture.data)
        graph.resourceNames[11] = "11.png"
        graph.valueTables[91] = fixture.pictureValue
        try graph.prepareMedia(pictures: pictures(fixture.data))
        let values = try outputs(graph)
        #expect(values[93] == .size(Size2(width: 750, height: 750)))
        #expect(values[94] == .number(2))
        #expect(values[95] == .bool(false))
        #expect(values[92] == nil)
    }

    @Test func missingOrNonImagePictureReportsZeroSizeAndScale() throws {
        var empty = imageGraph()
        try empty.prepareMedia()
        let none = try outputs(empty)
        #expect(none[93] == .size(.zero))
        #expect(none[94] == .number(0))
        #expect(none[95] == .bool(false))

        var fixture = Fixture()
        let video = fixture.value(referencing: 13)
        var graph = imageGraph(fixture.data)
        graph.valueTables[91] = video
        try graph.prepareMedia(pictures: pictures(fixture.data))
        let values = try outputs(graph)
        #expect(values[93] == .size(.zero))
        #expect(values[94] == .number(0))
    }

    @Test func missingPictureWarnsButKeepsItsOutputsForReplacement() throws {
        var fixture = Fixture()
        let unknown = fixture.value(referencing: 99)
        var graph = imageGraph(fixture.data)
        graph.valueTables[91] = unknown
        graph.connections = [(Self.imageID, 93, 1, 1)]
        try graph.prepareMedia(pictures: pictures(fixture.data))
        let result = try outputs(graph)
        #expect(result[93] == .size(.zero))
        #expect(result[94] == .number(0))
        #expect(result[95] == .bool(false))
        #expect(graph.warnings.contains { $0.contains("missing picture") })
        graph.layers[Self.imageID]?.set(.image, .text("replacement.png"))
        let layer = try #require(graph.layers[Self.imageID])
        let document = Document(screen: Layer(kind: .screen, children: [layer]), graph: Graph(nodes: graph.generated))
        let package = DocumentPackage(document: document, assets: ["replacement.png": ImageImportTests.png(width: 17, height: 8)])
        let host = PrototypeHost(package: try DocumentPackage(archive: package.archived()), sendsRequests: false)
        defer { host.stop() }
        host.tick(of: 0)
        let routes = try #require(graph.routedOutputs[Self.imageID])
        #expect(host.runtime.outputValue(routes[93]!) == .size(.init(width: 17, height: 8)))
        #expect(host.runtime.outputValue(routes[94]!) == .number(1))
    }

    /// Component_Viewfinder: the Image loop grows as the Camera's pictures are appended, and
    /// Origami reports a size, a scale and Loading for each of them.
    @Test func cabledPictureIsReportedForEachPictureOfItsLoop() throws {
        let fixture = Fixture()
        var graph = imageGraph(fixture.data)
        graph.resourceNames = [11: "11.png", 12: "12.png", 13: "13.mov"]
        graph.connections = [(1, 1, Self.imageID, 91), (Self.imageID, 94, 2, 2)]
        try graph.prepareMedia(pictures: pictures(fixture.data))
        #expect(graph.warnings.isEmpty)
        let routes = try #require(graph.routedOutputs[Self.imageID])
        let info = try #require(graph.generated.first { $0.kind == "origamiImageInfo" })
        #expect(routes[93] == PortRef(node: info.id, port: "size"))
        #expect(routes[94] == PortRef(node: info.id, port: "scale"))
        #expect(routes[95] == PortRef(node: info.id, port: "loading"))
        #expect(graph.generated.count == 1)
        let layer = try #require(graph.layers[Self.imageID])
        let view = try #require(graph.nodes[Self.imageID])
        let imageInput = PortRef(node: view.id, port: "image")

        var names = PatchNode(kind: "loopOverArray", position: .zero, valueType: .text)
        names.inputs["array"] = .array(["11.png", "", "13.mov", "capture:1", "0", "capture:2"].map(Value.text))
        let saved = try JSONEncoder().encode(Graph(
            nodes: [names, view] + graph.generated,
            connections: [Connection(from: PortRef(node: names.id, port: "value"), to: imageInput)]
        ))
        let runtime = Runtime(document: Document(screen: Layer(kind: .screen, children: [layer]),
                                                 graph: try JSONDecoder().decode(Graph.self, from: saved)))
        runtime.pictureMetadata = { $0 == "capture:1" ? PictureMetadata(size: Size2(width: 640, height: 480), scale: 1) : nil }
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(routes[93]!) == [
            .size(Size2(width: 750, height: 750)), .size(.zero), .size(.zero),
            .size(Size2(width: 640, height: 480)), .size(.zero), .size(.zero),
        ])
        #expect(runtime.outputValues(routes[94]!) == [2, 0, 0, 1, 0, 0].map(Value.number))
        #expect(runtime.outputValues(routes[95]!) == Array(repeating: .bool(false), count: 6))
    }

    @Test func incompleteArchiveDoesNotDisableOtherRowsOrFreezeReplacedAssets() throws {
        let fixture = Fixture()
        var graph = imageGraph(fixture.data)
        graph.resourceNames = [11: "11.png", 13: "13.mov", 40: "40.png"]
        graph.connections = [(1, 1, Self.imageID, 91), (Self.imageID, 94, 2, 2)]
        var resources = try pictures(fixture.data)
        resources[11]?.size = .zero // The scale survived but neither dimension did.
        try graph.prepareMedia(pictures: resources)
        let layer = try #require(graph.layers[Self.imageID])
        let view = try #require(graph.nodes[Self.imageID])
        let names = PatchNode(kind: "loopOverArray", inputs: [
            "array": .array(["11.png", "40.png", "", "13.mov", "missing.png"].map(Value.text))
        ], valueType: .text)
        var wired = Graph(nodes: [view, names] + graph.generated)
        let input = PortRef(node: view.id, port: "image")
        wired.connect(from: .init(node: names.id, port: "value"), to: input)
        let document = Document(screen: Layer(kind: .screen, children: [layer]), graph: wired)
        let first = ImageImportTests.png(width: 25, height: 19)
        let second = ImageImportTests.png(width: 8, height: 11)
        let package = DocumentPackage(document: document, assets: ["11.png": first, "40.png": second, "13.mov": first])
        let host = PrototypeHost(package: try DocumentPackage(archive: package.archived()), sendsRequests: false)
        defer { host.stop() }
        let routes = try #require(graph.routedOutputs[Self.imageID])
        let size = try #require(routes[93]), scale = try #require(routes[94]), loading = try #require(routes[95])
        host.tick(of: 0)
        #expect(host.runtime.outputValues(size) == [.size(.init(width: 25, height: 19)), .size(.init(width: 8, height: 11)),
                                                     .size(.zero), .size(.zero), .size(.zero)])
        #expect(host.runtime.outputValues(scale) == [2, 1, 0, 0, 0].map(Value.number))
        #expect(host.runtime.outputValues(loading) == Array(repeating: .bool(false), count: 5))

        host.update(document: host.runtime.document, assets: ["11.png": second, "40.png": first])
        host.tick(of: 0)
        #expect(host.runtime.outputValues(size) == [.size(.init(width: 8, height: 11)), .size(.init(width: 25, height: 19)),
                                                     .size(.zero), .size(.zero), .size(.zero)])
        #expect(host.runtime.outputValues(scale) == [2, 1, 0, 0, 0].map(Value.number))

        var edited = host.runtime.document
        let decode = edited.graph.add(PatchNode(kind: "origamiBase64DecodeImage", inputs: ["text": .text(first.base64EncodedString())]))
        edited.graph.connect(from: .init(node: decode, port: "data"), to: input)
        host.update(document: try PaperModel.Document.decode(from: edited.encoded()))
        host.tick(frames: 3, of: 1 / 60)
        #expect(host.runtime.outputValues(size) == [.size(.init(width: 25, height: 19))])
        #expect(host.runtime.outputValues(scale) == [.number(1)])
        #expect(host.runtime.outputValues(loading) == [.bool(false)])
        edited.graph.disconnect(input: input)
        edited.screen.update(layer.id) { $0.set(.image, .text("11.png")) }
        host.update(document: edited)
        host.tick(of: 0)
        #expect(host.runtime.outputValues(size) == [.size(.init(width: 8, height: 11))])
        #expect(host.runtime.outputValues(scale) == [.number(2)])
    }

    @Test func aFrozenFrameReportsItsCaptureScaleAfterTheHostCreatesIt() throws {
        var graph = imageGraph()
        graph.connections = [(1, 1, Self.imageID, 91)]
        try graph.prepareMedia()
        let layer = try #require(graph.layers[Self.imageID])
        let view = try #require(graph.nodes[Self.imageID])
        let routes = try #require(graph.routedOutputs[Self.imageID])
        var screen = Layer(kind: .screen, children: [layer])
        screen.origamiImageScales = ["photo.png": 3]
        var wired = Graph(nodes: [view] + graph.generated)
        let sample = wired.add(PatchNode(kind: "origamiCameraSample", inputs: ["value": .text("photo.png"), "sample": .bool(true)]))
        wired.connect(from: .init(node: sample, port: "value"), to: .init(node: view.id, port: "image"))
        let package = DocumentPackage(document: Document(screen: screen, graph: wired),
                                      assets: ["photo.png": ImageImportTests.png(width: 33, height: 12)])
        let host = PrototypeHost(package: try DocumentPackage(archive: package.archived()), sendsRequests: false, startsAtOnce: false)
        defer { host.stop() }
        host.tick(of: 0)
        #expect(host.runtime.needsAnotherFrame)
        host.tick(of: 1 / 60)
        #expect(host.runtime.outputValues(routes[93]!) == [.size(.init(width: 33, height: 12))])
        #expect(host.runtime.outputValues(routes[94]!) == [.number(3)])
        #expect(host.runtime.outputValues(routes[95]!) == [.bool(false)])
    }

    /// A Value carrying a picture without a ResourceInfoF declaration,
    /// and three downstream Values reading the Image layer's outputs.
    @Test func archivedImageCablesSurviveMissingDeclarationsAndReopen() throws {
        var b = OrigamiFixture.Builder()
        let root = b.file()
        let graph = b.table(11, [9, 10])
        b.link(b.slot(root, 4), graph)
        let patches = b.vector(5)
        b.link(b.slot(graph, 9), patches)
        let connections = b.vector(4)
        b.link(b.slot(graph, 10), connections)
        func patch(_ id: UInt64, _ builtin: UInt64) -> Int {
            let table = b.table(7, [0, 1, 5, 6])
            b.link(patches + Int(id) * 4, table)
            b.number(b.slot(table, 0), id, 8)
            b.number(b.slot(table, 1), builtin, 2)
            return table
        }
        func port(_ vector: Int, _ index: Int, _ id: UInt64, _ type: UInt64, tag: UInt64 = 0, literal: Bool = false) {
            let port = b.table(5, literal ? [0, 1, 3, 4] : [0, 1, 3])
            b.link(vector + 4 * (index + 1), port)
            b.number(b.slot(port, 0), id, 8)
            b.number(b.slot(port, 1), tag, 8)
            let info = OrigamiFixture.typeInfo(&b, type: type, subtype: type == 1 ? 2 : 0)
            b.link(b.slot(port, 3), info)
            if literal {
                let picture = b.table(8, [0, 7])
                b.link(b.slot(port, 4), picture)
                b.number(b.slot(picture, 0), 7, 1)
                b.number(b.slot(picture, 7), 40, 8)
            }
        }
        let image = patch(1, 7019)
        let input = b.vector(1), outputs = b.vector(3)
        b.link(b.slot(image, 5), input)
        b.link(b.slot(image, 6), outputs)
        port(input, 0, 10, 7, tag: 9)
        port(outputs, 0, 11, 1, tag: 1004)
        port(outputs, 1, 12, 0, tag: 1003)
        port(outputs, 2, 13, 5, tag: 2001)
        for (index, type) in [UInt64(7), 1, 0, 5].enumerated() {
            let id = UInt64(index + 2)
            let value = patch(id, 4001)
            let source = b.vector(1), destination = b.vector(1)
            b.link(b.slot(value, 5), source)
            b.link(b.slot(value, 6), destination)
            port(source, 0, id * 10, type, literal: index == 0)
            port(destination, 0, id * 10 + 1, type)
            let cable = b.table(4, [0, 1, 2, 3])
            b.link(connections + 4 * (index + 1), cable)
            let endpoints: [UInt64] = index == 0 ? [2, 21, 1, 10] : [1, 10 + UInt64(index), id, id * 10]
            for (slot, endpoint) in endpoints.enumerated() { b.number(b.slot(cable, slot), endpoint, 8) }
        }
        let archive = OrigamiFixture.zip([
            ("Image.diamond/graph", b.data),
            ("Image.diamond/previews/40.png", ImageImportTests.png(width: 2, height: 3)),
            ("Image.diamond/resources/40.preview.png", ImageImportTests.png(width: 1, height: 1)),
            ("Image.diamond/resources/40.png", ImageImportTests.png(width: 13, height: 21)),
        ])
        var imported: OrigamiGraph?
        let result = try OrigamiImport.load(archive, sourceProfile: .sRGB, preview: nil) { imported = $0 }
        let package = try DocumentPackage(archive: result.package.archived())
        let host = PrototypeHost(package: package, sendsRequests: false)
        defer { host.stop() }
        host.tick(of: 0)
        let nodes = try #require(imported?.nodes)
        func output(_ id: UInt64) throws -> Value? {
            let node = try #require(nodes[id])
            return host.runtime.outputValue(.init(node: node.id, port: "value"))
        }
        #expect(try output(3) == .size(.init(width: 13, height: 21)))
        #expect(try output(4) == .number(1))
        #expect(try output(5) == .bool(false))
        let replacement = ImageImportTests.png(width: 23, height: 9)
        host.update(document: package.document, assets: ["40.png": replacement])
        host.tick(of: 0)
        #expect(try output(3) == .size(.init(width: 23, height: 9)))
    }

    /// A stored URL goes to the layer's Image Info with Allow Requests off; the stored picture
    /// stays the reader's fallback, measured as before, and nothing is asked for.
    @Test func storedURLLowersOntoTheImageInfoWithRequestsOff() throws {
        let fixture = Fixture()
        var remote = imageGraph(fixture.data, url: .text("https://example.com/photo.png"))
        remote.resourceNames[11] = "11.png"
        remote.valueTables[91] = fixture.pictureValue
        try remote.prepareMedia(pictures: pictures(fixture.data))
        #expect(remote.warnings.isEmpty)
        let info = try #require(remote.generated.first { $0.kind == "origamiImageInfo" })
        #expect(info.inputs[OrigamiImageURL.urlPort] == .text("https://example.com/photo.png"))
        #expect(info.inputs[OrigamiImageURL.consentPort] == .bool(false))
        #expect(info.inputs["image"] == .text("11.png"))
        #expect(remote.layers[Self.imageID]?.value(.image) == .text("11.png"))
        #expect(remote.routedInputs[Self.imageID]?[90] == PortRef(node: info.id, port: OrigamiImageURL.urlPort))
        #expect(remote.routedInputs[Self.imageID]?[91] == nil)
        let routes = try #require(remote.routedOutputs[Self.imageID])
        #expect(routes[95] == PortRef(node: info.id, port: "loading"))
        let values = try outputs(remote)
        #expect(values[93] == .size(Size2(width: 750, height: 750)))
        #expect(values[94] == .number(2))
        #expect(values[95] == .bool(false))
    }

    /// Cables into URL and Image both move to the reader, whose Shown Image drives the view.
    @Test func cabledURLAndImageMoveToTheImageInfo() throws {
        var cabled = imageGraph()
        cabled.connections = [(1, 1, Self.imageID, 90), (2, 2, Self.imageID, 91)]
        try cabled.prepareMedia()
        #expect(cabled.warnings.isEmpty)
        let info = try #require(cabled.generated.first { $0.kind == "origamiImageInfo" })
        #expect(cabled.routedInputs[Self.imageID]?[90] == PortRef(node: info.id, port: OrigamiImageURL.urlPort))
        #expect(cabled.routedInputs[Self.imageID]?[91] == PortRef(node: info.id, port: "image"))
        #expect(info.inputs[OrigamiImageURL.urlPort] == .text(""))
        #expect(info.inputs[OrigamiImageURL.consentPort] == .bool(false))
        #expect(info.inputs["image"] == nil)
    }

    /// Origami's archive with a stored URL: the import cables the reader's Shown Image into the
    /// view, and after reopening nothing is asked for until Allow Requests is on. Then one GET
    /// goes to the host, which sends nothing itself here (as for pictures and snapshots), and
    /// the picture the host keeps from the answer is shown, measured and routed.
    @Test func archivedImageURLWaitsForConsentThenShowsTheLoadedPictureAfterReopening() throws {
        let address = "https://example.com/cat.png"
        var b = OrigamiFixture.Builder()
        let root = b.file()
        let graph = b.table(11, [9, 10])
        b.link(b.slot(root, 4), graph)
        let patches = b.vector(4)
        b.link(b.slot(graph, 9), patches)
        let connections = b.vector(3)
        b.link(b.slot(graph, 10), connections)
        func patch(_ id: UInt64, _ builtin: UInt64) -> Int {
            let table = b.table(7, [0, 1, 5, 6])
            b.link(patches + Int(id) * 4, table)
            b.number(b.slot(table, 0), id, 8)
            b.number(b.slot(table, 1), builtin, 2)
            return table
        }
        enum Literal { case empty, picture(UInt64), text(String) }
        func port(_ vector: Int, _ index: Int, _ id: UInt64, _ type: UInt64, tag: UInt64 = 0, literal: Literal = .empty) {
            let hasValue: Bool
            if case .empty = literal { hasValue = false } else { hasValue = true }
            let port = b.table(5, hasValue ? [0, 1, 3, 4] : [0, 1, 3])
            b.link(vector + 4 * (index + 1), port)
            b.number(b.slot(port, 0), id, 8)
            b.number(b.slot(port, 1), tag, 8)
            let info = OrigamiFixture.typeInfo(&b, type: type, subtype: type == 1 ? 2 : 0)
            b.link(b.slot(port, 3), info)
            switch literal {
            case .empty: break
            case let .picture(resource):
                let picture = b.table(8, [0, 7])
                b.link(b.slot(port, 4), picture)
                b.number(b.slot(picture, 0), 7, 1)
                b.number(b.slot(picture, 7), resource, 8)
            case let .text(text):
                let value = b.table(9, [0, 8])
                b.link(b.slot(port, 4), value)
                b.number(b.slot(value, 0), 11, 1)
                let string = b.string(text)
                b.link(b.slot(value, 8), string)
            }
        }
        let image = patch(1, 7019)
        let inputs = b.vector(2), outputs = b.vector(3)
        b.link(b.slot(image, 5), inputs)
        b.link(b.slot(image, 6), outputs)
        port(inputs, 0, 14, 11, tag: 36, literal: .text(address))
        port(inputs, 1, 10, 7, tag: 9, literal: .picture(40))
        port(outputs, 0, 11, 1, tag: 1004)
        port(outputs, 1, 12, 0, tag: 1003)
        port(outputs, 2, 13, 5, tag: 2001)
        for (index, type) in [UInt64(1), 0, 5].enumerated() {
            let id = UInt64(index + 2)
            let value = patch(id, 4001)
            let source = b.vector(1), destination = b.vector(1)
            b.link(b.slot(value, 5), source)
            b.link(b.slot(value, 6), destination)
            port(source, 0, id * 10, type)
            port(destination, 0, id * 10 + 1, type)
            OrigamiFixture.cable(&b, vector: connections, index: index, from: (1, 11 + UInt64(index)), to: (id, id * 10))
        }
        let archive = OrigamiFixture.zip([
            ("Image.diamond/graph", b.data),
            ("Image.diamond/resources/40.png", ImageImportTests.png(width: 13, height: 21)),
        ])
        var imported: OrigamiGraph?
        let result = try OrigamiImport.load(archive, sourceProfile: .sRGB, preview: nil) { imported = $0 }
        #expect(!result.warnings.contains { $0.contains("URL") || $0.contains("omitted") || $0.contains("not imported") }, "\(result.warnings)")
        let nodes = try #require(imported?.nodes)
        let reopened = try DocumentPackage(archive: result.package.archived())
        var document = reopened.document
        let info = try #require(document.graph.nodes.first { $0.kind == "origamiImageInfo" })
        #expect(info.inputs[OrigamiImageURL.urlPort] == .text(address))
        #expect(info.inputs[OrigamiImageURL.consentPort] == .bool(false))
        #expect(info.inputs["image"] == .text("40.png"))
        let layer = try #require(info.layerID)
        let view = try #require(document.graph.viewNode(layer: layer))
        #expect(document.graph.connection(into: PortRef(node: view.id, port: LayerProperty.image.rawValue))?.from
                == PortRef(node: info.id, port: OrigamiImageURL.pictureOutput))

        func run(_ document: PaperModel.Document) throws -> (PrototypeHost, () -> [NetworkRequest]) {
            let package = DocumentPackage(document: document, assets: reopened.assets)
            let host = PrototypeHost(package: try DocumentPackage(archive: package.archived()), sendsRequests: false, startsAtOnce: false)
            var sent: [NetworkRequest] = []
            let hosts = host.runtime.requestHandler
            host.runtime.requestHandler = { request in
                sent.append(request)
                hosts?(request)
            }
            return (host, { sent })
        }
        func output(_ host: PrototypeHost, _ id: UInt64) throws -> Value? {
            host.runtime.outputValue(.init(node: try #require(nodes[id]).id, port: "value"))
        }

        let (refused, refusedSent) = try run(document)
        defer { refused.stop() }
        refused.tick(of: 0)
        refused.tick(of: 1 / 60)
        #expect(refusedSent().isEmpty)
        #expect(try output(refused, 2) == .size(.init(width: 13, height: 21)))
        #expect(try output(refused, 3) == .number(1))
        #expect(try output(refused, 4) == .bool(false))
        #expect(refused.runtime.resolvedLayer(layer)?.value(.image) == .text("40.png"))

        #expect(document.graph.update(info.id) { $0.inputs[OrigamiImageURL.consentPort] = .bool(true) })
        document = try DocumentPackage(archive: DocumentPackage(document: document, assets: reopened.assets).archived()).document
        let (host, sent) = try run(document)
        defer { host.stop() }
        host.tick(of: 0)
        let asked = try #require(sent().first)
        #expect(sent().count == 1)
        #expect(asked.url == address && asked.method == "GET" && asked.body.isEmpty && asked.headers.isEmpty)
        #expect(asked.origin == nil && asked.service == nil)
        // A host that sends nothing has nothing in flight: Loading stays on, Image shows.
        #expect(host.requestsInFlight == 0)
        #expect(try output(host, 2) == .size(.zero))
        #expect(try output(host, 3) == .number(1))
        #expect(try output(host, 4) == .bool(true))
        #expect(host.runtime.resolvedLayer(layer)?.value(.image) == .text("40.png"))

        host.answer(asked.id, with: NetworkResponse(status: 200, body: ImageImportTests.png(width: 30, height: 20),
                                                    headers: ["content-type": "image/png"]))
        host.tick(of: 1 / 60)
        #expect(sent().count == 1)
        #expect(try output(host, 2) == .size(.init(width: 30, height: 20)))
        #expect(try output(host, 3) == .number(1))
        #expect(try output(host, 4) == .bool(false))
        #expect(host.runtime.resolvedLayer(layer)?.value(.image) == .text(NetworkRequest.pictureName(for: asked.id)))
    }

    @Test func mediaPortsDoNotTurnFloatDefaultsIntoFilenames() throws {
        var b = OrigamiFixture.Builder()
        let root = b.file()
        let graph = b.table(10, [9])
        b.link(b.slot(root, 4), graph)
        let patches = b.vector(4)
        b.link(b.slot(graph, 9), patches)
        for (index, type) in [7, 8, 9, 27].enumerated() {
            let patch = b.table(7, [0, 1, 5, 6])
            b.link(patches + (index + 1) * 4, patch)
            let id = UInt64(index + 1)
            b.number(b.slot(patch, 0), id, 8)
            b.number(b.slot(patch, 1), 4001, 2)
            for field in [5, 6] {
                let ports = b.vector(1)
                b.link(b.slot(patch, field), ports)
                let port = b.table(5, [0, 3, 4])
                b.link(ports + 4, port)
                b.number(b.slot(port, 0), id * 10 + UInt64(field), 8)
                let info = OrigamiFixture.typeInfo(&b, type: UInt64(type))
                b.link(b.slot(port, 3), info)
                let value = OrigamiFixture.numberValue(&b, 0)
                b.link(b.slot(port, 4), value)
            }
        }
        let document = try OrigamiImport.load(b.data).package.document
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 0)
        let media = document.graph.nodes.filter { $0.kind == "value" }
        #expect(media.count == 4)
        for node in media {
            #expect(runtime.outputValues(.init(node: node.id, port: "value")) == [.text("")])
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"] != nil))
    func viewfinderStartsWithAnEmptyThumbnailAfterReopening() throws {
        let path = try #require(ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"])
        let url = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("Component_Viewfinder.origami")
        let document = try OrigamiImport.load(Data(contentsOf: url)).package.document
        let append = try #require(document.graph.nodes.first { $0.kind == "origamiLoopAppend" })
        let runtime = Runtime(document: try PaperModel.Document.decode(from: document.encoded()))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(.init(node: append.id, port: "loop")) == [.text("")])
    }

    // Point TANGO_ORIGAMI_EXAMPLES at Origami's WelcomeWindowExternal directory.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"] != nil))
    func hoverExampleRoutesEveryImageLayersMetadata() throws {
        let path = try #require(ProcessInfo.processInfo.environment["TANGO_ORIGAMI_EXAMPLES"])
        let url = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("Interaction_Hover.origami")
        var imported: OrigamiGraph?
        let result = try OrigamiImport.load(Data(contentsOf: url), sourceProfile: .displayP3, preview: nil) { imported = $0 }
        let graph = try #require(imported)
        let runtime = Runtime(document: result.package.document)
        runtime.tick(dt: 0)
        let expected: [(patch: UInt64, size: UInt64, scale: UInt64, loading: UInt64, width: Double, height: Double)] = [
            (14288733967211226404, 15016947684977607725, 14093819425880197280, 16621950204252763350, 64, 64),
            (15870986926816240710, 14586102597675500879, 15680860226053474754, 13306073437288341305, 23, 37),
            (9171340242628793177, 7595893438814073424, 8834844850799673053, 1777569832576067025, 64, 64),
        ]
        for image in expected {
            let routes = try #require(graph.routedOutputs[image.patch])
            #expect(runtime.outputValues(try #require(routes[image.size])).first == .size(Size2(width: image.width, height: image.height)))
            #expect(runtime.outputValues(try #require(routes[image.scale])).first == .number(2))
            #expect(runtime.outputValues(try #require(routes[image.loading])).first == .bool(false))
        }
    }
}
