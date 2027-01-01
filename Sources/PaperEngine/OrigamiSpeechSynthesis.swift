import Foundation
import PaperModel

extension StandardPatches {
    static let origamiSpeechSynthesis = PatchDefinition(
        kind: "origamiSpeechSynthesis", name: "Text To Speech", category: .media,
        summary: "Read text aloud on this device and follow the words as they’re spoken.",
        inputs: [PortSpec("text", "Text", .text), PortSpec("play", "Play", .bool),
                 PortSpec("reset", "Reset", .pulse),
                 PortSpec("language", "Language", .number, options: OrigamiSpeechSynthesis.languages.map(\.name))],
        outputs: [PortSpec("currentText", "Current Text", .text), PortSpec("rangeStart", "Range Start", .number),
                  PortSpec("rangeLength", "Range Length", .number)])
}

/// SpeechSynthesisPatch (7121). The renderer reports a segment, not the full utterance.
/// A request lasts across pause and resume, but not a reset, edit or lost loop row.
package final class OrigamiSpeechSynthesis {
    // speech_synthesis_info.fbs order; a missing code selects the device default.
    package static let languages: [(name: String, code: String?)] = [
        ("Default", nil), ("English (US)", "en-US"), ("English (UK)", "en-GB"),
        ("English (Australia)", "en-AU"), ("Spanish (Spain)", "es-ES"), ("Spanish (Mexico)", "es-MX"),
        ("French (France)", "fr-FR"), ("French (Canada)", "fr-CA"), ("German", "de-DE"),
        ("Italian", "it-IT"), ("Portuguese (Brazil)", "pt-BR"), ("Portuguese (Portugal)", "pt-PT"),
        ("Japanese", "ja-JP"), ("Korean", "ko-KR"), ("Chinese (Mandarin)", "zh-CN"),
        ("Chinese (Cantonese)", "zh-HK"), ("Chinese (Taiwan)", "zh-TW"), ("Arabic", "ar-SA"),
        ("Hindi", "hi-IN"), ("Russian", "ru-RU"), ("Dutch", "nl-NL"), ("Swedish", "sv-SE"),
        ("Norwegian", "nb-NO"), ("Danish", "da-DK"), ("Finnish", "fi-FI"), ("Polish", "pl-PL"),
        ("Turkish", "tr-TR"), ("Greek", "el-GR"), ("Hebrew", "he-IL"), ("Thai", "th-TH"),
        ("Vietnamese", "vi-VN"), ("Indonesian", "id-ID"), ("Malay", "ms-MY"), ("Czech", "cs-CZ"),
        ("Romanian", "ro-RO"), ("Hungarian", "hu-HU"), ("Ukrainian", "uk-UA"),
        ("Catalan", "ca-ES"), ("Slovak", "sk-SK")
    ]

    package struct Key: Hashable {
        package let node: NodeID
        package let row: Int
    }

    package final class Request {
        package let text: String
        package let language: String?
        package fileprivate(set) var play: Bool
        package private(set) var finished = false
        // A Reset over a completed session is an event, not a queued command.
        // If no audible host accepts it this frame, keep the completion latch.
        fileprivate var replay = false
        private lazy var source = text as NSString
        private static let empty: [Value] = [.text(""), .number(0), .number(0)]
        fileprivate private(set) var output = Request.empty

        fileprivate init(text: String, language: String?, play: Bool) {
            self.text = text
            self.language = language
            self.play = play
        }

        /// AVSpeechSynthesizer uses NSString ranges, including for non-BMP text.
        package func highlight(_ range: NSRange) {
            guard range.location >= 0, range.length > 0, range.location <= source.length,
                  range.length <= source.length - range.location else {
                output = Self.empty
                return
            }
            output = [.text(source.substring(with: range)), .number(Double(range.location)), .number(Double(range.length))]
        }

        package func beginSpeaking() -> Bool {
            guard play, !text.isEmpty, !finished || replay else { return false }
            replay = false
            finished = false
            return true
        }

        package func finish() {
            output = Self.empty
            finished = true
        }
    }

    private var previous: [Key: Request] = [:]
    package private(set) var requests: [Key: Request] = [:]
    package private(set) var order: [Key] = []

    func beginFrame() {
        guard !requests.isEmpty || !previous.isEmpty else { return }
        swap(&previous, &requests)
        requests.removeAll(keepingCapacity: true)
        order.removeAll(keepingCapacity: true)
    }

    func reset() {
        previous.removeAll()
        requests.removeAll()
        order.removeAll()
    }

    func rows(node: NodeID, inputs: [[Value]]) -> [[Value]] {
        (0..<OrigamiBezier.loopCount(inputs)).map { row in
            func value(_ port: Int) -> Value? {
                let loop = inputs[port]
                return loop.isEmpty ? nil : loop[row % loop.count]
            }
            let key = Key(node: node, row: row)
            let text = value(0)?.textValue ?? ""
            let play = value(1)?.boolValue == true
            let reset = value(2)?.pulseValue == true
            let index = OrigamiAnimation.integer(value(3)?.numberValue ?? 0)
            let language = Self.languages.indices.contains(index) ? Self.languages[index].code : nil
            let request: Request
            if let old = previous[key], old.language == language, old.text.utf8.elementsEqual(text.utf8),
               !old.finished || (old.play && play) {
                if reset {
                    request = Request(text: text, language: language, play: play)
                    if old.finished {
                        request.finish()
                        request.replay = true
                    }
                } else {
                    request = old
                    request.play = play
                    request.replay = false
                }
            } else {
                request = Request(text: text, language: language, play: play)
            }
            requests[key] = request
            order.append(key)
            return request.output
        }
    }
}
