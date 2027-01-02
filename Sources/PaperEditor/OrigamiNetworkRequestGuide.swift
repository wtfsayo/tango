extension PatchGuide {
    static let origamiNetworkRequest: [String: PatchGuide] = [
        "origamiNetworkRequest": PatchGuide(
            "Origami’s Network Request, as imported. It sends nothing until Allow Requests is on: an imported one always starts with it off, so opening a document never reaches the network by itself. Then each Request pulse reads the other inputs once and sends one request, replacing any still on its way, whose late answer is ignored. Loading stays on until the answer comes. An answer outside 200–299 sets Error with “HTTP status code” and its number, but its body is still read into Result. URL Parameters are added to the address, and a POST, PUT or PATCH sends Body as JSON or as form fields. In a loop, each row sends its own request and keeps its own answer. Requests follow the Viewer’s rules: a shared prototype reaches only https, and pictures made by the agent send nothing.",
            tip: "Cable a button’s Tap into Request, set Result Type to JSON and read a field of Result with Value at Path into a Text view. Turn on Allow Requests first.",
            inputs: [
                "url": "An http or https address. Spaces around it are trimmed. Empty fails with “Must provide URL for request.”",
                "parameters": "A JSON object of names and values added to the address as a query, in name order and escaped. Empty values are left out, and nested objects are sent as their JSON text.",
                "body": "What a POST, PUT or PATCH sends. Other methods send no body.",
                "headers": "A JSON object of header names and values. Each value is sent as text, and one named Content-Type replaces the one Content Type sets.",
                "method": "GET, POST, PUT, HEAD, DELETE, PATCH or OPTIONS.",
                "contentType": "How Body is sent. Auto and application/json send it as JSON. multipart/form-data sends each field of a Body object as a form field.",
                "disableTimeout": "On lets the request wait up to 10 minutes.",
                "request": "Sends the request with the inputs as they are now, if Allow Requests is on.",
                "resultType": "JSON, UTF-8 text, a picture, sound, video, raw bytes as Base64 or a 3D model. Sound, Video and 3D Model accept self-contained files up to 4 MiB. For a model, use an ASCII OBJ with only vertices and triangular faces. An unreadable response sets Error.",
                "allowRequests": "Your consent to send. Off, Request sends nothing and Error says why. It’s off in every imported document until you turn it on.",
            ],
            outputs: [
                "loading": "On from the Request pulse until the answer arrives or the request fails.",
                "result": "The answer read as Result Type, or empty when there’s none.",
                "hasError": "On when the request failed, the server answered outside 200–299, or the answer couldn’t be read.",
                "error": "Why, as text. Empty when Error is off.",
                "headers": "The answer’s headers as a JSON object, with lowercase names.",
            ],
            tags: ["network", "http", "https", "fetch", "api", "rest", "request", "download", "get", "post", "json", "url", "origami"]
        ),
    ]
}
