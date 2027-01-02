import SwiftUI
import PaperModel
import PaperEngine

/// Keep a draft separate from the document: a partly typed object isn't a new
/// runtime value, and applying a large preset should take just one undo step.
struct OrigamiJSONEditor: View {
    enum Gradient {
        case stop, input, view

        init?(kind: String, input: String) {
            if kind == PatchKind.view, LayerProperty(rawValue: input)?.isGradient == true {
                self = .view
            } else if kind == LayerGradient.builderKind {
                self = .stop
            } else if LayerGradient.acceptsGradientInput(kind: kind) {
                self = .input
            } else {
                return nil
            }
        }
    }

    let value: Value
    var curve = false
    var gradient: Gradient?
    let commit: (Value) -> Void
    @State private var draft = ""
    @State private var editing = false
    @State private var cannotOpen = false

    static func text(_ value: Value) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: AssistantToolbox.plain(value),
                                              options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    // Project only when editing, not every time the Inspector draws a row.
    var editableValue: Value {
        switch gradient {
        case .input: LayerGradient.editableInput(value)
        case .view: LayerGradient(value)?.editableValue ?? value
        case .stop, nil: value
        }
    }

    func apply(_ text: String) -> Bool {
        let result = gradient == nil ? Value.parseJSON(text) : Value.parsePreciseJSON(text)
        guard let parsed = result, !curve || LayerEffect.Diamond.curveValues(parsed) != nil else { return false }
        let next: Value
        switch gradient {
        case .input, .view:
            guard parsed != editableValue else { return true }
            // An empty object restores the solid fill or stroke.
            if gradient == .view, parsed != .object([:]) {
                guard case let .object(fields) = parsed, case .array? = fields["stops"] else { return false }
            }
            next = LayerGradient.storedInput(parsed, preserving: value)
        case .stop, nil:
            next = parsed
        }
        if next != value { commit(next) }
        return true
    }

    var body: some View {
        Button("Edit JSON…") {
            do {
                draft = try Self.text(editableValue)
                editing = true
            } catch {
                cannotOpen = true
            }
        }
        .alert("Couldn’t open this value as JSON.", isPresented: $cannotOpen) {}
        .sheet(isPresented: $editing) {
            Sheet(editor: self, draft: draft) { editing = false }
        }
    }

    struct Sheet: View {
        let editor: OrigamiJSONEditor
        let close: () -> Void
        @State private var draft: String
        @State private var invalid = false
        @FocusState private var focused: Bool

        init(editor: OrigamiJSONEditor, draft: String, close: @escaping () -> Void) {
            self.editor = editor
            _draft = State(initialValue: draft)
            self.close = close
        }

        var body: some View {
            let gradient = editor.gradient
            let curve = editor.curve
            VStack(alignment: .leading, spacing: 12) {
                Text("Edit JSON").font(.headline)
                if curve {
                    Text("Tango interpolates evenly spaced samples from 0 to 1. Try [0, 0.8, 1] to lift midtones, [1, 0] to invert or [] for no change.")
                        .foregroundStyle(.secondary)
                }
                if let gradient {
                    if gradient == .stop {
                        Text(##"Use a hex color and a progress value, like {"color":"#FF8800","progress":0.5}."##)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(gradient == .view ? "Enter {} to use the solid color." : "For a solid color, enter a hex string or [red, green, blue, alpha].")
                            .foregroundStyle(.secondary)
                        Text(##"For a gradient, try {"stops":[{"position":0,"color":"#FF8800"},{"position":1,"color":"#FFFFFF"}]}."##)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                TextEditor(text: $draft)
                    .font(.system(.body, design: .monospaced))
                    .accessibilityLabel("JSON value")
                    .focused($focused)
                    .onAppear { focused = true }
                HStack {
                    if invalid {
                        Text(curve ? "Enter a JSON array of numbers, such as [0, 0.8, 1]." :
                                gradient == .view ? "Enter a JSON object with a stops array or {}." : "Check the JSON syntax before applying.")
                            .foregroundStyle(.red)
                    }
                    Spacer()
                    Button("Cancel", action: close)
                        .keyboardShortcut(.cancelAction)
                    Button("Apply") {
                        guard editor.apply(draft) else {
                            invalid = true
                            return
                        }
                        close()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding()
            .frame(width: 520, height: 420)
        }
    }
}
