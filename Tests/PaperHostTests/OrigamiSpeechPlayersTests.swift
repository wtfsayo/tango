import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperHost

@MainActor @Suite struct OrigamiSpeechPlayersTests {
    /// Keep the callback even after stop to model delegate messages already in flight.
    private final class Voice: OrigamiSpeechVoice {
        var text = ""
        var language: String?
        var report: ((NSRange?) -> Void)?
        var actions: [String] = []
        var acceptsPause = true
        func speak(text: String, language: String?, report: @escaping (NSRange?) -> Void) {
            self.text = text
            self.language = language
            self.report = report
            actions.append("speak")
        }
        func pause() -> Bool { actions.append("pause"); return acceptsPause }
        func resume() -> Bool { actions.append("resume"); return true }
        func stop() { actions.append("stop") }
    }

    private final class Session {
        let speech = PatchNode(kind: "origamiSpeechSynthesis", inputs: [
            "text": .text("𐐀 hello"), "play": .bool(true), "language": .number(2)
        ])
        let reset = PatchNode(kind: PatchKind.button)
        var document: PaperModel.Document
        let host: PrototypeHost
        var voices: [Voice] = []

        init() {
            var graph = Graph(nodes: [speech, reset])
            graph.connect(from: .init(node: reset.id, port: "pressed"), to: .init(node: speech.id, port: "reset"))
            document = PaperModel.Document(graph: graph)
            host = PrototypeHost(package: .init(document: document), sendsRequests: false)
            host.speechPlayers.makeVoice = { [weak self] in
                let voice = Voice()
                self?.voices.append(voice)
                return voice
            }
        }

        func tick() { host.tick(of: 0) }
        func edit(_ port: String, _ value: Value) {
            document.graph.update(speech.id) { $0.inputs[port] = value }
            host.update(document: document)
            tick()
        }
        func output(_ port: String) -> Value? { host.runtime.outputValue(.init(node: speech.id, port: port)) }
    }

    @Test func visiblePlaybackUsesRealRangesAndPausesWithoutReplayingCompletion() throws {
        let session = Session(), host = session.host
        defer { host.stop() }
        session.tick()
        #expect(session.voices.isEmpty)
        host.isOnScreen = false
        host.playsSound = true
        session.tick()
        #expect(session.voices.isEmpty)
        host.isOnScreen = true
        session.tick()
        let voice = try #require(session.voices.first)
        #expect(voice.language == "en-GB")
        #expect(voice.text == "𐐀 hello")
        var wakes = 0
        host.onWake = { wakes += 1 }
        voice.report?(NSRange(location: 3, length: 5))
        #expect(wakes == 1)
        #expect(host.runtime.needsAnotherFrame)
        session.tick()
        #expect(session.output("currentText") == .text("hello"))
        #expect(session.output("rangeStart") == .number(3))
        #expect(session.output("rangeLength") == .number(5))
        session.edit("play", .bool(false))
        voice.report?(NSRange(location: 0, length: 2))
        session.tick()
        #expect(session.output("currentText") == .text("hello"))
        session.edit("play", .bool(true))
        #expect(voice.actions == ["speak", "pause", "resume"])
        voice.report?(nil)
        voice.report?(NSRange(location: 0, length: 2))
        session.tick()
        #expect(session.output("rangeLength") == .number(0))
        #expect(session.output("currentText") == .text(""))
        #expect(session.voices.count == 1)
        session.edit("play", .bool(false))
        session.edit("play", .bool(true))
        #expect(session.voices.count == 2)
    }

    @Test func editsResetsAndRemovalRetireTheRightUtterance() throws {
        let session = Session(), host = session.host
        defer { host.stop() }
        host.playsSound = true
        session.tick()
        let first = try #require(session.voices.last)
        session.edit("language", .number(15))
        #expect(first.actions.last == "stop")
        #expect(session.voices.last?.language == "zh-HK")
        session.edit("text", .text("Next"))
        #expect(session.voices.last?.text == "Next")
        for count in [4, 5] {
            let previous = try #require(session.voices.last)
            host.runtime.press(control: session.reset.id)
            session.tick()
            #expect(previous.actions.last == "stop")
            #expect(session.voices.count == count)
        }
        let latest = try #require(session.voices.last)
        latest.report?(NSRange(location: 0, length: 4))
        first.report?(nil)
        session.tick()
        #expect(session.output("currentText") == .text("Next"))
        session.document.graph.remove(session.speech.id)
        host.update(document: session.document)
        session.tick()
        #expect(latest.actions.last == "stop")
        latest.report?(NSRange(location: 0, length: 4))
        #expect(host.runtime.speechSynthesis.requests.isEmpty)
    }

    @Test func silenceRestartAndStopInvalidateLateCallbacks() throws {
        let session = Session(), host = session.host
        host.playsSound = true
        session.tick()
        let first = try #require(session.voices.first)
        host.isOnScreen = false
        #expect(first.actions.last == "stop")
        first.report?(NSRange(location: 3, length: 5))
        host.isOnScreen = true
        session.tick()
        #expect(session.voices.count == 1)
        #expect(session.output("currentText") == .text(""))
        host.runtime.restart()
        session.tick()
        let second = try #require(session.voices.last)
        #expect(first !== second)
        host.playsSound = false
        #expect(second.actions.last == "stop")
        host.runtime.press(control: session.reset.id)
        session.tick()
        host.playsSound = true
        session.tick()
        #expect(session.voices.count == 2)
        host.runtime.press(control: session.reset.id)
        session.tick()
        let third = try #require(session.voices.last)
        host.runtime.restart()
        #expect(third.actions.last == "stop")
        session.tick()
        let fourth = try #require(session.voices.last)
        host.stop()
        #expect(fourth.actions.last == "stop")
        session.tick()
        #expect(session.voices.count == 4)
    }

    @Test func loopProgressIsIndependentAndOverflowDoesNotBuildAQueue() throws {
        let session = Session(), host = session.host
        defer { host.stop() }
        let count = OrigamiSpeechPlayers.voiceLimit + 2
        let loop = session.document.graph.add(PatchNode(kind: "loop", inputs: ["count": .number(Double(count))]))
        session.document.graph.connect(from: .init(node: loop, port: "index"),
                                       to: .init(node: session.speech.id, port: "language"))
        host.update(document: session.document)
        host.playsSound = true
        session.tick()
        #expect(session.voices.count == OrigamiSpeechPlayers.voiceLimit)
        let first = try #require(session.voices.first)
        let second = try #require(session.voices.first { $0.language == "en-US" })
        first.report?(NSRange(location: 0, length: 2))
        second.report?(NSRange(location: 3, length: 5))
        session.tick()
        let words = host.runtime.outputValues(.init(node: session.speech.id, port: "currentText"))
        #expect(words == [.text("𐐀"), .text("hello")] + Array(repeating: Value.text(""), count: count - 2))
        first.report?(nil)
        session.tick()
        #expect(session.voices.count == OrigamiSpeechPlayers.voiceLimit)
        session.document.graph.update(loop) { $0.inputs["count"] = .number(1) }
        host.update(document: session.document)
        session.tick()
        #expect(second.actions.last == "stop")
    }

    @Test func invalidRangesRefusedPauseUnknownLanguageAndEmptyText() throws {
        let session = Session(), host = session.host
        defer { host.stop() }
        host.playsSound = true
        session.edit("language", .number(1e100))
        let voice = try #require(session.voices.last)
        #expect(voice.language == nil)
        voice.report?(NSRange(location: 0, length: 2))
        session.tick()
        #expect(session.output("currentText") == .text("𐐀"))
        voice.report?(NSRange(location: 3, length: .max))
        session.tick()
        #expect(session.output("rangeLength") == .number(0))
        voice.acceptsPause = false
        session.edit("play", .bool(false))
        #expect(voice.actions == ["speak", "pause", "stop"])
        session.edit("text", .text(""))
        session.edit("play", .bool(true))
        #expect(session.voices.count == 1)
    }
}
