import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Scripts brought over from Origami run as Origami's JavaScript runtime runs them
/// (`xplat/diamond/jscore/jscore_tests/jsi_runtime_tests.mm` holds the cases several of
/// these follow).
@Suite struct OrigamiScriptRuntimeTests {
    let frame = 1.0 / 60.0

    final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var said: [(message: String, isError: Bool)] = []

        var report: OrigamiScriptRuntime.Report {
            { [self] message, isError in lock.withLock { said.append((message, isError)) } }
        }

        var lines: [(message: String, isError: Bool)] { lock.withLock { said } }

        func heard(_ text: String, isError: Bool? = nil) -> Bool {
            lines.contains { $0.message.contains(text) && (isError == nil || $0.isError == isError) }
        }
    }

    func slot(_ id: String, _ name: String, _ type: PortType) -> OrigamiScript.Slot {
        OrigamiScript.Slot(id: id, name: name, type: type, defaultValue: Value.defaultValue(for: type))
    }

    func make(
        _ source: String, inputs: [OrigamiScript.Slot], outputs: [OrigamiScript.Slot], expression: Bool = false
    ) -> (OrigamiScriptRuntime, Heard) {
        let heard = Heard()
        let schema = OrigamiScript(inputs: inputs, outputs: outputs, expression: expression)
        return (OrigamiScriptRuntime(source: source, schema: schema, report: heard.report), heard)
    }

    /// What Origami's editor writes for `c = a + b` (`MathExpressionParser::script`).
    static let sum = "import {Patch, PatchInput, PatchOutput} from 'core'; import types from 'types'; import _expressionEval from 'expression-eval';"
        + "var patch = new Patch(); patch.loopAware = true;\n"
        + "patch.inputs = [\n\tnew PatchInput(\"a\", [0,0]),\n\tnew PatchInput(\"b\", [0,0])\n];\n"
        + "patch.outputs = [\n\tnew PatchOutput(\"c\", [0,0])\n];\n"
        + "patch.evaluate = function() {\n"
        + "\t_expressionEval(patch, function(inputValues, outputValues, loopIndex) {outputValues[0][loopIndex] = inputValues[0] / inputValues[1] + inputValues[0];});\n"
        + "\n};export default patch;"

    @Test func aMathExpressionRunsPerRowAndWrapsTheShorterLoop() {
        let (runtime, heard) = make(
            Self.sum,
            inputs: [slot("1000", "a", .number), slot("1001", "b", .number)],
            outputs: [slot("1002", "c", .number)],
            expression: true
        )
        var result = runtime.run(inputs: [[.number(10)], [.number(5)]], dt: frame, time: 0)
        #expect(result.outputs == [[.number(12)]])
        #expect(!result.wantsNextFrame)
        result = runtime.run(inputs: [[.number(2), .number(4), .number(6)], [.number(2)]], dt: frame, time: frame)
        #expect(result.outputs == [[.number(3), .number(6), .number(9)]])
        // Dividing by zero gives infinity, which Origami writes as 0.
        result = runtime.run(inputs: [[.number(1)], [.number(0)]], dt: frame, time: 2 * frame)
        #expect(result.outputs == [[.number(0)]])
        #expect(!heard.lines.contains { $0.isError })
    }

    @Test func integerInputAndOutputKeepRepresentableValuesAboveTheOldClamp() {
        let (runtime, _) = make("""
        var patch = new Patch();
        patch.inputs = [new PatchInput("Index", types.INTEGER, 0)];
        patch.outputs = [new PatchOutput("Result", types.INTEGER, 0)];
        patch.evaluate = function() { patch.outputs[0].value = patch.inputs[0].value; };
        return patch;
        """, inputs: [slot("1000", "Index", .number)], outputs: [slot("1001", "Result", .number)])
        let result = runtime.run(inputs: [[.number(9.21e18)]], dt: frame, time: 0)
        #expect(result.outputs == [[.number(9.21e18)]])
    }

    @Test func aScriptReadsAndWritesItsPortsByValue() {
        let (runtime, heard) = make("""
        var patch = new Patch();
        patch.inputs = [
          new PatchInput("Haystack", types.STRING, ""),
          new PatchInput("Needle", types.STRING, "")
        ];
        patch.outputs = [
          new PatchOutput("Found", types.BOOLEAN, true),
          new PatchOutput("Start Index", types.INTEGER, 0)
        ];
        patch.evaluate = function() {
          patch.outputs[0].value = patch.inputs[0].value.includes(patch.inputs[1].value);
          patch.outputs[1].value = patch.inputs[0].value.indexOf(patch.inputs[1].value);
        }
        return patch;
        """,
            inputs: [slot("1000", "Haystack", .text), slot("1001", "Needle", .text)],
            outputs: [slot("1002", "Found", .bool), slot("1003", "Start Index", .number)]
        )
        let result = runtime.run(inputs: [[.text("The quick brown fox jumps over the lazy dog")], [.text("fox")]], dt: frame, time: 0)
        #expect(result.outputs == [[.bool(true)], [.number(16)]])
        #expect(heard.lines.isEmpty)
    }

    @Test func needsEvaluateDecidesWhetherEvaluateRuns() {
        let (runtime, heard) = make("""
        var patch = new Patch();
        patch.inputs = [new PatchInput("Email", types.STRING, "")];
        patch.outputs = [new PatchOutput("Valid", types.BOOLEAN, false)];
        patch.evaluate = function() {
          patch.outputs[0].value = patch.inputs[0].value.indexOf("@") > 0;
          console.log('evaluate');
        }
        patch.needsEvaluate = function() { return patch.inputs[0].value != "janedoe"; }
        return patch;
        """,
            inputs: [slot("1000", "Email", .text)],
            outputs: [slot("1001", "Valid", .bool)]
        )
        var result = runtime.run(inputs: [[.text("janedoe")]], dt: frame, time: 0)
        #expect(heard.lines.isEmpty)
        #expect(result.outputs == [[.bool(false)]])
        // A needsEvaluate function is asked every frame.
        #expect(result.wantsNextFrame)
        result = runtime.run(inputs: [[.text("jane@example.com")]], dt: frame, time: frame)
        #expect(heard.lines.map(\.message) == ["evaluate"])
        #expect(result.outputs == [[.bool(true)]])
    }

    func counter(loopAware: Bool) -> String {
        """
        var patch = new Patch();
        patch.loopAware = \(loopAware);
        patch.inputs = [new PatchInput("Index", types.INTEGER, 0)];
        patch.outputs = [new PatchOutput("Looped", types.INTEGER, 0)];
        var counter = 0;
        patch.evaluate = function() { patch.outputs[0].value = ++counter; }
        return patch;
        """
    }

    @Test func aScriptRunsOncePerRowUnlessItIsLoopAware() {
        let rows: [[Value]] = [[.number(0), .number(1), .number(2)]]
        let (perRow, _) = make(counter(loopAware: false), inputs: [slot("1000", "Index", .number)], outputs: [slot("1001", "Looped", .number)])
        #expect(perRow.run(inputs: rows, dt: frame, time: 0).outputs == [[.number(1), .number(2), .number(3)]])
        let (whole, _) = make(counter(loopAware: true), inputs: [slot("1000", "Index", .number)], outputs: [slot("1001", "Looped", .number)])
        #expect(whole.run(inputs: rows, dt: frame, time: 0).outputs == [[.number(1)]])
    }

    @Test func timersFollowFrameTimeWithoutRunningEvaluateAgain() {
        let (runtime, _) = make("""
        var patch = new Patch();
        patch.inputs = [new PatchInput("Go", types.BOOLEAN, false)];
        patch.outputs = [new PatchOutput("Fired", types.NUMBER), new PatchOutput("Runs", types.NUMBER)];
        var runs = 0, fired = 0;
        patch.evaluate = function () {
          runs += 1;
          patch.outputs[1].value = runs;
          setTimeout(function () { fired += 1; patch.outputs[0].value = fired; }, 40);
        };
        return patch;
        """,
            inputs: [slot("1000", "Go", .bool)],
            outputs: [slot("1001", "Fired", .number), slot("1002", "Runs", .number)]
        )
        // A 40 ms timeout at 60 frames a second fires on the third frame.
        var result = runtime.run(inputs: [[.bool(true)]], dt: frame, time: 0)
        #expect(result.outputs == [[.number(0)], [.number(1)]])
        #expect(result.wantsNextFrame)
        result = runtime.run(inputs: [[.bool(true)]], dt: frame, time: frame)
        #expect(result.outputs == [[.number(0)], [.number(1)]])
        #expect(result.wantsNextFrame)
        result = runtime.run(inputs: [[.bool(true)]], dt: frame, time: 2 * frame)
        #expect(result.outputs == [[.number(1)], [.number(1)]])
        #expect(!result.wantsNextFrame)
    }

    @Test func awaitedWorkFinishesBeforeTheFramesOutputs() {
        let (runtime, _) = make("""
        var patch = new Patch();
        patch.outputs = [new PatchOutput("Step", types.NUMBER)];
        patch.evaluate = async function () {
          patch.outputs[0].value = 1;
          await null;
          patch.outputs[0].value = 2;
        };
        return patch;
        """,
            inputs: [],
            outputs: [slot("1000", "Step", .number)]
        )
        #expect(runtime.run(inputs: [], dt: frame, time: 0).outputs == [[.number(2)]])
    }

    @Test func aPulseFiresForOneFrame() {
        let (runtime, _) = make("""
        var patch = new Patch();
        patch.inputs = [new PatchInput("Tap", types.PULSE)];
        patch.outputs = [new PatchOutput("Done", types.PULSE)];
        patch.inputs[0].onrising = function () { patch.outputs[0].pulse(); };
        return patch;
        """,
            inputs: [slot("1000", "Tap", .pulse)],
            outputs: [slot("1001", "Done", .pulse)]
        )
        var result = runtime.run(inputs: [[.pulse(true)]], dt: frame, time: 0)
        #expect(result.outputs == [[.pulse(true)]])
        #expect(result.wantsNextFrame)
        result = runtime.run(inputs: [[.pulse(false)]], dt: frame, time: frame)
        #expect(result.outputs == [[.pulse(false)]])
        #expect(!result.wantsNextFrame)
        result = runtime.run(inputs: [[.pulse(true)]], dt: frame, time: 2 * frame)
        #expect(result.outputs == [[.pulse(true)]])
        // A pulse on the next frame too is another event, and fires again.
        result = runtime.run(inputs: [[.pulse(true)]], dt: frame, time: 3 * frame)
        #expect(result.outputs == [[.pulse(true)]])
    }

    @Test func aThrownValueWhoseMessageNeverEndsIsCutOff() {
        let (runtime, heard) = make("""
        var patch = new Patch();
        patch.evaluate = function () { throw { get message() { while (true) {} } }; };
        return patch;
        """,
            inputs: [],
            outputs: []
        )
        let started = Date()
        _ = runtime.run(inputs: [], dt: frame, time: 0)
        #expect(Date().timeIntervalSince(started) < 3)
        #expect(heard.heard(Script.tooLong, isError: true))
    }

    @Test func importsAndExportDefaultAreDroppedAsOrigamiDoes() {
        let prepared = OrigamiScriptRuntime.prepare("import a from 'b';\nimport c from 'd';\nvar p = 1;\nexport default p;")
        #expect(prepared.text == "var p = 1;\nreturn p;")
        #expect(prepared.line == 2)
        #expect(OrigamiScriptRuntime.prepare("var patch = new Patch();\nreturn patch;").text == "var patch = new Patch();\nreturn patch;")
        #expect(OrigamiScriptRuntime.syntaxError(Self.sum) == nil)
    }

    @Test func aSyntaxErrorIsFoundWithoutRunningAnything() throws {
        let broken = try #require(OrigamiScriptRuntime.syntaxError("var patch = new Patch();\nreturxn patch;"))
        #expect(broken.hasPrefix("Unable to parse expression:\nError at: 2:"))
        // Lines count from the original, before its imports were dropped.
        let afterImports = try #require(OrigamiScriptRuntime.syntaxError("import x from 'y';\nvar a = ;\nreturn a;"))
        #expect(afterImports.hasPrefix("Unable to parse expression:\nError at: 2:"))
        // A script that would never end is only read.
        let started = Date()
        #expect(OrigamiScriptRuntime.syntaxError("while (true) {}\nreturn new Patch();") == nil)
        #expect(Date().timeIntervalSince(started) < 1)
    }

    @Test func aScriptThatIsNotAPatchSaysWhy() {
        let output = [slot("1000", "Out", .number)]
        for (source, message) in [
            ("var patch = new Patch(); patch.loopAware = \"true\"; return patch;", "The patch's loopAware field was modified improperly."),
            ("return 5;", "The script must return a Patch Object"),
            ("return {};", "The file did not export a valid Patch object. (exported [object Object])"),
            ("var patch = new Patch(); patch.inputs = [new PatchInput('a', 'NUMBER')]; return patch;", "One of the patch's ports has an invalid type."),
        ] {
            let (runtime, heard) = make(source, inputs: [], outputs: output)
            let result = runtime.run(inputs: [], dt: frame, time: 0)
            #expect(result.outputs == [[.number(0)]])
            #expect(!result.wantsNextFrame)
            #expect(heard.heard(message, isError: true), "\(source)")
        }
        let (empty, heard) = make("", inputs: [], outputs: output)
        _ = empty.run(inputs: [], dt: frame, time: 0)
        _ = empty.run(inputs: [], dt: frame, time: frame)
        #expect(heard.lines.map(\.message) == ["Unknown error loading Javascript script."])
    }

    @Test func requestsAreRefusedAndSaySo() {
        let (runtime, heard) = make("""
        var patch = new Patch();
        patch.outputs = [new PatchOutput("Error", types.STRING)];
        patch.evaluate = function () {
          Http.request("GET", "https://example.com").catch(function (e) { patch.outputs[0].value = e.message; });
        };
        return patch;
        """,
            inputs: [],
            outputs: [slot("1000", "Error", .text)]
        )
        let result = runtime.run(inputs: [], dt: frame, time: 0)
        #expect(result.outputs[0][0].textValue.contains("not available"))
        #expect(heard.heard("Http.request is not available", isError: true))
    }

    @Test func aScriptThatNeverEndsIsStoppedForGood() {
        let (runtime, heard) = make("""
        var patch = new Patch();
        patch.alwaysNeedsToEvaluate = true;
        patch.outputs = [new PatchOutput("Out", types.NUMBER)];
        patch.evaluate = function () { while (true) {} };
        return patch;
        """,
            inputs: [],
            outputs: [slot("1000", "Out", .number)]
        )
        let started = Date()
        var result = runtime.run(inputs: [], dt: frame, time: 0)
        #expect(Date().timeIntervalSince(started) < 3)
        #expect(heard.heard(Script.tooLong, isError: true))
        #expect(!result.wantsNextFrame)
        let after = Date()
        result = runtime.run(inputs: [], dt: frame, time: frame)
        #expect(Date().timeIntervalSince(after) < 0.2)
        #expect(result.outputs == [[.number(0)]])
    }

    static let difference = """
    var patch = new Patch();
    patch.inputs = [new PatchInput("A", types.NUMBER), new PatchInput("B", types.NUMBER)];
    patch.outputs = [new PatchOutput("Difference", types.NUMBER)];
    patch.evaluate = function () { patch.outputs[0].value = patch.inputs[0].value - patch.inputs[1].value; };
    return patch;
    """

    @Test func portsBindByTagWhenTheSlotsAreTagsAndOtherwiseByPosition() {
        let rows: [[Value]] = [[.number(2)], [.number(10)]]
        let (byTag, _) = make(Self.difference, inputs: [slot("1001", "B", .number), slot("1000", "A", .number)], outputs: [slot("1002", "Difference", .number)])
        #expect(byTag.run(inputs: rows, dt: frame, time: 0).outputs == [[.number(8)]])
        let (byPosition, _) = make(Self.difference, inputs: [slot("b", "B", .number), slot("a", "A", .number)], outputs: [slot("d", "Difference", .number)])
        #expect(byPosition.run(inputs: rows, dt: frame, time: 0).outputs == [[.number(-8)]])
        let (short, heard) = make(Self.difference, inputs: [slot("1000", "A", .number)], outputs: [slot("1002", "Difference", .number)])
        _ = short.run(inputs: [[.number(3)]], dt: frame, time: 0)
        #expect(heard.heard("The script declares 2 inputs and 1 outputs, but the patch has 1 and 1.", isError: true))
        #expect(heard.heard("Attempt to read from a port that does not exist.", isError: false))
    }

    @Test func valuesConvertAsOrigamiConvertsThem() {
        let (runtime, heard) = make("""
        var patch = new Patch();
        patch.inputs = [new PatchInput("Where", types.POSITION), new PatchInput("Tint", types.COLOR)];
        patch.outputs = [
          new PatchOutput("Moved", types.POSITION), new PatchOutput("Shade", types.COLOR),
          new PatchOutput("Count", types.INTEGER), new PatchOutput("Bad", types.NUMBER), new PatchOutput("Kept", types.NUMBER)
        ];
        patch.evaluate = function () {
          var p = patch.inputs[0].value, c = patch.inputs[1].value;
          patch.outputs[0].value = { x: p.x + 1, y: p.y * 2 };
          patch.outputs[1].value = { r: c.x, g: c.y, b: 0.5, a: 1 };
          patch.outputs[2].value = 2.6;
          patch.outputs[3].value = NaN;
          patch.outputs[4].value = undefined;
        };
        return patch;
        """,
            inputs: [slot("1000", "Where", .point), slot("1001", "Tint", .color)],
            outputs: [
                slot("1002", "Moved", .point), slot("1003", "Shade", .color), slot("1004", "Count", .number),
                slot("1005", "Bad", .number), slot("1006", "Kept", .number),
            ]
        )
        let result = runtime.run(inputs: [[.point(Point2(x: 3, y: 4))], [.color(ColorValue(red: 1, green: 0, blue: 0))]], dt: frame, time: 0)
        #expect(result.outputs == [
            [.point(Point2(x: 4, y: 8))], [.color(ColorValue(red: 1, green: 0, blue: 0.5, alpha: 1))],
            [.number(2)], [.number(0)], [.number(0)],
        ])
        #expect(heard.heard(OrigamiScriptRuntime.unconvertible, isError: true))
    }

    @Test func aThrowSkipsTheRowsAfterIt() {
        let (runtime, heard) = make("""
        var patch = new Patch();
        patch.inputs = [new PatchInput("Index", types.INTEGER)];
        patch.outputs = [new PatchOutput("Out", types.NUMBER)];
        patch.evaluate = function () {
          var i = patch.inputs[0].value;
          if (i === 1) throw new Error("boom");
          patch.outputs[0].value = (i + 1) * 10;
        };
        return patch;
        """,
            inputs: [slot("1000", "Index", .number)],
            outputs: [slot("1001", "Out", .number)]
        )
        let result = runtime.run(inputs: [[.number(0), .number(1), .number(2)]], dt: frame, time: 0)
        #expect(result.outputs == [[.number(10), .number(0), .number(0)]])
        #expect(heard.heard("JavaScript Evaluation Error: boom:", isError: true))
    }

    @Test func theConsolePrintsAsOrigamisDoes() {
        let (runtime, heard) = make("""
        var patch = new Patch();
        patch.evaluate = function () { console.log(1 / 3, [1, "a"], { a: 1 }, 1234567, true, null); console.error("bad"); };
        return patch;
        """,
            inputs: [],
            outputs: []
        )
        _ = runtime.run(inputs: [], dt: frame, time: 0)
        #expect(heard.lines.map(\.message) == ["0.333333 [1, a] {a:1} 1.23457e+06 true null", "bad"])
        #expect(heard.lines.map(\.isError) == [false, true])
    }

    @Test func variantPortsTakeTheTypeTheyWereImportedAs() {
        let (runtime, _) = make("""
        var patch = new Patch();
        patch.inputs = [new PatchInput("In", types.VARIANT)];
        patch.outputs = [new PatchOutput("Out", types.VARIANT)];
        patch.variants = [types.NUMBER, types.STRING];
        patch.evaluate = function () { patch.outputs[0].value = patch.inputs[0].value + patch.inputs[0].value; };
        return patch;
        """,
            inputs: [slot("1000", "In", .text)],
            outputs: [slot("1001", "Out", .text)]
        )
        #expect(runtime.run(inputs: [[.text("ab")]], dt: frame, time: 0).outputs == [[.text("abab")]])
    }
}
