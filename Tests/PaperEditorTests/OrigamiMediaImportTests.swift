import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

@Suite struct OrigamiMediaImportTests {
    private typealias Port = OrigamiGraph.SourcePort

    @Test func locationReopensWithNamedFloatPresetsAndFullPrecisionDeviceCoordinates() throws {
        let latitude = 19.0176147
        let longitude = 72.8561644
        let cases: [(Double, String, Double, Double)] = [
            (0, "", latitude, longitude),
            (1, "London, England", Double(Float(51.50998)), Double(Float(-0.1337))),
            (4, "Mumbai, India", 19.017614364624023, Double(Float(longitude))),
            (13, "Rio de Janeiro, Brazil", Double(Float(-22.9035393)), Double(Float(-43.2095869))),
        ]
        for (index, name, expectedLatitude, expectedLongitude) in cases {
            var graph = OrigamiGraph(data: Data(), assets: [:])
            graph.patches[1] = .init(
                builtin: 7113, prototype: "builtin.gps", name: "Location",
                inputs: [Port(id: 11, name: "Override", defaultValue: .number(0), type: 6)],
                outputs: [Port(id: 12, name: "Latitude", type: 0), Port(id: 13, name: "Longitude", type: 0),
                          Port(id: 14, name: "Name", type: 11)]
            )
            graph.patchOrder = [1]
            graph.values[11] = .number(index)
            try graph.prepareMedia()
            var cables: [Connection] = []
            try graph.connectMedia(screen: Layer(kind: .screen), cables: &cables)
            let location = try #require(graph.nodes[1])
            let lat = try #require(graph.ports[1]?[12])
            let lon = try #require(graph.ports[1]?[13])
            let label = try #require(graph.ports[1]?[14])
            #expect(PatchRegistry.standard.ports(for: location).output(label)?.name == "Name")
            // The override reads the device itself: no Location patch asks for it regardless.
            #expect(!graph.generated.contains { $0.kind == "location" } && cables.isEmpty)
            let document = PaperModel.Document(graph: Graph(nodes: [location] + graph.generated, connections: cables))
            let reopened = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
            let runtime = Runtime(document: reopened)
            runtime.setDevice("location.latitude", .number(latitude))
            runtime.setDevice("location.longitude", .number(longitude))
            runtime.setDevice("location.available", .bool(true))
            runtime.tick(dt: 0)
            #expect(runtime.outputValues(.init(node: location.id, port: lat)) == [.number(expectedLatitude)])
            #expect(runtime.outputValues(.init(node: location.id, port: lon)) == [.number(expectedLongitude)])
            #expect(runtime.outputValues(.init(node: location.id, port: label)) == [.text(name)])
            #expect(runtime.capabilities.contains(.location) == (index == 0))
        }
    }

    /// LocationPatch::Ports tags, not names, decide the ports (builtin 7113, renamed ports),
    /// and the preset the file chose reopens as an editable choice that can pick the device.
    @Test func locationMapsPortsByTagAndReopensAsAnEditableChoice() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches[1] = .init(
            builtin: 7113, prototype: "", name: "Where",
            inputs: [Port(id: 11, name: "Lieu", defaultValue: .number(0), type: 6, tag: 1)],
            outputs: [Port(id: 12, name: "Lat", type: 0, tag: 10), Port(id: 13, name: "Lng", type: 0, tag: 11),
                      Port(id: 14, name: "Nom", type: 11, tag: 12)]
        )
        graph.patchOrder = [1]
        graph.values[11] = .number(5)
        #expect(graph.handlesMedia(try #require(graph.patches[1])))
        try graph.prepareMedia()
        var cables: [Connection] = []
        try graph.connectMedia(screen: Layer(kind: .screen), cables: &cables)
        #expect(graph.ports[1] == [11: "override", 12: "latitude", 13: "longitude", 14: "name"])
        let location = try #require(graph.nodes[1])
        #expect(location.kind == OrigamiLocation.kind && location.inputs["override"] == .number(5))
        let override = try #require(PatchRegistry.standard.ports(for: location).input("override"))
        #expect(override.options.count == 14 && override.options[0] == "None" && override.options[5] == "Tokyo, Japan")

        var document = PaperModel.Document(graph: Graph(nodes: [location], connections: cables))
        document = try JSONDecoder().decode(PaperModel.Document.self, from: JSONEncoder().encode(document))
        let runtime = Runtime(document: document)
        runtime.setDevice("location.latitude", .number(1.5))
        runtime.setDevice("location.longitude", .number(2.5))
        runtime.setDevice("location.available", .bool(true))
        runtime.tick(dt: 1 / 60)
        let name = PortRef(node: location.id, port: "name")
        #expect(runtime.outputValues(name) == [.text("Tokyo, Japan")])
        #expect(!runtime.capabilities.contains(.location))

        // Choosing None after reopening reads the device, and asks for it.
        document.graph.update(location.id) { $0.inputs["override"] = .number(0) }
        runtime.update(document: document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(PortRef(node: location.id, port: "latitude")) == [.number(1.5)])
        #expect(runtime.outputValues(name) == [.text("")])
        #expect(runtime.capabilities == [.location])
    }

    @Test func videoLayerRoutesNaturalSizeThroughVideoTime() throws {
        let videoID: UInt64 = 7007
        let layer = Layer(name: "Video", kind: .video)
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [
            videoID: .init(
                builtin: 7007, prototype: "builtin.layer.video", name: "Video",
                inputs: [Port(id: 71, name: "Video", defaultValue: .text("clip.mov"), type: 13),
                         Port(id: 72, name: "Play", defaultValue: .bool(true), type: 5)],
                outputs: [Port(id: 81, name: "Current Time", type: 3),
                          Port(id: 82, name: "Duration", type: 3),
                          Port(id: 83, name: "Natural Size", type: 2, subtype: 2)]
            ),
        ]
        graph.patchOrder = [videoID]
        graph.layers[videoID] = layer
        graph.nodes[videoID] = PatchNode(kind: PatchKind.view, position: .zero, layerID: layer.id)
        var cables: [Connection] = []
        try graph.connectMedia(screen: Layer(kind: .screen), cables: &cables)
        let size = try #require(graph.routedOutputs[videoID]?[83])
        #expect(size.port == "size")
        let time = try #require(graph.generated.first { $0.kind == PatchKind.videoTime })
        #expect(PatchRegistry.standard.ports(for: time).output("size")?.type == .size)
        #expect(graph.routedOutputs[videoID]?[82]?.port == "duration")
    }

    @Test func microphoneRecordCableControlsMeteringAfterReopening() throws {
        typealias Patch = OrigamiSoundPlayerImportTests.Patch
        let data = OrigamiSoundPlayerImportTests.file([
            Patch(id: 1, builtin: 4001, name: "Listen", inputs: [.init(id: 11, tag: 1, type: 5, literal: .bool(false))],
                  outputs: [.init(id: 12, tag: 2, type: 5)]),
            Patch(id: 2, builtin: 7104, name: "Mic", inputs: [
                .init(id: 21, tag: 1, type: 5, literal: .bool(true)),
                .init(id: 22, tag: 3, type: 5, literal: .bool(true)),
            ], outputs: [.init(id: 23, tag: 20, type: 24, subtype: 1)]),
            Patch(id: 3, builtin: 7111, name: "Meter", inputs: [.init(id: 31, tag: 1, type: 24, subtype: 1)],
                  outputs: [.init(id: 32, tag: 11, type: 0)]),
        ], cables: [((1, 12), (2, 22)), ((2, 23), (3, 31))])
        let imported = try OrigamiImport.load(data)
        var document = try DocumentPackage(fileWrapper: imported.package.fileWrapper()).document
        let control = try #require(document.graph.nodes.first { $0.name == "Listen" })
        let meter = try #require(document.graph.nodes.first { $0.kind == OrigamiAudioMetering.kind })
        let volume = PortRef(node: meter.id, port: "volume")
        let runtime = Runtime(document: document)
        runtime.setDevice("microphone.level", .number(1))
        runtime.tick(dt: 0)
        #expect(runtime.capabilities.isEmpty)
        #expect(runtime.outputValue(volume) == .number(0))

        document.graph.update(control.id) { $0.inputs["value"] = .bool(true) }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.capabilities == [.microphone])
        #expect(runtime.outputValue(volume) == .number(1))

        document.graph.update(control.id) { $0.inputs["value"] = .bool(false) }
        runtime.update(document: document)
        for _ in 0..<3 {
            runtime.tick(dt: 1 / 60)
            #expect(runtime.capabilities.isEmpty)
            #expect(runtime.outputValue(volume) == .number(1))
            #expect(runtime.needsAnotherFrame)
        }
        runtime.tick(dt: 1 / 60)
        #expect(runtime.capabilities.isEmpty)
        #expect(runtime.outputValue(volume) == .number(0))

        // A fresh reading resets the hold, but removing the path clears it immediately.
        document.graph.update(control.id) { $0.inputs["value"] = .bool(true) }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(volume) == .number(1))
        document.graph.disconnect(input: .init(node: meter.id, port: "metering"))
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(volume) == .number(0))
    }

    @Test func importedMicrophoneDefaultsRecordOffEvenWithoutAStoredValue() throws {
        for inputs in [[Port](), [Port(id: 12, name: "Record", type: 5, tag: 3)]] {
            var graph = OrigamiGraph(data: Data(), assets: [:])
            graph.patches[1] = .init(
                builtin: 7104, prototype: "", name: "Mic",
                inputs: [Port(id: 11, name: "Enable", defaultValue: .bool(true), type: 5)] + inputs,
                outputs: [Port(id: 13, name: "Metering", type: 24, tag: 20)]
            )
            graph.patchOrder = [1]
            try graph.prepareMedia()
            var cables: [Connection] = []
            try graph.connectMedia(screen: Layer(kind: .screen), cables: &cables)
            let mic = try #require(graph.nodes[1])
            let meter = PatchNode(kind: OrigamiAudioMetering.kind)
            cables.append(Connection(from: .init(node: mic.id, port: "metering"), to: .init(node: meter.id, port: "metering")))
            let document = Document(graph: Graph(nodes: [mic, meter] + graph.generated, connections: cables))
            let reopened = try JSONDecoder().decode(Document.self, from: JSONEncoder().encode(document))
            let runtime = Runtime(document: reopened)
            runtime.setDevice("microphone.level", .number(1))
            runtime.tick(dt: 0)
            #expect(runtime.capabilities.isEmpty)
            #expect(runtime.outputValue(.init(node: meter.id, port: "volume")) == .number(0))
        }
    }

    @Test func microphoneUsesTaggedEnableAndMeteringRatherThanMisleadingNames() throws {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches[1] = .init(
            builtin: 7104, prototype: "", name: "Microphone",
            inputs: [Port(id: 11, name: "Activer", defaultValue: .bool(false), type: 5, tag: 1),
                     Port(id: 12, name: "Enable", defaultValue: .bool(true), type: 5, tag: 3)],
            outputs: [Port(id: 13, name: "Niveau", type: 0, tag: 20),
                      Port(id: 14, name: "Metering", type: 0, tag: 22)]
        )
        graph.patchOrder = [1]
        #expect(graph.handlesMedia(try #require(graph.patches[1])))
        try graph.prepareMedia()
        var cables: [Connection] = []
        try graph.connectMedia(screen: Layer(kind: .screen), cables: &cables)
        #expect(graph.ports[1] == [11: "enable", 12: "record", 13: "metering"])
        let pack = try #require(graph.nodes[1])
        var document = Document(graph: Graph(nodes: [pack] + graph.generated, connections: cables))
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.capabilities.isEmpty)
        document.graph.update(pack.id) { $0.inputs["enable"] = .bool(true) }
        runtime.update(document: document)
        runtime.setDevice("microphone.level", .number(0.5))
        runtime.tick(dt: 0)
        #expect(runtime.capabilities == [.microphone])
        #expect(runtime.outputValue(.init(node: pack.id, port: "metering")) == .array([.number(0.5), .number(0)]))
    }

    @Test func audioMeterRoutesBandIndexThroughItsOwnLoop() throws {
        let micID: UInt64 = 1
        let meterID: UInt64 = 2
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patches = [
            micID: .init(
                builtin: 8000, prototype: "builtin.microphone", name: "Microphone",
                inputs: [Port(id: 11, name: "Enable", defaultValue: .bool(true), type: 5),
                         Port(id: 12, name: "Record", defaultValue: .bool(false), type: 5)],
                outputs: [Port(id: 13, name: "Metering", type: 0)]
            ),
            meterID: .init(
                builtin: 8001, prototype: "builtin.audioMetering", name: "Audio Metering",
                inputs: [Port(id: 21, name: "Metering", type: 0),
                         Port(id: 22, name: "Resolution", defaultValue: .number(3), type: 0),
                         Port(id: 23, name: "Format", defaultValue: .number(0), type: 0)],
                outputs: [Port(id: 24, name: "Volume", type: 0),
                          Port(id: 25, name: "Peak Volume", type: 0),
                          Port(id: 26, name: "Index", type: 0),
                          Port(id: 27, name: "Waveform Data", type: 0)]
            ),
        ]
        graph.patchOrder = [micID, meterID]
        graph.connections = [(micID, 13, meterID, 21)]
        graph.values[12] = .bool(true)
        try graph.prepareMedia()

        let micNode = try #require(graph.nodes[micID])
        #expect(graph.ports[micID] == [11: "enable", 12: "record", 13: "metering"])
        let meterNode = try #require(graph.nodes[meterID])
        var cables: [Connection] = []
        try graph.connectMedia(screen: Layer(kind: .screen), cables: &cables)
        let waveform = try #require(graph.routedOutputs[meterID]?[27])
        let index = try #require(graph.routedOutputs[meterID]?[26])
        var connections = cables
        connections.append(Connection(
            from: PortRef(node: micNode.id, port: "metering"), to: PortRef(node: meterNode.id, port: "metering")
        ))
        let runtime = Runtime(document: Document(
            graph: Graph(nodes: Array(graph.nodes.values) + graph.generated, connections: connections)
        ))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(index) == [.number(0), .number(0), .number(0)])
        #expect(runtime.outputValues(waveform) == [.number(0), .number(0), .number(0)])

        runtime.setDevice("microphone.spectrum", .array([0.1, 0.3, 0.4, 0.6, 0.8, 1.0].map(Value.number)))
        runtime.setDevice("microphone.level", .number(1))
        runtime.setDevice("microphone.peak", .number(1))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(index) == [.number(0), .number(1), .number(2)])
        let bands = runtime.outputValues(waveform).map(\.numberValue)
        #expect(bands.count == 3)
        for (band, expected) in zip(bands, [0.1, 0.1, 0.3]) {
            #expect(abs(band - expected) < 0.00001)
        }
    }
}
