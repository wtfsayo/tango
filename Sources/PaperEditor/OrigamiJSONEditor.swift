import SwiftUI
import PaperModel

/// Keep a draft separate from the document: a partly typed object isn't a new
/// runtime value, and applying a large preset should take just one undo step.
struct OrigamiJSONEditor: View {
    let value: Value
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
                TextEditor(text: $draft)
                    .font(.system(.body, design: .monospaced))
                    .accessibilityLabel("JSON value")
                HStack {
                    if invalid { Text("Check the JSON syntax before applying.").foregroundStyle(.red) }
                    Spacer()
                    Button("Cancel") { editing = false }
                        .keyboardShortcut(.cancelAction)
                    Button("Apply") {
                        guard let parsed = Value.parseJSON(draft) else { invalid = true; return }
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
