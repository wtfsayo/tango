extension PatchGuide {
    static let origamiMapView: [String: PatchGuide] = [
        "origamiMapView": PatchGuide(
            "Keeps the region an imported Origami Map View shows. Map Center and Map Span move the map only when they change, so a person can pan with one or two fingers, pinch or double-tap to zoom, and the map stays where they left it. Its outputs report the region in view. The map picture is drawn once the region settles; while it moves, the last picture moves with it.",
            tip: "Region Changed into a Switch's Turn On shows a “Search this area” button; Visible Map Center and Visible Map Span are the area to search. In a loop, zooming about a finger measures from the first copy of the view.",
            inputs: [
                "enable": "Off removes the map: every output is off or (0, 0), and it starts again from Map Center and Map Span.",
                "center": "Latitude in X and longitude in Y. Applied when it changes, held to −90…90 and −180…180.",
                "span": "Degrees of latitude in X and longitude in Y the map shows. Applied when it changes, grown to the view’s shape.",
                "style": "0 Standard, 1 Hybrid, 2 Satellite. Changing it keeps the region.",
                "showPOI": "Shows businesses and landmarks on Standard and Hybrid maps.",
                "appearance": "0 follows the app or the device, 1 Light, 2 Dark.",
                "width": "The view’s width in points.", "height": "The view’s height in points.",
                "panning": "On while the view’s Pan is dragging.", "panPosition": "Where the Pan’s fingers are, in screen points.",
                "panVelocity": "The Pan’s speed, for coasting on release.",
                "pinching": "On while the view’s Pinch is under way.", "pinchScale": "The Pinch’s scale.",
                "pinchCenter": "The point between the fingers, in screen points.",
                "doubleTap": "A double tap: the map centers on the tap and zooms in 2×.", "tapPosition": "Where it landed, in screen points.",
                "origin": "Screen (0, 0) in the view’s points.", "unitX": "Screen (1, 0) in the view’s points.",
                "unitY": "Screen (0, 1) in the view’s points.",
                "loaded": "The size of the picture being drawn, zero until it arrives.",
                "identity": "Names the map’s pictures.",
            ],
            outputs: [
                "loading": "On while the next picture of the map is being drawn.",
                "regionChanged": "Pulses each frame the region moves by a pan, a pinch, a double tap, coasting or a resize; never for Map Center or Map Span.",
                "visibleCenter": "The latitude and longitude in the middle of the view.",
                "visibleSpan": "The degrees of latitude and longitude in view.",
                "locatingUser": "Always off: the map never locates the device.",
                "userLocationAvailable": "Always off.", "userLocation": "Always (0, 0).",
                "visible": "Enable, for the view.",
                "image": "The last picture drawn.", "imageX": "Where it sits in the view, from the left.",
                "imageY": "From the top.", "imageWidth": "Its width in the view.", "imageHeight": "Its height in the view.",
                "next": "The picture being drawn, shown over the last once it arrives.",
                "nextX": "Where it sits in the view, from the left.", "nextY": "From the top.",
                "nextWidth": "Its width in the view.", "nextHeight": "Its height in the view.",
            ],
            tags: ["map", "maps", "mapkit", "location", "latitude", "longitude", "region", "pan", "zoom", "satellite"]
        ),
    ]
}
