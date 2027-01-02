import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperPlayer

/// An imported Origami Camera's Quality reaches the phone's camera without starting it.
@Suite struct PlayerCameraQualityTests {
    @Test func qualityConfiguresTheCameraButNeverStartsIt() {
        var heard: [String] = []
        let device = PlayerDevice(
            report: { _, _ in }, appearance: { ("Test iPhone", false, 3) }, haptic: { _ in }, sound: { _, _ in },
            camera: .init(start: { heard.append("start") }, stop: { heard.append("stop") }, capture: { _ in heard.append("capture") },
                          quality: { heard.append("quality \($0.map(String.init) ?? "none")") })
        )
        // Kept before the camera runs, so it starts configured; asking never starts it.
        device.perform(.cameraQuality(3))
        #expect(heard == ["quality 3"])
        #expect(device.active.isEmpty)
        device.sync([.camera])
        device.perform(.cameraQuality(nil))
        #expect(heard == ["quality 3", "start", "quality none"])
    }
}
