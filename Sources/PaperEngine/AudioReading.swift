import PaperModel

/// A short interval of audio as patch values. Sample buffers stay in the host.
public struct AudioReading: Sendable, Hashable {
    public static let points = 32
    public let level, peak, low, mid, high, frequency: Double
    public let waveform: [Double]
    public let spectrum: [Double]

    public init(level: Double = 0, peak: Double = 0, low: Double = 0, mid: Double = 0, high: Double = 0,
                frequency: Double = 0, waveform: [Double] = [], spectrum: [Double] = []) {
        self.level = level.clampedFinite(0...1)
        self.peak = peak.clampedFinite(0...1)
        self.low = low.clampedFinite(0...1)
        self.mid = mid.clampedFinite(0...1)
        self.high = high.clampedFinite(0...1)
        self.frequency = frequency.clampedFinite(0...20_000)
        self.waveform = waveform.prefix(Self.points).map { $0.clampedFinite(-1...1) }
        self.spectrum = spectrum.prefix(512).map { $0.clampedFinite(0...1) }
    }

    static let ports = [
        PortSpec("level", "Level", .number), PortSpec("peak", "Peak", .number),
        PortSpec("low", "Low", .number), PortSpec("mid", "Mid", .number), PortSpec("high", "High", .number),
        PortSpec("frequency", "Frequency", .number), PortSpec("waveform", "Waveform", .array),
        PortSpec("spectrum", "Spectrum", .array),
    ]

    private var values: [Value] {
        [.number(level), .number(peak), .number(low), .number(mid), .number(high), .number(frequency),
         .array(waveform.map(Value.number)), .array(spectrum.map(Value.number))]
    }

    /// Speak and Transcribe both end in these ports.
    func publish(in row: inout [Value]) {
        row.replaceSubrange(row.indices.suffix(Self.ports.count), with: values)
    }

    public func publishMicrophone(to runtime: Runtime) {
        publishMicrophone { runtime.setDevice($0, $1) }
    }

    /// Each reading as the hardware key the Microphone patch reads (`microphone.level` and
    /// the rest), for a host that hands values on itself, as the iPhone player does.
    public func publishMicrophone(_ set: (String, Value) -> Void) {
        for (port, value) in zip(Self.ports, values) { set("microphone." + port.id, value) }
    }
}
