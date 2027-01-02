extension PatchGuide {
    static let origamiTextSize: [String: PatchGuide] = [
        "origamiTextSize": PatchGuide(
            "Sets the text as Origami does, without showing it, and reports the size it takes up. Lines wrap by word at Box Size's width and break at each line break. Width is the widest line, rounded up to a whole point. Height covers every line and is at least one line tall, even for empty text. A face whose own line height is taller than the one in use adds the difference. A Box Size width or height of 0 sets no limit; a nonzero one caps that side of Size. Only plain text is measured: alignment, truncation, letter case and text styles don't change the result. In a loop, each row is measured separately, and shorter loops repeat from their start.",
            tip: "Set Box Size to 280 by 0 and cable Size into a bubble's Size to fit a chat message, with a Loop Builder feeding one message per row.",
            inputs: [
                "box": "Where lines wrap and the largest Size can be, in points. 0 on either side means no limit.",
                "text": "The text to measure.",
                "font": "An Origami face name such as HelveticaNeue-Bold or System-Light. A face that isn't installed measures as the system face with the weight and italic its name ends with.",
                "fontSize": "In points. Sizes below 0.001 measure as 0.001, and sizes above 2,000 measure as 2,000.",
                "characterSpacing": "Extra space between characters, in points. Negative values tighten the text. -10000 is auto and keeps the face's own spacing.",
                "lineHeight": "Each line's height, in points. 0 is auto: 1.25 times the font size, or Origami's iOS table for the system face, Roboto and Segoe UI.",
                "paragraphSpacing": "Extra space after each line break, in points. 0 is auto, which adds none.",
            ],
            outputs: ["size": "The width and height of the laid-out text, never larger than a nonzero side of Box Size."],
            tags: ["measure text", "text bounds", "text width", "text height", "bounding box", "fit text", "wrap", "auto size", "boundingrect", "origami"]
        ),
        "origamiFontFace": PatchGuide(
            "Reads an Origami font the way an imported text reads its Font Name. A font is a face name such as HelveticaNeue-BoldItalic, or a variable font's object with its name under \"name\" and its axes beside it. Only the name is used; the axes are dropped. An object without a name, and a point or a color, give no name: the system's face. The name splits into a family Tango knows, a weight from the style after the hyphen (Light 300, Medium 500, Bold 700, Heavy 800 and the rest) and whether it ends in Italic or Oblique. A family that isn't on this device keeps the whole name and is drawn in the system face.",
            tip: "Cable Family, Weight and Italic into a text view's Font, Weight and Italic to switch its face by name.",
            inputs: [
                "font": "A face name, or an object such as {\"name\": \"HelveticaNeue-Bold\", \"wght\": 700}.",
            ],
            outputs: [
                "name": "The face name on its own, as a Text Size or Text Style takes it.",
                "family": "The family Tango sets: empty for the system's, or the whole name for a family it doesn't know.",
                "weight": "100 to 900, 400 when the name gives no weight.",
                "italic": "On when the face name ends in Italic or Oblique.",
            ],
            tags: ["font", "font name", "face", "variable font", "weight", "italic", "typeface", "origami"]
        ),
    ]
}
