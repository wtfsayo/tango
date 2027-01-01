extension PatchGuide {
    private static let colorSpaceNote = "sRGB, or Display P3 for a prototype imported from Origami with its display's colors: the components are read and written in that space."

    static let origamiColor: [String: PatchGuide] = [
        "origamiAccentColor": PatchGuide("Uses the stored accent color, as in open-source Origami.",
            inputs: ["image": "The original picture binding. Changing the picture doesn’t change the color.",
                     "value": "Edit this color or connect a color patch."],
            outputs: ["value": "The stored color, independent of the picture."], tags: ["material", "accent", "origami"]),
        "origamiVectorToColor": PatchGuide("Reads four numbers as a color. Values outside 0–1 stay intact.",
            inputs: ["vector": "Red, green, blue and alpha, in order.", "colorSpace": colorSpaceNote],
            outputs: ["color": "The color."], tags: ["rgba", "vector", "origami"]),
        "origamiColorToVector": PatchGuide("Packs the color’s four channels into one array per loop row.",
            inputs: ["color": "The color to read.", "colorSpace": colorSpaceNote],
            outputs: ["vector": "Red, green, blue and alpha, in order."], tags: ["rgba", "vector", "origami"]),
        "origamiRGBColor": PatchGuide(
            "Builds a solid color from four fractions, each clamped to 0–1, as Origami’s RGB Color does. A loop on any input makes one color per item; an empty loop reads 0.",
            tip: "Divide 0–255 design values by 255 before cabling them in.",
            inputs: ["red": "Red, from 0 to 1.", "green": "Green, from 0 to 1.", "blue": "Blue, from 0 to 1.",
                     "alpha": "Opacity, from 0 (clear) to 1.", "colorSpace": colorSpaceNote],
            outputs: ["color": "The color."],
            tags: ["rgb", "rgba", "color", "colour", "channels", "origami"]),
        "origamiHSLColor": PatchGuide(
            "Builds a color from hue, saturation and lightness fractions, as Origami’s HSL Color does. Hue wraps once past either end; a saturation of exactly 0 gives the lightness as gray, unclamped. Alpha is passed through as it is.",
            tip: "Animate Hue from 0 to 1 to cycle through the rainbow.",
            inputs: ["hue": "Hue as a fraction of the color wheel: 0 red, 1/3 green, 2/3 blue.", "saturation": "0 gray to 1 vivid.",
                     "lightness": "0 black, 0.5 the pure hue, 1 white.", "alpha": "Opacity, from 0 (clear) to 1.", "colorSpace": colorSpaceNote],
            outputs: ["color": "The color."],
            tags: ["hsl", "hsla", "hue", "saturation", "lightness", "color", "colour", "origami"]),
        "origamiHexColor": PatchGuide(
            "Reads a color from hex text, as Origami’s Hex Color does: an optional # then 3, 6 or 8 digits, the last pair being alpha. Anything else, including spaces, gives opaque black.",
            inputs: ["hex": "Text such as #3B5998, 3b5998, #FFF or #FFFFFF80.", "colorSpace": colorSpaceNote],
            outputs: ["color": "The color."],
            tags: ["hex", "hexadecimal", "color", "colour", "css", "origami"]),
        "origamiColorToRGB": PatchGuide(
            "Splits a color into red, green, blue and alpha fractions, as Origami’s Color to RGB does. A loop of colors gives a loop of each.",
            inputs: ["color": "The color to split.", "colorSpace": colorSpaceNote],
            outputs: ["red": "Red, usually 0 to 1.", "green": "Green, usually 0 to 1.", "blue": "Blue, usually 0 to 1.", "alpha": "Opacity."],
            tags: ["rgb", "rgba", "split", "channels", "components", "color", "colour", "origami"]),
        "origamiColorToHSL": PatchGuide(
            "Splits a color into hue, saturation, lightness and alpha fractions, as Origami’s Color to HSL does. A gray has hue and saturation 0.",
            tip: "Cable Lightness through a math patch and back into HSL Color to make a lighter or darker shade.",
            inputs: ["color": "The color to split.", "colorSpace": colorSpaceNote],
            outputs: ["hue": "Hue as a fraction of the color wheel.", "saturation": "0 gray to 1 vivid.",
                      "lightness": "0 black to 1 white.", "alpha": "Opacity."],
            tags: ["hsl", "hsla", "hue", "saturation", "lightness", "split", "color", "colour", "origami"]),
        "origamiColorToHex": PatchGuide(
            "Writes a color as #RRGGBB text in capitals, as Origami’s Color to Hex does. Each channel is clamped to 0–1 and rounded; alpha is left out.",
            inputs: ["color": "The color to write.", "colorSpace": colorSpaceNote],
            outputs: ["hex": "Text such as #3B5998."],
            tags: ["hex", "hexadecimal", "css", "text", "color", "colour", "origami"]),
    ]
}
