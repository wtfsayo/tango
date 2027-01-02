import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperHost

@Suite struct PrototypeHardwareTests {
    @Test func touchpadCompactsActiveSlotsInOrderAndFlipsOnlyY() {
        let primary: Value = .object(["point": .object(["x": .number(-0.25), "y": .number(0)])])
        let secondary: Value = .object(["point": .object(["x": .number(0), "y": .number(0.75)])])
        let both = PrototypeHardware.touchpadValue(pressed: false, primary: (-0.25, 0), secondary: (0, -0.75))
        #expect(both == .object(["pressed": .bool(false), "touches": .array([primary, secondary])]))
        let remaining = PrototypeHardware.touchpadValue(pressed: true, primary: (0, 0), secondary: (0, -0.75))
        #expect(remaining == .object(["pressed": .bool(true), "touches": .array([secondary])]))
        let click = PrototypeHardware.touchpadValue(pressed: true, primary: (0, 0), secondary: (0, 0))
        #expect(click == .object(["pressed": .bool(true), "touches": .array([])]))
        let released = PrototypeHardware.touchpadValue(pressed: false, primary: (0, 0), secondary: (0, 0))
        #expect(released == .object(["pressed": .bool(false), "touches": .array([])]))
    }

    @Test func changingToAMotionOnlyControllerClearsTheGamepadButKeepsConnectionAndMotion() {
        let hardware = PrototypeHardware()
        let id = UUID()
        var values: [String: Value] = [:]
        hardware.report = { values[$0] = $1 }
        let motion: Value = .array([.number(1), .number(2), .number(3)])
        hardware.publish(id, "connected", .bool(true))
        hardware.publish(id, "rotationRate", motion)
        hardware.publish(id, "a", .bool(true))
        hardware.publish(id, "touchpad", PrototypeHardware.touchpadValue(pressed: true, primary: (1, 0), secondary: (0, 0)))
        hardware.clearGamepad(id)
        #expect(values[HardwareRequest.key(id, "connected")] == .bool(true))
        #expect(values[HardwareRequest.key(id, "rotationRate")] == motion)
        #expect(values[HardwareRequest.key(id, "a")] == .bool(false))
        #expect(values[HardwareRequest.key(id, "touchpad")] == .object(["pressed": .bool(false), "touches": .array([])]))
    }

    @Test func optionsFiresOncePerPressAndDisconnectClearsControllerSignals() {
        var graph = Graph()
        let id = graph.add(PatchNode(kind: "gameController", inputs: ["enabled": .bool(true)]))
        let host = PrototypeHost(package: DocumentPackage(document: Document(graph: graph)), sendsRequests: false)
        let runtime = host.runtime
        runtime.tick(dt: 0)
        let options = PortRef(node: id, port: "options")
        let controller = ObjectIdentifier(host)
        let menu = PortRef(node: id, port: "menu")
        let rotation = PortRef(node: id, port: "rotationRate")
        let touchpad = PortRef(node: id, port: "touchpad")
        let touched = PrototypeHardware.touchpadValue(pressed: true, primary: (0.5, 0.25), secondary: (0, 0))
        host.hardware.publish(id, "touchpad", touched)
        let reading: Value = .array([.number(-2), .number(0.25), .number(3)])
        host.hardware.publish(id, "menu", .bool(true))
        host.hardware.publish(id, "rotationRate", reading)
        host.hardware.updateOptions(id, controller: controller, pressed: true)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(options) == .pulse(true))
        #expect(runtime.outputValue(menu) == .bool(true))
        #expect(runtime.outputValue(rotation) == reading)
        #expect(runtime.outputValue(touchpad) == touched)

        host.hardware.updateOptions(id, controller: controller, pressed: true)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(options) == .pulse(false))
        host.hardware.updateOptions(id, controller: controller, pressed: false)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(options) == .pulse(false))
        host.hardware.updateOptions(id, controller: controller, pressed: true)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(options) == .pulse(true))

        host.hardware.clear(id, .controller(index: 0))
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(options) == .pulse(false))
        #expect(runtime.outputValue(menu) == .bool(false))
        #expect(runtime.outputValue(rotation) == .array([.number(0), .number(0), .number(0)]))
        #expect(runtime.outputValue(touchpad) == .object(["pressed": .bool(false), "touches": .array([])]))
    }

    @Test func clearingPublishedValuesDuringRefreshDoesNotRearmHeldOptions() {
        let hardware = PrototypeHardware()
        let id = UUID()
        let first = NSObject(), second = NSObject()
        var presses = 0
        var touchpad: Value?
        hardware.report = { key, value in
            if key == HardwareRequest.key(id, "options"), value == .pulse(true) { presses += 1 }
            if key == HardwareRequest.key(id, "touchpad") { touchpad = value }
        }
        hardware.updateOptions(id, controller: ObjectIdentifier(first), pressed: true)
        hardware.publish(id, "touchpad", PrototypeHardware.touchpadValue(pressed: true, primary: (1, 0), secondary: (0, 0)))
        hardware.clear(id, .controller(index: 0), keeping: .controller(index: 0))
        #expect(touchpad == .object(["pressed": .bool(false), "touches": .array([])]))
        hardware.updateOptions(id, controller: ObjectIdentifier(first), pressed: true)
        #expect(presses == 1)
        hardware.updateOptions(id, controller: ObjectIdentifier(second), pressed: true)
        #expect(presses == 2)
        hardware.clear(id, .controller(index: 0))
        hardware.updateOptions(id, controller: ObjectIdentifier(second), pressed: true)
        #expect(presses == 3)
        hardware.clear(id, .controller(index: 0), keeping: .controller(index: 1))
        hardware.updateOptions(id, controller: ObjectIdentifier(second), pressed: true)
        #expect(presses == 4)
    }

    @Test func subscriptionsWaitForConsentAndIgnoreLateConsent() {
        let hardware = PrototypeHardware()
        let id = UUID()
        var answers: [(Bool) -> Void] = []
        var changes: [(String, Value)] = []
        hardware.requestAuthorization = { answers.append($0) }
        hardware.report = { changes.append(($0, $1)) }
        hardware.sync([id: .advertisement(service: "180D")])
        #expect(answers.isEmpty)
        hardware.isActive = true
        #expect(answers.count == 1)
        #expect(changes.isEmpty)
        hardware.isActive = false
        answers[0](true)
        #expect(changes.isEmpty)
        hardware.isActive = true
        #expect(answers.count == 2)
        answers[1](false)
        #expect(changes.isEmpty)
        hardware.sync([:])
        hardware.sync([id: .advertisement(service: "180D")])
        #expect(answers.count == 3)
        hardware.stop()
        answers[2](true)
        #expect(changes.isEmpty)
    }
}
