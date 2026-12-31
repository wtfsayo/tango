import Foundation
import Observation
import PaperEngine
import PaperModel
import SwiftUI

/// A bounded recording of one output, sampled only when the Viewer produces a frame.
@Observable
final class MotionTrace {
    struct Sample {
        let time: Double
        let position: Double
        let velocity: Double?
        let acceleration: Double?
        let connectsToPrevious: Bool
    }

    static let capacity = 240
    @ObservationIgnored private var buffer: [Sample?] = Array(repeating: nil, count: capacity)
    @ObservationIgnored private var next = 0
    @ObservationIgnored private var count = 0
    @ObservationIgnored private var previous: Sample?
    @ObservationIgnored private weak var store: DocumentStore?
    @ObservationIgnored private var output: PortRef?
    private(set) var revision = 0
    var paused = false {
        didSet { if paused != oldValue { previous = nil } }
    }

    var samples: [Sample] {
        _ = revision
        let start = (next - count + Self.capacity) % Self.capacity
        return (0..<count).compactMap { buffer[(start + $0) % Self.capacity] }
    }

    func start(store: DocumentStore, output: PortRef) {
        stop()
        clear()
        self.store = store
        self.output = output
        store.addFrameObserver(self) { [weak self] in self?.capture() }
        capture()
    }

    func stop() {
        store?.removeFrameObserver(self)
        store = nil
        output = nil
        previous = nil
    }

    func clear() {
        buffer = Array(repeating: nil, count: Self.capacity)
        next = 0
        count = 0
        previous = nil
        revision &+= 1
    }

    func capture() {
        guard !paused, let runtime = store?.runtime, let output,
              case let .number(position)? = runtime.outputValue(output), position.isFinite,
              runtime.time.isFinite else { previous = nil; return }
        let time = runtime.time
        if let previous, time <= previous.time {
            if time < previous.time { clear() }
            else { return }
        }
        var velocity: Double?
        var acceleration: Double?
        if let previous {
            let dt = time - previous.time
            let v = (position - previous.position) / dt
            if v.isFinite {
                velocity = v
                if let oldVelocity = previous.velocity {
                    let a = (v - oldVelocity) / dt
                    if a.isFinite { acceleration = a }
                }
            }
        }
        let sample = Sample(time: time, position: position, velocity: velocity, acceleration: acceleration,
                            connectsToPrevious: previous != nil)
        buffer[next] = sample
        next = (next + 1) % Self.capacity
        count = min(count + 1, Self.capacity)
        previous = sample
        revision &+= 1
    }
}

struct MotionInspector: View {
    let store: DocumentStore
    let node: PatchNode
    let outputs: [PaperEngine.Port]
    @State private var trace = MotionTrace()
    @State private var selectedOutput = ""
    @State private var expanded = false

    var body: some View {
        Section(isExpanded: $expanded) {
            if expanded {
                Picker("Output", selection: $selectedOutput) {
                    ForEach(outputs) { port in Text(port.name).tag(port.id) }
                }
                HStack {
                    Button(trace.paused ? "Resume" : "Pause", systemImage: trace.paused ? "play.fill" : "pause.fill") {
                        trace.paused.toggle()
                    }
                    Button("Clear", systemImage: "trash") { trace.clear() }
                }
                let samples = trace.samples
                MotionCurve(title: "Position", samples: samples, value: \.positionValue, color: .accentColor)
                MotionCurve(title: "Velocity", samples: samples, value: \.velocity, color: .orange)
                MotionCurve(title: "Acceleration", samples: samples, value: \.acceleration, color: .green)
                Text("Tracks the first value of this output while the Viewer runs. Velocity and acceleration are estimates.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            InspectorSectionHeader(title: "Motion", symbol: "waveform.path")
        }
        .onAppear { if selectedOutput.isEmpty { selectedOutput = outputs.first?.id ?? "" } }
        .onChange(of: expanded) { _, open in
            if open { start() } else { trace.stop() }
        }
        .onChange(of: selectedOutput) { _, _ in if expanded { start() } }
        .onChange(of: node.id) { _, _ in if expanded { start() } }
        .onChange(of: outputs.map(\.id)) { _, ids in
            if !ids.contains(selectedOutput) { selectedOutput = ids.first ?? "" }
        }
        .onDisappear { trace.stop() }
    }

    private func start() {
        guard !selectedOutput.isEmpty else { return }
        trace.start(store: store, output: PortRef(node: node.id, port: selectedOutput))
    }
}

private extension MotionTrace.Sample {
    var positionValue: Double? { position }
}

private struct MotionCurve: View {
    let title: String
    let samples: [MotionTrace.Sample]
    let value: KeyPath<MotionTrace.Sample, Double?>
    let color: Color

    var body: some View {
        let latest = samples.last?[keyPath: value]
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(latest.map { $0.formatted(.number.precision(.fractionLength(0...3))) } ?? "—")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            Canvas { context, size in
                let values = samples.compactMap { $0[keyPath: value] }
                guard let low = values.min(), let high = values.max(),
                      let first = samples.first?.time, let last = samples.last?.time else { return }
                let magnitude = max(abs(low), abs(high), 1)
                let lo = low / magnitude, hi = high / magnitude
                let span = max(hi - lo, 0.000001)
                let duration = last - first
                guard duration.isFinite, duration > 0 else { return }
                var path = Path()
                var drawing = false
                for sample in samples {
                    guard let v = sample[keyPath: value] else { drawing = false; continue }
                    let x = (sample.time - first) / duration * size.width
                    let y = size.height - (v / magnitude - lo) / span * size.height
                    let point = CGPoint(x: x, y: y)
                    if drawing && sample.connectsToPrevious { path.addLine(to: point) }
                    else { path.move(to: point); drawing = true }
                }
                context.stroke(path, with: .color(color), lineWidth: 1.5)
            }
            .frame(height: 48)
            .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), latest value")
        .accessibilityValue(latest.map { $0.formatted(.number.precision(.fractionLength(0...3))) } ?? "Unavailable")
    }
}
