import PaperModel
@testable import PaperEngine

@main struct Link {
    static func main() {
        let taps = StandardPatches.origamiSignals.first { $0.kind == "origamiDoubleTap" }!
        let hold = StandardPatches.origamiSignals.first { $0.kind == "origamiLongPress" }!
        for d in 0..<5 {
            let delay = Value.number(Double(d) / 8)
            for mask in 0..<256 {
                var window: (any Sendable)?, start: (any Sendable)?
                for tick in 0..<12 {
                    let pressed = mask & (1 << tick) != 0
                    let now = Double(tick) / 8
                    var a = EvalContext(inputs: [.pulse(pressed), delay], outputs: [.pulse(false), .pulse(false)],
                                        state: window, dt: 0.125, time: now, valueType: .number)
                    var b = EvalContext(inputs: [.bool(pressed), delay], outputs: [.bool(false)],
                                        state: start, dt: 0.125, time: now, valueType: .number)
                    taps.evaluate(&a)
                    hold.evaluate(&b)
                    window = a.state
                    start = b.state
                    print((a.outputs[0] == .pulse(true) ? 4 : 0) + (a.outputs[1] == .pulse(true) ? 2 : 0)
                          + (b.outputs[0] == .bool(true) ? 1 : 0))
                }
            }
        }
    }
}
