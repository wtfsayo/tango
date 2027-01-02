import Foundation
import PaperModel
import PaperGallery
@testable import PaperHost
@testable import PaperEngine
@testable import PaperEditor

@main struct Link {
    static func main() {
        let taps = StandardPatches.origamiSignals.first { $0.kind == "origamiDoubleTap" }!
        let hold = StandardPatches.origamiSignals.first { $0.kind == "origamiLongPress" }!
        for schedule in 0..<6 {
            for mask in 0..<256 {
                var window: (any Sendable)?, start: (any Sendable)?
                var held = Value.bool(false)
                for tick in 0..<12 {
                    let pressed = mask & (1 << tick) != 0
                    let d = schedule < 5 ? schedule : (tick < 2 ? 1 : 4)
                    let delay = Value.number(Double(d) / 8)
                    let now = Double(tick) / 8
                    var a = EvalContext(inputs: [.pulse(pressed), delay], outputs: [.pulse(false), .pulse(false)],
                                        state: window, dt: 0.125, time: now, valueType: .number)
                    var b = EvalContext(inputs: [.bool(pressed), delay], outputs: [held],
                                        state: start, dt: 0.125, time: now, valueType: .number)
                    taps.evaluate(&a)
                    hold.evaluate(&b)
                    window = a.state
                    start = b.state
                    held = b.outputs[0]
                    print((a.outputs[0] == .pulse(true) ? 4 : 0) + (a.outputs[1] == .pulse(true) ? 2 : 0)
                          + (held.boolValue ? 1 : 0))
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
        try! printClearTraces()
        printPageTraces()
        printTargetTraces()
        printOptionTraces()
        printPositionTraces()
        printScrubTraces()
        printClockTraces()
        printVisibilityTraces()
        printShimmerTraces()
        printEdgeTraces()
        printAppendTraces()
        printRestartTraces()
        printTransferTraces()
        printSocketTraces()
        printStreamTraces()
        printLinkTraces()
        printRadioTraces()
        for mask in 0..<256 {
            let candidates: [Value] = (0..<8).map { index in
                .object(["id": .text("pin"), "latitude": .number(Double(index)),
                         "longitude": mask & (1 << index) != 0 ? .number(0) : .bool(false)])
            }
            let pins = OrigamiMapAnnotation.parse(.array(candidates))
            precondition(pins.count <= 1)
            print(Int(pins.first?.latitude ?? 8))
        }
        for x in [false, true] {
            for y in [false, true] {
                for count in 0...6 {
                    for mask in 0..<(1 << count) {
                        let rows = (0..<count).map { Value.number(mask & (1 << $0) != 0 ? 0 : 5) }
                        print(OrigamiLocation.evaluate([rows, [.number(1)], [.number(2)]],
                                                       wired: (x, y), device: [:]).needsDevice)
                    }
                }
            }
        }
        printSensorDemand()
        printStillTraces()
        printPicturePasteTraces()
        printTouchSlotTraces()
        printPointerTraces()
        let sides: [Double?] = [nil, -2, 0, 2]
        for lo in sides {
            for hi in sides where (lo ?? -3) <= (hi ?? 3) {
                let limits = PortLimits(minimum: lo, maximum: hi)
                for x in -4...4 { print(Int(limits?.clamp(Double(x)) ?? Double(x))) }
            }
        }
        let values = [-2.0, 0, 3]
        for k in -6...10 {
            for a in values {
                for m in values {
                    for b in values {
                        var ctx = EvalContext(inputs: [.number(Double(k) / 4), .number(a), .number(m), .number(b)],
                                              outputs: [.number(0)], state: nil, dt: 0, time: 0, valueType: .number)
                        StandardPatches.origamiArcTransition.evaluate(&ctx)
                        print(Int(exactly: ctx.outputs[0].numberValue * 4)!)
                    }
                }
            }
        }
        for enabled in [false, true] {
            for absolute in [false, true] {
                for setup in [false, true] {
                    var ctx = EvalContext(inputs: [.bool(enabled), .point(.zero), .number(absolute ? 1 : 0),
                                                   .size(OrigamiHitArea.size), .point(.zero), .bool(setup)],
                                          outputs: Array(repeating: .number(0), count: OrigamiHitArea.bindings.count),
                                          state: nil, dt: 0, time: 0, valueType: .number)
                    StandardPatches.origamiHitArea.evaluate(&ctx)
                    print(ctx.outputs[0].boolValue, ctx.outputs[2].boolValue, ctx.outputs[5].colorValue.alpha > 0)
                }
            }
        }
        for columns in 1...8 {
            for index in 0..<32 {
                var ctx = EvalContext(inputs: [.number(Double(index)), .number(Double(columns)), .point(.zero),
                                               .number(367), .number(100), .number(2)],
                                      outputs: [.point(.zero), .size(.zero)], state: nil, dt: 0, time: 0, valueType: .number)
                StandardPatches.origamiGridLayout.evaluate(&ctx)
                let p = ctx.outputs[0].pointValue
                print(Int(p.x), Int(p.y), Int(ctx.outputs[1].sizeValue.width))
            }
        }
        let compare = PatchRegistry.standard.definition("origamiEqualsExactlyDimension")!.evaluateLoop!
        let sizes = Array(repeating: Value.size(.zero), count: 5)
        for w in OrigamiDimensionMode.allCases {
            for h in OrigamiDimensionMode.allCases {
                for x in 0..<4 {
                    for y in 0..<4 {
                        let target = Value.array([.number(Double(x)), .number(Double(y))])
                        let modes: [Value] = [.array([.array([.text(w.text), .text(h.text)]), target]),
                                              .array([.array([.text(h.text), .text(w.text)]), target])]
                        var ctx = LoopContext(inputs: [modes, sizes, [.size(.zero)]], outputs: [], state: nil,
                                              dt: 0, time: 0, valueType: .size)
                        compare(&ctx)
                        for row in ctx.outputs { print(row[0].boolValue) }
                    }
                }
            }
        }
        let components = [0.0, 0.5, 1]
        for r in components {
            for g in components {
                for b in components {
                    for a in components {
                        let color = ColorValue(red: r, green: g, blue: b, alpha: a)
                        var ctx = EvalContext(inputs: [.number(1), .color(color)], outputs: [.object([:])],
                                              state: nil, dt: 0, time: 0, valueType: .number)
                        StandardPatches.origamiSettingsJSON.evaluate(&ctx)
                        guard case let .object(fields) = ctx.outputs[0], case let .object(bar)? = fields["Bar"] else {
                            fatalError("Missing Settings JSON channels")
                        }
                        func channel(_ key: String) -> Int { Int(exactly: bar[key]!.numberValue * 2)! }
                        print(bar.count, channel("X"), channel("Y"), channel("Z"), channel("W"))
                    }
                }
            }
        }
        let priority = PatchRegistry.standard.definition("origamiOptionSwitch")!
        for prev in 0..<5 {
            for mask in 0..<32 {
                let pulses = (0..<5).map { Value.pulse(mask & (1 << $0) != 0) }
                var ctx = EvalContext(inputs: pulses, outputs: [.number(Double(prev))],
                                      state: nil, dt: 0, time: 0, valueType: .number)
                priority.evaluate(&ctx)
                print(Int(exactly: ctx.outputs[0].numberValue)!)
            }
        }
        printScrollPlacement()
        printGestureRows()
        for mask in 0..<32 {
            func files(_ offset: Int) -> [String: Data] {
                var result: [String: Data] = [:]
                if mask & (1 << offset) != 0 { result["42.png"] = Data() }
                if mask & (2 << offset) != 0 { result["Card.png"] = Data() }
                return result
            }
            var graph = OrigamiGraph(data: Data(), assets: files(2))
            graph.scriptFiles = files(0)
            let name = graph.resourceFile(main: "42.png", original: "Card.png", script: mask & 16 != 0)
            print(name == nil ? 0 : name == "42.png" ? 1 : 2)
        }
        let axes: [Float] = [-1, 0, 1]
        for pressed in [false, true] {
            for x in axes { for y in axes { for u in axes { for v in axes {
                let pad = PrototypeHardware.touchpadValue(pressed: pressed, primary: (x, y), secondary: (u, v))
                let points = pad.value(atPath: "touches")!.arrayValue.map { touch in
                    let a = Int(touch.value(atPath: "point.x")!.numberValue)
                    let b = Int(touch.value(atPath: "point.y")!.numberValue)
                    return "(\(a), \(b))"
                }
                print(pad.value(atPath: "pressed")!.boolValue, "[" + points.joined(separator: ", ") + "]")
            }}}}
        }
        for gesture in [false, true] {
            for tag: UInt64 in [0, 1001, 1002, 1003, 1004, 1005, 1010, 9999] {
                for label in ["", "Tap", "Down", "Position", "Velocity", "Translation", "Force"] {
                    let port = OrigamiGraph.SourcePort(id: 1, name: label, tag: tag)
                    print(port.touchOutput(gesture: gesture) ?? "")
                }
            }
        }
        let cameras: [CameraFacing?] = [nil, .front, .rear]
        for first in cameras {
            for release in [false, true] {
                for next in cameras {
                    for held in [false, true] {
                        for reply: String? in [nil, "", "clip"] {
                            var row = OrigamiCameraStream.Recording()
                            _ = row.step(facing: first, held: true, completion: nil)
                            _ = row.step(facing: first, held: !release, completion: nil)
                            let sent = row.step(facing: next, held: held, completion: reply)
                            print(row.active != nil, row.pending != nil, sent != nil)
                        }
                    }
                }
            }
        }
        let terms = ["true", "index", "1", "p", "float3(1)", "half4(1)"]
        let arguments = [""] + terms + terms.flatMap { a in terms.map { "\(a),\($0)" } }
        for helper in [false, true] {
            for args in arguments {
                let sample = "iImage1.eval(\(args))"
                let functions = helper ? "half4 f(float2 p) { return \(sample); }" : ""
                let body = helper ? "f(p)" : sample
                let source = "uniform int index; \(functions) half4 main(float2 p) { return \(body); }"
                do {
                    var program = try OrigamiShaderProgram(source)
                    print(try program.translate().contains("childPixel(frame, "))
                } catch { print(false) }
            }
        }
        for kind in 0..<4 {
            for count in 0...8 { printGradient(kind, count) }
        }
        printScreenStacks()
        for layer: UInt64 in [7007, 7012, 7021] {
            for tag: UInt64 in [0, 1, 23, 505, 141, 142, 143, 144, 145, 146, 147, 148, 999] {
                for label in ["", "Enable", "Visible", "Video", "Animation", "Lottie", "Lottie Animation",
                              "Play", "Playing", "Scrub", "Scrub Time", "Rate", "Playback Rate", "Loop",
                              "Volume", "Playback", "Playback Type", "URL"] {
                    let port = OrigamiGraph.SourcePort(id: 1, name: label, tag: tag)
                    print(port.playbackInput(on: layer).map { String(describing: $0) } ?? "")
                }
            }
        }
        printScreenSelectors()
        printImportedIndices()
        printSceneAxes()
        printGradientFlow()
        printGradientCombinations()
        for tag in UInt64(0)...1201 {
            let port = OrigamiGraph.SourcePort(id: 1, name: "Renamed", tag: tag)
            print(port.textStyleInput ?? "")
        }
        let original = Value.color(ColorValue(red: 300, green: -20, blue: 40, fromDisplayP3: .init(red: 1, green: 0, blue: 0, alpha: 127)))
        for r in [0, 255, 300] {
            for g in [-20, 0] {
                for b in [40, 100] {
                    for a in [0, 127, 255] {
                        let draft = Value.parsePreciseJSON("[\(r),\(g),\(b),\(a)]")!
                        let c = LayerGradient.storedInput(draft, preserving: original).colorValue
                        print(Int(c.red), Int(c.green), Int(c.blue), Int(c.alpha), c.displayP3Components != nil)
                    }
                }
            }
        }
        for tag: UInt64 in [0, 6, 18, 20, 21, 22, 27] {
            for name in ["Color", "Width", "Start", "End", "Stroke Color", "Stroke Width", "Stroke Start", "Stroke End", "Fill", ""] {
                let port = OrigamiGraph.SourcePort(id: 1, name: name, tag: tag)
                for index in 0..<4 {
                    for trim in [nil, 0, 1, 2, 3, 4] {
                        print(port.strokeProperty(at: index, trimStart: trim)?.rawValue ?? "")
                    }
                }
            }
        }
        for pulse in [false, true] {
            var list = Layer.new(.scrollView)
            list.set(.scrollJump, .pulse(pulse))
            print(list.value(.scrollJump).pulseValue)
        }
        let tile = Layer(name: "Tile", kind: .view, properties: [.size: .size(Size2(width: 20, height: 20))])
        let root = Layer(name: "Screen", kind: .screen, children: [tile])
        let positions = (0..<6).map { Value.point(Point2(x: Double(40 * $0), y: 0)) }
        for mask in 0..<64 {
            let visible = (0..<6).map { Value.bool(mask & (1 << $0) != 0) }
            let tree = ResolvedLayer(root, loops: [tile.id: [.position: positions, .visible: visible]])
            for row in [nil, 0, 1, 2, 3, 4, 5, 6] {
                print(ViewerSnapshot.center(of: tile.id, row: row, in: tree).map { String(Int($0.x)) } ?? "missing")
            }
        }
    }

    private static func printGradientCombinations() {
        let combine = PatchRegistry.standard.definition(LayerGradient.combinerKind)!
        let choices = (0...4).map { count in
            LayerGradient(shape: .linear, stops: (0..<count).map { .init(position: Double($0), color: .white) },
                          start: .zero, end: .init(x: 1, y: 1)).value
        }
        for a in choices {
            for b in choices {
                for step in 0...4 {
                    for mode in [0.0, 1.0] {
                        var c = EvalContext(inputs: [.number(Double(step) / 4), b, .number(mode), a, .text("sRGB")],
                                            outputs: [.object([:]), .color(.clear)], state: nil, dt: 0, time: 0, valueType: .json)
                        combine.evaluate(&c)
                        let result = LayerGradient(c.outputs[0])!
                        precondition(c.outputs[1] == .color(result.firstColor))
                        print(result.stops.count)
                    }
                }
            }
        }
    }

    private static func printGradientFlow() {
        let registry = PatchRegistry.standard
        let transition = registry.definition(LayerGradient.transitionKind)!
        let delay = registry.definition(LayerGradient.delayKind)!.evaluateLoop!
        let sample = registry.definition(LayerGradient.sampleKind)!.evaluateLoop!
        let choices = (0...4).map { count in
            LayerGradient(shape: .linear, stops: (0..<count).map { .init(position: Double($0), color: .white) },
                          start: .zero, end: .init(x: 1, y: 1)).value
        }
        func count(_ row: [Value]) -> Int {
            let gradient = LayerGradient(row[0])!
            precondition(row[1] == .color(gradient.firstColor))
            return gradient.stops.count
        }
        for a in choices {
            for b in choices {
                var delayed = LoopContext(inputs: [], outputs: [], state: nil, dt: 0, time: 0, valueType: .json)
                var held = delayed
                for step in 0...4 {
                    var blend = EvalContext(inputs: [.number(Double(step) / 4), a, b, .text("sRGB")],
                                            outputs: [.object([:]), .color(.clear)], state: nil, dt: 0, time: 0, valueType: .json)
                    transition.evaluate(&blend)
                    for on in [false, true] {
                        for reset in [false, true] {
                            delayed = LoopContext(inputs: [[blend.outputs[0]]], outputs: delayed.outputs,
                                                  state: delayed.state, dt: 0, time: 0, valueType: .json)
                            delay(&delayed)
                            held = LoopContext(inputs: [[delayed.outputs[0][0]], [.bool(on)], [.pulse(reset)]],
                                               outputs: held.outputs, state: held.state, dt: 0, time: 0, valueType: .json)
                            sample(&held)
                            print(count(blend.outputs), count(delayed.outputs[0]), count(held.outputs[0]))
                        }
                    }
                }
            }
        }
    }

    private static func printImportedIndices() {
        for n: Double in [-1e19, -2e15, -2, 0, 1, 2e15, 1e19] {
            print(OrigamiAnimation.integer(n))
            for start in 0..<5 {
                var graph = Graph()
                let rows = graph.add(PatchNode(kind: "origamiLoop", inputs: ["count": .number(5)]))
                let groups = graph.add(PatchNode(kind: "loopBuilder", inputs: [
                    "value0": .number(Double(start)), "value1": .number(n),
                ], inputCount: 2))
                let any = graph.add(PatchNode(kind: "origamiLoopAny"))
                graph.connect(from: .init(node: rows, port: "index"), to: .init(node: any, port: "loop"))
                graph.connect(from: .init(node: groups, port: "loop"), to: .init(node: any, port: "grouping"))
                let runtime = Runtime(document: PaperModel.Document(graph: graph))
                runtime.tick(dt: 0)
                print(runtime.outputValues(.init(node: any, port: "any"))[1].boolValue)
            }
        }
    }

    private static func printSceneAxes() {
        let axes = [-10000.0, -3, 0, 1, 2]
        let graph = OrigamiGraph(data: Data(), assets: [:])
        for x: Double in [-2, 0, 3] {
            for y in axes {
                for z in axes {
                    var view = Layer(name: "Scene", kind: .view, properties: [.scale: .number(x)])
                    view.origamiTransform = true
                    view.scene = SceneUse(objects: [], values: [:])
                    graph.importScaleAxes(y: y, z: z, into: &view)
                    let scale = ResolvedLayer(view).scaleAxes
                    print(Int(scale.x), Int(scale.y), Int(scale.z))
                }
            }
        }
    }

    private static func printScreenSelectors() {
        let styles: [Navigation.Style] = [.push, .modal, .replace, .morph, .fade]
        let home = UUID(), detail = UUID(), presenter = UUID(), other = UUID()
        for imported in [false, true] {
            for owner in [false, true] {
                for current in styles.prefix(3) {
                    for next in styles {
                        var nav = Navigation()
                        nav.settle(pages: [home, detail])
                        nav.presentAtRest(detail, style: current, origamiTiming: imported, source: presenter)
                        nav.selectTransition(next, for: detail, from: owner ? presenter : other)
                        print(styles.firstIndex(of: nav.stack.last!.style)!)
                    }
                }
            }
        }
    }

    private static func printScreenStacks() {
        let pages = (0...2).map { Layer.newPage(name: "Page \($0)") }
        let screen = Layer(kind: .screen, children: pages)
        let keys = ["a", "b", "c", "d"]
        for style in ["Instant", "Push", "Modal"] {
            var graph = Graph()
            for i in 1...2 {
                let back = PatchNode(kind: PatchKind.navigateBack)
                var show = PatchNode(kind: PatchKind.navigate, inputs: [
                    "style": .text(style), "origamiTiming": .bool(true),
                ], layerID: pages[i].id)
                show.origamiDismiss = back.id
                for (j, patch) in [show, back].enumerated() {
                    let key = keys[(i - 1) * 2 + j]
                    let input = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text(key)]))
                    let target = graph.add(patch)
                    graph.connect(from: .init(node: input, port: "pressed"), to: .init(node: target, port: "go"))
                }
            }
            let document = Document(screen: screen, graph: graph)
            for a in keys { for b in keys { for c in keys {
                let runtime = Runtime(document: document)
                runtime.tick(dt: 0)
                for key in [a, b, c] {
                    runtime.send(.keyDown(key))
                    runtime.tick(dt: 1 / 60)
                    print(runtime.navigation.stack.map { entry in pages.firstIndex { $0.id == entry.page }! })
                    runtime.send(.keyUp(key))
                    runtime.tick(dt: 1 / 60)
                }
            } } }
        }
    }

    private static func printGradient(_ kind: Int, _ count: Int) {
        // ValueF → GradientColorF → vector of GradientStopF, with reversed positions.
        var bytes = Data(count: 92 + 20 * count)
        func put(_ offset: Int, _ n: Int, _ width: Int) {
            for i in 0..<width { bytes[offset + i] = UInt8(truncatingIfNeeded: n >> (8 * i)) }
        }
        put(0, 46, 2); put(2, 12, 2); put(4, 4, 2); put(44, 8, 2)
        put(48, 48, 4); put(52, 30, 1); put(56, 12, 4)
        put(60, 8, 2); put(62, 12, 2); put(64, 4, 2); put(66, 8, 2)
        put(68, 8, 4); put(72, 8, 4); put(76, kind, 1); put(80, count, 4)
        let table = 84 + count * 4
        put(table, 6, 2); put(table + 2, 16, 2); put(table + 4, 8, 2)
        for i in 0..<count {
            let entry = table + 8 + 16 * i, slot = 84 + 4 * i
            put(slot, entry - slot, 4); put(entry, entry - table, 4)
            put(entry + 8, Int(Double(count - i - 1).bitPattern), 8)
        }
        if let gradient = try! OrigamiFlatbuffer(data: bytes).gradient(48, space: .sRGB) {
            print(gradient.shape == .radial, gradient.stops.map { Int($0.position) })
        } else { print("solid") }
    }

    @MainActor static func printScrollPlacement() {
        for x in OrigamiScrollMode.allCases {
            for y in OrigamiScrollMode.allCases {
                for mask in 0..<8 {
                    let store = DocumentStore()
                    let viewport = store.addView(.view)
                    let content = store.addView(.view, into: viewport)!
                    let view = store.document.graph.viewNode(layer: content)!
                    for (bit, port) in ["position", "x", "y"].enumerated() where mask & (1 << bit) != 0 {
                        precondition(store.publish(.init(node: view.id, port: port), output: false) != nil)
                    }
                    let before = store.document
                    do {
                        try store.makeOrigamiScroll(content: content, horizontal: x, vertical: y)
                        print(true)
                    } catch {
                        precondition(store.document == before)
                        print(false)
                    }
                }
            }
        }
    }

    static func printGestureRows() {
        let node = NodeID()
        for used in [0, 1, 998, 999, 1000] {
            for count in [0, 1, 2, 999, 1000] {
                var touches = OrigamiVirtualTouches()
                for (copy, length) in [used, count].enumerated() {
                    touches.add(node: node, copy: copy + 1, downs: [.bool(copy == 1)],
                                positions: [.point(.zero)], forces: Array(repeating: .number(1), count: length))
                }
                _ = touches.step()
                print(touches.current.count)
            }
        }
        for mask in 0..<32 {
            let enabled = (0..<3).map { Value.bool(mask & (1 << $0) != 0) }
            let reset = (3..<5).map { Value.pulse(mask & (1 << $0) != 0) }
            var rows: [[Value]] = [], states: [(any Sendable)?] = []
            for (tick, x) in [-180.0, -170, -90].enumerated() {
                _ = EdgeSwipe.evaluate([enabled, tick == 2 ? reset : [.pulse(false)]], down: true, x: x,
                                       width: 375, clock: Double(tick) / 60, rows: &rows, states: &states)
            }
            for row in rows { print(row[4].pulseValue) }
        }
    }

    @MainActor static func printPointerTraces() {
        let toolbox = AssistantToolbox(store: DocumentStore())
        let names = ["left", "right", "middle", "other"]
        for n in 0...4 {
            for code in 0..<(1 << (2 * n)) {
                let buttons = (0..<n).map { names[(code >> (2 * $0)) & 3] }
                let input: [String: Any] = ["do": "mouseButtons", "buttons": buttons, "at": ["x": 4, "y": 6]]
                guard let parsed = try? toolbox.interactionSteps([input]) else { print("-"); continue }
                guard case let .concrete(.mouseButtons(state, _)) = parsed.steps.first else {
                    preconditionFailure("Expected a mouse button set")
                }
                print(state.rawValue)
            }
        }
    }

    @MainActor static func printTouchSlotTraces() {
        for mask in 0..<1024 {
            var steps: [ViewerSnapshot.Step] = []
            for id in 0..<10 where mask & (1 << id) != 0 {
                steps.append(.down(.zero, finger: id + 1))
            }
            steps.append(.pinch(at: .zero, scale: 2, rotation: 0, seconds: 0.1))
            var pair = "-"
            for case let .frame(frame) in ViewerSnapshot.beats(for: steps) {
                if frame.events.count == 2, case let .touchBegan(a, _) = frame.events[0],
                   case let .touchBegan(b, _) = frame.events[1] {
                    pair = "\(a) \(b)"
                }
            }
            print(pair)
        }
    }

    @MainActor static func printPicturePasteTraces() {
        let file = "photo.png"
        let names: [[String: String]?] = [nil, [file: "Sky.png"], [file: "River.png"]]
        let scales: [[String: Double]?] = [nil, [file: 2], [file: 3]]
        for byte in UInt8(0)...1 {
            for scale in scales {
                for name in names {
                    var document = PaperModel.Document()
                    document.screen.origamiImageScales = scale
                    document.screen.origamiImageNames = name
                    for otherScale in scales {
                        for otherName in names {
                            let store = DocumentStore(package: .init(document: document, assets: [file: Data([1])]))
                            var fragment = DocumentFragment()
                            fragment.nodes = [PatchNode(kind: "origamiResourceInfo", inputs: ["image": .text(file)])]
                            fragment.assets = [file: Data([byte])]
                            fragment.imageScales = otherScale
                            fragment.imageNames = otherName
                            precondition(store.insert(fragment))
                            let reader = store.document.graph.nodes.first { $0.kind == "origamiResourceInfo" }!
                            print(reader.inputs["image"] == .text(file))
                        }
                    }
                }
            }
        }
    }

    static func printStillTraces() {
        for mask in 0..<4 {
            for reply in 0..<5 {
                var graph = Graph()
                let key = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("s")]))
                let enable = graph.add(PatchNode(kind: "loopBuilder", inputs: ["value0": .bool(true), "value1": .bool(true)], valueType: .bool, inputCount: 2))
                let stream = graph.add(PatchNode(kind: "origamiCameraStream"))
                graph.connect(from: .init(node: key, port: "pressed"), to: .init(node: stream, port: "capture"))
                graph.connect(from: .init(node: enable, port: "loop"), to: .init(node: stream, port: "enable"))
                let runtime = Runtime(document: Document(graph: graph))
                runtime.tick(dt: 0)
                var requests: [UUID] = []
                for _ in 0..<2 {
                    runtime.send(.keyDown("s"))
                    runtime.tick(dt: 1 / 60)
                    for case let .captureImage(id, _) in runtime.takeEffects() { requests.append(id) }
                    runtime.send(.keyUp("s"))
                    runtime.tick(dt: 1 / 60)
                }
                precondition(Set(requests).count == 4)
                requests.append(UUID())
                graph.update(enable) {
                    $0.inputs["value0"] = .bool(mask & 1 != 0)
                    $0.inputs["value1"] = .bool(mask & 2 != 0)
                }
                runtime.update(document: Document(graph: graph))
                runtime.receiveCameraImage(requests[reply], name: "capture:1")
                runtime.tick(dt: 1 / 60)
                for value in runtime.outputValues(.init(node: stream, port: "image")) {
                    print(value == .text("capture:1") ? 1 : 0)
                }
            }
        }
    }

    static func printSensorDemand() {
        func report(_ graph: Graph, _ capability: DeviceCapability) {
            let runtime = Runtime(document: Document(screen: Layer(kind: .screen), graph: graph))
            runtime.tick(dt: 0)
            let requested = runtime.capabilities.contains(capability)
            let heading = runtime.mapHeadingRequested
            runtime.tick(dt: 0)
            precondition(requested == runtime.capabilities.contains(capability))
            precondition(heading == runtime.mapHeadingRequested)
            print(requested)
            if capability == .location { print(heading) }
        }
        for a in [false, true] {
            for b in [false, true] {
                for mode in 0...4 {
                    let map = PatchNode(kind: OrigamiMapView.kind, inputs: [
                        "enable": .bool(a), "useDeviceLocation": .bool(b), "userLocationMode": .number(Double(mode)),
                    ])
                    report(Graph(nodes: [map]), .location)
                }
                for mask in 0..<64 {
                    var graph = Graph()
                    let mic = graph.add(PatchNode(kind: "microphone"))
                    if a { _ = graph.add(PatchNode(kind: "microphone")) }
                    let pack = graph.add(PatchNode(kind: "origamiMicrophone"))
                    graph.connect(from: .init(node: mic, port: "level"), to: .init(node: pack, port: "level"))
                    for (offset, port) in [(0, "enable"), (3, "record")] {
                        let flags = Dictionary(uniqueKeysWithValues: (0..<3).map {
                            ("value\($0)", Value.bool(mask & (1 << ($0 + offset)) != 0))
                        })
                        let loop = graph.add(PatchNode(kind: "loopBuilder", inputs: flags, valueType: .bool, inputCount: 3))
                        graph.connect(from: .init(node: loop, port: "loop"), to: .init(node: pack, port: port))
                    }
                    if !b {
                        let empty = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(0)]))
                        graph.connect(from: .init(node: empty, port: "index"), to: .init(node: pack, port: "peak"))
                    }
                    report(graph, .microphone)
                }
            }
        }
    }

    @MainActor static func printRadioTraces() {
        final class Radio: OrigamiBluetoothRadio {
            var events: ((OrigamiBluetoothRadioEvent) -> Void)?
            var status = OrigamiBluetooth.enabled
            var isScanning = false
            var peripherals: [OrigamiBluetoothPeripheral] = []
            var sent = 0
            func setScanning(_ on: Bool) { isScanning = on }
            func connect(_ device: String) { events?(.connected(device)) }
            func disconnect(_ device: String) { events?(.disconnected(device, error: "")) }
            func subscribe(_ device: String, _ characteristic: String) {}
            func has(_ device: String, _ characteristic: String) -> Bool { true }
            func write(_ data: Data, _ device: String, _ characteristic: String) -> String? {
                sent += 1
                return nil
            }
            func stop() { events = nil }
        }
        for mask in 0..<16 {
            let host = OrigamiBluetoothHost()
            let radio = Radio()
            host.makeRadio = { radio }
            var reply: ((Bool) -> Void)?
            host.requestWriteAuthorization = { _, answer in reply = answer }
            func request(_ attempt: Int) {
                host.run(.init(links: ["c": .init(device: "d", attempt: attempt)], commands: [
                    .write(connection: "c", attempt: attempt, characteristic: "a", data: Data([1]))
                ]), allowed: true)
            }
            request(1)
            let answer = reply!
            if mask & 1 != 0 { radio.status = 3; radio.events?(.changed) }
            if mask & 2 != 0 { host.deactivate() }
            if mask & 4 != 0 { radio.disconnect("d") }
            answer(mask & 8 != 0)
            radio.status = OrigamiBluetooth.enabled
            radio.sent = 0
            request(2)
            print(radio.sent)
        }
    }

    static func printLinkTraces() {
        for mask in 0..<64 {
            let session = OrigamiOpenURL.Session()
            var rows: [[Value]] = []
            var states: [(any Sendable)?] = []
            let first = Value.text("https://example.org/a")
            let addresses = [first, mask & 8 != 0 ? first : .text("https://example.org/b")]
            if mask & 1 != 0 { session.markInput(at: 0) }
            session.consumed(1)
            _ = session.evaluate([[.pulse(mask & 2 != 0), .pulse(mask & 4 != 0)], addresses],
                                 rows: &rows, states: &states)
            session.endFrame()
            let request = session.review
            if mask & 16 != 0 { session.cancel() }
            if let request { _ = session.complete(request, opened: mask & 32 != 0) }
            _ = session.evaluate([[.pulse(false)], addresses], rows: &rows, states: &states)
            session.endFrame()
            print(rows[0][0].pulseValue ? 1 : 0)
        }
    }

    @MainActor static func printStreamTraces() {
        let patch = VideoStream.definition
        var ctx = EvalContext(inputs: [.text("https://media.example.org/demo.m3u8"), .bool(false), .number(0)],
                              outputs: [.text(""), .number(-1)], state: nil, dt: 0, time: 0, valueType: .text)
        patch.evaluate(&ctx)
        let source = ctx.outputs[0].textValue
        // An empty screen exercises the actual host lookup without starting a player.
        for mask in 0..<32 {
            let host = PrototypeHost(package: .init(document: Document(), assets: [:]),
                                     sendsRequests: mask & 1 != 0, reachesLocalNetwork: mask & 2 != 0,
                                     startsAtOnce: false)
            host.setStreamAllowed(true, for: source)
            if mask & 4 == 0 { host.setStreamAllowed(false, for: source) }
            host.playsVideo = mask & 16 != 0
            let requested = mask & 8 != 0 ? source : source + "?other"
            print(host.renderer.videoURL?(requested) == nil ? 0 : 1)
        }
    }

    static func printSocketTraces() {
        final class Commands: @unchecked Sendable { var values: [Int] = [] }
        for mask in 0..<256 {
            let node = PatchNode(kind: OrigamiWebSocket.connect, inputs: ["url": .text("wss://example.invalid/")])
            var document = Document(screen: Layer(kind: .screen), graph: Graph(nodes: [node]))
            let runtime = Runtime(document: document)
            let commands = Commands()
            runtime.webSocketHandler = { request in
                switch request.action {
                case .connect: commands.values.append(1)
                case .close: commands.values.append(2)
                default: preconditionFailure()
                }
            }
            for i in 0..<4 {
                document.graph.update(node.id) {
                    $0.inputs["connect"] = .bool(mask & (1 << i) != 0)
                    $0.inputs[OrigamiWebSocket.consentPort] = .bool(mask & (1 << (i + 4)) != 0)
                }
                runtime.update(document: document)
                runtime.tick(dt: 1 / 60)
                precondition(commands.values.count <= 1)
                print(commands.values.first ?? 0)
                commands.values.removeAll(keepingCapacity: true)
            }
        }
    }

    static func printTransferTraces() {
        let decode = PatchRegistry.standard.definition("origamiBase64Decode")!
        let request = StandardPatches.origamiNetworkRequest
        let ports = PatchRegistry.standard.ports(for: PatchNode(kind: OrigamiNetworkRequest.kind))
        for mask in 0..<64 {
            var state: (any Sendable)?
            for i in 0..<3 {
                let value = mask & (1 << i) != 0
                let queue = mask & (1 << (i + 3)) != 0
                var ctx = EvalContext(inputs: [.text(value ? "QQ==" : "Qg=="), .bool(queue)],
                                      outputs: [.bool(false), .text("")], state: state, dt: 0, time: 0, valueType: .text)
                decode.evaluate(&ctx)
                state = ctx.state
                let inputs: [Value] = ports.inputs.map { port in
                    switch port.id {
                    case "url": .text("https://example.invalid/")
                    case "request": .pulse(value)
                    case "allowRequests": .bool(queue)
                    default: port.defaultValue
                    }
                }
                var send = EvalContext(inputs: inputs, outputs: ports.outputs.map(\.defaultValue),
                                       state: nil, dt: 0, time: 0, valueType: .json)
                request.evaluate(&send)
                print(ctx.outputs[0].boolValue ? 1 : 0, ctx.outputs[1].textValue.isEmpty ? 0 : 1, send.requests.count)
            }
        }
    }

    static func printContentTouches(enabled: Bool) {
        for armed in [false, true] {
            for inside in [false, true] {
                for child in [false, true] {
                    let home = Layer.newPage(name: "Home")
                    var detail = Layer.newPage(name: "Detail")
                    detail.origamiTransform = true
                    detail.startsPresented = !armed
                    var content = Layer(kind: .view, properties: [.size: .size(Size2(width: 180, height: 600))])
                    content.screenContent = true
                    detail.children = [content]
                    let screen = Layer(kind: .screen, properties: [.size: .size(Size2(width: 375, height: 667))],
                                       children: [home, detail])
                    let touch = PatchNode.interaction(on: home.id)
                    let key = PatchNode(kind: "keyboard", inputs: ["key": .text("p")])
                    let go = PatchNode(kind: PatchKind.navigate, inputs: [
                        "style": .text("Push"), "origamiTiming": .bool(true), "edgeSwipe": .bool(enabled),
                    ], layerID: detail.id)
                    var graph = Graph(nodes: [touch, key, go])
                    if child { graph.nodes.append(PatchNode.interaction(on: detail.id)) }
                    graph.connect(from: PortRef(node: key.id, port: "pressed"), to: PortRef(node: go.id, port: "go"))
                    let runtime = Runtime(document: Document(screen: screen, graph: graph))
                    runtime.tick(dt: 1 / 60)
                    if armed {
                        runtime.send(.keyDown("p"))
                        runtime.tick(dt: 1 / 60)
                        runtime.send(.keyUp("p"))
                        runtime.advance(seconds: 2)
                    }
                    let point = Point2(x: inside ? 100 : 300, y: 120)
                    let hits = runtime.resolved.hitTest(point)
                    precondition(hits.contains(detail.id) && hits.contains(home.id) && hits.contains(content.id) == inside)
                    runtime.send(.touchDown(point))
                    runtime.tick(dt: 1 / 60)
                    print(runtime.outputValue(PortRef(node: touch.id, port: "down"))!.boolValue)
                }
            }
        }
    }

    static func printAppendTraces() {
        let button = PatchNode(kind: PatchKind.button)
        let delay = PatchNode(kind: "origamiDelayOne", valueType: .pulse)
        let direct = PatchNode(kind: "origamiArrayAppend")
        let delayed = PatchNode(kind: "origamiArrayAppend")
        var graph = Graph(nodes: [button, delay, direct, delayed])
        let pressed = PortRef(node: button.id, port: "pressed")
        let previous = PortRef(node: delay.id, port: "value")
        graph.connect(from: pressed, to: previous)
        graph.connect(from: pressed, to: .init(node: direct.id, port: "append"))
        graph.connect(from: previous, to: .init(node: delayed.id, port: "append"))
        for mask in 0..<64 {
            var document = Document(graph: graph)
            let runtime = Runtime(document: document)
            func sample(_ node: PatchNode) -> Int {
                let items = runtime.outputValue(.init(node: node.id, port: "array"))!.arrayValue
                precondition(items.count <= 1)
                return Int(items.first?.numberValue ?? 0)
            }
            for tick in 0..<8 {
                for node in [direct, delayed] {
                    document.graph.update(node.id) { $0.inputs["item"] = .number(Double(tick + 1)) }
                }
                runtime.update(document: document)
                if mask & (1 << tick) != 0 { runtime.press(control: button.id) }
                runtime.tick(dt: 1 / 60)
                print(sample(direct), sample(delayed))
            }
        }
    }

    static func printRestartTraces() {
        let button = PatchNode(kind: PatchKind.button)
        let restart = PatchNode(kind: "restartPrototype")
        var graph = Graph(nodes: [button, restart])
        graph.connect(from: .init(node: button.id, port: "pressed"), to: .init(node: restart.id, port: "restart"))
        for mask in 0..<64 {
            let runtime = Runtime(document: Document(graph: graph))
            for tick in 0..<8 {
                if mask & (1 << tick) != 0 { runtime.press(control: button.id) }
                runtime.tick(dt: 1 / 60)
                print(runtime.frameCount)
            }
        }
    }

    static func printEdgeTraces() {
        let home = Layer.newPage(name: "Home").id
        let detail = Layer.newPage(name: "Detail").id
        let frame = 1.0 / 60
        for enabled in [false, true] {
            printContentTouches(enabled: enabled)
            var settled = Navigation()
            settled.settle(pages: [home, detail])
            settled.samplePointer(down: false, x: 0, width: 256)
            settled.go(to: detail, style: .push, origamiTiming: true, edgeSwipe: enabled)
            while settled.step(dt: frame) {}
            for captured in [false, true] {
                func trace(_ xs: [Int]) {
                    var nav = settled
                    if captured { nav.touchBegan(1, onScreen: detail) }
                    for x in xs {
                        nav.samplePointer(down: true, x: Double(x) / 16 - 128, width: 256)
                        _ = nav.step(dt: frame)
                        let presence = nav.importedPresence(of: detail) * 4096
                        precondition(presence == presence.rounded())
                        print(nav.isDraggingBack(detail), Int(presence))
                    }
                    nav.touchEnded(1)
                    nav.samplePointer(down: false, x: Double(xs.last!) / 16 - 128, width: 256)
                    _ = nav.step(dt: frame)
                    let onLift = nav.presented(of: detail)
                    _ = nav.step(dt: frame)
                    print(onLift, nav.presented(of: detail))
                }
                for x in [0, 400, 479, 480, 481, 2048] {
                    for dx in [-16, 0, 3, 4, 320] {
                        let y = x + dx
                        trace([x, y])
                        for a in [-16, 0, 160, 1840, 2048, 2240, 4400] {
                            let z = y + a
                            trace([x, y, z])
                            for b in [-192, -16, 0, 1, 16, 160, 2048] {
                                trace([x, y, z, z + b])
                            }
                        }
                    }
                }
            }
        }
    }

    static func printVisibilityTraces() {
        let samples = [0, 1, 913, 999, 1000, 1100, 1000000].map { Double($0) / 1_000_000 }
        for shown in samples {
            for entering in [false, true] {
                for push in [nil] + samples.map(Optional.some) {
                    print(Navigation.iosScreenVisible(progress: shown, entering: entering, push: push ?? shown))
                }
            }
        }
    }

    static func printClockTraces() {
        let patch = PatchRegistry.standard.definition("origamiVideoClock")!
        let held = StandardPatches.OrigamiVideoClockState(currentTime: 2, video: "clip")
        for mode in [0.0, 1.0] {
            for seek in [false, true] {
                for target in 0..<6 {
                    for player in 0..<6 {
                        let inputs: [Value] = [.bool(true), .text("clip"), .bool(false), .number(1), .bool(false),
                                               .bool(seek), .number(Double(target)), .number(4), .number(mode), .number(Double(player))]
                        var context = EvalContext(inputs: inputs, outputs: Array(repeating: .number(0), count: 7),
                                                  state: held, dt: 1 / 60, time: 1, valueType: .number)
                        patch.evaluate(&context)
                        print(Int(context.outputs[0].numberValue))
                    }
                }
            }
        }
    }

    static func printScrubTraces() {
        let patch = PatchRegistry.standard.definition("origamiVideoScrub")!
        for duration in 0..<5 {
            for target in -2..<6 {
                var state: (any Sendable)?
                for player in -2..<4 {
                    let inputs: [Value] = [.bool(player.isMultiple(of: 2)), .number(Double(target)),
                                           .number(Double(player)), .number(Double(duration))]
                    var context = EvalContext(inputs: inputs, outputs: [.number(0), .number(0), .bool(false), .number(0)],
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

    static func printTargetTraces() {
        for count in 0...4 {
            let pages = (0..<count).map { Layer.newPage(name: "Page \($0)") }
            let screen = Layer(kind: .screen, children: pages)
            let ids = [screen.id] + pages.map(\.id)
            for target in [nil] + (0...(count + 1)).map({ Optional(UInt64($0)) }) {
                var graph = OrigamiGraph(data: Data(), assets: [:])
                graph.patchOrder = [10]
                graph.patches[10] = .init(builtin: 7500, prototype: "builtin.layer.interaction",
                                          name: "Interaction", inputs: [.init(id: 11, name: "Layer")], outputs: [])
                graph.targets[11] = target
                for (index, page) in pages.enumerated() { graph.layers[UInt64(index + 1)] = page }
                var node = PatchNode(kind: PatchKind.interaction)
                node.origamiInteraction = true
                graph.nodes[10] = node
                var cables: [Connection] = []
                graph.attachInputs(to: screen, cables: &cables)
                if let id = graph.nodes[10]!.layerID { print(ids.firstIndex(of: id)!) }
                else { print("unbound") }
            }
        }
    }

    static func printShimmerTraces() {
        let patch = StandardPatches.origamiPresentation.first { $0.kind == "shimmerProgress" }!
        for rate in [0, 1, 2, 4, 5] {
            for mask in 0..<256 {
                var state: (any Sendable)?
                for frame in 0..<8 {
                    let inputs: [Value] = [.bool(mask & (1 << frame) != 0), .number(Double(rate * 60)), .number(4), .number(0.5)]
                    var context = EvalContext(inputs: inputs, outputs: [.number(0), .bool(false), .color(.black), .number(0)],
                                              state: state, dt: 1 / 60, time: Double(frame) / 60, valueType: .number)
                    patch.evaluate(&context)
                    state = context.state
                    print(Int((context.outputs[0].numberValue * 4).rounded()), context.outputs[1].boolValue)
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

    static func printClearTraces() throws {
        enum Finish { case tap, cancel, liftAway }
        for q in [-1250000, 0, 750000, 1000000, 1500000, 1999000, 1999999,
                  2000000, 2750000, 3000000, 4250000] {
            var source = OrigamiGraph(data: Data(), assets: [:])
            source.patchOrder = [1]
            source.patches[1] = .init(builtin: 7000, prototype: "ios.TextField", name: "Text Field", inputs: [
                .init(id: 11, name: "Clear Button", defaultValue: .number(Double(q) / 1_000_000), tag: 28600),
                .init(id: 12, name: "End Editing", type: 5, subtype: 1),
            ], outputs: [.init(id: 13, name: "Text"), .init(id: 14, name: "Editing", type: 5),
                         .init(id: 15, name: "Enter Pressed", type: 5, subtype: 1)])
            try source.createNodes()
            var cables: [Connection] = []
            source.connectPresentation(cables: &cables)
            let text = source.routedOutputs[1]![13]!
            let editing = source.routedOutputs[1]![14]!
            let changed = PortRef(node: text.node, port: "changed")
            // Dismiss via Enter after typing to exercise Unless Editing with real text.
            cables.append(Connection(from: source.routedOutputs[1]![15]!, to: source.routedInputs[1]![12]!))
            var field = source.layers[1]!
            field.set(.anchor, .point(.zero))
            field.set(.position, .point(Point2(x: 20, y: 100)))
            field.set(.size, .size(Size2(width: 257, height: 120)))
            field.set(.text, .text(""))
            let document = PaperModel.Document(screen: Layer(kind: .screen, children: [field]),
                                               graph: Graph(nodes: source.generated, connections: cables))
            let reopened = try PaperModel.Document.decode(from: document.encoded())
            print(ResolvedLayer.clearButtonMode(reopened.screen.children[0].value(.clearButton)))
            let body = Point2(x: 140, y: 160)
            let clear = Point2(x: 260, y: 160)
            for focused in [false, true] {
                for filled in [false, true] {
                    for finish in [Finish.tap, .cancel, .liftAway] {
                        let runtime = Runtime(document: reopened)
                        func tick(_ event: InputEvent? = nil) {
                            if let event { runtime.send(event) }
                            runtime.tick(dt: 1 / 60)
                        }
                        func report() {
                            let shown = runtime.resolved.find(field.id)!
                            let value = runtime.outputValue(text)!
                            precondition(shown.value(.text) == value)
                            print(shown.showsClearButton, shown.isClearPressed, runtime.outputValue(editing)!.boolValue,
                                  runtime.outputValue(changed)!.pulseValue, "[\(value.textValue)]")
                        }
                        tick()
                        tick(.touchDown(body))
                        tick(.touchUp(body))
                        if filled { tick(.text("Draft")) }
                        if !focused { tick(.submit) }
                        tick()
                        report()
                        tick(.touchDown(clear)); report()
                        tick(); report()
                        tick(); report()
                        tick(finish == .liftAway ? .touchMoved(body) : nil); report()
                        switch finish {
                        case .tap: tick(.touchUp(clear))
                        case .cancel: tick(.touchCancelled(id: 0))
                        case .liftAway: tick(.touchUp(body))
                        }
                        report()
                        tick(); report()
                        tick(); report()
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
