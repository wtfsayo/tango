import Foundation
import Testing
import PaperModel
import PaperEngine
@testable import PaperEditor

/// Text Input Info (builtin 7107, `builtin.layer.textInput.info`) against imported iOS Text
/// Fields: TextInputInfoPatch and TextInputLayerPatch in text_layer_patches.cpp.
@MainActor
@Suite struct OrigamiTextInputInfoTests {
    private struct Form {
        let runtime: Runtime
        let editing: PortRef, keyboardType: PortRef
        /// The Email (Keyboard Type 7) and Amount (Keyboard Type 4) fields' Editing outputs.
        let emailEditing: PortRef, amountEditing: PortRef
        /// Amount's Keyboard Type input, on the Text Input patch the import adds.
        let amountType: PortRef
        let email: LayerID
    }

    /// Text Input Info, then two iOS Text Fields whose Enter Pressed is cabled to their own
    /// End Editing, as a form that resigns on Return does. Saved and reopened.
    private func form() throws -> Form {
        var graph = OrigamiGraph(data: Data(), assets: [:])
        graph.patchOrder = [1, 2, 3]
        // The ports the stock Fake Keyboards' copies store: BOOLEAN, and INTEGER Enum.
        graph.patches[1] = .init(builtin: 7107, prototype: "builtin.layer.textInput.info", name: "Text Input Info",
                                 inputs: [], outputs: [
                                    .init(id: 11, name: "Editing", type: 5, tag: 1001),
                                    .init(id: 12, name: "Keyboard Type", type: 6, subtype: 2, tag: 1002),
                                 ])
        for (id, name, type) in [(UInt64(2), "Email", 7.0), (3, "Amount", 4.0)] {
            let base = id * 10
            graph.patches[id] = .init(builtin: 7000, prototype: "ios.TextField", name: name, inputs: [
                .init(id: base + 1, name: "Keyboard Type", defaultValue: .number(type)),
                .init(id: base + 2, name: "End Editing", type: 5, subtype: 1),
            ], outputs: [
                .init(id: base + 3, name: "Editing", type: 5),
                .init(id: base + 4, name: "Enter Pressed", type: 5, subtype: 1),
            ])
        }
        try graph.createNodes()
        #expect(!graph.warnings.contains { $0.contains("7107") })
        var cables: [Connection] = []
        graph.connectPresentation(cables: &cables)
        let info = try #require(graph.nodes[1])
        #expect(info.kind == "textInputInfo")
        #expect(graph.ports[1]?[11] == "editing")
        #expect(graph.ports[1]?[12] == "keyboardType")
        for id in [UInt64(2), 3] {
            let base = id * 10
            cables.append(Connection(from: try #require(graph.routedOutputs[id]?[base + 4]),
                                     to: try #require(graph.routedInputs[id]?[base + 2])))
        }
        var screen = Layer(name: "Screen", kind: .screen)
        for id in [UInt64(2), 3] {
            var field = try #require(graph.layers[id])
            field.set(.anchor, .point(.zero))
            field.set(.position, .point(Point2(x: 20, y: Double(id - 1) * 100)))
            field.set(.size, .size(Size2(width: 200, height: 44)))
            screen.children.append(field)
        }
        let saved = PaperModel.Document(screen: screen, graph: Graph(nodes: [info] + graph.generated, connections: cables))
        let document = try PaperModel.Document.decode(from: saved.encoded())
        #expect(document.graph.node(info.id)?.kind == "textInputInfo")
        return Form(
            runtime: Runtime(document: document),
            editing: PortRef(node: info.id, port: "editing"), keyboardType: PortRef(node: info.id, port: "keyboardType"),
            emailEditing: try #require(graph.routedOutputs[2]?[23]), amountEditing: try #require(graph.routedOutputs[3]?[33]),
            amountType: try #require(graph.routedInputs[3]?[31]), email: try #require(graph.layers[2]?.id))
    }

    private let idle: [Value?] = [.bool(false), .number(0)]

    private func status(_ form: Form) -> [Value?] {
        [form.runtime.outputValue(form.editing), form.runtime.outputValue(form.keyboardType)]
    }

    private func tick(_ form: Form) { form.runtime.tick(dt: 1.0 / 60) }

    private func tap(_ form: Form, y: Double) {
        form.runtime.send(.touchDown(Point2(x: 80, y: y)))
        tick(form)
        form.runtime.send(.touchUp(Point2(x: 80, y: y)))
        tick(form)
    }

    /// Stores a new Keyboard Type on Amount while the prototype runs, as the Inspector does.
    private func setAmountType(_ form: Form, _ type: Double) throws {
        var document = form.runtime.document
        let index = try #require(document.graph.nodes.firstIndex { $0.id == form.amountType.node })
        document.graph.nodes[index].inputs[form.amountType.port] = .number(type)
        form.runtime.update(document: document)
    }

    @Test func focusMovesBetweenFieldsAndReturnResignsAFrameLater() throws {
        let form = try form()
        tick(form)
        #expect(status(form) == idle)

        tap(form, y: 120)
        #expect(form.runtime.outputValue(form.emailEditing) == .bool(true))
        // Origami's event manager hands the status over on the next frame.
        #expect(status(form) == idle)
        tick(form)
        #expect(status(form) == [.bool(true), .number(7)])

        // Another field takes focus with no frame of Editing off.
        tap(form, y: 220)
        #expect(form.runtime.outputValue(form.emailEditing) == .bool(false))
        #expect(form.runtime.outputValue(form.amountEditing) == .bool(true))
        #expect(status(form) == [.bool(true), .number(7)])
        tick(form)
        #expect(status(form) == [.bool(true), .number(4)])

        // Return pulses Enter Pressed; its End Editing resigns on the next frame, and
        // Keyboard Type is Default again in the same update that turns Editing off.
        form.runtime.send(.submit)
        tick(form)
        #expect(form.runtime.outputValue(form.amountEditing) == .bool(true))
        #expect(status(form) == [.bool(true), .number(4)])
        tick(form)
        #expect(form.runtime.outputValue(form.amountEditing) == .bool(false))
        #expect(!form.runtime.isEditingText)
        #expect(status(form) == [.bool(true), .number(4)])
        tick(form)
        #expect(status(form) == idle)

        // Editing again reads the field's Keyboard Type anew.
        tap(form, y: 120)
        tick(form)
        #expect(status(form) == [.bool(true), .number(7)])
        form.runtime.restart()
        tick(form)
        #expect(status(form) == idle)
    }

    /// The status keeps the Keyboard Type a field began editing with. Typing writes the
    /// field's current one; Return does not.
    @Test func keyboardTypeChangesReachTheStatusWhenTheFieldTakesText() throws {
        let form = try form()
        tick(form)
        tap(form, y: 220)
        tick(form)
        #expect(status(form) == [.bool(true), .number(4)])

        try setAmountType(form, 8)
        tick(form)
        tick(form)
        #expect(form.runtime.outputValue(form.amountEditing) == .bool(true))
        #expect(status(form) == [.bool(true), .number(4)])

        form.runtime.send(.text("1"))
        tick(form)
        #expect(status(form) == [.bool(true), .number(4)])
        tick(form)
        #expect(status(form) == [.bool(true), .number(8)])

        try setAmountType(form, 2)
        form.runtime.send(.submit)
        tick(form)
        tick(form)
        #expect(!form.runtime.isEditingText)
        #expect(status(form) == [.bool(true), .number(8)])
        tick(form)
        #expect(status(form) == idle)

        // Beginning again takes the type stored now.
        tap(form, y: 220)
        tick(form)
        #expect(status(form) == [.bool(true), .number(2)])
    }

    /// A field that goes away while it is edited resigns, as a removed layer does in Origami.
    @Test func removingTheEditedFieldClearsTheStatus() throws {
        let form = try form()
        tick(form)
        tap(form, y: 120)
        tick(form)
        #expect(status(form) == [.bool(true), .number(7)])

        var document = form.runtime.document
        document.screen.children.removeAll { $0.id == form.email }
        form.runtime.update(document: document)
        tick(form)
        #expect(!form.runtime.isEditingText)
        #expect(status(form) == [.bool(true), .number(7)])
        tick(form)
        #expect(status(form) == idle)
    }
}

/// The stock Fake Keyboards from Origami's system libraries, imported as they ship. Point
/// TANGO_ORIGAMI_SYSTEM_PATCHES at Origami's Apps/Diamond/Patches directory.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"] != nil))
struct OrigamiFakeKeyboardTests {
    private func load(_ path: String) throws -> (document: PaperModel.Document, info: PatchNode, sent: Set<String>) {
        let folder = try #require(ProcessInfo.processInfo.environment["TANGO_ORIGAMI_SYSTEM_PATCHES"])
        let url = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(path)
        let result = try OrigamiImport.load(Data(contentsOf: url), sourceProfile: .sRGB)
        #expect(!result.warnings.contains { $0.contains("builtin 7107") }, "\(result.warnings)")
        let document = try PaperModel.Document.decode(from: result.package.document.encoded())
        let info = try #require(document.graph.nodes.first { $0.kind == "textInputInfo" })
        // Editing goes to the Or with Show (Editing on Android).
        let sent = Set(document.graph.connections.filter { $0.from.node == info.id }.map(\.from.port))
        #expect(sent.contains("editing"))
        return (document, info, sent)
    }

    /// Adds a Tango text field at the top of the screen, clear of the keyboard.
    private func withField(_ document: PaperModel.Document) -> PaperModel.Document {
        var document = document
        document.screen.children.append(Layer(name: "Field", kind: .textField, properties: [
            .anchor: .point(.zero), .position: .point(Point2(x: 20, y: 100)), .size: .size(Size2(width: 200, height: 44)),
        ]))
        return document
    }

    @Test func iOSFakeKeyboardReadsTextInputInfo() throws {
        let (document, info, _) = try load("iOS.origami-system/patches/ios.FakeKeyboard.diamond/graph")
        let runtime = Runtime(document: withField(document))
        let editing = PortRef(node: info.id, port: "editing")
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.outputValue(editing) == .bool(false))
        runtime.send(.touchDown(Point2(x: 80, y: 120)))
        runtime.tick(dt: 1.0 / 60)
        runtime.send(.touchUp(Point2(x: 80, y: 120)))
        runtime.tick(dt: 1.0 / 60)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.outputValue(editing) == .bool(true))
        #expect(runtime.outputValue(PortRef(node: info.id, port: "keyboardType")) == .number(0))
    }

    /// Editing or Text Input Info's Editing runs a 0.4 s Classic Animation to 1 and back.
    @Test func androidFakeKeyboardSlidesWhileAFieldIsEdited() throws {
        let (document, info, sent) = try load("Android.origami-system/patches/material.FakeKeyboard.diamond/graph")
        // Keyboard Type goes to the Option that picks the letters or the number pad.
        #expect(sent == ["editing", "keyboardType"])
        let graph = document.graph
        let or = try #require(graph.connections.first { $0.from == PortRef(node: info.id, port: "editing") }?.to.node)
        #expect(graph.node(or)?.kind == "or")
        let animation = try #require(graph.connections.first { $0.from.node == or }?.to.node)
        let node = try #require(graph.node(animation))
        let output = try #require(PatchRegistry.standard.ports(for: node).outputs.first)
        let runtime = Runtime(document: withField(document))
        func progress() -> Double { runtime.outputValue(PortRef(node: animation, port: output.id))?.numberValue ?? .nan }
        func run(_ seconds: Double) { for _ in 0..<Int(seconds * 60) { runtime.tick(dt: 1.0 / 60) } }
        func tap(_ point: Point2) {
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1.0 / 60)
            runtime.send(.touchUp(point))
            runtime.tick(dt: 1.0 / 60)
        }
        runtime.tick(dt: 1.0 / 60)
        #expect(progress() == 0)
        tap(Point2(x: 80, y: 120))
        #expect(runtime.isEditingText)
        run(0.6)
        #expect(abs(progress() - 1) < 1e-9)
        // A background tap blurs a Tango field; the keyboard slides away.
        tap(Point2(x: 300, y: 20))
        #expect(!runtime.isEditingText)
        run(0.6)
        #expect(abs(progress()) < 1e-9)
    }
}
