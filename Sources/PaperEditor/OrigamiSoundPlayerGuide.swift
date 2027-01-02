import PaperEngine

extension PatchGuide {
    static let origamiSoundPlayers: [String: PatchGuide] = [
        OrigamiSoundPlayback.kind: PatchGuide(
            "Plays one of the document's sounds while Play is on, in the Viewer that is on screen and on the iPhone Player. Play pauses and resumes it; a sound that ended stays stopped until Play turns off and on again, or Reset arrives while Play is on. Each loop row has its own player.",
            tip: "Cable Sound Player Settings into Settings to change its volume, speed, pitch or pan.",
            inputs: [
                "sound": "The name of an audio file in the document. Any other name plays nothing.",
                "play": "On plays, off pauses. Turning it on again resumes where it paused.",
                "reset": "A pulse rewinds to the start; with Play on, the sound plays again from the start.",
                "loop": "Repeats the sound. Switched off while playing, the pass that is playing ends it.",
                "settings": "A JSON object with Volume, Rate, Pitch and Pan; a missing key keeps 1, 1, 1 and 0.",
            ],
            outputs: [
                "currentTime": "Seconds into the sound, as its player last reported; 0 with no player.",
                "duration": "The sound's length in seconds; 0 until it is loaded or with no player.",
                "metering": "Names this row's player for Audio Metering, which measures what it plays.",
            ],
            tags: ["origami", "audio", "sound", "music", "loop", "playback"]
        ),
        OrigamiSoundPlayback.rawDataKind: PatchGuide(
            "Plays raw audio samples from the graph while Play is on, in the Viewer that is on screen and on the iPhone Player. Each time Raw Data changes while Play is on, its bytes join the end of what is waiting and play in order; off pauses and keeps them. A Raw Data loop is joined into one stream, and each Play or Settings row has its own player. There is no Reset, Loop, time or length, and Volume is not applied, as in Origami.",
            tip: "Set Format to an object such as {\"sampleType\": \"Int16\", \"channels\": 1, \"sampleRate\": 16000}.",
            inputs: [
                "rawData": "Bytes written as Base64: interleaved little-endian samples in Format. Text that is not Base64 adds nothing, and a change of more than 4 MiB is skipped.",
                "format": "A JSON object with sampleType (Float32, Float64, Int16 or Int32), channels (1 or 2) and sampleRate (1000 to 384000). Anything else plays nothing; a new format drops what was waiting.",
                "play": "On plays what arrives, off pauses. At most 256 changes, or 32 MiB of decoded audio, wait to play; past that new ones are dropped.",
                "settings": "A JSON object with Rate, Pitch and Pan; a missing key keeps 1, 1 and 0. Volume is not applied.",
            ],
            outputs: [
                "metering": "Names this row's player for Audio Metering, which measures what it plays.",
            ],
            tags: ["origami", "audio", "sound", "stream", "raw data", "pcm", "samples", "playback"]
        ),
        OrigamiSoundPlayback.settingsKind: PatchGuide(
            "Bundles volume, rate, pitch and pan into the Settings object a Sound Player reads. Each value is held to its range.",
            inputs: [
                "volume": "How loud, from 0 to 1.",
                "rate": "How fast, from 0.03125 to 32 times.",
                "pitch": "The shift in cents, from −2400 to 2400.",
                "pan": "Where in stereo, from −1 (left) to 1 (right).",
            ],
            outputs: ["settings": "The object for a Sound Player's Settings input."],
            tags: ["origami", "audio", "volume", "speed", "pitch", "pan"]
        ),
    ]
}
