import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperHost

@Suite struct PrototypeHardwareTests {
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
