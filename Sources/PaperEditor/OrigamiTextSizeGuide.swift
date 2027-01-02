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
            "Reads a face name or the name in a variable font. Only the name determines the family, weight and italic style. For example, HelveticaNeue-Bold gives Helvetica Neue and weight 700, regardless of the font’s axes. A missing name selects the system font. If a family isn’t installed, Tango keeps its name and draws the system font.",
            tip: "Cable Family, Weight and Italic into a text view's Font, Weight and Italic to switch its face by name.",
            inputs: [
                "font": "A face name, or an object such as {\"name\": \"HelveticaNeue-Bold\", \"wght\": 700}.",
            ],
            outputs: [
                "name": "The face name for Text Size. Cable the original font to Text Style to keep its axes.",
                "family": "The family Tango sets: empty for the system's, or the whole name for a family it doesn't know.",
                "weight": "100 to 900, 400 when the name gives no weight.",
                "italic": "On when the face name ends in Italic or Oblique.",
            ],
            tags: ["font", "font name", "face", "variable font", "weight", "italic", "typeface", "origami"]
        ),
    ]
}
