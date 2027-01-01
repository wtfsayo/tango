extension PatchGuide {
    static let origamiTextInputInfo: [String: PatchGuide] = [
        "textInputInfo": PatchGuide(
            "Reports text editing for the whole prototype, as Origami's Text Input Info does. It reads the field being edited a frame after the field’s own Editing changes. Keyboard Type is what that field asked for when it began editing, and is updated when its text changes. It is 0 again when editing ends.",
            tip: "Combine Editing with a Show input through Or to slide a fake keyboard in whenever a field is focused.",
            outputs: [
                "editing": "On while any text field has focus.",
                "keyboardType": "The focused field’s Keyboard Type, such as 4 for Number Pad or 7 for Email Address. 0 while nothing is edited and for fields without a Keyboard Type.",
            ],
            tags: ["keyboard", "focus", "editing", "first responder", "text field"]
        ),
    ]
}
