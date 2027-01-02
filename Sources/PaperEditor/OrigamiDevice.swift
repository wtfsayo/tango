extension PatchGuide {
    static let origamiDevice: [String: PatchGuide] = [
        "origamiHapticiOS": PatchGuide(
            "Plays feedback on a phone. A Mac trackpad uses alignment for selections and notifications, and level change for impacts.",
            inputs: [
                "play": "A pulse plays the current type once.",
                "type": "Choose Selection (0), an impact (1–3), a notification (4–6) or Custom Pattern (7).",
                "file": "For Custom Pattern, choose Edit JSON and paste an Apple haptic pattern (AHAP) or cable in a JSON object. Use haptic events only, not audio or file paths.",
            ],
            tags: ["phone", "impact", "notification", "ahap"]
        ),
        "origamiHapticmacOS": PatchGuide(
            "Plays feedback on a Mac trackpad that supports it. A phone ignores this patch.",
            inputs: ["play": "A pulse plays the current type once.", "type": "Choose Alignment (0) or Level Change (1)."],
            tags: ["trackpad", "alignment", "level change"]
        ),
        "origamiVibrate": PatchGuide(
            "Vibrates a supported phone. A Mac ignores this patch.",
            inputs: ["play": "A pulse vibrates the phone once."], tags: ["phone", "vibration"]
        ),
        "origamiHapticPlayer": PatchGuide(
            "Requests the selected feedback from the player. Played Frame records the request even without hardware.",
            inputs: [
                "play": "A pulse requests feedback once.",
                "type": "Choose Vibrate (0), Selection (1), an impact (2–4), a notification (5–7), Alignment (8), Level Change (9) or Custom Pattern (iOS) (10).",
                "ahap": "For Custom Pattern (iOS), choose Edit JSON and paste an Apple haptic pattern or cable in a JSON object. Use haptic events only, not audio or file paths.",
            ],
            outputs: ["playedFrame": "The frame number on a Play pulse, otherwise 0."],
            tags: ["feedback", "impact", "ahap"]
        ),
        "origamiSoundKit": PatchGuide(
            "Plays one of the interface sounds an imported Origami Sound Kit carries in the document. Each pulse plays the sound from its start. A sound still playing 4 seconds after the last pulse stops. Each loop row plays on its own.",
            tip: "Cable a button's Tap into Play and set Sound to 15 (Success 1) for a completed action.",
            inputs: [
                "sound": "Which sound, counting from 0: Button 1–7 (0–6), Collapse, Expand, Tab 1–3, Complete 1–3, Success 1–3, Cancel 1–2, Error 1–5, Alert 1–5 and Notification 1–9 (30–38). Below 0 plays Button 1; past the last plays nothing.",
                "play": "A pulse plays the chosen sound from its start.",
                "volume": "How loud, from 0 to 1. Changing it changes a sound that is playing.",
                "sounds": "The document's audio files, in Sound order, read from the Origami file.",
            ],
            tags: ["origami", "audio", "sound effect", "ui sound", "feedback"]
        ),
        "origamiMotion": PatchGuide(
            "Reads raw motion on the iPhone Player. The Mac Viewer’s simulated tilt drives Device Motion instead.",
            tip: "Connect Acceleration to Split 3D Vector to use one axis at a time.",
            inputs: ["enabled": "Request readings while on.", "hardware": "0 reads the device. 1 reads compatible AirPods."],
            outputs: [
                "hasAcceleration": "On when the selected source supplies acceleration.",
                "acceleration": "Acceleration along X, Y and Z in g, including gravity. Zero when unavailable.",
                "hasRotationRate": "On when the selected source supplies rotation rate.",
                "rotationRate": "Rotation around X, Y and Z in radians per second. Zero when unavailable.",
            ], tags: ["gyroscope", "accelerometer", "headphones", "airpods", "shake"]
        ),
        "origamiBrowserChrome": PatchGuide(
            "Shows a browser bar in the Mac Viewer. The last loop item sets the controls.",
            inputs: [
                "enabled": "Show the bar.", "url": "Address to display. The Viewer never loads it.",
                "enableBack": "Allow Back presses.", "enableForward": "Allow Forward presses.",
            ], tags: ["browser", "address bar", "navigation"]
        ),
        "origamiBrowserButtons": PatchGuide(
            "Reports clicks in the bar shown by Browser Chrome.",
            outputs: ["back": "Pulses when you press Back.", "forward": "Pulses when you press Forward."],
            tags: ["browser", "back", "forward", "navigation"]
        ),
        "origamiDeviceInfo": PatchGuide(
            "Reads the imported device profile and the current screen. Turning the phone can change Orientation without rotating the layout.",
            tip: "Use the first Safe Area value to place a status bar below the camera.",
            inputs: [
                "profile": "The Origami device preset. Changing it leaves the document’s screen size alone.",
                "rotation": "Automatic follows the phone, or the preset’s default if no reading is available. Choose a position to preview it.",
            ],
            outputs: [
                "size": "The screen size in points, turned by Interface Orientation when the prototype has one.",
                "scale": "Pixels per point for the preset.",
                "orientation": "Degrees from the device’s default position: 0, 90, 180 or 270.",
                "mouse": "On for presets that use a mouse.",
                "name": "The preset’s display name, or empty text for Custom.",
                "appearance": "0 for light mode and 1 for dark mode.",
                "safeArea": "Top, left, bottom and right insets in points for the current screen layout.",
                "radius": "The preset’s screen corner radius in points.",
            ],
            tags: ["device", "orientation", "insets", "status bar", "appearance"]
        ),
        "origamiInterfaceOrientation": PatchGuide(
            "Sets which ways the screen may turn. The prototype starts and restarts in Start In, or another allowed way if that one is not. When the phone reports that it turned to an allowed way, or that way becomes allowed, the screen turns with it: a landscape way is wider than tall and a portrait way taller than wide, and the views are laid out again. Turning off the way the screen is in turns it to Start In, or another allowed way. With several of these patches, the first whose Start In is not -1 decides.",
            tip: "Cable a Switch into Landscape Left and Landscape Right to allow landscape only after a tap.",
            inputs: [
                "startIn": "The way the screen starts and returns to: 0 Portrait, 1 Landscape Right, 2 Landscape Left, 3 Upside Down.",
                "portrait": "Allow the screen upright.",
                "landscapeLeft": "Allow the screen turned so the phone's top is on the right.",
                "landscapeRight": "Allow the screen turned so the phone's top is on the left.",
                "upsideDown": "Allow the screen upside down. Off by default. With nothing allowed, the screen stays upright.",
            ],
            tags: ["device", "orientation", "rotation", "landscape", "portrait", "rotate"]
        ),
        "origamiDeviceTime": PatchGuide(
            "Reads the local clock every frame. Turning Enable off sets both outputs to 0.",
            tip: "Connect Seconds to Time on Date & Time Formatter for a status bar clock.",
            inputs: ["enabled": "On by default. If any item in a loop is on, the patch returns one reading."],
            outputs: [
                "seconds": "Whole seconds since January 1, 1970, adjusted for the local time zone and daylight saving time.",
                "milliseconds": "The fraction of the current second, from 0 to 0.999.",
            ],
            tags: ["clock", "date", "time", "status bar"]
        ),
        "origamiDeviceIdentifier": PatchGuide(
            "Reads the selected iPhone preset’s model code. The code is shared by all phones of that model.",
            tip: "Connect Identifier to Text Length and use Is Empty to choose a fallback layout.",
            outputs: ["identifier": "The model code, or empty text when the preview or player supplies none."],
            tags: ["device", "iphone", "model", "status bar"]
        ),
        "origamiDeviceButtons": PatchGuide(
            "Reports the back button of the device playing the prototype. An iPhone, iPad and Mac have none, so press Escape on a keyboard connected to the Viewer or the phone instead. Holding the button is one press.",
            tip: "Connect Back to a Counter’s Decrease to step back through screens.",
            outputs: ["back": "Pulses on the frame the back button or Escape goes down. Several devices pressing at once pulse once."],
            tags: ["back button", "hardware back", "android", "escape", "dismiss", "go back"]
        ),
    ]
}
