import Foundation
import Testing
@testable import PaperEngine
import PaperModel
@testable import PaperPlayer

/// An imported Origami Camera's Camera picks the phone's front or back camera: one session
/// at a time, the stale one's frames and photos dropped. No camera is touched: the phone's
/// cameras are simulated as `PlayerCamera` drives them.
@Suite struct PlayerCameraSelectionTests {
    /// `PlayerCamera`'s sessions without AVFoundation: each starts through `CameraSelection`,
    /// says its camera before its frames, and a switch lets the running one go first.
    private final class SimulatedCamera {
        var selection = CameraSelection()
        var wanted = false
        struct Session {
            var number: Int
            var facing: CameraFacing
        }

        /// Each session started, and the camera it ran.
        var sessions: [Session] = []
        var photos: [Int64] = []
        private var nextPhoto: Int64 = 0
        let report: (String, Value) -> Void

        init(report: @escaping (String, Value) -> Void) { self.report = report }

        var camera: PlayerDevice.Camera {
            .init(start: { self.start() }, stop: { self.stop() }, capture: { self.capture($0) },
                  facing: { self.setFacing($0) })
        }

        func start() {
            wanted = true
            let number = selection.advance()
            sessions.append(Session(number: number, facing: selection.facing))
            report("camera.facing", .number(Double(selection.facing.rawValue)))
        }

        func stop() {
            wanted = false
            release()
        }

        private func release() {
            _ = selection.advance()
            report("camera.stream", .text(""))
            report("camera.facing", .text(""))
        }

        func setFacing(_ facing: CameraFacing?) {
            guard selection.request(facing), wanted else { return }
            release()
            start()
        }

        func capture(_ destination: CameraPhoto) {
            nextPhoto += 1
            _ = selection.capturing(nextPhoto, for: destination)
        }

        /// A frame of session `number` arrives; one from a session let go of is dropped.
        func frame(_ name: String, from number: Int) {
            guard selection.isCurrent(number) else { return }
            report("camera.stream", .text(name))
        }

        /// The photo `id` arrives; one a session let go of took is dropped.
        func photo(_ id: Int64) {
            if selection.took(id) != nil { photos.append(id) }
        }
    }

    private func reopened(_ document: Document) throws -> Document {
        try JSONDecoder().decode(Document.self, from: JSONEncoder().encode(document))
    }

    @Test func facingSwitchesTheCameraButNeverStartsIt() {
        var heard: [String] = []
        let device = PlayerDevice(
            report: { _, _ in }, appearance: { ("Test iPhone", false, 3) }, haptic: { _ in }, sound: { _, _ in },
            camera: .init(start: { heard.append("start") }, stop: { heard.append("stop") }, capture: { _ in heard.append("capture") },
                          facing: { heard.append("facing \($0.map { "\($0)" } ?? "none")") })
        )
        // Kept before the camera runs, so it starts with it; asking never starts it.
        device.perform(.cameraFacing(.front))
        device.perform(.capturePhoto)
        #expect(heard == ["facing front"])
        #expect(device.active.isEmpty)
        device.sync([.camera])
        device.perform(.cameraFacing(nil))
        device.perform(.capturePhoto)
        device.sync([])
        #expect(heard == ["facing front", "start", "facing none", "capture", "stop"])
    }

    /// The player's own camera is the back one: asking for the rear, or for nothing, starts
    /// no other session; only the other camera does, and it makes earlier sessions and
    /// their photos stale.
    @Test func onlyTheOtherCameraReplacesTheSession() {
        var selection = CameraSelection()
        #expect(selection.facing == .rear)
        let rear = selection.request(.rear)
        let automatic = selection.request(nil)
        #expect(!rear && !automatic)
        let first = selection.advance()
        _ = selection.capturing(7, for: .native)
        let switched = selection.request(.front)
        let repeated = selection.request(.front)
        #expect(switched && !repeated)
        #expect(selection.facing == .front)
        let second = selection.advance()
        #expect(!selection.isCurrent(first) && selection.isCurrent(second))
        let stale = selection.took(7)
        #expect(stale == nil)
        let image = CameraPhoto.image(UUID(), .front)
        _ = selection.capturing(8, for: image)
        _ = selection.capturing(9, for: .native)
        let wrongCamera = selection.capturing(10, for: .image(UUID(), .rear))
        #expect(!wrongCamera)
        let native = selection.took(9)
        #expect(native == .native)
        let current = selection.took(8)
        let duplicate = selection.took(8)
        #expect(current == image && duplicate == nil)
        let restored = selection.request(nil)
        #expect(restored)
        #expect(selection.facing == .rear)
    }

    @Test func thePhoneReturnsEachStillToItsShutter() throws {
        var graph = Graph()
        let shutter = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("s")]))
        let camera = graph.add(PatchNode(kind: "camera"))
        let stream = graph.add(PatchNode(kind: "origamiCameraStream", inputs: ["enable": .bool(true)]))
        graph.connect(from: .init(node: shutter, port: "pressed"), to: .init(node: stream, port: "capture"))
        let runtime = Runtime(document: try reopened(Document(graph: graph)))
        let phone = SimulatedCamera { runtime.setDevice($0, $1) }
        let device = PlayerDevice(report: { runtime.setDevice($0, $1) }, appearance: { ("Phone", false, 3) },
                                  haptic: { _ in }, sound: { _, _ in }, camera: phone.camera)
        func frame() {
            runtime.tick(dt: 1 / 60)
            for effect in runtime.takeEffects() { device.perform(effect) }
            device.sync(runtime.capabilities)
        }
        frame()
        runtime.send(.keyDown("s"))
        frame()
        device.perform(.capturePhoto)
        let image = PortRef(node: stream, port: "image")
        let photo = PortRef(node: camera, port: "photo")
        let second = phone.selection.took(2)
        let native = try #require(second)
        native.publish("capture:2", to: runtime)
        frame()
        #expect(runtime.outputValue(photo) == .text("capture:2"))
        #expect(runtime.outputValue(image) == .text(""))
        let first = phone.selection.took(1)
        let imported = try #require(first)
        imported.publish("capture:1", to: runtime)
        frame()
        #expect(runtime.outputValue(photo) == .text("capture:2"))
        #expect(runtime.outputValue(image) == .text("capture:1"))
    }

    /// From the saved document to the simulated phone: a Camera edited from Rear to Front
    /// stops the back session and starts the front one; the back one's late frame and
    /// photo are dropped, and the Stream shows the front camera's frame.
    @Test func anEditedCameraSwitchesTheSessionAndDropsTheOldOnesFrames() throws {
        var graph = Graph()
        let cameraNode = graph.add(PatchNode(kind: "camera"))
        let stream = graph.add(PatchNode(kind: "origamiCameraStream", inputs: ["enable": .bool(true), "camera": .number(1)]))
        graph.connect(from: .init(node: cameraNode, port: "stream"), to: .init(node: stream, port: "frame"))
        var document = try reopened(Document(graph: graph))
        let runtime = Runtime(document: document)
        let output = PortRef(node: stream, port: "stream")
        let camera = SimulatedCamera { [weak runtime] key, value in runtime?.setDevice(key, value) }
        let device = PlayerDevice(
            report: { [weak runtime] key, value in runtime?.setDevice(key, value) },
            appearance: { ("Test iPhone", false, 3) }, haptic: { _ in }, sound: { _, _ in }, camera: camera.camera
        )
        // The player's frame: the runtime steps, its effects are performed, then the
        // phone's services follow what it needs.
        func frame() {
            runtime.tick(dt: 1 / 60)
            for effect in runtime.takeEffects() { device.perform(effect) }
            device.sync(runtime.capabilities)
        }

        frame()
        #expect(camera.sessions.map(\.facing) == [.rear])
        let back = try #require(camera.sessions.last?.number)
        camera.frame("capture:stream:1", from: back)
        frame()
        #expect(runtime.outputValue(output) == .text("capture:stream:1"))
        device.perform(.capturePhoto)
        let backPhoto: Int64 = 1

        document.graph.update(stream) { $0.inputs["camera"] = .number(0) }
        runtime.update(document: try reopened(document))
        frame()
        #expect(camera.sessions.map(\.facing) == [.rear, .front])
        // The back session's last frame and its photo arrive after the switch.
        camera.frame("capture:stream:2", from: back)
        camera.photo(backPhoto)
        frame()
        #expect(camera.photos.isEmpty)
        #expect(runtime.outputValue(output) == .text(OrigamiCameraStream.live))
        let front = try #require(camera.sessions.last?.number)
        camera.frame("capture:stream:3", from: front)
        frame()
        #expect(runtime.outputValue(output) == .text("capture:stream:3"))

        // Disabled, the Camera lets the camera go.
        document.graph.update(stream) { $0.inputs["enable"] = .bool(false) }
        runtime.update(document: try reopened(document))
        frame()
        #expect(!device.active.contains(.camera))
        #expect(!camera.wanted)
        #expect(runtime.outputValue(output) == .text(OrigamiCameraStream.disabled))
    }
}
