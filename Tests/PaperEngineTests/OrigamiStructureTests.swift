import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Origami's structure patches, including StructurePathPatch and the JSON formatters.
@Suite struct OrigamiStructureTests {
    /// Runs one patch after a save and reopen, and returns its first output.
    private func run(_ kind: String, type: PortType? = nil, inputCount: Int? = nil, _ inputs: [String: Value]) throws -> Value {
        let node = PatchNode(kind: kind, inputs: inputs, valueType: type, inputCount: inputCount)
        let document = try Document.decode(from: Document(graph: Graph(nodes: [node])).encoded())
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1 / 60)
        let output = try #require(PatchRegistry.standard.ports(for: node).outputs.first)
        return try #require(runtime.outputValue(PortRef(node: node.id, port: output.id)))
    }

    private let person: Value = .object([
        "name": .text("Ada"), "age": .number(36), "ok": .bool(true),
        "quote": .text("say \"hi\""), "list": .array([.number(1), .number(2.5), .bool(false)]),
        "nested": .object(["b": .number(1), "B": .text("x"), "a": .object([:])]),
        "percent": .text("50%"), "word": .text("abc"), "nothing": OrigamiJSON.undefined,
        "position": .object(["x": .number(3), "Y": .text("4"), "y": .number(9)]),
    ])

    @Test func jsonReaderUsesUnstructuredTruthAndAxisRules() throws {
        for value in [Value.array([]), .object([:]), .text("false"), .text("0"), .number(-1)] {
            #expect(try run("origamiReadJSON", type: .bool, ["json": value]) == .bool(true))
        }
        for value in [OrigamiJSON.undefined, .number(0), .bool(false)] {
            #expect(try run("origamiReadJSON", type: .bool, ["json": value]) == .bool(false))
        }
        let cases: [(Value, Double, Double)] = [
            (.object(["x": .number(1), "X": .text("50%"), "y": .bool(true)]), 0.5, 1),
            (.array([.text("-7")]), -7, 0),
            (.array([.object([:]), .number(4), .number(9)]), 0, 4),
            (.text("25%"), 0.25, 0.25), (.bool(true), 1, 1), (.number(-2), -2, -2),
        ]
        for (json, x, y) in cases {
            #expect(try run("origamiReadJSON", type: .point, ["json": json]) == .point(.init(x: x, y: y)))
            #expect(try run("origamiReadJSON", type: .size, ["json": json]) == .size(.init(width: x, height: y)))
        }
    }

    @Test func valueForKeyReadsAsTheVariantType() throws {
        #expect(try run("origamiValueForKey", ["object": person, "key": .text("nested")])
            == .object(["b": .number(1), "B": .text("x"), "a": .object([:])]))
        #expect(try run("origamiValueForKey", type: .text, ["object": person, "key": .text("age")]) == .text("36"))
        // Nested text escapes only its quotes; keys go in byte order, capitals first.
        #expect(try run("origamiValueForKey", type: .text, ["object": person, "key": .text("nested")]) == .text(#"{"B":"x","a":{},"b":1}"#))
        #expect(try run("origamiValueForKey", type: .text, ["object": person, "key": .text("list")]) == .text("[1,2.5,false]"))
        #expect(try run("origamiValueForKey", type: .text, ["object": person, "key": .text("quote")]) == .text("say \"hi\""))
        #expect(try run("origamiValueForKey", type: .number, ["object": person, "key": .text("percent")]) == .number(0.5))
        // Text that is not a number reads as 1, as Origami's stringToFloat does.
        #expect(try run("origamiValueForKey", type: .number, ["object": person, "key": .text("word")]) == .number(1))
        #expect(try run("origamiValueForKey", type: .number, ["object": person, "key": .text("ok")]) == .number(1))
        #expect(try run("origamiValueForKey", type: .bool, ["object": person, "key": .text("nested")]) == .bool(true))
        #expect(try run("origamiValueForKey", type: .bool, ["object": person, "key": .text("nothing")]) == .bool(false))
        #expect(try run("origamiValueForKey", type: .point, ["object": person, "key": .text("list")]) == .point(Point2(x: 1, y: 2.5)))
        // Axis keys match without case, the capital first.
        #expect(try run("origamiValueForKey", type: .point, ["object": person, "key": .text("position")]) == .point(Point2(x: 3, y: 4)))
        #expect(try run("origamiValueForKey", type: .size, ["object": person, "key": .text("nested")]) == .size(.zero))
    }

    @Test func missingKeysNonObjectsAndLookalikeKeysGiveNothing() throws {
        for (type, nothing) in [(PortType.json, OrigamiJSON.undefined), (.number, .number(0)), (.bool, .bool(false)),
                                (.text, .text("null")), (.point, .point(.zero)), (.color, .color(.clear))] {
            #expect(try run("origamiValueForKey", type: type, ["object": person, "key": .text("missing")]) == nothing)
            #expect(try run("origamiValueForKey", type: type, ["object": .array([person]), "key": .text("name")]) == nothing)
            #expect(try run("origamiValueForKey", type: type, ["object": person, "key": .text("")]) == nothing)
        }
        // std::map compares bytes: é written as e and a combining accent is another key.
        let accented: Value = .object(["caf\u{E9}": .number(1)])
        #expect(try run("origamiValueForKey", type: .number, ["object": accented, "key": .text("caf\u{E9}")]) == .number(1))
        #expect(try run("origamiValueForKey", type: .number, ["object": accented, "key": .text("cafe\u{301}")]) == .number(0))
    }

    @Test func valueAtIndexReadsArraysAndNumberedKeys() throws {
        let array: Value = .array([.text("a"), .object(["k": .number(2)]), .number(3)])
        #expect(try run("origamiValueAtIndex", type: .text, ["array": array, "index": .number(0)]) == .text("a"))
        #expect(try run("origamiValueAtIndex", ["array": array, "index": .number(1)]) == .object(["k": .number(2)]))
        // Within 0.00001 of a whole number rounds to it; otherwise the fraction is cut off.
        #expect(try run("origamiValueAtIndex", type: .number, ["array": array, "index": .number(1.999999)]) == .number(3))
        #expect(try run("origamiValueAtIndex", type: .text, ["array": array, "index": .number(1.5)]) == .text(#"{"k":2}"#))
        #expect(try run("origamiValueAtIndex", type: .text, ["array": array, "index": .number(-1)]) == .text("null"))
        #expect(try run("origamiValueAtIndex", ["array": array, "index": .number(3)]) == OrigamiJSON.undefined)
        #expect(try run("origamiValueAtIndex", type: .text, ["array": .object(["1": .text("one")]), "index": .number(1)]) == .text("one"))
        #expect(try run("origamiValueAtIndex", type: .number, ["array": .text("[1]"), "index": .number(0)]) == .number(0))
    }

    @Test func jsonObjectStoresWhatOrigamiStores() throws {
        #expect(try run("origamiJSONObject", type: .number, ["key": .text(""), "value": .number(4)]) == .object([:]))
        #expect(try run("origamiJSONObject", ["key": .text("k")]) == .object(["k": OrigamiJSON.undefined]))
        #expect(try run("origamiJSONObject", type: .point, ["key": .text("p"), "value": .point(Point2(x: 1, y: -2))])
            == .object(["p": .object(["X": .number(1), "Y": .number(-2)])]))
        let color = ColorValue(red: 1, green: 0.5, blue: 0, alpha: 0.25)
        let stored = try run("origamiJSONObject", type: .color, ["key": .text("c"), "value": .color(color)])
        #expect(stored == .object(["c": .object([
            "type": .text("none"), "ratio": .number(1),
            "startPoint": .object(["x": .number(0), "y": .number(0)]), "endPoint": .object(["x": .number(1), "y": .number(1)]),
            "stops": .array([.object(["color": .text("FF8000"), "progress": .number(0)])]),
            "X": .number(1), "Y": .number(0.5), "Z": .number(0), "W": .number(0.25),
        ])]))
        // Read back as a color, the gradient's first stop wins and its hex has no alpha.
        #expect(try run("origamiValueForKey", type: .color, ["object": stored, "key": .text("c")])
            == .color(ColorValue(red: 1, green: 128.0 / 255, blue: 0)))
        // Without map stops, X, Y, Z and W are the channels.
        #expect(try run("origamiValueForKey", type: .color, ["object": .object(["c": .object(["x": .number(0.5), "W": .number(1)])]), "key": .text("c")])
            == .color(ColorValue(red: 0.5, green: 0, blue: 0, alpha: 1)))
        #expect(try run("origamiValueForKey", type: .color, ["object": .object(["c": .object(["stops": .array([.object([:])])])]), "key": .text("c")])
            == .color(.black))
    }

    @Test func setValueForKeyCopiesAndReplaces() throws {
        let base: Value = .object(["a": .number(1), "b": .number(2)])
        #expect(try run("origamiSetValueForKey", type: .number, ["object": base, "key": .text("b"), "value": .number(5)])
            == .object(["a": .number(1), "b": .number(5)]))
        #expect(try run("origamiSetValueForKey", type: .text, ["object": base, "key": .text("c"), "value": .text("x")])
            == .object(["a": .number(1), "b": .number(2), "c": .text("x")]))
        #expect(try run("origamiSetValueForKey", type: .number, ["object": base, "key": .text(""), "value": .number(5)]) == base)
        // An array is not an object: the copy starts empty.
        #expect(try run("origamiSetValueForKey", type: .bool, ["object": .array([.number(1)]), "key": .text("k"), "value": .bool(true)])
            == .object(["k": .bool(true)]))
        #expect(try run("origamiSetValueForKey", type: .size, ["object": .object([:]), "key": .text("s"), "value": .size(Size2(width: 3, height: 4))])
            == .object(["s": .object(["X": .number(3), "Y": .number(4)])]))
    }

    @Test func getKeysSortsByBytes() throws {
        let object: Value = .object(["b": .number(0), "_": .number(0), "B": .number(0), "\u{E9}": .number(0), "a": .number(0)])
        #expect(try run("origamiGetKeys", ["object": object]) == .array(["B", "_", "a", "b", "\u{E9}"].map(Value.text)))
        #expect(try run("origamiGetKeys", ["object": .array([object])]) == .array([]))
        #expect(try run("origamiGetKeys", ["object": OrigamiJSON.undefined]) == .array([]))
    }

    @Test func objectJoinMergesInOrder() throws {
        let joined = try run("origamiObjectJoin", inputCount: 3, [
            "object0": .object(["a": .number(1), "b": .number(1)]),
            "object1": .array([.number(9)]),
            "object2": .object(["b": .number(3), "c": .object(["d": .bool(true)])]),
        ])
        #expect(joined == .object(["a": .number(1), "b": .number(3), "c": .object(["d": .bool(true)])]))
        #expect(try run("origamiObjectJoin", [:]) == .object([:]))
    }

    @Test func prettyTextUsesOrigamiStreamFormattingRatherThanCompactJSON() throws {
        let value: Value = .object([
            "b": .array([.bool(true), .bool(false), .number(1.23456789), .text("a\t\"b\"\n"), OrigamiJSON.undefined]),
            "A": .object([:]),
        ])
        let expected = """
        {
          "A": {
          },
          "b": [
            1,
            0,
            1.23457,
            "a\\t"b"\\n",
            null
          ]
        }
        """
        #expect(try run("origamiJSONToText", ["json": value]) == .text(expected))
        #expect(try run("origamiJSONToText", ["json": .array([])]) == .text("[\n]"))
        #expect(try run("origamiJSONToText", [:]) == .text("null"))
    }

    @Test func pathsQuoteSpecialKeysAndCollectMatchesInSourceOrder() throws {
        let nested: Value = .object(["name": .text("inner")])
        let data: Value = .object([
            "a.b": .object(["0": .text("zero"), "*": .number(7)]),
            "rows": .object(["z": .object(["name": .text("last")]), "A": .object(["name": nested])]),
            "lists": .array([.array([.number(1), .number(2)]), .bool(false), .array([]), .array([.number(3)])]),
        ])
        func lookup(_ path: String, as type: PortType = .json) throws -> Value {
            try run("origamiValueAtPath", type: type, ["object": data, "path": .text(path)])
        }
        #expect(try lookup("") == data)
        #expect(try lookup(#""a.b"."0""#) == .text("zero"))
        #expect(try lookup(#""a.b"."*""#) == .number(7))
        #expect(try lookup(#""a.b".0"#, as: .text) == .text("null"))
        #expect(try lookup("rows.*.name") == .array([nested, .text("last")]))
        #expect(try lookup("..name") == .array([.text("inner"), nested, .text("last")]))
        #expect(try lookup("lists.*.0") == .array([.number(1), .number(3)]))
        #expect(try lookup("lists.0.99999999999999999999999", as: .number) == .number(0))
        #expect(try lookup("rows.*.absent") == .array([]))
        #expect(try lookup("rows.*.0") == OrigamiJSON.undefined)
    }

    @Test func arrayOperationsKeepNestedItemsAndClampBothEnds() throws {
        let items: Value = .array([.number(2), .number(3)])
        let built = try run("origamiJSONArray", inputCount: 2, ["item0": .number(1), "item1": items])
        #expect(built == .array([.number(1), items]))
        let joined = try run("origamiArrayJoin", inputCount: 3, ["array0": built, "array1": person, "array2": items])
        #expect(try run("origamiArrayReverse", ["array": joined]) == .array([.number(3), .number(2), items, .number(1)]))
        #expect(try run("origamiSubarray", ["array": joined, "location": .number(99), "length": .number(7)]) == .array([.number(3)]))
        #expect(try run("origamiSubarray", ["array": joined, "location": .number(-1), "length": .number(2)]) == built)
        #expect(try run("origamiSubarray", ["array": joined, "length": .number(-1)]) == .array([]))
        #expect(try run("origamiSubarray", ["array": person]) == .array([]))
    }

    @Test func appendRebuildsOnlyOnArrayChangeOrRisingEdge() throws {
        let nested: Value = .array([person, .bool(false)])
        let add = PatchNode(kind: "origamiArrayAppend", inputs: ["array": .text("[1]"), "item": nested])
        var document = try Document.decode(from: Document(graph: Graph(nodes: [add])).encoded())
        let runtime = Runtime(document: document)
        func frame(_ changes: [String: Value]) -> Value? {
            document.graph.update(add.id) { $0.inputs.merge(changes) { _, new in new } }
            runtime.update(document: document)
            runtime.tick(dt: 1 / 60)
            return runtime.outputValue(.init(node: add.id, port: "array"))
        }
        #expect(frame([:]) == .array([]))
        #expect(frame(["append": .bool(true)]) == .array([nested]))
        #expect(frame(["item": person]) == .array([nested]))
        #expect(frame(["append": .bool(false)]) == .array([nested]))
        #expect(frame(["append": .bool(true)]) == .array([person]))
        #expect(frame(["array": .array([nested])]) == .array([nested, person]))
        #expect(frame(["array": .array([.number(3)]), "append": .bool(false)]) == .array([.number(3)]))
        #expect(try run("origamiArrayAppend", ["append": .bool(true)]) == .array([OrigamiJSON.undefined]))
        #expect(try run("origamiArrayAppend", ["append": .bool(true), "item": .point(.init(x: 2, y: 4))])
            == .array([.object(["X": .number(2), "Y": .number(4)])]))
    }

    @Test func consecutivePulsesAppendTheCurrentItemButDelayedLevelsDoNotRetrigger() {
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
        var document = Document(graph: graph)
        let runtime = Runtime(document: document)
        for item in 1...3 {
            for node in [direct, delayed] {
                document.graph.update(node.id) { $0.inputs["item"] = .number(Double(item)) }
            }
            runtime.update(document: document)
            runtime.press(control: button.id)
            runtime.tick(dt: 1 / 60)
            #expect(runtime.outputValue(.init(node: direct.id, port: "array")) == .array([.number(Double(item))]))
            #expect(runtime.outputValue(.init(node: delayed.id, port: "array")) == .array(item == 1 ? [] : [.number(2)]))
        }
    }

    @Test func sortUsesNumericBooleanAndByteOrderWithoutFlattening() throws {
        let numbers = [10, -2.5, 3, 10, 0].map(Value.number)
        #expect(try run("origamiArraySort", ["array": .array(numbers)]) == .array([-2.5, 0, 3, 10, 10].map(Value.number)))
        #expect(try run("origamiArraySort", ["array": .array([.bool(false), .bool(true)]), "ascending": .bool(false)])
            == .array([.bool(true), .bool(false)]))
        let words = ["9", "Z", "10", "é", "e\u{301}", "a", "f"]
        #expect(try run("origamiArraySort", ["array": .array(words.map(Value.text))])
            == .array(["10", "9", "Z", "a", "e\u{301}", "f", "é"].map(Value.text)))
        let nested: Value = .array([.array(numbers), person])
        #expect(try run("origamiArraySort", ["array": nested, "ascending": .bool(false)]) == nested)
        #expect(try run("origamiArraySort", ["array": .text("[3,1]")]) == .array([]))
    }

    @Test func appendTracksDirtyPortsAcrossRowsAndSortRepeatsShortLoops() {
        let flags = PatchNode(kind: "loopBuilder", inputs: ["value0": .bool(true), "value1": .bool(false)],
                              valueType: .bool, inputCount: 2)
        let items = PatchNode(kind: "loopBuilder", inputs: ["value0": .number(4), "value1": .number(1), "value2": .number(7)],
                              valueType: .number, inputCount: 3)
        let add = PatchNode(kind: "origamiArrayAppend", inputs: ["array": .array([.number(2)])])
        let sort = PatchNode(kind: "origamiArraySort")
        var graph = Graph(nodes: [flags, items, add, sort])
        graph.connect(from: .init(node: flags.id, port: "loop"), to: .init(node: add.id, port: "append"))
        graph.connect(from: .init(node: flags.id, port: "loop"), to: .init(node: sort.id, port: "ascending"))
        graph.connect(from: .init(node: items.id, port: "loop"), to: .init(node: add.id, port: "item"))
        graph.connect(from: .init(node: add.id, port: "array"), to: .init(node: sort.id, port: "array"))
        var document = Document(graph: graph)
        let runtime = Runtime(document: document)
        func frame() -> [Value] {
            runtime.update(document: document)
            runtime.tick(dt: 1 / 60)
            return runtime.outputValues(.init(node: sort.id, port: "array"))
        }
        let initial: [Value] = [.array([.number(2), .number(4)]), .array([.number(2)]), .array([.number(2), .number(7)])]
        #expect(frame() == initial)
        document.graph.update(items.id) { $0.inputs["value0"] = .number(9) }
        #expect(frame() == initial)
        document.graph.update(flags.id) { $0.inputs["value1"] = .bool(true) }
        #expect(frame() == [.array([.number(2), .number(9)]), .array([.number(1), .number(2)]), .array([.number(2), .number(7)])])
    }

    @Test func pathsAndArraysLiftOverRowsWithoutFlatteningThem() throws {
        let paths = PatchNode(kind: "loopBuilder", inputs: ["value0": .text("list.1"), "value1": .text("percent")],
                              valueType: .text, inputCount: 2)
        let read = PatchNode(kind: "origamiValueAtPath", inputs: ["object": person], valueType: .number)
        let array = PatchNode(kind: "origamiJSONArray", inputs: ["item1": .number(8)], valueType: .number, inputCount: 2)
        var graph = Graph(nodes: [paths, read, array])
        graph.connect(from: .init(node: paths.id, port: "loop"), to: .init(node: read.id, port: "path"))
        graph.connect(from: .init(node: read.id, port: "value"), to: .init(node: array.id, port: "item0"))
        let runtime = Runtime(document: try Document.decode(from: Document(graph: graph).encoded()))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(.init(node: array.id, port: "array"))
            == [.array([.number(2.5), .number(8)]), .array([.number(0.5), .number(8)])])
    }

    @Test func textToJSONParsesOrGivesNothing() throws {
        #expect(try run("origamiTextToJSON", ["text": .text(#" {"a": [1, null, "x"], "b": {"c": true}} "#)])
            == .object(["a": .array([.number(1), OrigamiJSON.undefined, .text("x")]), "b": .object(["c": .bool(true)])]))
        #expect(try run("origamiTextToJSON", ["text": .text("42")]) == .number(42))
        #expect(try run("origamiTextToJSON", ["text": .text(#""hi""#)]) == .text("hi"))
        for malformed in ["", "{", "[1] 2", "null", "nope"] {
            #expect(try run("origamiTextToJSON", ["text": .text(malformed)]) == OrigamiJSON.undefined, "\(malformed)")
        }
    }

    /// Each key of a loop is looked up in the same object, and a joined loop of objects is
    /// read row by row.
    @Test func loopsEvaluateRowByRow() throws {
        let keys = PatchNode(kind: "loopBuilder", inputs: ["value0": .text("name"), "value1": .text("missing"), "value2": .text("age")],
                             valueType: .text, inputCount: 3)
        let read = PatchNode(kind: "origamiValueForKey", inputs: ["object": person], valueType: .text)
        let wrap = PatchNode(kind: "origamiJSONObject", inputs: ["key": .text("row")], valueType: .text)
        let keysOf = PatchNode(kind: "origamiGetKeys")
        var graph = Graph(nodes: [keys, read, wrap, keysOf])
        graph.connect(from: .init(node: keys.id, port: "loop"), to: .init(node: read.id, port: "key"))
        graph.connect(from: .init(node: read.id, port: "value"), to: .init(node: wrap.id, port: "value"))
        graph.connect(from: .init(node: wrap.id, port: "object"), to: .init(node: keysOf.id, port: "object"))
        let runtime = Runtime(document: try Document.decode(from: Document(graph: graph).encoded()))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValues(.init(node: read.id, port: "value")) == [.text("Ada"), .text("null"), .text("36")])
        #expect(runtime.outputValues(.init(node: wrap.id, port: "object"))
            == [.object(["row": .text("Ada")]), .object(["row": .text("null")]), .object(["row": .text("36")])])
        #expect(runtime.outputValues(.init(node: keysOf.id, port: "keys")) == Array(repeating: .array([.text("row")]), count: 3))
    }

    @Test func conversionsMatchOrigami() {
        #expect(OrigamiJSON.format(1234.56789) == "1234.5679")
        #expect(OrigamiJSON.format(0.123456) == "0.12346")
        #expect(OrigamiJSON.format(-0.000001) == "0")
        #expect(OrigamiJSON.format(2) == "2")
        #expect(OrigamiJSON.parseFloat(" 12.5") == 12.5)
        #expect(OrigamiJSON.parseFloat("12.5px") == 1)
        #expect(OrigamiJSON.parseFloat("") == 0)
        #expect(OrigamiJSON.parseFloat("1e999") == .greatestFiniteMagnitude)
        #expect(OrigamiJSON.integer(-1.5) == -1)
        #expect(OrigamiJSON.integer(2.9999999) == 3)
        #expect(OrigamiJSON.integer(.nan) == 0)
        // Diamond’s divide, round and multiply move these doubles by one ULP.
        #expect(OrigamiJSON.integer(9.1e18) == 9_100_000_000_000_001_024)
        #expect(OrigamiJSON.integer(Double(Int.min)) == -9_223_372_036_854_774_784)
        #expect(OrigamiJSON.integer(.greatestFiniteMagnitude) == Int.max)
        #expect(OrigamiJSON.integer(-.greatestFiniteMagnitude) == Int.min)
        let gradient: Value = .object(["stops": .array([.object(["color": .text("FF000080")])])])
        #expect(OrigamiJSON.read(gradient, as: .color) == .color(ColorValue(red: 1, green: 0, blue: 0, alpha: 128.0 / 255)))
    }
}
