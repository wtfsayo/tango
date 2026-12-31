import PaperModel
import PaperGallery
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
        for count in 1...4 {
            var list = Layer.new(.scrollView, name: "List")
            list.set(.size, .size(Size2(width: 70, height: 100)))
            list.children = [Layer(kind: .view, properties: [.size: .size(Size2(width: 70, height: 200))])]
            var builder = SampleDocuments.Builder(screen: Layer(kind: .screen, children: [list]))
            let loop = builder.add("loop", at: .zero, inputs: ["count": .number(Double(count))])
            let spacing = builder.add("multiply", at: .zero, inputs: ["b": .number(80)])
            let view = builder.view(list.id)
            builder.connect(loop, "index", to: spacing, "a")
            builder.connect(spacing, "result", to: view, "x")
            let document = builder.document
            let frame = 1.0 / 60
            for hit in 0..<count {
                let x = Double(hit * 80 + 35)
                for travel in 0...30 {
                    let runtime = Runtime(document: document)
                    runtime.tick(dt: frame)
                    runtime.tick(dt: frame)
                    runtime.send(.touchDown(Point2(x: x, y: 80)))
                    runtime.tick(dt: frame)
                    runtime.send(.touchMoved(Point2(x: x, y: 80 - Double(travel))))
                    runtime.tick(dt: frame)
                    let offsets = runtime.outputValues(PortRef(node: view, port: "offset"))
                    let dragging = runtime.outputValues(PortRef(node: view, port: "dragging"))
                    precondition(offsets.count == count && dragging.count == count)
                    for (offset, active) in zip(offsets, dragging) {
                        let distance = -offset.numberValue
                        precondition(abs(distance - distance.rounded()) < 1e-9)
                        print(Int(distance.rounded()), active.boolValue)
                    }
                }
            }
        }
    }
}
