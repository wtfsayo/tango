import Foundation
import PaperEngine
import PaperModel
import SwiftUI

nonisolated extension OrigamiGraph {
    /// A Clone Layer's Layer port (LayerPorts::CloneSourceLayer), or one from before tags
    /// by its name.
    static func isCloneSource(_ port: SourcePort) -> Bool {
        port.tag == OrigamiClone.sourceTag || (port.tag == 0 && port.name == "Layer")
    }

    /// Origami's Clone Layer stores the layer it mirrors as a reference to it (an ID or a
    /// path, of which the import keeps the last layer). Tango names it by the view's ID as
    /// text in `cloneLayer`; None stays empty, and a layer that is not in the document is
    /// named by no ID, so the clone shows nothing, as in Origami.
    mutating func initializeCloneSources() {
        for id in patchOrder {
            guard let source = patches[id], source.builtin == OrigamiClone.builtin, var layer = layers[id],
                  let port = source.inputs.first(where: Self.isCloneSource),
                  let target = targets[port.id], target != 0 else { continue }
            if let found = layers[target] {
                layer.set(.cloneLayer, .text(found.id.uuidString))
            } else {
                layer.set(.cloneLayer, .text("missing"))
                warnings.append("Clone Layer “\(layer.name)” names missing view \(target). It shows nothing.")
            }
            layers[id] = layer
        }
    }
}

/// Chooses the view a Clone Layer mirrors: None, or any view of what is being edited, the
/// clone itself included (which shows nothing), as Origami's Layer dropdown offers them.
struct CloneSourcePicker: View {
    let store: DocumentStore
    let layer: Layer

    var body: some View {
        let stored = layer.value(.cloneLayer).textValue
        // An ID written in lowercase still names its view.
        let current = UUID(uuidString: stored.trimmingCharacters(in: .whitespacesAndNewlines))?.uuidString ?? stored
        let choices = store.document.screen.flattened
        Picker("Layer", selection: Binding(get: { current }, set: {
            store.setProperty(.cloneLayer, of: layer.id, to: .text($0))
        })) {
            Text("None").tag("")
            if !current.isEmpty && !choices.contains(where: { $0.id.uuidString == current }) {
                Text("Missing view").tag(current)
            }
            ForEach(choices) { choice in
                Text(choice.id == layer.id
                     ? "\(choice.name) (this clone)"
                     : "\(choice.name) · \(AssistantToolbox.short(choice.id))").tag(choice.id.uuidString)
            }
        }
        .labelsHidden()
        .help("The view this clone shows a live copy of, in its own frame. None, the clone itself or a chain of clones that comes back to it shows nothing.")
    }
}
