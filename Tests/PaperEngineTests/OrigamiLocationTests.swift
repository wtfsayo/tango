import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// LocationPatch.cpp: only a row whose Override is 0 reads the device and asks for it
/// (`setNeedsGPS`), and it reads 0, 0 until location is authorized.
@Suite struct OrigamiLocationTests {
    private let frame = 1.0 / 60

    private func override(_ value: Double) -> PatchNode {
        PatchNode(kind: OrigamiLocation.kind, inputs: ["override": .number(value)])
    }

    private func column(_ runtime: Runtime, _ node: NodeID, _ port: String) -> [Value] {
        runtime.outputValues(PortRef(node: node, port: port))
    }

    private func reopened(_ graph: Graph) throws -> Document {
        try JSONDecoder().decode(Document.self, from: JSONEncoder().encode(Document(graph: graph)))
    }

    @Test func presetsAloneNeverAskForTheDeviceAndIgnoreItsReading() throws {
        var graph = Graph()
        let node = graph.add(override(9))
        let runtime = Runtime(document: try reopened(graph))
        runtime.setDevice("location.latitude", .number(1))
        runtime.setDevice("location.longitude", .number(2))
        runtime.setDevice("location.available", .bool(true))
        runtime.advance(seconds: 0.1)
        #expect(runtime.capabilities.isEmpty)
        #expect(column(runtime, node, "latitude") == [.number(Double(Float(37.7873589)))])
        #expect(column(runtime, node, "longitude") == [.number(Double(Float(-122.408227)))])
        #expect(column(runtime, node, "name") == [.text("San Francisco, CA, USA")])
    }

    @Test func aCabledOverrideStartsAndStopsTheRequestAsItIsEdited() throws {
        var graph = Graph()
        let value = graph.add(PatchNode(kind: "value", inputs: ["value": .number(1)], valueType: .number))
        let node = graph.add(override(3))
        graph.connect(from: PortRef(node: value, port: "value"), to: PortRef(node: node, port: "override"))
        var document = try reopened(graph)
        let runtime = Runtime(document: document)
        runtime.tick(dt: frame)
        #expect(column(runtime, node, "name") == [.text("London, England")])
        #expect(!runtime.capabilities.contains(.location))

        // Until authorized, the device row is 0, 0 with no name, yet it asks.
        document.graph.update(value) { $0.inputs["value"] = .number(0) }
        runtime.update(document: document)
        runtime.setDevice("location.latitude", .number(48.85))
        runtime.setDevice("location.longitude", .number(2.35))
        runtime.tick(dt: frame)
        #expect(runtime.capabilities == [.location])
        #expect(column(runtime, node, "latitude") == [.number(0)] && column(runtime, node, "longitude") == [.number(0)])
        #expect(column(runtime, node, "name") == [.text("")])

        runtime.setDevice("location.available", .bool(true))
        runtime.tick(dt: frame)
        #expect(column(runtime, node, "latitude") == [.number(48.85)] && column(runtime, node, "longitude") == [.number(2.35)])

        // Refused later: back to 0, 0, still asking, as Origami's unauthorized row does.
        runtime.setDevice("location.available", .bool(false))
        runtime.tick(dt: frame)
        #expect(column(runtime, node, "latitude") == [.number(0)])
        #expect(runtime.capabilities == [.location])

        // A preset again: the request ends on that frame.
        document.graph.update(value) { $0.inputs["value"] = .number(13) }
        runtime.update(document: document)
        runtime.tick(dt: frame)
        #expect(runtime.capabilities.isEmpty)
        #expect(column(runtime, node, "name") == [.text("Rio de Janeiro, Brazil")])

        // Deleting a patch that asked stops the request before another frame runs.
        document.graph.update(value) { $0.inputs["value"] = .number(0) }
        runtime.update(document: document)
        runtime.tick(dt: frame)
        #expect(runtime.capabilities == [.location])
        document.graph.remove(node)
        runtime.update(document: document)
        #expect(runtime.capabilities.isEmpty)
    }

    @Test func aMixedLoopAsksOnlyWhileARowPicksTheDevice() throws {
        var graph = Graph()
        let loop = graph.add(PatchNode(
            kind: "loopBuilder", inputs: ["value0": .number(5), "value1": .number(0), "value2": .number(7)], valueType: .number
        ))
        let node = graph.add(override(0))
        graph.connect(from: PortRef(node: loop, port: "loop"), to: PortRef(node: node, port: "override"))
        var document = try reopened(graph)
        let runtime = Runtime(document: document)
        runtime.setDevice("location.latitude", .number(-1))
        runtime.setDevice("location.longitude", .number(-2))
        runtime.setDevice("location.available", .bool(true))
        runtime.tick(dt: frame)
        #expect(column(runtime, node, "name") == [.text("Tokyo, Japan"), .text(""), .text("Hong Kong, China")])
        #expect(column(runtime, node, "latitude")[1] == .number(-1))
        #expect(runtime.capabilities == [.location])

        document.graph.update(loop) { $0.inputs["value1"] = .number(12) }
        runtime.update(document: document)
        runtime.tick(dt: frame)
        #expect(column(runtime, node, "name") == [.text("Tokyo, Japan"), .text("New York, NY"), .text("Hong Kong, China")])
        #expect(runtime.capabilities.isEmpty)

        // An empty loop has no rows and asks for nothing.
        let empty = document.graph.add(PatchNode(kind: "loopOverArray", inputs: ["array": .array([])], valueType: .number))
        document.graph.connect(from: PortRef(node: empty, port: "value"), to: PortRef(node: node, port: "override"))
        runtime.update(document: document)
        runtime.tick(dt: frame)
        #expect(column(runtime, node, "name").isEmpty)
        #expect(runtime.capabilities.isEmpty)
    }

    /// Origami's enum offers 0 to 13 and its engine indexes the presets unchecked. Tango
    /// converts as Origami's Integer does (0.6 is 0, the device) but never turns a number
    /// outside the presets into a request.
    @Test func overridesOutsideThePresetsGiveZeroAndNeverAsk() {
        let device: [String: Value] = ["location.available": .bool(true), "location.latitude": .number(9),
                                       "location.longitude": .number(8)]
        let cases: [(Double, [Value], Bool)] = [
            (-1, [.number(0), .number(0), .text("")], false),
            (-0.000001, [.number(0), .number(0), .text("")], false),
            (0.6, [.number(9), .number(8), .text("")], true),
            (13.9, [.number(Double(Float(-22.9035393))), .number(Double(Float(-43.2095869))), .text("Rio de Janeiro, Brazil")], false),
            (14, [.number(0), .number(0), .text("")], false),
            (.nan, [.number(0), .number(0), .text("")], false),
            (-.infinity, [.number(0), .number(0), .text("")], false),
        ]
        for (value, row, asks) in cases {
            let frame = OrigamiLocation.evaluate([[.number(value)], [.number(0)], [.number(0)]], wired: (false, false), device: device)
            #expect(frame.rows == [row], "\(value)")
            #expect(frame.needsDevice == asks, "\(value)")
        }
    }

    @Test func malformedStoredOverridesNeverEnableGPSAfterReopening() throws {
        for value in [Double.nan, .infinity, -.infinity] {
            var graph = Graph()
            let node = graph.add(override(value))
            let runtime = Runtime(document: try reopened(graph))
            runtime.setDevice("location.available", .bool(true))
            runtime.setDevice("location.latitude", .number(9))
            runtime.tick(dt: frame)
            #expect(!runtime.capabilities.contains(.location))
            #expect(column(runtime, node, "latitude") == [.number(0)])
        }
    }

    @Test func aNativeLocationPatchKeepsItsOwnRequest() throws {
        var graph = Graph()
        let native = graph.add(PatchNode(kind: "location"))
        let node = graph.add(override(1))
        let runtime = Runtime(document: try reopened(graph))
        runtime.setDevice("location.latitude", .number(3))
        runtime.setDevice("location.available", .bool(true))
        runtime.advance(seconds: 0.1)
        #expect(runtime.capabilities == [.location])
        #expect(column(runtime, native, "latitude") == [.number(3)])
        #expect(column(runtime, node, "name") == [.text("London, England")])
    }

    /// Imports made before the override read the device cabled a Location patch into its
    /// Device Latitude and Longitude. Reopened, the cables stay and show the same values,
    /// but that patch no longer asks by itself: only a row set to None does.
    @Test func anOlderImportKeepsItsCablesWithoutAskingForPresets() throws {
        var graph = Graph()
        let feeder = graph.add(PatchNode(kind: "location"))
        let node = graph.add(override(2))
        for port in ["latitude", "longitude"] {
            graph.connect(from: PortRef(node: feeder, port: port), to: PortRef(node: node, port: port))
        }
        var document = try reopened(graph)
        #expect(document.graph.connections.count == 2)
        let runtime = Runtime(document: document)
        runtime.setDevice("location.latitude", .number(51))
        runtime.setDevice("location.longitude", .number(-1))
        runtime.setDevice("location.available", .bool(true))
        runtime.advance(seconds: 0.1)
        #expect(runtime.capabilities.isEmpty)
        #expect(column(runtime, node, "name") == [.text("Johannesburg, South Africa")])

        document.graph.update(node) { $0.inputs["override"] = .number(0) }
        runtime.update(document: document)
        runtime.tick(dt: frame)
        #expect(runtime.capabilities == [.location])
        #expect(column(runtime, node, "latitude") == [.number(51)] && column(runtime, node, "longitude") == [.number(-1)])

        // The same Location patch cabled anywhere else is a native consumer again.
        let reader = document.graph.add(PatchNode(kind: "value", valueType: .number))
        document.graph.connect(from: PortRef(node: feeder, port: "latitude"), to: PortRef(node: reader, port: "value"))
        document.graph.update(node) { $0.inputs["override"] = .number(2) }
        runtime.update(document: document)
        runtime.tick(dt: frame)
        #expect(runtime.capabilities == [.location])
    }

    /// Device Latitude and Longitude cabled from something other than a Location patch
    /// are what a None row shows: no device, no request.
    @Test func wiredCoordinatesAreShownWithoutARequest() throws {
        var graph = Graph()
        let lat = graph.add(PatchNode(kind: "value", inputs: ["value": .number(10)], valueType: .number))
        let lon = graph.add(PatchNode(kind: "value", inputs: ["value": .number(20)], valueType: .number))
        let node = graph.add(override(0))
        graph.connect(from: PortRef(node: lat, port: "value"), to: PortRef(node: node, port: "latitude"))
        graph.connect(from: PortRef(node: lon, port: "value"), to: PortRef(node: node, port: "longitude"))
        let runtime = Runtime(document: try reopened(graph))
        runtime.advance(seconds: 0.1)
        #expect(column(runtime, node, "latitude") == [.number(10)] && column(runtime, node, "longitude") == [.number(20)])
        #expect(runtime.capabilities.isEmpty)
    }
}
