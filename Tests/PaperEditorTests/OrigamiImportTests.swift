import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiImportTests {
    @Test func phoneStartsInAnAllowedOrientationWithoutChangingCustomScreens() {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        let portrait = Size2(width: 375, height: 667), landscape = Size2(width: 667, height: 375)
        let rotated = Point2(x: 667, y: 375)
        #expect(graph.viewportSize(device: "iPhone6", selected: rotated) == portrait)
        #expect(graph.viewportSize(device: "Custom", selected: rotated) == landscape)
        #expect(graph.viewportSize(device: "iPhone6", selected: Point2(x: 640, y: 400)) == Size2(width: 640, height: 400))

        let inputs = [101, 102, 104, 103, 105].map { tag in
            OrigamiGraph.SourcePort(id: UInt64(tag), name: "", defaultValue: nil, defaultTable: nil, tag: UInt64(tag))
        }
        graph.patchOrder = [1]
        graph.patches[1] = .init(builtin: 5013, prototype: "", name: "", inputs: inputs, outputs: [], position: nil)
        graph.values = [101: .number(1)]
        #expect(graph.viewportSize(device: "iPhone6", selected: .zero) == landscape)
        graph.values[103] = .bool(false)
        #expect(graph.viewportSize(device: "iPhone6", selected: rotated) == portrait)
        graph.values[102] = .bool(false)
        #expect(graph.viewportSize(device: "iPhone6", selected: nil) == landscape)
        graph.values[104] = .bool(false)
        #expect(graph.viewportSize(device: "iPhone6", selected: rotated) == portrait)
        graph.patches[2] = .init(builtin: 5013, prototype: "", name: "", inputs: [
            .init(id: 201, name: "", defaultValue: .number(2), defaultTable: nil, tag: 101)
        ], outputs: [], position: nil)
        graph.patchOrder.append(2)
        #expect(graph.viewportSize(device: "iPhone6", selected: rotated) == portrait)
        graph.values[101] = .number(-1)
        #expect(graph.viewportSize(device: "iPhone6", selected: nil) == landscape)
    }

    @Test func sourceProfileAppliesToViewGraphAndFormattedTextButNotInsets() throws {
        let data = OrigamiFixture.colors()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).origami")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let standard = try PrototypeImport.load(url, sourceProfile: .sRGB).package.document
        let wide = try OrigamiImport.load(data).package.document
        let automatic = try PrototypeImport.load(url).package.document
        #expect(automatic.screen.children.map { $0.value(.fill) } == wide.screen.children.map { $0.value(.fill) })
        let original = ColorValue(red: 0.25, green: 0.75, blue: 0.5, alpha: 0.625)
        for document in [standard, wide] {
            let card = try #require(document.screen.children.first { $0.kind == .view })
            let text = try #require(document.screen.children.first { $0.kind == .text })
            let node = try #require(document.graph.nodes.first { $0.kind == "value" })
            let fill = card.value(.fill)
            #expect(text.value(.textColor) == fill)
            #expect(node.inputs["value"] == fill)
            #expect(fill.colorValue.alpha == original.alpha)
            #expect(card.value(.paddingRight) == .number(original.green))
            #expect(card.value(.paddingLeft) == .number(original.alpha))
        }
        #expect(standard.screen.children.first { $0.kind == .view }?.value(.fill) == .color(original))
        #expect(try #require(wide.screen.children.first { $0.kind == .view }).value(.fill).colorValue.red < 0.15)
    }

    @Test func importsAnEditableNestedView() throws {
        let result = try OrigamiImport.load(OrigamiFixture.graph())
        let group = try #require(result.package.document.screen.children.first)
        #expect(group.name == "Imported card")
        #expect(group.value(.opacity) == .number(0.4))
        let store = DocumentStore(package: result.package)
        store.setProperty(.opacity, of: group.id, to: .number(0.8))
        #expect(store.document.layer(group.id)?.value(.opacity) == .number(0.8))
        #expect(result.warnings.contains { $0.contains("layout") })
    }

    @Test func sharedControlsRemainAboveEveryImportedPage() throws {
        let document = try OrigamiImport.load(OrigamiFixture.pagesWithSharedControl()).package.document
        let runtime = Runtime(document: document)
        let control = try #require(document.screen.children.first { !$0.isPage })
        let pages = document.screen.pages
        #expect(pages.count == 2)
        for page in pages {
            runtime.startPage = page.id
            runtime.restart()
            runtime.tick(dt: 1.0 / 60)
            #expect(runtime.resolved.find(page.id)?.size == runtime.resolved.size)
            let point = try #require(ViewerSnapshot.center(of: control.id, in: runtime.resolved))
            let hits = runtime.resolved.hits(at: point).map(\.layer)
            #expect(hits.first == control.id)
            #expect(hits.contains(page.id))
        }
    }

    @Test func importedGraphDrivesTheView() throws {
        let result = try OrigamiImport.load(OrigamiFixture.graph())
        let layer = try #require(result.package.document.screen.children.first)
        let runtime = Runtime(document: result.package.document)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.resolved.find(layer.id)?.opacity == 0.5)
        runtime.tick(dt: 1.0 / 60)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func scrollGeometryStaysLocalWhenSettingsAreSharedOrIndirect() throws {
        typealias Port = OrigamiGraph.SourcePort
        func content(_ name: String, anchor: Point2, padding: (Double, Double, Double, Double) = (0, 0, 0, 0)) -> Layer {
            Layer(name: name, kind: .view, properties: [
                .anchor: .point(anchor),
                .paddingTop: .number(padding.0), .paddingRight: .number(padding.1),
                .paddingBottom: .number(padding.2), .paddingLeft: .number(padding.3),
            ])
        }
        let contentA = content("A", anchor: Point2(x: 0.25, y: 0.5), padding: (20, 0, 20, 0))
        let contentB = content("B", anchor: .zero)
        let contentC = content("C", anchor: Point2(x: 0.5, y: 0.25), padding: (5, 10, 5, 10))
        let contentD = content("D", anchor: Point2(x: 0, y: 0.5), padding: (8, 0, 8, 0))
        var views: [Layer] = []
        for child in [contentA, contentB, contentC, contentD] {
            var view = Layer(name: child.name + " view", kind: .view)
            view.children = [child]
            views.append(view)
        }
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.layers = [1: contentA, 2: views[0], 3: contentB, 4: views[1], 5: contentC, 6: views[2], 7: contentD, 8: views[3]]
        for (id, layer) in graph.layers { graph.nodes[id] = PatchNode.view(of: layer.id) }
        func scrollSource(_ id: UInt64, _ base: UInt64, _ x: Double, _ y: Double) -> OrigamiGraph.SourcePatch {
            .init(builtin: 7502, prototype: "builtin.layer.scroll", name: "Scroll \(id)", inputs: [
                Port(id: base, name: "Content Layer"),
                Port(id: base + 1, name: "Settings"),
                Port(id: base + 2, name: "Scroll X", defaultValue: .number(x)),
                Port(id: base + 3, name: "Scroll Y", defaultValue: .number(y)),
            ], outputs: [
                Port(id: base + 4, name: "X"), Port(id: base + 5, name: "Y"),
                Port(id: base + 6, name: "Page X"), Port(id: base + 7, name: "Page Y"),
            ])
        }
        graph.patches = [
            10: scrollSource(10, 100, 1, 2), 11: scrollSource(11, 110, 1, 2),
            12: scrollSource(12, 120, 2, 1), 13: scrollSource(13, 130, 0, 2),
        ]
        graph.patchOrder = [10, 11, 12, 13]
        for id in [UInt64(10), 11, 12, 13] { graph.nodes[id] = PatchNode(kind: "scroll") }
        graph.nodes[20] = PatchNode(kind: "origamiScrollSettings", inputs: [
            "contentPadding": .size(Size2(width: 99, height: 99)),
        ])
        graph.nodes[21] = PatchNode(kind: "value", inputs: ["value": .text("indirect")])
        graph.nodes[22] = PatchNode(kind: "origamiScrollSettings")
        graph.targets = [100: 1, 110: 3, 120: 5, 130: 7]
        graph.connections = [
            (20, 200, 10, 101), (20, 200, 11, 111),
            (21, 210, 12, 121), (22, 220, 13, 131),
        ]
        let screen = Layer(kind: .screen, children: views)
        var cables: [Connection] = []
        graph.attachInputs(to: screen, cables: &cables)
        try graph.connectScroll(screen: screen, cables: &cables)

        #expect(graph.connections.count == 4)
        #expect(graph.nodes[20]?.inputs["contentPadding"] == .size(Size2(width: 99, height: 99)))
        #expect(graph.nodes[21]?.inputs["value"] == .text("indirect"))
        let expected: [(UInt64, Size2, Point2)] = [
            (10, Size2(width: 0, height: 40), Point2(x: 0.25, y: 0.5)),
            (11, .zero, .zero),
            (12, Size2(width: 20, height: 0), Point2(x: 0.5, y: 0.25)),
        ]
        for (id, padding, anchor) in expected {
            let node = try #require(graph.nodes[id])
            #expect(node.inputs["contentPadding"] == .size(padding), "scroll \(id) padding")
            #expect(node.inputs["contentAnchor"] == .point(anchor), "scroll \(id) anchor")
            #expect(node.inputs["localGeometry"] == .bool(true), "scroll \(id) local")
        }
        let exclusive = try #require(graph.nodes[13])
        #expect(exclusive.inputs["localGeometry"] == nil)
        #expect(graph.nodes[22]?.inputs["contentPadding"] == .size(Size2(width: 0, height: 16)))
        #expect(graph.nodes[22]?.inputs["contentAnchor"] == .point(Point2(x: 0, y: 0.5)))
        #expect(graph.ports[10]?[104] == "offsetX" && graph.ports[10]?[105] == "offsetY")
        #expect(graph.ports[10]?[106] == "pageX" && graph.ports[10]?[107] == "pageY")
        let viewport = try #require(graph.nodes[2])
        let contentNode = try #require(graph.nodes[1])
        let scroll = try #require(graph.nodes[10])
        for (from, fromPort, toPort) in [
            (viewport.id, "frameWidth", "viewportWidth"), (viewport.id, "frameHeight", "viewportHeight"),
            (contentNode.id, "frameWidth", "contentWidth"), (contentNode.id, "frameHeight", "contentHeight"),
        ] {
            #expect(cables.contains { $0.from == PortRef(node: from, port: fromPort) && $0.to == PortRef(node: scroll.id, port: toPort) })
        }
    }

    @Test func importedScreenCarriesEdgeSwipeToNavigate() throws {
        typealias Port = OrigamiGraph.SourcePort
        func makeGraph(edgeSwipe: Bool?, live: Bool) -> (OrigamiGraph, Layer, Layer) {
            let detail = Layer.newPage(name: "Detail")
            let screen = Layer(kind: .screen, children: [detail])
            var graph = OrigamiGraph(data: Data(), assets: [:])
            graph.layers = [1: detail]
            graph.nodes = [1: PatchNode(kind: "view", position: Point2(x: 200, y: 200), layerID: detail.id)]
            graph.patches = [1: .init(builtin: 7000, prototype: "ios.Screen", name: "Detail", inputs: [
                Port(id: 11, name: "Present"),
                Port(id: 12, name: "Edge Swipe", defaultValue: .bool(true)),
            ], outputs: [])]
            graph.patchOrder = [1]
            if let edgeSwipe { graph.values[12] = .bool(edgeSwipe) }
            graph.connections = [(2, 21, 1, 11)] + (live ? [(2, 22, 1, 12)] : [])
            return (graph, screen, detail)
        }

        // Edge Swipe on is carried as an input, and off locks the swipe.
        let cases: [(Bool?, Bool)] = [(nil, true), (true, true), (false, false)]
        for (enabled, expected) in cases {
            var (graph, screen, detail) = makeGraph(edgeSwipe: enabled, live: false)
            graph.attachNavigation(to: screen)
            let show = try #require(graph.generated.first { $0.kind == PatchKind.navigate })
            #expect(show.layerID == detail.id)
            #expect(show.inputs["style"] == .text("Push"))
            #expect(show.inputs["origamiTiming"] == .bool(true))
            #expect(show.inputs["edgeSwipe"] == .bool(expected))
        }

        // A wired Edge Swipe port stays live on the Navigate patch.
        var (live, screen, _) = makeGraph(edgeSwipe: true, live: true)
        live.attachNavigation(to: screen)
        let show = try #require(live.generated.first { $0.kind == PatchKind.navigate })
        #expect(show.inputs["edgeSwipe"] == nil)
        #expect(live.routedInputs[1]?[12] == PortRef(node: show.id, port: "edgeSwipe"))
    }

    @Test func iosScreenEdgeSwipeIsNotAnUnsupportedLayerProperty() throws {
        for enabled in [true, false] {
            let result = try OrigamiImport.load(OrigamiFixture.pageWithEdgeSwipe(enabled))
            #expect(result.package.document.screen.pages.count == 1)
            #expect(!result.warnings.contains { $0.contains("Edge Swipe") })
        }
    }

    @Test func extraOperandsAffectTheImportedResult() throws {
        let result = try OrigamiImport.load(OrigamiFixture.graph(operandCount: 3))
        let layer = try #require(result.package.document.screen.children.first)
        let runtime = Runtime(document: result.package.document)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.resolved.find(layer.id)?.opacity == 0.75)
    }

    @Test func importsStoredZipAssetsAndRejectsBadChecksum() throws {
        let archive = OrigamiFixture.zip([
            ("Example.diamond/graph", OrigamiFixture.graph()),
            ("Example.diamond/resources/42.png", Data([1, 2, 3])),
        ])
        let result = try OrigamiImport.load(archive)
        #expect(result.package.assets["42.png"] == Data([1, 2, 3]))
        var corrupt = archive
        let payload = 30 + "Example.diamond/graph".utf8.count
        corrupt[payload + 4] = 0
        #expect(throws: OrigamiImport.Error.self) { try OrigamiImport.load(corrupt) }
    }

    @Test func importsSlicesAtTheirOwnOrigin() throws {
        let graph = OrigamiFixture.graph()
        let zip = OrigamiFixture.zip([("Example.diamond/graph", graph)])
        for file in [graph, zip] {
            let data = Data(repeating: 0xff, count: 37) + file
            let result = try OrigamiImport.load(data.dropFirst(37))
            #expect(result.package.document.screen.children.first?.name == "Imported card")
        }
    }

    @Test func rejectsMismatchedCableTypesWithoutLosingTheView() throws {
        let result = try OrigamiImport.load(OrigamiFixture.graph(property: "Background"))
        #expect(result.package.document.screen.children.first?.name == "Imported card")
        #expect(result.package.document.graph.connections.isEmpty)
        #expect(result.warnings.contains { $0.contains("number to color") })
    }

    @Test func optionPickerPreservesSizeModesThroughBinding() throws {
        let grow = try OrigamiImport.load(OrigamiFixture.dimensionModeGraph(option: 0)).package.document
        let growLayer = try #require(grow.screen.children.first)
        #expect(growLayer.value(.widthMode) == .text("Grow"))
        #expect(growLayer.value(.heightMode) == .text("Grow"))

        let fixed = try OrigamiImport.load(OrigamiFixture.dimensionModeGraph(option: 1)).package.document
        let fixedLayer = try #require(fixed.screen.children.first)
        #expect(fixedLayer.value(.widthMode) == .text("Fixed"))
        #expect(fixedLayer.value(.heightMode) == .text("Fixed"))

        let dynamic = try OrigamiImport.load(OrigamiFixture.dimensionModeGraph(option: 0, dynamicOption: true)).package.document
        let dynamicLayer = try #require(dynamic.screen.children.first)
        #expect(dynamicLayer.value(.widthMode) == .text("Grow"))
        #expect(dynamicLayer.value(.heightMode) == .text("Grow"))
        let view = try #require(dynamic.graph.viewNode(layer: dynamicLayer.id))
        let modeNodes = dynamic.graph.nodes.filter { $0.kind == "origamiOptionPicker" && $0.valueType == .text }
        #expect(modeNodes.count == 1)
        let modes = try #require(modeNodes.first)
        #expect(modes.inputs["value0"] == .text("Grow"))
        #expect(modes.inputs["value1"] == .text("Fixed"))
        #expect(dynamic.graph.connections.contains {
            $0.from == PortRef(node: modes.id, port: "value") && $0.to == PortRef(node: view.id, port: "widthMode")
        })
        #expect(dynamic.graph.connections.contains {
            $0.from == PortRef(node: modes.id, port: "value") && $0.to == PortRef(node: view.id, port: "heightMode")
        })
        let runtime = Runtime(document: dynamic)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.resolved.find(dynamicLayer.id)?.value(.widthMode) == .text("Grow"))
        #expect(runtime.resolved.find(dynamicLayer.id)?.value(.heightMode) == .text("Grow"))
    }

    @Test func sharedNestedOptionPickersKeepOneCompanionPerSelector() throws {
        let document = try OrigamiImport.load(OrigamiFixture.dimensionModeGraph(nested: true)).package.document
        let layer = try #require(document.screen.children.first)
        #expect(layer.value(.widthMode) == .text("Grow"))
        #expect(layer.value(.heightMode) == .text("Grow"))
        let modeNodes = document.graph.nodes.filter { $0.kind == "origamiOptionPicker" && $0.valueType == .text }
        #expect(modeNodes.count == 2)
        let inner = try #require(modeNodes.first { $0.inputCount == 2 })
        let outer = try #require(modeNodes.first { $0.inputCount == 3 })
        #expect(inner.inputs["value0"] == .text("Grow"))
        #expect(inner.inputs["value1"] == .text("Fixed"))
        #expect(outer.inputs["value0"] == nil)
        #expect(outer.inputs["value1"] == nil)
        #expect(outer.inputs["value2"] == .text("Grow"))
        let outerInputs = document.graph.connections.filter {
            $0.to.node == outer.id && ($0.to.port == "value0" || $0.to.port == "value1")
        }
        #expect(outerInputs.count == 2)
        #expect(outerInputs.allSatisfy { $0.from == PortRef(node: inner.id, port: "value") })
        let view = try #require(document.graph.viewNode(layer: layer.id))
        #expect(document.graph.connections.contains {
            $0.from == PortRef(node: outer.id, port: "value") && $0.to == PortRef(node: view.id, port: "widthMode")
        })
        #expect(document.graph.connections.contains {
            $0.from == PortRef(node: outer.id, port: "value") && $0.to == PortRef(node: view.id, port: "heightMode")
        })
    }

    @Test func rejectsTruncatedAndInvalidGraphs() {
        let graph = OrigamiFixture.graph()
        #expect(throws: OrigamiImport.Error.self) { try OrigamiImport.load(Data(graph.prefix(12))) }
        #expect(throws: OrigamiImport.Error.self) { try OrigamiImport.load(Data([0, 1, 2, 3])) }
        var corrupt = graph
        corrupt[0] = 0xff
        corrupt[1] = 0xff
        corrupt[2] = 0xff
        corrupt[3] = 0x7f
        #expect(throws: OrigamiImport.Error.self) { try OrigamiImport.load(corrupt) }
    }
}

/// Builds a small ORGM file without relying on another application's installation.
private enum OrigamiFixture {
    struct Builder {
        var data = Data([0, 0, 0, 0, 79, 82, 71, 77])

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
    }

    static func zip(_ entries: [(String, Data)]) -> Data {
        func little(_ value: UInt64, _ count: Int) -> Data {
            Data((0..<count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
        }
        func crc(_ bytes: Data) -> UInt32 {
            var value: UInt32 = 0xffffffff
            for byte in bytes {
                value ^= UInt32(byte)
                for _ in 0..<8 { value = (value >> 1) ^ (value & 1 == 0 ? 0 : 0xedb88320) }
            }
            return value ^ 0xffffffff
        }
        var archive = Data(), directory = Data()
        for (path, content) in entries {
            let name = Data(path.utf8), offset = archive.count, sum = crc(content)
            archive.append(little(0x04034b50, 4))
            archive.append(little(20, 2))
            archive.append(little(0, 2))
            archive.append(little(0, 2))
            archive.append(Data(count: 4))
            archive.append(little(UInt64(sum), 4))
            archive.append(little(UInt64(content.count), 4))
            archive.append(little(UInt64(content.count), 4))
            archive.append(little(UInt64(name.count), 2))
            archive.append(little(0, 2))
            archive.append(name)
            archive.append(content)
            directory.append(little(0x02014b50, 4))
            directory.append(little(20, 2))
            directory.append(little(20, 2))
            directory.append(little(0, 2))
            directory.append(little(0, 2))
            directory.append(Data(count: 4))
            directory.append(little(UInt64(sum), 4))
            directory.append(little(UInt64(content.count), 4))
            directory.append(little(UInt64(content.count), 4))
            directory.append(little(UInt64(name.count), 2))
            directory.append(Data(count: 12))
            directory.append(little(UInt64(offset), 4))
            directory.append(name)
        }
        let start = archive.count
        archive.append(directory)
        archive.append(little(0x06054b50, 4))
        archive.append(Data(count: 4))
        archive.append(little(UInt64(entries.count), 2))
        archive.append(little(UInt64(entries.count), 2))
        archive.append(little(UInt64(directory.count), 4))
        archive.append(little(UInt64(start), 4))
        archive.append(little(0, 2))
        return archive
    }

    static func dimensionTable(_ b: inout Builder, mode: UInt64, value: Double) -> Int {
        let t = b.table(2, [0, 1])
        b.number(b.slot(t, 0), mode, 1)
        b.number(b.slot(t, 1), value.bitPattern, 8)
        return t
    }

    static func sizeTable(_ b: inout Builder, widthMode: UInt64, width: Double, heightMode: UInt64, height: Double) -> Int {
        let value = b.table(13, [0, 12])
        b.number(b.slot(value, 0), 17, 1)
        let dimensions = b.table(2, [0, 1])
        b.link(b.slot(value, 12), dimensions)
        let x = dimensionTable(&b, mode: widthMode, value: width)
        let y = dimensionTable(&b, mode: heightMode, value: height)
        b.link(b.slot(dimensions, 0), x)
        b.link(b.slot(dimensions, 1), y)
        return value
    }

    static func typeInfo(_ b: inout Builder, type: UInt64, subtype: UInt64 = 0) -> Int {
        let t = b.table(2, [0, 1])
        b.number(b.slot(t, 0), type, 1)
        b.number(b.slot(t, 1), subtype, 1)
        return t
    }

    static func numberValue(_ b: inout Builder, _ value: Double) -> Int {
        let t = b.table(2, [0, 1])
        b.number(b.slot(t, 0), 0, 1)
        b.number(b.slot(t, 1), value.bitPattern, 8)
        return t
    }

    static func optionPort(_ b: inout Builder, id: UInt64, option: Double) -> Int {
        let port = b.table(5, [0, 2, 3, 4])
        b.number(b.slot(port, 0), id, 8)
        let name = b.string("Option")
        b.link(b.slot(port, 2), name)
        let info = typeInfo(&b, type: 6)
        b.link(b.slot(port, 3), info)
        let value = numberValue(&b, option)
        b.link(b.slot(port, 4), value)
        return port
    }

    static func sizePort(
        _ b: inout Builder, id: UInt64, name: String,
        widthMode: UInt64, width: Double, heightMode: UInt64, height: Double
    ) -> Int {
        let port = b.table(5, [0, 2, 3, 4])
        b.number(b.slot(port, 0), id, 8)
        let portName = b.string(name)
        b.link(b.slot(port, 2), portName)
        let info = typeInfo(&b, type: 17)
        b.link(b.slot(port, 3), info)
        let value = sizeTable(&b, widthMode: widthMode, width: width, heightMode: heightMode, height: height)
        b.link(b.slot(port, 4), value)
        return port
    }

    static func sizeOutputPort(_ b: inout Builder, id: UInt64, name: String) -> Int {
        let port = b.table(4, [0, 2, 3])
        b.number(b.slot(port, 0), id, 8)
        let portName = b.string(name)
        b.link(b.slot(port, 2), portName)
        let info = typeInfo(&b, type: 17)
        b.link(b.slot(port, 3), info)
        return port
    }

    static func cable(_ b: inout Builder, vector: Int, index: Int, from: (UInt64, UInt64), to: (UInt64, UInt64)) {
        let t = b.table(4, [0, 1, 2, 3])
        b.link(vector + 4 + index * 4, t)
        b.number(b.slot(t, 0), from.0, 8)
        b.number(b.slot(t, 1), from.1, 8)
        b.number(b.slot(t, 2), to.0, 8)
        b.number(b.slot(t, 3), to.1, 8)
    }

    static func dimensionModeGraph(option: Double = 0, dynamicOption: Bool = false, nested: Bool = false) -> Data {
        var b = Builder()
        let root = b.table(5, [4])
        b.number(0, UInt64(root), 4)
        let patch = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), patch)
        let patches = b.vector(nested ? 5 : (dynamicOption ? 4 : 3))
        b.link(b.slot(patch, 9), patches)
        let hierarchy = b.table(3, [1])
        b.link(b.slot(patch, 3), hierarchy)
        let children = b.vector(1)
        b.link(b.slot(hierarchy, 1), children)
        let layerHierarchy = b.table(3, [0])
        b.link(children + 4, layerHierarchy)
        b.number(b.slot(layerHierarchy, 0), 42, 8)

        let layer = b.table(11, [0, 1, 4, 5])
        b.link(patches + 4, layer)
        b.number(b.slot(layer, 0), 42, 8)
        b.number(b.slot(layer, 1), 7000, 2)
        let layerName = b.string("Imported card")
        b.link(b.slot(layer, 4), layerName)
        let layerInputs = b.vector(1)
        b.link(b.slot(layer, 5), layerInputs)
        let layerSize = sizePort(&b, id: 99, name: "Size", widthMode: 0, width: 300, heightMode: 0, height: 300)
        b.link(layerInputs + 4, layerSize)

        let binding = b.table(11, [0, 1, 2, 4, 5, 6])
        b.link(patches + 8, binding)
        b.number(b.slot(binding, 0), 43, 8)
        b.number(b.slot(binding, 1), 4001, 2)
        let bindingProto = b.string("builtin.layer.binding")
        b.link(b.slot(binding, 2), bindingProto)
        let bindingName = b.string("Size")
        b.link(b.slot(binding, 4), bindingName)
        let bindingInputs = b.vector(1)
        b.link(b.slot(binding, 5), bindingInputs)
        let bindingInput = sizePort(&b, id: 100, name: "Size", widthMode: 0, width: 300, heightMode: 0, height: 300)
        b.link(bindingInputs + 4, bindingInput)
        let bindingOutputs = b.vector(1)
        b.link(b.slot(binding, 6), bindingOutputs)
        let bindingOutput = sizeOutputPort(&b, id: 101, name: "Size")
        b.link(bindingOutputs + 4, bindingOutput)

        let picker = b.table(11, [0, 1, 2, 4, 5, 6])
        b.link(patches + 12, picker)
        b.number(b.slot(picker, 0), 44, 8)
        b.number(b.slot(picker, 1), 4000, 2)
        let pickerProto = b.string("builtin.multiplexer")
        b.link(b.slot(picker, 2), pickerProto)
        let pickerName = b.string("Option Picker")
        b.link(b.slot(picker, 4), pickerName)
        let pickerInputs = b.vector(3)
        b.link(b.slot(picker, 5), pickerInputs)
        let pickerOption = optionPort(&b, id: 102, option: option)
        b.link(pickerInputs + 4, pickerOption)
        let pickerValue0 = sizePort(&b, id: 103, name: "", widthMode: 2, width: 150, heightMode: 2, height: 150)
        b.link(pickerInputs + 8, pickerValue0)
        let pickerValue1 = sizePort(&b, id: 104, name: "", widthMode: 0, width: 40, heightMode: 0, height: 20)
        b.link(pickerInputs + 12, pickerValue1)
        let pickerOutputs = b.vector(1)
        b.link(b.slot(picker, 6), pickerOutputs)
        let pickerOutput = sizeOutputPort(&b, id: 105, name: "")
        b.link(pickerOutputs + 4, pickerOutput)

        var bindingSourcePort: UInt64 = 105
        var counterPatch: UInt64 = 45
        var counterPatchIndex = 3
        if nested {
            let outer = b.table(11, [0, 1, 2, 4, 5, 6])
            b.link(patches + 16, outer)
            b.number(b.slot(outer, 0), 45, 8)
            b.number(b.slot(outer, 1), 4000, 2)
            let outerProto = b.string("builtin.multiplexer")
            b.link(b.slot(outer, 2), outerProto)
            let outerName = b.string("Outer Option Picker")
            b.link(b.slot(outer, 4), outerName)
            let outerInputs = b.vector(4)
            b.link(b.slot(outer, 5), outerInputs)
            let outerOption = optionPort(&b, id: 112, option: 0)
            b.link(outerInputs + 4, outerOption)
            let outerValue0 = sizePort(&b, id: 113, name: "", widthMode: 0, width: 40, heightMode: 0, height: 20)
            b.link(outerInputs + 8, outerValue0)
            let outerValue1 = sizePort(&b, id: 114, name: "", widthMode: 0, width: 40, heightMode: 0, height: 20)
            b.link(outerInputs + 12, outerValue1)
            let outerValue2 = sizePort(&b, id: 115, name: "", widthMode: 2, width: 150, heightMode: 2, height: 150)
            b.link(outerInputs + 16, outerValue2)
            let outerOutputs = b.vector(1)
            b.link(b.slot(outer, 6), outerOutputs)
            let outerOutput = sizeOutputPort(&b, id: 116, name: "")
            b.link(outerOutputs + 4, outerOutput)
            bindingSourcePort = 116
            counterPatch = 46
            counterPatchIndex = 4
        }

        var counterOutputPort: UInt64 = 0
        if dynamicOption || nested {
            let counter = b.table(11, [0, 1, 2, 4, 5, 6])
            b.link(patches + 4 + counterPatchIndex * 4, counter)
            b.number(b.slot(counter, 0), counterPatch, 8)
            b.number(b.slot(counter, 1), 4007, 2)
            let counterProto = b.string("builtin.counter")
            b.link(b.slot(counter, 2), counterProto)
            let counterName = b.string("Counter")
            b.link(b.slot(counter, 4), counterName)
            let counterInputs = b.vector(1)
            b.link(b.slot(counter, 5), counterInputs)
            let increase = b.table(5, [0, 2])
            b.link(counterInputs + 4, increase)
            b.number(b.slot(increase, 0), 110, 8)
            let increaseName = b.string("Increase")
            b.link(b.slot(increase, 2), increaseName)
            let counterOutputs = b.vector(1)
            b.link(b.slot(counter, 6), counterOutputs)
            let counterOutput = b.table(4, [0, 2, 3])
            b.link(counterOutputs + 4, counterOutput)
            counterOutputPort = 117
            b.number(b.slot(counterOutput, 0), counterOutputPort, 8)
            let counterOutputName = b.string("")
            b.link(b.slot(counterOutput, 2), counterOutputName)
            let counterInfo = typeInfo(&b, type: 6)
            b.link(b.slot(counterOutput, 3), counterInfo)
        }

        let cables = b.vector(nested ? 6 : (dynamicOption ? 3 : 2))
        b.link(b.slot(patch, 10), cables)
        var cableIndex = 0
        if nested {
            cable(&b, vector: cables, index: cableIndex, from: (44, 105), to: (45, 113))
            cableIndex += 1
            cable(&b, vector: cables, index: cableIndex, from: (44, 105), to: (45, 114))
            cableIndex += 1
            cable(&b, vector: cables, index: cableIndex, from: (45, bindingSourcePort), to: (43, 100))
            cableIndex += 1
        } else {
            cable(&b, vector: cables, index: cableIndex, from: (44, bindingSourcePort), to: (43, 100))
            cableIndex += 1
        }
        cable(&b, vector: cables, index: cableIndex, from: (43, 101), to: (42, 99))
        cableIndex += 1
        if dynamicOption || nested {
            cable(&b, vector: cables, index: cableIndex, from: (counterPatch, counterOutputPort), to: (44, 102))
            cableIndex += 1
            if nested {
                cable(&b, vector: cables, index: cableIndex, from: (counterPatch, counterOutputPort), to: (45, 112))
            }
        }
        return b.data
    }

    static func colors() -> Data {
        var b = Builder()
        let root = b.table(5, [3, 4])
        b.number(0, UInt64(root), 4)
        let patch = b.table(10, [9])
        b.link(b.slot(root, 4), patch)
        let patches = b.vector(3)
        b.link(b.slot(patch, 9), patches)
        let map = b.table(1, [0])
        b.link(b.slot(root, 3), map)
        let entries = b.vector(1)
        b.link(b.slot(map, 0), entries)
        let entry = b.table(2, [0, 1])
        b.link(entries + 4, entry)
        b.number(b.slot(entry, 0), 10, 8)

        func inputs(_ index: Int, builtin: UInt64, count: Int) -> Int {
            let patch = b.table(6, [0, 1, 5])
            b.link(patches + 4 * (index + 1), patch)
            b.number(b.slot(patch, 0), UInt64(index + 1), 8)
            b.number(b.slot(patch, 1), builtin, 2)
            let ports = b.vector(count)
            b.link(b.slot(patch, 5), ports)
            return ports
        }
        func port(_ location: Int, id: UInt64, name: String, type: UInt64, subtype: UInt64 = 0, tag: UInt64 = 0) -> Int {
            let port = b.table(5, [0, 1, 2, 3, 4])
            b.link(location, port)
            b.number(b.slot(port, 0), id, 8)
            b.number(b.slot(port, 1), tag, 8)
            let label = b.string(name)
            b.link(b.slot(port, 2), label)
            let info = typeInfo(&b, type: type, subtype: subtype)
            b.link(b.slot(port, 3), info)
            return b.slot(port, 4)
        }
        func writeColor(_ offset: Int) {
            for (component, value) in [0.25, 0.75, 0.5, 0.625].enumerated() {
                b.number(offset + component * 8, value.bitPattern, 8)
            }
        }
        let card = inputs(0, builtin: 7000, count: 2)
        let background = port(card + 4, id: 10, name: "Background", type: 3, subtype: 4)
        let padding = port(card + 8, id: 11, name: "Padding", type: 3, subtype: 12)
        let clear = b.table(1, [0])
        b.number(b.slot(clear, 0), 3, 1)
        b.link(background, clear)
        let vector = b.table(8, [0, 4])
        b.number(b.slot(vector, 0), 3, 1)
        writeColor(b.slot(vector, 4))
        b.link(b.slot(entry, 1), vector)
        b.link(padding, vector)

        let binding = inputs(1, builtin: 4001, count: 1)
        let literal = port(binding + 4, id: 12, name: "Value", type: 30)
        let value = b.table(21, [0, 20])
        b.link(literal, value)
        b.number(b.slot(value, 0), 30, 1)
        let gradient = b.table(1, [0])
        b.link(b.slot(value, 20), gradient)
        let stops = b.vector(1)
        b.link(b.slot(gradient, 0), stops)
        let stop = b.table(5, [1])
        b.link(stops + 4, stop)
        writeColor(b.slot(stop, 1))

        let text = inputs(2, builtin: 7002, count: 1)
        let style = port(text + 4, id: 13, name: "Text Attributes", type: 18, tag: 188)
        let formatted = b.table(14, [0, 13])
        b.link(style, formatted)
        b.number(b.slot(formatted, 0), 18, 1)
        let attributes = b.table(2, [0, 1])
        b.link(b.slot(formatted, 13), attributes)
        b.number(b.slot(attributes, 0), 1, 8)
        let runs = b.vector(1)
        b.link(b.slot(attributes, 1), runs)
        let run = b.table(7, [0, 3])
        b.link(runs + 4, run)
        let range = b.table(2, [1])
        b.link(b.slot(run, 0), range)
        b.number(b.slot(range, 1), 1, 8)
        writeColor(b.slot(run, 3))
        return b.data
    }

    static func pagesWithSharedControl() -> Data {
        var b = Builder()
        let root = b.table(5, [4])
        b.number(0, UInt64(root), 4)
        let patch = b.table(11, [3, 9])
        b.link(b.slot(root, 4), patch)
        let patches = b.vector(3)
        b.link(b.slot(patch, 9), patches)
        let hierarchy = b.table(3, [1])
        b.link(b.slot(patch, 3), hierarchy)
        let children = b.vector(3)
        b.link(b.slot(hierarchy, 1), children)
        for (index, prototype) in ["ios.Screen", "desktop.Screen", "builtin.layer.layer"].enumerated() {
            let id = UInt64(index + 1)
            let child = b.table(3, [0])
            b.link(children + 4 * (index + 1), child)
            b.number(b.slot(child, 0), id, 8)
            let layer = b.table(11, [0, 1, 2])
            b.link(patches + 4 * (index + 1), layer)
            b.number(b.slot(layer, 0), id, 8)
            b.number(b.slot(layer, 1), 7000, 2)
            let kind = b.string(prototype)
            b.link(b.slot(layer, 2), kind)
        }
        return b.data
    }

    static func pageWithEdgeSwipe(_ enabled: Bool) -> Data {
        var b = Builder()
        let root = b.table(5, [3, 4])
        b.number(0, UInt64(root), 4)
        let patch = b.table(11, [3, 9])
        b.link(b.slot(root, 4), patch)
        let patches = b.vector(1)
        b.link(b.slot(patch, 9), patches)
        let hierarchy = b.table(3, [1])
        b.link(b.slot(patch, 3), hierarchy)
        let children = b.vector(1)
        b.link(b.slot(hierarchy, 1), children)
        let layerHierarchy = b.table(3, [0])
        b.link(children + 4, layerHierarchy)
        b.number(b.slot(layerHierarchy, 0), 42, 8)
        let layer = b.table(11, [0, 1, 2, 4, 5])
        b.link(patches + 4, layer)
        b.number(b.slot(layer, 0), 42, 8)
        b.number(b.slot(layer, 1), 7000, 2)
        let prototype = b.string("ios.Screen")
        b.link(b.slot(layer, 2), prototype)
        let name = b.string("Screen")
        b.link(b.slot(layer, 4), name)
        let inputs = b.vector(1)
        b.link(b.slot(layer, 5), inputs)
        let port = b.table(8, [0, 1, 2, 3])
        b.link(inputs + 4, port)
        b.number(b.slot(port, 0), 99, 8)
        b.number(b.slot(port, 1), 104, 8)
        let portName = b.string("Edge Swipe")
        b.link(b.slot(port, 2), portName)
        let info = b.table(2, [0, 1])
        b.link(b.slot(port, 3), info)
        b.number(b.slot(info, 0), 5, 1)
        let map = b.table(1, [0])
        b.link(b.slot(root, 3), map)
        let entries = b.vector(1)
        b.link(b.slot(map, 0), entries)
        let entry = b.table(2, [0, 1])
        b.link(entries + 4, entry)
        b.number(b.slot(entry, 0), 99, 8)
        let value = b.table(7, [0, 6])
        b.link(b.slot(entry, 1), value)
        b.number(b.slot(value, 0), 5, 1)
        b.number(b.slot(value, 6), enabled ? 1 : 0, 1)
        return b.data
    }

    static func graph(property: String = "Opacity", operandCount: Int = 2) -> Data {
        var b = Builder()
        let root = b.table(5, [3, 4])
        b.number(0, UInt64(root), 4)
        let patch = b.table(11, [3, 9, 10])
        b.link(b.slot(root, 4), patch)
        let patches = b.vector(2)
        b.link(b.slot(patch, 9), patches)
        let hierarchy = b.table(3, [1])
        b.link(b.slot(patch, 3), hierarchy)
        let children = b.vector(1)
        b.link(b.slot(hierarchy, 1), children)
        let layerHierarchy = b.table(3, [0])
        b.link(children + 4, layerHierarchy)
        b.number(b.slot(layerHierarchy, 0), 42, 8)
        let layer = b.table(11, [0, 1, 4, 5])
        b.link(patches + 4, layer)
        b.number(b.slot(layer, 0), 42, 8)
        b.number(b.slot(layer, 1), 7000, 2)
        let name = b.string("Imported card")
        b.link(b.slot(layer, 4), name)
        let inputs = b.vector(1)
        b.link(b.slot(layer, 5), inputs)
        let port = b.table(5, [0, 2])
        b.link(inputs + 4, port)
        b.number(b.slot(port, 0), 99, 8)
        let portName = b.string(property)
        b.link(b.slot(port, 2), portName)
        let map = b.table(1, [0])
        b.link(b.slot(root, 3), map)
        let entries = b.vector(1)
        b.link(b.slot(map, 0), entries)
        let entry = b.table(2, [0, 1])
        b.link(entries + 4, entry)
        b.number(b.slot(entry, 0), 99, 8)
        let value = b.table(2, [1])
        b.link(b.slot(entry, 1), value)
        b.number(b.slot(value, 1), Double(0.4).bitPattern, 8)
        let add = b.table(11, [0, 1, 5, 6])
        b.link(patches + 8, add)
        b.number(b.slot(add, 0), 43, 8)
        b.number(b.slot(add, 1), 1000, 2)
        let addInputs = b.vector(operandCount)
        b.link(b.slot(add, 5), addInputs)
        for index in 0..<operandCount {
            let input = b.table(5, [0, 2, 4])
            b.link(addInputs + 4 + index * 4, input)
            b.number(b.slot(input, 0), UInt64(100 + index), 8)
            let label = b.string("")
            b.link(b.slot(input, 2), label)
            let literal = b.table(2, [1])
            b.link(b.slot(input, 4), literal)
            b.number(b.slot(literal, 1), Double(0.25).bitPattern, 8)
        }
        let outputs = b.vector(1)
        b.link(b.slot(add, 6), outputs)
        let output = b.table(3, [0, 2])
        b.link(outputs + 4, output)
        b.number(b.slot(output, 0), 200, 8)
        let outputName = b.string("Result")
        b.link(b.slot(output, 2), outputName)
        let cables = b.vector(1)
        b.link(b.slot(patch, 10), cables)
        let cable = b.table(4, [0, 1, 2, 3])
        b.link(cables + 4, cable)
        b.number(b.slot(cable, 0), 43, 8)
        b.number(b.slot(cable, 1), 200, 8)
        b.number(b.slot(cable, 2), 42, 8)
        b.number(b.slot(cable, 3), 99, 8)
        return b.data
    }
}
