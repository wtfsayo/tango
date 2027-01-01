extension PatchGuide {
    static let origamiStructure: [String: PatchGuide] = [
        "origamiJSONValue": PatchGuide(
            "Keeps a JSON value from Origami. A cable replaces the stored value while it’s connected.",
            tip: "In Liquid Glass, edit Light, Dark or Clear to change the Props sent to the Reflective Layer. The open-source layer doesn’t draw reflections.",
            inputs: ["value": "Edit the JSON in the Inspector or connect another JSON source."],
            outputs: ["value": "The same value, including nested objects and arrays."],
            tags: ["json", "value", "origami"]),
        "origamiDataFile": PatchGuide(
            "Reads the copy of a JSON file saved in the document. Edit the text or connect a new string to replace it. Invalid JSON and null give nothing.",
            tip: "Connect Contents to Value for Key to read a named field.",
            inputs: ["resource": "JSON text, not a file path or URL."],
            outputs: ["contents": "The parsed object, array or single value."],
            tags: ["json", "data file", "resource", "origami"]),
        "origamiReadJSON": PatchGuide(
            "Converts a JSON value to the selected type. For a color, X, Y, Z and W give red, green, blue and alpha.",
            tip: "Points and sizes use X and Y or the first two array items. For booleans, even empty arrays and objects count as On.",
            inputs: ["json": "The value to convert.", "colorSpace": "The space the color components use."],
            outputs: ["value": "The resulting number, boolean, text, color, point or size."],
            tags: ["json", "convert", "boolean", "color", "point", "size", "origami"]),
        "origamiValueForKey": PatchGuide(
            "Looks a key up exactly, letter for letter. A missing key, or an input that is not an object, gives nothing: empty JSON, 0, Off, the text null, a zero point or size, or a clear color, whichever type the patch is set to.",
            tip: "Cable Text to JSON into Object to read a field of pasted data into a Text layer.",
            inputs: ["object": "The JSON object to read.", "key": "The key to look up."],
            outputs: ["value": "The key’s value, read as the patch’s type."],
            tags: ["json", "object", "dictionary", "key", "field", "lookup", "structure key", "origami"]),
        "origamiValueAtIndex": PatchGuide(
            "Reads an array element, or an object’s key named by the index as a whole number. An index past either end gives nothing.",
            inputs: ["array": "The JSON array or object to read.", "index": "Which element, counting from 0. Fractions are cut off."],
            outputs: ["value": "The element, read as the patch’s type."],
            tags: ["json", "array", "index", "element", "object at index", "get value from array", "origami"]),
        "origamiJSONObject": PatchGuide(
            "Makes a new object holding one key. A point or size is stored as X and Y, a color as its solid gradient description.",
            inputs: ["key": "The key’s name. Empty makes an empty object.", "value": "What the key holds."],
            outputs: ["object": "The new object."],
            tags: ["json", "object", "dictionary", "make object", "origami"]),
        "origamiSetValueForKey": PatchGuide(
            "Leaves its input unchanged and outputs a copy with the key set. An input that is not an object is replaced by an empty one.",
            inputs: ["object": "The object to copy.", "key": "The key to set. Empty changes nothing.", "value": "What the key holds."],
            outputs: ["object": "The copy with the key set."],
            tags: ["json", "object", "dictionary", "set", "update", "origami"]),
        "origamiGetKeys": PatchGuide(
            "Sorts the keys by their bytes, so capitals come before lower case.",
            inputs: ["object": "The object whose keys to list."],
            outputs: ["keys": "An array of the keys as text, empty for anything but an object."],
            tags: ["json", "object", "keys", "dictionary", "origami"]),
        "origamiObjectJoin": PatchGuide(
            "Combines objects into one. Where two have the same key, the later input wins.",
            inputs: ["object": "The objects to merge, in order."],
            outputs: ["object": "Every key of every input."],
            tags: ["json", "object", "merge", "join", "assign", "spread", "origami"]),
        "origamiJSONToText": PatchGuide(
            "Formats data for display. Booleans appear as 1 or 0. Quotes inside text stay unescaped, so the result isn’t always valid JSON.",
            inputs: ["json": "The value to format."],
            outputs: ["text": "Indented text with object keys in byte order."],
            tags: ["json", "format", "encode", "origami"]),
        "origamiJSONToLottie": PatchGuide(
            "Makes one animation per JSON object. Connect Lottie Animation to the Video input of a Lottie view.",
            tip: "For pasted text, use Text to JSON first. Embed images in the animation instead of linking to files.",
            inputs: ["json": "A Lottie object with width (w), height (h), frame rate (fr), in point (ip) and out point (op)."],
            outputs: ["animation": "The animation, or nothing on error.",
                      "error": "On if the size or duration isn’t positive, the data is too large or it links to external resources."],
            tags: ["json", "lottie", "animation", "bodymovin", "origami"]),
        "origamiJSONToShape": PatchGuide(
            "Reads the steps in JSON’s path array in order: moveTo and lineTo need a point, curveTo needs point, curveFrom and curveTo, and closePath needs nothing. Keys and step names must match exactly. The first step that fails empties the shape.",
            tip: "Connect Shape to a view’s Shape to draw it. Write points from 0 to 1 and set Coordinate Space to the size you want, so the same JSON draws at any size.",
            inputs: ["json": "An object whose path key holds the steps. A point is an object with x and y, an array of two numbers, or one number for both.",
                     "coordinateSpace": "Multiplies every point’s x and y. A negative side mirrors the shape."],
            outputs: ["shape": "The path, empty if any step fails.",
                      "error": "Why it failed: missing path key, missing instructions array, the missing key, or an unknown step’s type. Empty when the shape built, and also when a step is not an object."],
            tags: ["json", "shape", "path", "bezier", "svg path", "draw", "move to", "line to", "curve to", "close path", "origami"]),
        "origamiValueAtPath": PatchGuide(
            "Use items.0.name for the first item, items.*.name for every item, or ..name to search all levels. Put double quotes around keys that contain dots or look like numbers.",
            inputs: ["object": "The data to search.", "path": "Keys and positions separated by dots. Leave empty to read the whole value."],
            outputs: ["value": "The result, read as the selected type."],
            tags: ["lookup", "wildcard", "recursive", "origami"]),
        "origamiJSONArray": PatchGuide(
            "Builds one array per loop row. Each input adds one item, even if the item is an array.",
            inputs: ["item": "Values to include, in order."],
            outputs: ["array": "The new array."],
            tags: ["json", "array builder", "origami"]),
        "origamiArrayAppend": PatchGuide(
            "Adds one item to the end of Array when Append turns on or when Array changes while Append is on.",
            tip: "Changing Item alone or turning Append off keeps the last result. Each update starts from Array, not the last result.",
            inputs: ["array": "Starting array. Other values count as an empty array.",
                     "item": "The value to add. A nested array counts as one item.",
                     "append": "Turn on to add Item. While off, a change to Array passes the new array through."],
            outputs: ["array": "The last array produced."],
            tags: ["json", "push", "add item", "origami"]),
        "origamiArraySort": PatchGuide(
            "Sorts the top level of a JSON array. Text order is case-sensitive, and false comes before true.",
            tip: "Use items of one type for predictable results. Objects and nested arrays have no sort order.",
            inputs: ["array": "An array of numbers, text or booleans.", "ascending": "On for smallest first, off for largest first."],
            outputs: ["array": "The sorted array, or an empty array for other inputs."],
            tags: ["json", "order", "descending", "origami"]),
        "origamiArrayJoin": PatchGuide(
            "Combines arrays without flattening nested items.",
            inputs: ["array": "Arrays to join. Other inputs are ignored."],
            outputs: ["array": "All elements in input order."],
            tags: ["json", "concatenate", "origami"]),
        "origamiArrayReverse": PatchGuide(
            "Reads an array from last to first.",
            inputs: ["array": "The array to reverse."],
            outputs: ["array": "The reversed array, or an empty array for other inputs."],
            tags: ["json", "order", "origami"]),
        "origamiSubarray": PatchGuide(
            "Copies consecutive items from an array. A start past the end selects the last item.",
            inputs: ["array": "The array to read.", "location": "First position, counting from 0.", "length": "Maximum number of items to copy."],
            outputs: ["subarray": "The selected items."],
            tags: ["json", "slice", "range", "origami"]),
        "origamiIndexOf": PatchGuide(
            "Reads each array element as the selected type before comparing it with Item.",
            inputs: ["array": "The array to search.", "item": "The value to find."],
            outputs: ["index": "First matching position, counting from 0, or −1 if missing.", "contains": "On if any item matches."],
            tags: ["json", "contains", "search", "origami"]),
        "origamiTextToJSON": PatchGuide(
            "Parses JSON text. Anything that does not parse, and JSON null, gives nothing.",
            inputs: ["text": "The JSON text."],
            outputs: ["json": "The parsed value."],
            tags: ["json", "parse", "text", "decode", "origami"]),
    ]
}
