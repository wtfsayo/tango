import Foundation
import PaperModel

/// OpenURLPatch.cpp (11006), spec 6.2 and 7.7. A renderer has one URL slot per
/// frame. Only rows that asked for the winning address hear its successful reply.
public enum OrigamiOpenURL {
    public static let kind = "origamiOpenURL"

    package struct Request: Equatable, Sendable {
        fileprivate let batch: UUID
        package let address: String

        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.batch == rhs.batch && lhs.address.utf8.elementsEqual(rhs.address.utf8)
        }
    }

    /// No I/O or saved permission. The Mac Viewer marks actual input in the event
    /// queue; a fast click's up can be processed one tick after its down.
    package final class Session {
        private var inputs: [Int] = []
        private var activated = false
        private var candidate: Request?
        private var pending: Request?
        private var seen = false
        private var answer: Bool?

        package var review: Request? { answer == nil ? pending : nil }

        func markInput(at index: Int) {
            inputs.append(index)
        }

        func consumed(_ count: Int) {
            guard let first = inputs.first else { return }
            activated = first < count
            inputs.removeAll { $0 < count }
            for index in inputs.indices { inputs[index] -= count }
        }

        func evaluate(_ loops: [[Value]], rows: inout [[Value]], states: inout [(any Sendable)?]) -> Bool {
            let pulses = loops[0], addresses = loops[1]
            let count = pulses.isEmpty || addresses.isEmpty ? 0 : max(pulses.count, addresses.count)
            var changed = rows.count != count
            rows.removeLast(max(0, rows.count - count))
            states.removeLast(max(0, states.count - count))
            while rows.count < count { rows.append([.pulse(false)]) }
            while states.count < count { states.append(nil) }
            for row in 0..<count {
                if let attempt = states[row] as? Request {
                    if attempt == pending {
                        seen = true
                        guard let answer else { continue }
                        rows[row][0] = .pulse(answer)
                    }
                    // The response frame consumes the attempt, never a second Open.
                    states[row] = nil
                    continue
                }
                guard activated, pending == nil, pulses[row % pulses.count].pulseValue else { continue }
                let address = addresses[row % addresses.count].textValue
                guard !address.isEmpty else { continue }
                let request = Request(batch: candidate?.batch ?? UUID(), address: address)
                candidate = request
                states[row] = request
                changed = true
            }
            return changed
        }

        func endFrame() {
            // Don't poll while the person reads. Forget a row that left its loop.
            if pending != nil, !seen || answer != nil {
                pending = nil
                answer = nil
            }
            if let candidate { pending = candidate; self.candidate = nil }
            seen = false
            activated = false
        }

        func complete(_ request: Request, opened: Bool) -> Bool {
            guard review == request else { return false }
            answer = opened
            return true
        }

        package func cancel() {
            inputs.removeAll(keepingCapacity: true)
            activated = false
            candidate = nil
            pending = nil
            seen = false
            answer = nil
        }
    }
}

extension StandardPatches {
    static let origamiOpenURL = PatchDefinition(
        kind: OrigamiOpenURL.kind, name: "Open URL", category: .device,
        summary: "Asks before opening an HTTPS link from a click or key in the Mac Viewer.",
        inputs: [PortSpec("open", "Open", .pulse), PortSpec("url", "URL", .text, .text(""))],
        outputs: [PortSpec("result", "Result", .pulse)]
    )
}
