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
        for copies in 1...4 {
            for observes in [false, true] {
                let child = Layer(kind: .view, properties: [.size: .size(Size2(width: 70, height: 70))])
                let card = Layer(kind: .view, properties: [.size: .size(Size2(width: 90, height: 90))], children: [child])
                let group = Layer(kind: .view, properties: [.size: .size(Size2(width: 360, height: 100))], children: [card])
                let behind = Layer(kind: .view, properties: [.size: .size(Size2(width: 360, height: 100))])
                var builder = SampleDocuments.Builder(screen: Layer(kind: .screen, children: [behind, group]))
                let loop = builder.add("loop", at: .zero, inputs: ["count": .number(Double(copies))])
                let spacing = builder.add("multiply", at: .zero, inputs: ["b": .number(80)])
                let view = builder.view(card.id)
                builder.connect(loop, "index", to: spacing, "a")
                builder.connect(spacing, "result", to: view, "x")
                var document = builder.document
                let listeners = [child, behind, group, card].map { layer in
                    var patch = PatchNode.interaction(on: layer.id)
                    if observes && layer.id != child.id { patch.observesDescendantTouches = true }
                    return patch
                }
                document.graph.nodes += listeners
                for hit in 0..<copies {
                    let runtime = Runtime(document: document)
                    runtime.advance(seconds: 0.1)
                    runtime.send(.touchDown(Point2(x: Double(hit * 80 + 5), y: 35)))
                    runtime.tick(dt: 1 / 60)
                    for patch in listeners {
                        let values = runtime.outputValues(PortRef(node: patch.id, port: "down"))
                        if patch.layerID == child.id { print(values[hit].boolValue) }
                        else { for value in values { print(value.boolValue) } }
                    }
                }
            }
        }
        // An imported Scroll (Scroll X/Y ≥ 0), free vertically, dragged up from y = 150 by
        // whole points a frame; the content stays inside its bounds.
        for lock in [true, false] {
            let body = Layer(kind: .view, properties: [.size: .size(Size2(width: 200, height: 2000))])
            var port = Layer(kind: .view, properties: [.size: .size(Size2(width: 200, height: 300))])
            port.children = [body]
            let scroll = PatchNode(kind: "scroll", inputs: [
                "axis": .text("Vertical"), "modeX": .number(0), "modeY": .number(1),
                "settings": .object(["DirectionalLockEnabled": .bool(lock)]),
                "viewportWidth": .number(200), "viewportHeight": .number(300),
                "contentWidth": .number(200), "contentHeight": .number(2000),
            ], layerID: port.id)
            let document = Document(screen: Layer(kind: .screen, children: [port]), graph: Graph(nodes: [scroll]))
            func drag(_ moves: [Int]) {
                let runtime = Runtime(document: document)
                runtime.tick(dt: 1 / 60)
                runtime.tick(dt: 1 / 60)
                var y = 150.0
                runtime.send(.touchDown(Point2(x: 100, y: y)))
                runtime.tick(dt: 1 / 60)
                for move in moves {
                    y -= Double(move)
                    runtime.send(.touchMoved(Point2(x: 100, y: y)))
                    runtime.tick(dt: 1 / 60)
                    let distance = -runtime.outputValue(PortRef(node: scroll.id, port: "offset"))!.numberValue
                    precondition(abs(distance - distance.rounded()) < 1e-9)
                    print(Int(distance.rounded()))
                }
            }
            for d in Array(0...40) + [100] { drag([d]) }
            for p in 0..<9 { for q in 1..<13 { drag([p, q]) } }
            for a in 0..<7 { for b in 0..<7 { for c in 0..<7 { drag([a, b, c]) } } }
        }
        printFocusTraces()
        printPageTraces()
        printOptionTraces()
        printPositionTraces()
        printScrubTraces()
    }

    static func printScrubTraces() {
        let patch = PatchRegistry.standard.definition("origamiVideoScrub")!
        for duration in 0..<5 {
            for target in -2..<6 {
                var state: (any Sendable)?
                for player in 0..<4 {
                    let inputs: [Value] = [.bool(player.isMultiple(of: 2)), .number(Double(target)),
                                           .number(Double(player)), .number(Double(duration))]
                    var context = EvalContext(inputs: inputs, outputs: [.number(0), .number(0), .bool(false)],
                                              state: state, dt: 1 / 60, time: 0, valueType: .number)
                    patch.evaluate(&context)
                    state = context.state
                    print(Int(context.outputs[0].numberValue), Int(context.outputs[1].numberValue), context.outputs[2].boolValue)
                }
            }
        }
    }

    static func printPositionTraces() {
        let card = Layer(kind: .view, properties: [.size: .size(Size2(width: 200, height: 200))])
        var interaction = PatchNode.interaction(on: card.id)
        interaction.origamiInteraction = true
        interaction.observesDescendantTouches = true
        let count = PatchNode(kind: "add", inputs: ["b": .number(1)])
        var document = Document(screen: Layer(kind: .screen, children: [card]),
                                graph: Graph(nodes: [interaction, count]))
        let view = document.graph.viewNode(layer: card.id)!
        let result = PortRef(node: count.id, port: "result")
        document.graph.connect(from: result, to: .init(node: count.id, port: "a"))
        document.graph.connect(from: result, to: .init(node: view.id, port: "x"))
        let position = PortRef(node: interaction.id, port: "position")
        for mask in 0..<32 {
            let runtime = Runtime(document: document)
            runtime.tick(dt: 1 / 60)
            runtime.tick(dt: 1 / 60)
            let start = runtime.resolved.find(card.id)!.position.x
            let point = Point2(x: start + 100, y: 100)
            for tick in 0..<8 {
                switch tick {
                case 0, 7: runtime.send(.touchDown(point))
                case 6: runtime.send(.touchUp(point))
                default:
                    if mask & (1 << (tick - 1)) != 0 { runtime.send(.touchMoved(point)) }
                }
                runtime.tick(dt: 1 / 60)
                let x = runtime.outputValue(position)!.pointValue.x
                precondition(x == x.rounded())
                print(Int(x))
            }
        }
    }

    static func printOptionTraces() {
        let selection = PatchRegistry.standard.definition("origamiOptionSwitch")!
        for count in 2...8 {
            for previous in 0..<count {
                for mask in 0..<(1 << count) {
                    let pulses = (0..<count).map { Value.pulse(mask & (1 << $0) != 0) }
                    var context = EvalContext(inputs: pulses, outputs: [.number(Double(previous))],
                                              state: nil, dt: 0, time: 0, valueType: .number)
                    selection.evaluate(&context)
                    print(Int(context.outputs[0].numberValue))
                }
            }
        }
    }

    static func printPageTraces() {
        for count in 1...3 {
            for imports in 0..<(1 << count) {
                for listeners in 0..<(1 << count) {
                    var pages: [Layer] = []
                    var nodes: [PatchNode] = []
                    var touches: [Int: NodeID] = [:]
                    for i in 0..<count {
                        var page = Layer.newPage(name: "Page \(i)")
                        page.origamiTransform = imports & (1 << i) != 0
                        if i > 0 {
                            page.startsPresented = true
                            nodes.append(PatchNode(kind: PatchKind.navigate, inputs: [
                                "style": .text("Push"), "origamiTiming": .bool(true),
                            ], layerID: page.id))
                        }
                        if listeners & (1 << i) != 0 {
                            let touch = PatchNode.interaction(on: page.id)
                            nodes.append(touch)
                            touches[i] = touch.id
                        }
                        pages.append(page)
                    }
                    let screen = Layer(kind: .screen, properties: [.size: .size(Size2(width: 375, height: 667))], children: pages)
                    let runtime = Runtime(document: Document(screen: screen, graph: Graph(nodes: nodes)))
                    runtime.tick(dt: 1 / 60)
                    let point = Point2(x: 120, y: 160)
                    let hits = runtime.resolved.hitTest(point)
                    precondition(pages.allSatisfy { hits.contains($0.id) })
                    runtime.send(.touchDown(point))
                    runtime.tick(dt: 1 / 60)
                    for i in 0..<count {
                        guard let id = touches[i] else { print(false); continue }
                        print(runtime.outputValue(PortRef(node: id, port: "down"))!.boolValue)
                    }
                }
            }
        }
    }

    static func printFocusTraces() {
        func field(_ y: Double) -> Layer {
            Layer(kind: .textField, properties: [
                .position: .point(Point2(x: 20, y: y)), .size: .size(Size2(width: 200, height: 44)),
            ])
        }
        let native = field(100)
        var imported = field(200)
        imported.origamiTextInput = true
        let screen = Layer(kind: .screen, children: [native, imported])
        let inputs = screen.children.map { PatchNode(kind: "textInput", layerID: $0.id) }
        let feedback = inputs.map {
            Connection(from: PortRef(node: $0.id, port: "submitted"), to: PortRef(node: $0.id, port: "dismiss"))
        }
        // Tap y coordinates in Lean action order; nil sends Enter.
        let actions: [Double?] = [120, 220, 320, nil]
        for wired in [false, true] {
            let document = Document(screen: screen, graph: Graph(nodes: inputs, connections: wired ? feedback : []))
            func trace(_ taps: [Double?]) {
                let runtime = Runtime(document: document)
                func tick() { runtime.tick(dt: 1 / 60) }
                tick()
                for y in taps {
                    if let y {
                        let point = Point2(x: 80, y: y)
                        runtime.send(.touchDown(point))
                        tick()
                        runtime.send(.touchUp(point))
                    } else {
                        runtime.send(.submit)
                    }
                    for _ in 0..<2 {
                        tick()
                        for input in inputs {
                            let editing = runtime.outputValue(PortRef(node: input.id, port: "editing"))!
                            let submitted = runtime.outputValue(PortRef(node: input.id, port: "submitted"))!
                            print(editing.boolValue, submitted.pulseValue)
                        }
                    }
                }
            }
            for a in actions { for b in actions { for c in actions { trace([a, b, c]) } } }
        }
    }
}
