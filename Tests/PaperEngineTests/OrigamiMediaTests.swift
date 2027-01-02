import Foundation
import Testing
import PaperModel
@testable import PaperEngine

@Suite struct OrigamiMediaTests {
    @Test func microphoneDemandRequiresBothSwitchesOnTheSameLoopRow() throws {
        var graph = Graph()
        let mic = graph.add(PatchNode(kind: "microphone"))
        let pack = graph.add(PatchNode(kind: "origamiMicrophone"))
        let enable = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .bool(true), "value1": .bool(false)],
                                         valueType: .bool, inputCount: 2))
        let record = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .bool(false), "value1": .bool(true),
                                                                     "value2": .bool(false)], valueType: .bool, inputCount: 3))
        graph.connect(from: .init(node: mic, port: "level"), to: .init(node: pack, port: "level"))
        graph.connect(from: .init(node: enable, port: "loop"), to: .init(node: pack, port: "enable"))
        graph.connect(from: .init(node: record, port: "loop"), to: .init(node: pack, port: "record"))
        let output = PortRef(node: pack, port: "metering")
        var document = try JSONDecoder().decode(Document.self, from: JSONEncoder().encode(Document(graph: graph)))
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.capabilities.isEmpty)
        #expect(runtime.outputValues(output) == [.array([]), .array([]), .array([])])

        // Only the third row is active, wrapping Enable to its first value.
        document.graph.update(record) { $0.inputs["value2"] = .bool(true) }
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.capabilities == [.microphone])
        runtime.tick(dt: 0)
        #expect(runtime.capabilities == [.microphone])
        runtime.setDevice("microphone.level", .number(1))
        runtime.tick(dt: 0)
        #expect(runtime.outputValues(output) == [.array([]), .array([]), .array([.number(1), .number(0)])])

        let empty = document.graph.add(PatchNode(kind: "loop", inputs: ["count": .number(0)]))
        document.graph.connect(from: .init(node: empty, port: "index"), to: .init(node: pack, port: "record"))
        runtime.update(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.capabilities.isEmpty)
        #expect(runtime.outputValues(output).isEmpty)
    }

    @Test func meterReceivesActualSpectrumAndResolution() {
        var graph = Graph()
        let microphone = graph.add(PatchNode(kind: "microphone"))
        let pack = graph.add(PatchNode(kind: "origamiMicrophone", inputs: ["enable": .bool(true)]))
        let meter = graph.add(PatchNode(kind: "origamiAudioMeter", inputs: ["resolution": .number(3)]))
        for port in ["spectrum", "level", "peak"] {
            graph.connect(from: .init(node: microphone, port: port), to: .init(node: pack, port: port))
        }
        graph.connect(from: .init(node: pack, port: "metering"), to: .init(node: meter, port: "metering"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.setDevice("microphone.spectrum", .array([0.1, 0.3, 0.4, 0.6, 0.8, 1.0].map(Value.number)))
        runtime.setDevice("microphone.level", .number(1))
        runtime.setDevice("microphone.peak", .number(1))
        runtime.tick(dt: 0)
        let bands = runtime.outputValue(.init(node: meter, port: "bands"))!.arrayValue.map(\.numberValue)
        #expect(bands.count == 3)
        // Origami's 0-250, 250-4000 and 4000-6000 Hz ranges floor to bin ranges
        // [0, 0], [0, 1] and [1, 1] over six bins at a 22050 Hz sample rate.
        #expect(abs(bands[0] - 0.1) < 0.00001)
        #expect(abs(bands[1] - 0.1) < 0.00001)
        #expect(abs(bands[2] - 0.3) < 0.00001)
        #expect(runtime.outputValue(.init(node: meter, port: "volume")) == .number(1))
        #expect(runtime.outputValue(.init(node: meter, port: "peak")) == .number(1))
    }

    private func meterReading(
        spectrum: [Double], level: Double, peak: Double,
        resolution: Int, format: Int = 0, enable: Bool = true
    ) -> (volume: Double, peak: Double, bands: [Double], indices: [Double]) {
        var graph = Graph()
        let microphone = graph.add(PatchNode(kind: "microphone"))
        let pack = graph.add(PatchNode(kind: "origamiMicrophone", inputs: ["enable": .bool(enable)]))
        let meter = graph.add(PatchNode(kind: "origamiAudioMeter", inputs: [
            "resolution": .number(Double(resolution)), "format": .number(Double(format)),
        ]))
        for port in ["spectrum", "level", "peak"] {
            graph.connect(from: .init(node: microphone, port: port), to: .init(node: pack, port: port))
        }
        graph.connect(from: .init(node: pack, port: "metering"), to: .init(node: meter, port: "metering"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.setDevice("microphone.spectrum", .array(spectrum.map(Value.number)))
        runtime.setDevice("microphone.level", .number(level))
        runtime.setDevice("microphone.peak", .number(peak))
        runtime.tick(dt: 0)
        return (
            runtime.outputValue(.init(node: meter, port: "volume"))!.numberValue,
            runtime.outputValue(.init(node: meter, port: "peak"))!.numberValue,
            runtime.outputValue(.init(node: meter, port: "bands"))!.arrayValue.map(\.numberValue),
            runtime.outputValue(.init(node: meter, port: "indices"))!.arrayValue.map(\.numberValue)
        )
    }

    @Test func meterConvertsLevelsAndBandsToDecibels() {
        let reading = meterReading(
            spectrum: [0.1, 0.3, 0.4, 0.6, 0.8, 1.0], level: 0.5, peak: 1, resolution: 3, format: 1
        )
        #expect(reading.volume == -25)
        #expect(reading.peak == 0)
        #expect(reading.bands.count == 3)
        #expect(abs(reading.bands[0] + 20) < 0.00001)
        #expect(abs(reading.bands[1] + 20) < 0.00001)
        #expect(abs(reading.bands[2] + 10.457574844) < 0.00001)
    }

    @Test func meterGivesExtraLowResolutionBandsToHighFrequencies() {
        let reading = meterReading(spectrum: [0.1, 0.3, 0.4, 0.6, 0.8, 1.0], level: 1, peak: 1, resolution: 4)
        #expect(reading.bands.count == 4)
        let expected = [0.1, 0.1, 0.3, 0.3]
        for (band, value) in zip(reading.bands, expected) {
            #expect(abs(band - value) < 0.00001)
        }
    }

    @Test func meterAveragesSparseSpectrumInDecibels() {
        var spectrum = [Double](repeating: 0, count: 12)
        spectrum[1] = 0.5
        let decibels = meterReading(spectrum: spectrum, level: 1, peak: 1, resolution: 3, format: 1)
        #expect(decibels.bands.count == 3)
        #expect(abs(decibels.bands[0] + 100) < 0.00001)
        #expect(abs(decibels.bands[1] + 53.0102996826) < 0.00001)
        #expect(abs(decibels.bands[2] + 100) < 0.00001)
        let percent = meterReading(spectrum: spectrum, level: 1, peak: 1, resolution: 3)
        #expect(abs(percent.bands[0] - 0.00001) < 0.0000001)
        #expect(abs(percent.bands[1] - 0.0022360680159) < 0.00001)
        #expect(abs(percent.bands[2] - 0.00001) < 0.0000001)
    }

    @Test func meterSplitsWideResolutionAcrossFullFrequencyRange() {
        let spectrum = (1...12).map { Double($0) / 10 }
        let reading = meterReading(spectrum: spectrum, level: 1, peak: 1, resolution: 12)
        #expect(reading.bands.count == 12)
        let expected = [0.1, 0.2, 0.3, 0.4, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0, 1.1]
        for (band, value) in zip(reading.bands, expected) {
            #expect(abs(band - value) < 0.00001)
        }
    }

    @Test func meterHandlesEmptyAndShortSpectra() {
        let short = meterReading(spectrum: [0.5], level: 1, peak: 1, resolution: 3, format: 1)
        #expect(short.bands.count == 3)
        for band in short.bands {
            #expect(abs(band + 6.0205998421) < 0.00001)
        }
        let emptyBins = meterReading(spectrum: [], level: 0.5, peak: 0.8, resolution: 4, format: 1)
        #expect(emptyBins.volume == -25)
        #expect(emptyBins.peak == -10)
        #expect(emptyBins.bands == [0, 0, 0, 0])
    }

    @Test func meterKeepsZeroWhenNoDataIsAvailable() {
        for format in [0, 1] {
            let reading = meterReading(
                spectrum: [], level: 0.5, peak: 0.8, resolution: 4, format: format, enable: false
            )
            #expect(reading.volume == 0)
            #expect(reading.peak == 0)
            #expect(reading.bands == [0, 0, 0, 0])
        }
    }

    @Test func meterTreatsAbsentMicrophoneSamplesAsNoData() {
        for format in [0, 1] {
            var graph = Graph()
            let microphone = graph.add(PatchNode(kind: "microphone"))
            let pack = graph.add(PatchNode(kind: "origamiMicrophone", inputs: ["enable": .bool(true)]))
            let meter = graph.add(PatchNode(kind: "origamiAudioMeter", inputs: [
                "resolution": .number(3), "format": .number(Double(format)),
            ]))
            for port in ["spectrum", "level", "peak"] {
                graph.connect(from: .init(node: microphone, port: port), to: .init(node: pack, port: port))
            }
            graph.connect(from: .init(node: pack, port: "metering"), to: .init(node: meter, port: "metering"))
            let runtime = Runtime(document: Document(graph: graph))
            runtime.tick(dt: 0)
            #expect(runtime.outputValue(.init(node: meter, port: "volume")) == .number(0))
            #expect(runtime.outputValue(.init(node: meter, port: "peak")) == .number(0))
            #expect(runtime.outputValue(.init(node: meter, port: "bands")) == .array([0, 0, 0].map(Value.number)))
            #expect(runtime.outputValue(.init(node: meter, port: "indices")) == .array([0, 0, 0].map(Value.number)))
        }
    }

    @Test func meterIndexesBandsOnlyWhenSpectrumIsReady() {
        let ready = meterReading(spectrum: [0.1, 0.3, 0.4, 0.6, 0.8, 1.0], level: 1, peak: 1, resolution: 3)
        #expect(ready.indices == [0, 1, 2])
        let noSpectrum = meterReading(spectrum: [], level: 0.5, peak: 0.8, resolution: 4)
        #expect(noSpectrum.indices == [0, 0, 0, 0])
        let disabled = meterReading(spectrum: [0.1], level: 1, peak: 1, resolution: 3, enable: false)
        #expect(disabled.indices == [0, 0, 0])
    }

    @Test func meterMapsSilentDataToDecibelFloor() {
        let decibels = meterReading(spectrum: [0, 0, 0, 0, 0, 0], level: 0, peak: 0, resolution: 3, format: 1)
        #expect(decibels.volume == -50)
        #expect(decibels.peak == -50)
        #expect(decibels.bands.count == 3)
        for band in decibels.bands {
            #expect(abs(band + 100) < 0.00001)
        }
        let percent = meterReading(spectrum: [0, 0, 0, 0, 0, 0], level: 0, peak: 0, resolution: 3)
        #expect(abs(percent.volume - 0.00316227766017) < 0.00001)
        #expect(abs(percent.peak - 0.00316227766017) < 0.00001)
        for band in percent.bands {
            #expect(abs(band - 0.00001) < 0.0000001)
        }
    }

    @Test func videoScrubHoldsTheLastRequestedSeek() {
        var graph = Graph()
        let mic = graph.add(PatchNode(kind: "microphone"))
        let scrub = graph.add(PatchNode(kind: "origamiVideoScrub"))
        graph.connect(from: .init(node: mic, port: "available"), to: .init(node: scrub, port: "scrub"))
        graph.connect(from: .init(node: mic, port: "level"), to: .init(node: scrub, port: "time"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.setDevice("microphone.available", .bool(true))
        runtime.setDevice("microphone.level", .number(0.4))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: scrub, port: "time")) == .number(0.4))
        runtime.setDevice("microphone.available", .bool(false))
        runtime.setDevice("microphone.level", .number(0.8))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: scrub, port: "time")) == .number(0.4))
    }

    @Test func cameraSamplingFreezesTheCurrentFrame() {
        var graph = Graph()
        let camera = graph.add(PatchNode(kind: "camera"))
        let sample = graph.add(PatchNode(kind: "origamiCameraSample", inputs: [
            "sample": .bool(true), "identity": .text("sample"),
        ]))
        graph.connect(from: .init(node: camera, port: "stream"), to: .init(node: sample, port: "value"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.setDevice("camera.stream", .text("capture:stream:1"))
        runtime.tick(dt: 0)
        let image = runtime.outputValue(.init(node: sample, port: "value"))!.textValue
        #expect(runtime.takeEffects().contains(.freezeImage(source: "capture:stream:1", name: image)))
        runtime.setDevice("camera.stream", .text("capture:stream:2"))
        runtime.tick(dt: 1 / 60)
        let next = runtime.outputValue(.init(node: sample, port: "value"))!.textValue
        #expect(next != image)
        #expect(runtime.takeEffects().contains(.freezeImage(source: "capture:stream:2", name: next)))
        runtime.setDevice("camera.stream", .text(""))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(.init(node: sample, port: "value")) == .text(""))
        #expect(runtime.takeEffects().isEmpty)
    }

    /// Origami's Camera Stream is never empty (`CameraPatch::evaluate`): the live feed while
    /// enabled with Camera 0 or 1, and otherwise a placeholder that Sample and Hold keeps as is.
    @Test func importedCameraStreamAlwaysNamesAStream() {
        var graph = Graph()
        let camera = graph.add(PatchNode(kind: "camera"))
        let stream = graph.add(PatchNode(kind: "origamiCameraStream"))
        let sample = graph.add(PatchNode(kind: "origamiCameraSample", inputs: [
            "sample": .bool(true), "identity": .text("sample"),
        ]))
        graph.connect(from: .init(node: camera, port: "stream"), to: .init(node: stream, port: "frame"))
        graph.connect(from: .init(node: stream, port: "stream"), to: .init(node: sample, port: "value"))
        var document = Document(graph: graph)
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: stream, port: "stream")) == .text(OrigamiCameraStream.disabled))
        #expect(runtime.outputValue(.init(node: sample, port: "value")) == .text(OrigamiCameraStream.disabled))
        #expect(runtime.takeEffects().isEmpty)

        func streamed(camera direction: Double, frame: String) -> Value? {
            document.graph.update(stream) { $0.inputs = ["enable": .bool(true), "camera": .number(direction)] }
            let runtime = Runtime(document: document)
            runtime.setDevice("camera.stream", .text(frame))
            runtime.tick(dt: 0)
            return runtime.outputValue(.init(node: stream, port: "stream"))
        }
        #expect(streamed(camera: 0, frame: "") == .text(OrigamiCameraStream.live))
        #expect(streamed(camera: 0.999999, frame: "capture:stream:4") == .text("capture:stream:4"))
        #expect(streamed(camera: 1, frame: "capture:stream:4") == .text("capture:stream:4"))
        #expect(streamed(camera: 2, frame: "capture:stream:4") == .text(OrigamiCameraStream.invalidDirection))
        #expect(streamed(camera: -1, frame: "capture:stream:4") == .text(OrigamiCameraStream.invalidDirection))
    }

    /// A Video File layer showing a camera stream reports Origami's renderer size a frame
    /// later: the latest frame's pixels while it plays, otherwise 1920 × 1080 (`DRVideoLayer`).
    @Test func importedVideoOfACameraStreamReportsOrigamisNaturalSize() {
        func setup(origami: Bool, enabled: Bool, playing: Bool = true) -> (runtime: Runtime, time: NodeID) {
            var video = Layer.new(.video, name: "Viewfinder")
            video.origamiTransform = origami
            video.set(.playing, .bool(playing))
            var graph = Graph()
            let camera = graph.add(PatchNode(kind: "camera"))
            let stream = graph.add(PatchNode(kind: "origamiCameraStream", inputs: ["enable": .bool(enabled)]))
            let view = graph.add(.view(of: video.id))
            let time = graph.add(PatchNode(kind: PatchKind.videoTime, layerID: video.id))
            graph.connect(from: .init(node: camera, port: "stream"), to: .init(node: stream, port: "frame"))
            graph.connect(from: .init(node: stream, port: "stream"), to: .init(node: view, port: LayerProperty.video.rawValue))
            let runtime = Runtime(document: Document(screen: Layer(kind: .screen, children: [video]), graph: graph))
            runtime.pictureMetadata = { name in
                name == "capture:stream:7" ? PictureMetadata(size: Size2(width: 640, height: 480), scale: 1) : nil
            }
            return (runtime, time)
        }
        let hd = Value.size(OrigamiCameraStream.defaultSize)
        for enabled in [false, true] {
            let (runtime, time) = setup(origami: true, enabled: enabled)
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValue(.init(node: time, port: "size")) == .size(.zero))
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValue(.init(node: time, port: "size")) == hd)
        }

        for playing in [true, false] {
            let (runtime, time) = setup(origami: true, enabled: true, playing: playing)
            runtime.setDevice("camera.stream", .text("capture:stream:6"))
            runtime.tick(dt: 1 / 60)
            // The view drew frame 6; the feed has moved on to frame 7, which the layer shows.
            runtime.setDevice("camera.stream", .text("capture:stream:7"))
            runtime.tick(dt: 1 / 60)
            // A paused (frozen) stream reports the default size.
            #expect(runtime.outputValue(.init(node: time, port: "size")) == (playing ? .size(Size2(width: 640, height: 480)) : hd))
        }

        // Tango's own videos report no size for a camera stream.
        let native = setup(origami: false, enabled: true)
        native.runtime.tick(dt: 1 / 60)
        native.runtime.tick(dt: 1 / 60)
        #expect(native.runtime.outputValue(.init(node: native.time, port: "size")) == .size(.zero))
    }

    /// SnapshotPatch.cpp: a Sample starts a request and Image keeps the last capture until
    /// the host completes it (COMPLETED), an error empties it (ERROR), and a request replaced
    /// by a later Sample is ignored when its answer comes late.
    @Test func snapshotKeepsItsImageUntilTheHostCompletesTheRequest() throws {
        var graph = Graph()
        let key = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("s")]))
        let layer = UUID().uuidString
        let snapshot = graph.add(PatchNode(kind: "origamiSnapshot", inputs: ["layer": .text(layer), "identity": .text("test")]))
        graph.connect(from: .init(node: key, port: "pressed"), to: .init(node: snapshot, port: "sample"))
        let runtime = Runtime(document: Document(graph: graph))
        let image = PortRef(node: snapshot, port: "image")
        runtime.tick(dt: 0)
        #expect(runtime.takeEffects().isEmpty)

        func sample() throws -> UUID {
            runtime.send(.keyDown("s"))
            runtime.tick(dt: 1 / 60)
            let effects = runtime.takeEffects()
            guard effects.count == 1, case let .snapshot(target, instance, request) = effects[0] else {
                Issue.record("expected one request, got \(effects)")
                throw CancellationError()
            }
            #expect(target == layer && instance == 0)
            runtime.send(.keyUp("s"))
            runtime.tick(dt: 1 / 60)
            #expect(runtime.takeEffects().isEmpty)
            return request
        }

        let first = try sample()
        #expect(runtime.outputValue(image) == .text(""))
        runtime.receiveSnapshot(first, succeeded: true)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(image) == .text(OrigamiSnapshot.name(for: first)))
        #expect(runtime.takeDroppedSnapshots().isEmpty)

        // The previous capture stays while two more wait; the replaced one's answer is ignored.
        let replaced = try sample()
        let latest = try sample()
        #expect(Set([first, replaced, latest]).count == 3)
        #expect(runtime.outputValue(image) == .text(OrigamiSnapshot.name(for: first)))
        runtime.receiveSnapshot(replaced, succeeded: true)
        runtime.receiveSnapshot(latest, succeeded: true)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(image) == .text(OrigamiSnapshot.name(for: latest)))
        #expect(runtime.takeDroppedSnapshots() == [OrigamiSnapshot.name(for: replaced)])

        // A request the host could not capture empties Image; an answer again is ignored.
        let failed = try sample()
        runtime.receiveSnapshot(failed, succeeded: false)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(image) == .text(""))
        runtime.receiveSnapshot(failed, succeeded: true)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(image) == .text(""))
        #expect(runtime.takeDroppedSnapshots() == [OrigamiSnapshot.name(for: failed)])
        #expect(runtime.takeEffects().isEmpty)
    }
}
