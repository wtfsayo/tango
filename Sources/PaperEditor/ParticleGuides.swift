extension PatchGuide {
    static var particleGuides: [String: PatchGuide] {
        ["particleEmitter": PatchGuide(
            "Create a seeded stream or burst of particles. Each output is a loop with one value per living particle.",
            tip: "Connect X and Y to a view's position, Size to its width and height, and Opacity to its opacity. The view repeats for each particle.",
            inputs: ["enabled": "Emit continuously while on. Existing particles finish after it is turned off.",
                     "rate": "Particles per second, up to 10,000; at most 512 can live at once.",
                     "burst": "Emit one burst, even when continuous emission is off.",
                     "burstCount": "Number emitted by a burst, limited to 512.",
                     "reset": "Remove all particles and restart the seeded sequence.",
                     "seed": "Determines the random sequence for new particles.",
                     "lifetime": "Lifetime in seconds, up to 3,600.",
                     "lifeVariation": "Random amount added to or subtracted from lifetime at birth.",
                     "x": "Emitter origin in horizontal points.", "y": "Emitter origin in vertical points.",
                     "shape": "Point, rectangle, or filled ellipse.",
                     "width": "Emitter shape width in points.", "height": "Emitter shape height in points.",
                     "angle": "Initial direction in degrees: zero points right, 90 down.",
                     "spread": "Full random angular range in degrees.",
                     "speed": "Initial speed in points per second.",
                     "speedVariation": "Random amount added to or subtracted from speed at birth.",
                     "gravityX": "Horizontal acceleration in points per second squared.",
                     "gravityY": "Vertical acceleration in points per second squared.",
                     "startSize": "Size at birth in points.", "endSize": "Size at the end of life in points.",
                     "sizeVariation": "Random fractional size variation, chosen at birth.",
                     "startOpacity": "Opacity at birth, from 0 to 1.", "endOpacity": "Opacity at the end of life, from 0 to 1."],
            outputs: ["x": "Horizontal position per particle.", "y": "Vertical position per particle.",
                      "size": "Interpolated size per particle.", "opacity": "Interpolated opacity per particle.",
                      "progress": "Age divided by lifetime, from 0 to 1.", "id": "Birth sequence number for each particle; reset starts it over."],
            tags: ["particles", "emitter", "burst", "confetti", "motion", "loop"])]
    }
}
