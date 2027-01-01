import Foundation
import PaperModel

/// Origami's one text input status for the whole prototype (`RendererTextInputStatus`), as
/// Text Input Info reads it (TextInputInfoPatch and TextInputLayerPatch in
/// text_layer_patches.cpp, Apache License 2.0, see LICENSE-Origami).
///
/// A field writes its Keyboard Type into the status when it begins editing, when Set Text
/// reaches it while it edits and when typing changes its text; Return changes nothing, so a
/// Keyboard Type changed while a field edits is reported once it takes text. Resigning
/// clears the status, so Keyboard Type is back to Default in the same update that turns
/// Editing off. A Tango field has no Keyboard Type and asks for Default.
package struct OrigamiTextInputStatus: Equatable, Sendable {
    package let field: ResolvedLayer.Hit
    /// `static_cast<KeyboardType>((Integer)value)`: any integer, not only the twelve named.
    package let keyboardType: Int

    package init(field: ResolvedLayer.Hit, keyboardType: Value?) {
        self.field = field
        self.keyboardType = keyboardType.map { OrigamiJSON.integer($0.numberValue) } ?? 0
    }

    /// Editing, then Keyboard Type: `!editingTextLayerPath.empty()` and `status.keyboard`.
    package static func outputs(_ status: OrigamiTextInputStatus?) -> [Value] {
        [.bool(status != nil), .number(Double(status?.keyboardType ?? 0))]
    }
}

extension StandardPatches {
    /// Builtin 7107, `builtin.layer.textInput.info`. The runtime feeds it.
    static let origamiTextInputInfo = PatchDefinition(
        kind: "textInputInfo", name: "Text Input Info", category: .device,
        summary: "Reports whether any text field is being edited and the keyboard type it asked for.",
        outputs: [PortSpec("editing", "Editing", .bool, .bool(false)),
                  PortSpec("keyboardType", "Keyboard Type", .number, .number(0))])
}
