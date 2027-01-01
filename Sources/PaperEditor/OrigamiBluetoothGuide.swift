import PaperEngine

extension PatchGuide {
    static let origamiBluetooth: [String: PatchGuide] = {
        let consent = "Nothing reaches Bluetooth until you allow device input in a visible Viewer; hiding the prototype stops the radio and disconnects."
        let connection = "The Connection output of an Origami Bluetooth Device. Only its first value is read."
        let characteristic = "The characteristic's UUID exactly as the system writes it, such as 2A37 or a full uppercase UUID."
        let sendDetails = "Origami’s Bluetooth Send, as imported. Each Send pulse writes that row’s Message to that row’s Characteristic, without response, rows in order. Every write asks you first, once for each device and characteristic while the prototype stays visible; a write you declined leaves its Bluetooth Device’s Error saying so. A device that isn’t connected gets nothing, and its Bluetooth Device’s Error says “Sent to a closed connection.” A characteristic the device doesn’t have gets nothing either. At most 16 writes of 512 bytes each go in a frame."
        let receiveDetails = "Origami’s Bluetooth Receive, as imported. When its Bluetooth Device connects, it subscribes to Characteristic and reads it. Each frame values came, Message holds every one since the last frame, a row each, and Received pulses on each row; otherwise it keeps the last. Emptying Connection clears it."
        let tags = ["bluetooth", "ble", "bluetooth low energy", "peripheral", "characteristic", "gatt", "corebluetooth", "hardware", "origami"]
        return [
            OrigamiBluetooth.manager: PatchGuide(
                "Origami’s Bluetooth Manager, as imported. While Scan is on it scans for nearby Bluetooth devices and refreshes every frame; otherwise its outputs hold until Scan changes. Devices lists at most 128 devices found since the prototype became visible, and keeps the list as it was when scanning stopped. Connecting a device stops the scan for a moment. " + consent,
                tip: "Turn Scan on, pick a device’s identifier out of Devices, and give it to a Bluetooth Device’s Device UUID.",
                inputs: ["scan": "On scans for nearby devices. Only the first value is read."],
                outputs: [
                    "scanning": "On while Scan is on and the scan is running.",
                    "status": "Bluetooth’s state: Unknown, Unsupported, Unauthorized (also when you didn’t allow device input), Disabled (off) or Enabled.",
                    "devices": "An array of the devices found, each with identifier, name, rssi, isConnected, isConnectable, txPower and its advertised services.",
                ],
                tags: tags + ["scan", "discover", "nearby", "rssi"]
            ),
            OrigamiBluetooth.device: PatchGuide(
                "Origami’s Bluetooth Device, as imported. From the prototype’s second frame, Connect turning on connects to the device whose identifier is Device UUID, and turning off disconnects. Only a device the Bluetooth Manager’s scan has found connects; another never answers. A device that disconnects stays disconnected until Connect turns off and on again. At most 16 Devices connect at once. " + consent,
                tip: "Cable a Switch into Connect and Connection into Bluetooth Receive and Send patches.",
                inputs: [
                    "connect": "On connects, off disconnects. Only the first value is read.",
                    "device": "The identifier of a device in the Bluetooth Manager’s Devices. Read when Connect turns on.",
                ],
                outputs: [
                    "connection": "The connection, for Bluetooth Send and Receive patches.",
                    "connected": "On once the device connected, off when it disconnects or fails.",
                    "error": "Why connecting failed, the device disconnected, or a write wasn’t sent, as text.",
                ],
                tags: tags + ["connect", "connection", "device"]
            ),
            OrigamiBluetooth.send: PatchGuide(
                sendDetails + " Text goes as its UTF-8 bytes.",
                tip: "A Tap’s pulse into Send and the command into Message.",
                inputs: ["connection": connection, "characteristic": characteristic,
                         "send": "Each pulse writes its row.", "message": "The text to write."],
                tags: tags + ["send", "write"]
            ),
            OrigamiBluetooth.sendRawData: PatchGuide(
                sendDetails + " Message is Base64; text that isn’t is not sent, and Error says so.",
                tip: "A Base64 Encode’s output into Message.",
                inputs: ["connection": connection, "characteristic": characteristic,
                         "send": "Each pulse writes its row.", "message": "The bytes to write, as Base64."],
                tags: tags + ["send", "write", "bytes", "raw data"]
            ),
            OrigamiBluetooth.receive: PatchGuide(
                receiveDetails + " Each value is its bytes read as UTF-8 text.",
                tip: "Message into a Text view to see what the device says.",
                inputs: ["connection": connection, "characteristic": characteristic],
                outputs: ["message": "The values that came, a row each.", "received": "Pulses on each row a value came."],
                tags: tags + ["receive", "notify", "read"]
            ),
            OrigamiBluetooth.receiveRawData: PatchGuide(
                receiveDetails + " Each value is its bytes as Base64.",
                tip: "Message into a Base64 Decode, or into a script that reads the bytes.",
                inputs: ["connection": connection, "characteristic": characteristic],
                outputs: ["message": "The values that came, as Base64, a row each.", "received": "Pulses on each row a value came."],
                tags: tags + ["receive", "notify", "read", "bytes", "raw data"]
            ),
        ]
    }()
}
