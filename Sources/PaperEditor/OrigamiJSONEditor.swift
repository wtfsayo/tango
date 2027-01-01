import SwiftUI
import PaperModel
import PaperEngine

/// Keep a draft separate from the document: a partly typed object isn't a new
/// runtime value, and applying a large preset should take just one undo step.
struct OrigamiJSONEditor: View {
    let value: Value
    var curve = false
    let commit: (Value) -> Void
    @State private var draft = ""
    @State private var editing = false
    @State private var invalid = false
    @State private var cannotOpen = false

    static func text(_ value: Value) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: AssistantToolbox.plain(value),
                                              options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    var body: some View {
        Button("Edit JSON…") {
            do {
                draft = try Self.text(value)
                invalid = false
                editing = true
            } catch {
                cannotOpen = true
            }
        }
        .alert("Couldn’t open this value as JSON.", isPresented: $cannotOpen) {}
        .sheet(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Edit JSON").font(.headline)
                if curve {
                    Text("Tango interpolates evenly spaced samples from 0 to 1. Try [0, 0.8, 1] to lift midtones, [1, 0] to invert or [] for no change.")
                        .foregroundStyle(.secondary)
                }
                TextEditor(text: $draft)
                    .font(.system(.body, design: .monospaced))
                    .accessibilityLabel("JSON value")
                HStack {
                    if invalid {
                        Text(curve ? "Enter a JSON array of numbers, such as [0, 0.8, 1]." : "Check the JSON syntax before applying.")
                            .foregroundStyle(.red)
                    }
                    Spacer()
                    Button("Cancel") { editing = false }
                        .keyboardShortcut(.cancelAction)
                    Button("Apply") {
                        guard let parsed = Value.parseJSON(draft), !curve || LayerEffect.Diamond.curveValues(parsed) != nil else {
                            invalid = true
                            return
                        }
                        if parsed != value { commit(parsed) }
                        editing = false
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding()
            .frame(width: 520, height: 420)
        }
    }
}
