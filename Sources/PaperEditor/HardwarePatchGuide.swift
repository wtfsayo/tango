import PaperModel

extension PatchGuide {
    static var hardwareGuides: [String: PatchGuide] {
        [
            "bluetoothAdvertisement": PatchGuide(
                "Reads Bluetooth LE advertisements matching a service UUID while enabled and the prototype is visible. Tango asks before using device input, and the system may also ask for Bluetooth permission. The latest matching advertisement replaces the previous one.",
                tip: "Use the Peripheral ID with Bluetooth Characteristic to read a service on that device.",
                inputs: ["enabled": "Opt in to scanning. Off stops this subscription.", "service": "The 16-bit, 32-bit or 128-bit service UUID to scan for."],
                outputs: ["available": "Whether Bluetooth is powered on and available.", "peripheral": "The last matching device’s identifier on this device.", "name": "The advertised device name, if present.", "rssi": "The received signal strength in dBm.", "data": "Up to 512 manufacturer-data bytes in hexadecimal."],
                tags: ["ble", "scan", "beacon", "radio"]
            ),
            "bluetoothCharacteristic": PatchGuide(
                "Connects to the selected peripheral and reads the selected service characteristic. It also subscribes to notifications or indications when supported. This patch never writes to the device.",
                inputs: ["enabled": "Opt in to the connection. Off disconnects it when no longer needed.", "peripheral": "A peripheral identifier from Bluetooth Advertisement on this device.", "service": "The service UUID.", "characteristic": "The characteristic UUID."],
                outputs: ["connected": "The selected characteristic was discovered on the connected peripheral.", "value": "The latest value, up to 512 bytes in hexadecimal.", "error": "The most recent connection or read error."],
                tags: ["ble", "gatt", "notification", "sensor"]
            ),
            "gameController": PatchGuide(
                "Reads a game controller while enabled and the prototype is visible. Index selects one of the first four controllers. Connected stays on even if the controller lacks buttons or sticks.",
                inputs: ["enabled": "Opt in to controller input.", "index": "Zero-based controller index, from 0 to 3."],
                outputs: [
                    "connected": "Whether the selected controller is connected.", "name": "The controller’s reported name.",
                    "leftX": "Left stick horizontal position, −1 to 1.", "leftY": "Left stick vertical position, −1 to 1.",
                    "rightX": "Right stick horizontal position, −1 to 1.", "rightY": "Right stick vertical position, −1 to 1.",
                    "dpadX": "Directional pad horizontal position, −1 to 1.", "dpadY": "Directional pad vertical position, −1 to 1.",
                    "a": "Whether the A button is pressed.", "b": "Whether the B button is pressed.",
                    "x": "Whether the X button is pressed.", "y": "Whether the Y button is pressed.",
                    "leftTrigger": "Left trigger pressure, 0 to 1.", "rightTrigger": "Right trigger pressure, 0 to 1.",
                    "leftShoulder": "Whether the left shoulder button is pressed.",
                    "rightShoulder": "Whether the right shoulder button is pressed.",
                    "leftStickButton": "Whether the left stick is pressed in.",
                    "rightStickButton": "Whether the right stick is pressed in.",
                    "home": "Whether Home is pressed, if the system reports it.", "menu": "Whether Menu is pressed.",
                    "options": "Pulses once when you press Options.",
                    "acceleration": "X, Y and Z acceleration in g, excluding gravity when supported. All zeros without a sensor.",
                    "rotationRate": "X, Y and Z rotation rates in radians per second. All zeros without a gyroscope.",
                    "touchpad": "JSON with pressed and up to two touches. Read touches.0.point.x and touches.0.point.y for the first finger. Y increases downward.",
                ],
                tags: ["gamepad", "joystick", "buttons", "controller", "touchpad", "dualsense", "dualshock"]
            ),
        ]
    }
}
