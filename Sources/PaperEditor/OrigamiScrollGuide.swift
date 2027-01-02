extension PatchGuide {
    static let origamiScroll: [String: PatchGuide] = [
        "origamiScrollSettings": PatchGuide("Configures an imported scroll: paging, content size, direction locking, deceleration and programmatic jumps.", inputs: [
            "contentSize": "Override the measured content size.", "directionLocking": "Constrain motion to the active axis.",
            "pageSize": "Width and height of a page.", "pagePadding": "Gap between pages on each axis.",
            "jumpStyleX": "How to reach the horizontal destination.", "jumpX": "Trigger the horizontal jump.", "jumpPositionX": "Horizontal destination.",
            "jumpStyleY": "How to reach the vertical destination.", "jumpY": "Trigger the vertical jump.", "jumpPositionY": "Vertical destination.",
            "deceleration": "How quickly a released scroll slows down.",
            "contentPadding": "Padding around the scrolled content on the axes that page, used when calculating page bounds.",
            "contentAnchor": "The scrolled layer’s anchor on each scrolling axis, used to convert the position the scroll reports.",
        ], outputs: ["settings": "Connect to Scroll’s Settings input."], tags: ["scroll", "paging", "jump", "padding", "anchor"]),
        "origamiDragSettings": PatchGuide("Bundles clipping bounds and momentum for a drag.", inputs: [
            "clip": "Keep the position inside the bounds.", "min": "Smallest X and Y.", "max": "Largest X and Y.",
            "momentum": "Coast on release.", "friction": "How quickly the drag slows down.",
        ], outputs: ["settings": "Connect to Drag Position."], tags: ["drag", "bounds", "momentum"]),
        "origamiDragPosition": PatchGuide("Accumulates movement across touches. Touch → Drag starts at the view’s position and moves it unless layout, a cable or a published input controls placement.", inputs: [
            "enabled": "Drive this and the Interaction’s Enabled from the same signal to release the touch when off.",
            "start": "Position before the first drag.", "reset": "Return to Start.",
            "settings": "Clipping and momentum from Drag Settings.", "down": "Whether a finger is touching.",
            "translation": "Distance since the finger landed.", "velocity": "Release speed in points per second from the Interaction; Velocity is measured from Translation.",
        ], outputs: [
            "position": "Current accumulated position, to whole pixels.", "enabled": "Whether the drag is enabled.",
            "translation": "Distance dragged since the touch began, zero until it passes 4 points and on release.",
            "velocity": "Drag speed in points per second with the vertical sign flipped, zero until the touch passes 4 points and on release.",
        ], tags: ["drag", "position"]),
        "origamiScrollaway": PatchGuide("Hides and reveals a bar after the scroll changes direction.", inputs: [
            "position": "Current scroll offset.", "offset": "Half the travel for a full change.", "bottom": "Lower limit.", "top": "Upper limit.",
        ], outputs: ["progress": "Visibility from zero to one."], tags: ["scroll", "header"]),
    ]
}
