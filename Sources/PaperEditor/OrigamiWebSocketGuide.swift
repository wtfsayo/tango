import PaperEngine

extension PatchGuide {
    static let origamiWebSocket: [String: PatchGuide] = {
        let connection = "The Connection output of an Origami WebSocket Connection. Only its first value is read."
        let sendDetails = "Origami’s WebSocket Send, as imported. Each Send pulse sends that row’s Message on the connection, rows in order, so a loop of messages sends them all. A connection that isn’t open sends nothing, and its WebSocket Connection’s Error says “Sent to a closed connection.” once for that frame. Without a Connection nothing happens."
        let receiveDetails = "Origami’s WebSocket Receive, as imported. Each frame a message came, Message holds every one that came since the last frame, a row each, and Received pulses on each row. Otherwise it keeps the last messages. Emptying Connection clears it. Every Receive on the same connection gets every message."
        let tags = ["websocket", "socket", "ws", "wss", "realtime", "live", "messages", "origami"]
        return [
            OrigamiWebSocket.connect: PatchGuide(
                "Origami’s WebSocket Connection, as imported. It opens nothing until Allow Connections is on: an imported one always starts with it off, so opening a document never reaches the network by itself. Then, from the prototype’s second frame, Connect turning on opens a connection to URL and Connect turning off closes it. A connection the server closed, or one that failed, stays closed until Connect turns off and on again. Connection goes to WebSocket Send and Receive patches. Sockets follow the Viewer’s rules: a shared prototype reaches only wss on port 443 and never this device’s network, pictures made by the agent open nothing (Connected stays off), and at most 16 sockets are open at once.",
                tip: "Cable a Switch into Connect, and Connection into a WebSocket Receive and a WebSocket Send. Turn on Allow Connections first.",
                inputs: [
                    "connect": "On connects, off disconnects. Only the first value is read.",
                    "url": "A ws or wss address.",
                    "headers": "A JSON object of header names and values sent when connecting. Each value is sent as text. Headers larger than 64 KB connect nothing, and Error says so.",
                    "allowConnections": "Your consent to connect. Off, Connect opens nothing and Error says why, and turning it off closes the connection. It’s off in every imported document until you turn it on.",
                ],
                outputs: [
                    "connection": "The connection, for WebSocket Send and Receive patches.",
                    "connected": "On once the server has opened the connection, off when it closes or fails.",
                    "error": "Why the connection failed, closed or couldn’t send, as text. Empty once it connects, or closes cleanly.",
                ],
                tags: tags + ["connect", "connection"]
            ),
            OrigamiWebSocket.send: PatchGuide(
                sendDetails + " Text goes as it is; JSON goes as its text, with keys in order.",
                tip: "A Text Field’s Submitted into Send and its text into Message.",
                inputs: [
                    "connection": connection,
                    "send": "Sends this row’s Message.",
                    "message": "What to send, as a text message.",
                ],
                tags: tags + ["send"]
            ),
            OrigamiWebSocket.sendRawData: PatchGuide(
                sendDetails + " Message is bytes written as Base64, and goes as one binary message. Text that isn’t Base64 is not sent, and Error says so.",
                inputs: [
                    "connection": connection,
                    "send": "Sends this row’s Message.",
                    "message": "The bytes to send, written as Base64.",
                ],
                tags: tags + ["send", "binary", "raw data", "bytes"]
            ),
            OrigamiWebSocket.receive: PatchGuide(
                receiveDetails + " As in Origami, a text message that starts with { and ends with } is JSON (an empty object when it doesn’t read as JSON) and reaches only a JSON Receive; any other text reaches only a Text Receive. Binary messages reach neither: only a Raw Data Receive gets them. At most 256 messages or 4 MB wait between frames; past that the oldest are dropped.",
                tip: "Message through a JSON Value into a Text view, or Received into a counter to count every message.",
                inputs: ["connection": connection],
                outputs: [
                    "message": "Every message that came since the last frame, a row each.",
                    "received": "Pulses on each row in the frame messages come, even when a message repeats the last.",
                ],
                tags: tags + ["receive", "listen"]
            ),
            OrigamiWebSocket.receiveRawData: PatchGuide(
                receiveDetails + " It gets the binary messages, each as Base64 text, and never text ones. This is Tango’s own: Origami’s players drop binary messages, so there this Receive never outputs anything. At most 256 messages or 4 MB wait between frames; past that the oldest are dropped.",
                tip: "Message into a Base64 Decode Raw Data or Image patch to read what the server sent.",
                inputs: ["connection": connection],
                outputs: [
                    "message": "Every binary message that came since the last frame, as Base64, a row each.",
                    "received": "Pulses on each row in the frame binary messages come.",
                ],
                tags: tags + ["receive", "binary", "raw data", "bytes"]
            ),
        ]
    }()
}
