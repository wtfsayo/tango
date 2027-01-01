import Testing
import PaperModel
@testable import PaperEngine

/// Text Input Info (Origami builtin 7107) over Tango's own text fields.
@Suite struct OrigamiTextInputStatusTests {
    let frame = 1.0 / 60

    /// `(Integer)status.keyboard` after `static_cast<KeyboardType>((Integer)value)`:
    /// `conversion::floatToInteger`, so any integer, truncated toward zero.
    @Test func keyboardTypeConvertsAsOrigamiIntegers() {
        let field = ResolvedLayer.Hit(layer: LayerID(), instance: 0)
        func type(_ value: Value?) -> Int { OrigamiTextInputStatus(field: field, keyboardType: value).keyboardType }
        #expect(type(nil) == 0)
        #expect(type(.number(4.6)) == 4)
        #expect(type(.number(4.999999)) == 5)
        #expect(type(.number(-1.5)) == -1)
        #expect(type(.number(12)) == 12)
        #expect(type(.number(.nan)) == 0)
        #expect(OrigamiTextInputStatus.outputs(nil) == [.bool(false), .number(0)])
        #expect(OrigamiTextInputStatus.outputs(.init(field: field, keyboardType: .number(8))) == [.bool(true), .number(8)])
    }

    /// Tango fields keep their own ports and focus rules; Text Input Info sees them as
    /// fields asking for the default keyboard, with or without a Text Input patch.
    @Test func tangoFieldsReportTheDefaultKeyboardAndBlurOnABackgroundTapAfterReopening() throws {
        func field(_ name: String, _ y: Double) -> Layer {
            Layer(name: name, kind: .textField, properties: [
                .anchor: .point(.zero), .position: .point(Point2(x: 20, y: y)), .size: .size(Size2(width: 200, height: 44)),
            ])
        }
        let name = field("Name", 100), email = field("Email", 200)
        let info = PatchNode(kind: "textInputInfo", position: .zero)
        let input = PatchNode(kind: "textInput", position: Point2(x: 0, y: 200), layerID: name.id)
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [name, email]
        let saved = Document(screen: screen, graph: Graph(nodes: [info, input]))
        let document = try Document.decode(from: saved.encoded())
        #expect(document.graph.node(info.id)?.kind == "textInputInfo")
        #expect(PatchRegistry.standard.ports(for: input).inputs.map(\.id) == ["focus", "dismiss", "clear"])

        let runtime = Runtime(document: document)
        func tick() { runtime.tick(dt: frame) }
        func tap(_ x: Double, _ y: Double) {
            runtime.send(.touchDown(Point2(x: x, y: y)))
            tick()
            runtime.send(.touchUp(Point2(x: x, y: y)))
            tick()
        }
        func status() -> [Value?] {
            ["editing", "keyboardType"].map { runtime.outputValue(PortRef(node: info.id, port: $0)) }
        }
        let idle: [Value?] = [.bool(false), .number(0)]
        let editing: [Value?] = [.bool(true), .number(0)]

        tick()
        #expect(status() == idle)
        tap(80, 120)
        #expect(runtime.isEditingText)
        #expect(runtime.outputValue(PortRef(node: input.id, port: "editing")) == .bool(true))
        // Text Input Info reads the status the frame before left.
        #expect(status() == idle)
        tick()
        #expect(status() == editing)

        // A field without a Text Input patch edits too; Editing never drops on the way.
        tap(80, 220)
        #expect(runtime.outputValue(PortRef(node: input.id, port: "editing")) == .bool(false))
        #expect(status() == editing)
        tick()
        #expect(status() == editing)

        tap(300, 500)
        #expect(!runtime.isEditingText)
        #expect(status() == editing)
        tick()
        #expect(status() == idle)

        tap(80, 120)
        tick()
        #expect(status() == editing)
        runtime.restart()
        tick()
        #expect(status() == idle)
    }
}
