extension PatchGuide {
    static let origamiTextOperations: [String: PatchGuide] = [
        "origamiTextSubstring": PatchGuide(
            "Counts visible characters from the start of the text. A letter with a combining accent counts as one. Negative positions and lengths count as zero.",
            tip: "Set Length to 3 to take the first three characters, or cable a counter to Position to move the window.",
            inputs: ["text": "The text to cut.", "position": "Where to start, counting from 0.", "length": "How many characters to keep. Set this above zero to see text."],
            outputs: ["text": "The selected characters, stopping at the end of the text."],
            tags: ["substring", "slice", "extract", "origami"]
        ),
        "origamiTextPrefix": PatchGuide(
            "The prefix must match the first part of the text, including case, spaces and accents. An empty prefix never matches.",
            tip: "Check for https:// before showing a link.",
            inputs: ["text": "The text to check.", "prefix": "The beginning to look for."],
            outputs: ["result": "On when the text starts with the prefix."],
            tags: ["prefix", "compare", "origami"]
        ),
        "origamiTextSuffix": PatchGuide(
            "The suffix must match the last part of the text, including case, spaces and accents. An empty suffix never matches.",
            tip: "Check for .png to pick an icon for a file name.",
            inputs: ["text": "The text to check.", "suffix": "The ending to look for."],
            outputs: ["result": "On when the text ends with the suffix."],
            tags: ["suffix", "compare", "origami"]
        ),
        "origamiTextTransform": PatchGuide(
            "Changes letter case one Unicode scalar at a time. Capitalize changes the first letter of each lowercase run, even after a capital or a digit.",
            tip: "For a label in capitals, connect its title to Text and leave Transform at 0.",
            inputs: ["text": "The text to change.", "transform": "0 for uppercase, 1 for lowercase, 2 to capitalize. Other values use uppercase."],
            outputs: ["text": "The text with its new letter case."],
            tags: ["uppercase", "lowercase", "capitalize", "origami"]
        ),
        "origamiTextReplace": PatchGuide(
            "Replaces matches from left to right. It treats punctuation literally and skips over the text it just inserted.",
            tip: "Leave Replace empty to remove a word from a label.",
            inputs: ["text": "The text to search.", "find": "The exact text to find. Leave empty to make no changes.", "replace": "What to put in each match’s place.", "caseSensitive": "Turn off to ignore letter case."],
            outputs: ["text": "The text after all replacements."],
            tags: ["find", "substitute", "remove", "origami"]
        ),
        "origamiTextSplitByToken": PatchGuide(
            "Makes a loop rather than an array. It keeps spaces and empty pieces, including a final empty piece after a trailing token. If the inputs loop, only the last row is split.",
            tip: "Connect Text to a label to repeat it once per piece. For an array with whitespace trimmed, use Split Text instead.",
            inputs: ["text": "The text to split.", "token": "The exact separator to remove. An empty token keeps the entire text in one row."],
            outputs: ["text": "One row per piece, in order, up to 1,000 rows."],
            tags: ["split text", "separator", "token", "origami"]
        ),
    ]
}
