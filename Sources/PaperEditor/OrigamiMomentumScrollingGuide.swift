import PaperModel

// Spec 7.9: Origami's Momentum Scrolling Engine, evaluated as Origami evaluates it.
extension PatchGuide {
    static let origamiMomentumScrolling: [String: PatchGuide] = [
        "origamiMomentumScrolling": PatchGuide(
            "While Sample Value is on, the output is Value and the patch measures its speed: the first sampled frame stops any coasting, the second takes the change over the frame time, and later ones average half and half with the estimate. When Sample Value turns off, the output coasts on that speed and slows under Scrolling Friction, in eight steps a frame. At or past a boundary a spring pulls it back, and without Stick To Boundaries the spring lets go once the value is back inside. The first frame, and a new loop row, starts at End Boundary. On the frame it settles it shows where it stopped, a hair from the boundary; the next evaluation shows the boundary itself. Unlike Momentum, it has no detents and no rubber band while sampling.",
            tip: "Connect Interaction Down to Sample Value, the scroll position at touch-down plus the drag’s Y to Value, and the output to the content’s Y position. Set End Boundary to 0 and Start Boundary to the view height minus the content height.",
            inputs: ["sample": "While on, follow Value and measure its speed. Turning it off lets go into momentum.",
                     "value": "The position to follow while sampling, not a distance. Not a number reads as 0.",
                     "scrollingFriction": "How quickly coasting slows inside the boundaries, per second. 0 never slows.",
                     "rubberBandFriction": "Damping of the spring at a boundary.",
                     "start": "Lower limit. At or below it the value springs back up to it.",
                     "end": "Upper limit and where the output starts. At or above it the value springs back down to it. It wins when the limits cross, and then the value bounces around it forever.",
                     "tension": "Stiffness of the spring at a boundary.",
                     "stick": "Keep a value that reached a boundary on its spring until the next sample, so it settles there."],
            outputs: ["value": "The scroll position: Value while sampling, otherwise the coasting or springing position."],
            tags: ["momentum scrolling", "scroll", "fling", "inertia", "coast", "rubber band", "overscroll", "friction", "origami"]),
    ]
}
