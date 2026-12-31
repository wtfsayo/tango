import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct MotionInspectorTests {
    @Test func recordsRuntimeFramesAndStopsWithInspector() throws {
        let store = DocumentStore()
        let id = store.addPatch("time")
        let runtime = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = runtime
        let trace = MotionTrace()
        trace.start(store: store, output: PortRef(node: id, port: "time"))
        for _ in 0..<4 {
            runtime.tick(dt: 0.1)
            store.frameDidTick()
        }
        let latest = try #require(trace.samples.last)
        #expect(abs(latest.position - runtime.time) < 0.00001)
        #expect(abs(try #require(latest.velocity) - 1) < 0.00001)
        #expect(abs(try #require(latest.acceleration)) < 0.00001)
        trace.stop()
        let count = trace.samples.count
        runtime.tick(dt: 0.1)
        store.frameDidTick()
        #expect(trace.samples.count == count)
    }

    @Test func pauseClearAndBoundedHistory() throws {
        let store = DocumentStore()
        let id = store.addPatch("time")
        let runtime = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = runtime
        let trace = MotionTrace()
        trace.start(store: store, output: PortRef(node: id, port: "time"))
        for _ in 0..<300 {
            runtime.tick(dt: 0.01)
            store.frameDidTick()
        }
        #expect(trace.samples.count == MotionTrace.capacity)
        let last = try #require(trace.samples.last)
        trace.paused = true
        runtime.tick(dt: 1)
        store.frameDidTick()
        #expect(trace.samples.last?.time == last.time)
        trace.paused = false
        runtime.tick(dt: 0.1)
        store.frameDidTick()
        let resumed = try #require(trace.samples.last)
        #expect(resumed.velocity == nil)
        #expect(!resumed.connectsToPrevious)
        trace.clear()
        #expect(trace.samples.isEmpty)
        runtime.tick(dt: 0.1)
        store.frameDidTick()
        #expect(trace.samples.count == 1)
        #expect(trace.samples.first?.velocity == nil)
        trace.stop()
    }

    @Test func tuningPatchInputsChangesTheRecordedMotion() throws {
        let store = DocumentStore()
        let id = store.addPatch("spring")
        let runtime = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.runtime = runtime
        let trace = MotionTrace()
        trace.start(store: store, output: PortRef(node: id, port: "value"))
        runtime.tick(dt: 0.016)
        store.frameDidTick()
        store.setLiteral(.number(1), node: id, port: "target")
        runtime.update(document: store.runtimeDocument)
        for _ in 0..<12 {
            runtime.tick(dt: 0.016)
            store.frameDidTick()
        }
        #expect(try #require(trace.samples.last).position > 0)
        #expect(trace.samples.contains { ($0.velocity ?? 0) > 0 })
        trace.stop()
    }
}
