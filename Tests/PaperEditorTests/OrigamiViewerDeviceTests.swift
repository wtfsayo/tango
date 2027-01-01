import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@MainActor
@Suite struct OrigamiViewerDeviceTests {
    @Test func legacyHardwareWithoutEnableDrivesAllThreeAxesAfterReopening() throws {
        let file = OrigamiStructureImportTests.file([
            .init(id: 1, builtin: 5008, name: "Motion", inputs: [
                .init(id: 11, tag: 100, type: 6, literal: .integer(1)),
            ], outputs: [.init(id: 12, tag: 1012, type: 2), .init(id: 13, tag: 1002, type: 2),
                         .init(id: 14, tag: 1011, type: 5), .init(id: 15, tag: 1001, type: 5)]),
            .init(id: 2, builtin: 8004, name: "Axes", inputs: [.init(id: 21, tag: 1, type: 2)],
                  outputs: [.init(id: 22, tag: 203, type: 0)]),
        ], cables: [((1, 13), (2, 21))])
        let imported = try OrigamiImport.load(file)
        #expect(!imported.warnings.contains { $0.contains("omitted") })
        var document = try DocumentPackage(fileWrapper: imported.package.fileWrapper()).document
        let motion = try #require(document.graph.nodes.first { $0.kind == "origamiMotion" })
        let axes = try #require(document.graph.nodes.first { $0.kind == "split3D" })
        let runtime = Runtime(document: document)
        #expect(runtime.tick(dt: 0))
        #expect(runtime.origamiMotionSources == [.headphones])
        #expect(!runtime.capabilities.contains(.motion))
        let sample: Value = .array([.number(-2), .number(0.25), .number(0.625)])
        runtime.setDevice(OrigamiMotionSource.headphones.accelerationKey, sample)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: motion.id, port: "hasAcceleration")) == .bool(true))
        #expect(runtime.outputValue(.init(node: motion.id, port: "hasRotationRate")) == .bool(false))
        for (port, expected) in zip(["x", "y", "z"], sample.arrayValue) {
            #expect(runtime.outputValue(.init(node: axes.id, port: port)) == expected)
        }
        document.graph.update(motion.id) { $0.inputs["enabled"] = .bool(false) }
        runtime.update(document: document)
        #expect(!runtime.tick(dt: 0))
        #expect(runtime.origamiMotionSources.isEmpty)
        #expect(runtime.outputValue(.init(node: axes.id, port: "z")) == .number(0))
    }

    @Test func motionLoopsWrapShortInputsAndStopRequestingRemovedRows() throws {
        var graph = Graph()
        let enable = graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array([.bool(true), .bool(false)])], valueType: .bool))
        let hardware = graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array([.number(0), .number(0), .number(1)])], valueType: .number))
        let motion = graph.add(PatchNode(kind: "origamiMotion"))
        graph.connect(from: .init(node: enable, port: "value"), to: .init(node: motion, port: "enabled"))
        graph.connect(from: .init(node: hardware, port: "value"), to: .init(node: motion, port: "hardware"))
        var document = PaperModel.Document(graph: graph)
        let runtime = Runtime(document: document)
        let rate: Value = .array([.number(0), .number(-0.25), .number(4)])
        let zero: Value = .array([.number(0), .number(0), .number(0)])
        runtime.setDevice(OrigamiMotionSource.headphones.rotationRateKey, rate)
        runtime.setDevice(OrigamiMotionSource.device.accelerationKey, zero)
        runtime.tick(dt: 0)
        func rows(_ port: String) -> [Value] { runtime.outputValues(.init(node: motion, port: port)) }
        #expect(runtime.origamiMotionSources == [.device, .headphones])
        #expect(rows("hasAcceleration") == [.bool(true), .bool(false), .bool(false)])
        #expect(rows("hasRotationRate") == [.bool(false), .bool(false), .bool(true)])
        #expect(rows("rotationRate") == [zero, zero, rate])
        document.graph.update(hardware) { $0.inputs["array"] = .array([.number(0)]) }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.origamiMotionSources == [.device])
        #expect(rows("rotationRate") == [zero, zero])
        document.graph.update(enable) { $0.inputs["array"] = .array([]) }
        runtime.update(document: document)
        #expect(!runtime.tick(dt: 0))
        #expect(runtime.origamiMotionSources.isEmpty)
        #expect(rows("hasAcceleration") == [.bool(false)])
    }

    @Test func browserTagsKeepButtonDirectionsAndLiveAddressAfterReopening() throws {
        let file = OrigamiStructureImportTests.file([
            .init(id: 1, builtin: 5006, name: "Bar", inputs: [
                .init(id: 11, tag: 112, type: 5, literal: .bool(false)),
                .init(id: 12, tag: 111, type: 5, literal: .bool(true)),
                .init(id: 13, tag: 102, type: 11, literal: .text("example.invalid/a")),
                .init(id: 14, tag: 100, type: 5, literal: .bool(true)),
            ], outputs: []),
            .init(id: 2, builtin: 5007, name: "Buttons", inputs: [], outputs: [
                .init(id: 21, tag: 102, type: 5, subtype: 1), .init(id: 22, tag: 101, type: 5, subtype: 1),
            ]),
            .init(id: 3, builtin: 4007, name: "Clicks", inputs: [.init(id: 31, tag: 11, type: 5, subtype: 1)],
                  outputs: [.init(id: 32, tag: 100, type: 6)]),
        ], cables: [((2, 22), (3, 31))])
        let imported = try OrigamiImport.load(file)
        #expect(!imported.warnings.contains { $0.contains("omitted") })
        var document = try DocumentPackage(fileWrapper: imported.package.fileWrapper()).document
        let chrome = try #require(document.graph.nodes.first { $0.kind == "origamiBrowserChrome" })
        let counter = try #require(document.graph.nodes.first { $0.kind == "counter" })
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.browserChrome?.url == "example.invalid/a")
        #expect(runtime.browserChrome?.enableBack == true)
        #expect(runtime.browserChrome?.enableForward == false)
        runtime.deviceEvent("browser.back")
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: counter.id, port: "value")) == .number(1))
        let urls = document.graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array([.text("a"), .text("b")])], valueType: .text))
        let flags = document.graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array([.bool(false), .bool(false), .bool(true)])], valueType: .bool))
        document.graph.connect(from: .init(node: urls, port: "value"), to: .init(node: chrome.id, port: "url"))
        document.graph.connect(from: .init(node: flags, port: "value"), to: .init(node: chrome.id, port: "enableForward"))
        runtime.update(document: document)
        runtime.deviceEvent("browser.forward")
        runtime.tick(dt: 0)
        #expect(runtime.browserChrome?.url == "a")
        #expect(runtime.browserChrome?.enableForward == true)
        #expect(runtime.outputValue(.init(node: counter.id, port: "value")) == .number(1))
        runtime.restart()
        #expect(runtime.browserChrome == nil)
    }
}
