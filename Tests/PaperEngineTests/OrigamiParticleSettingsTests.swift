import Foundation
import Testing
import PaperModel
@testable import PaperEngine

@Suite struct OrigamiParticleSettingsTests {
    @Test func defaultsEmitAMovingFadingStream() throws {
        let settings = OrigamiParticleSettings.defaults
        let particles = settings.particles(at: 1)
        #expect(particles.count == 50)
        let oldest = try #require(particles.max { $0.age < $1.age })
        let newest = try #require(particles.min { $0.age < $1.age })
        #expect(abs(oldest.age - 0.98) < 0.000001)
        #expect(abs(newest.age) < 0.000001)
        // A newborn (age zero) has not moved from the emitter yet.
        #expect(newest.position == .zero)
        // Angle 90 ± 45 and acceleration y keep every older particle below the emitter,
        // with |x| no larger than y.
        let moving = particles.filter { $0.age > 0 }
        #expect(moving.count == 49)
        #expect(moving.allSatisfy { $0.position.y > 0 && abs($0.position.x) <= $0.position.y + 0.000001 })
        // Angle Range gives different directions, so the stream spreads sideways.
        let xs = particles.map(\.position.x)
        #expect((xs.max() ?? 0) - (xs.min() ?? 0) > 1)
        // Color and scale move toward Color End and Size Delta over the lifetime.
        #expect(abs(newest.color.alpha - 1) < 0.000001)
        #expect(abs(oldest.color.alpha - 0.02) < 0.000001)
        #expect(abs(oldest.color.red - 0.51) < 0.000001)
        #expect(abs(newest.scale - 1) < 0.000001)
        #expect(abs(oldest.scale - 0.9902) < 0.000001)
        #expect(settings.particles(at: 0).isEmpty)
    }

    @Test func seededVariationIsDeterministicAndNotFrozen() {
        let settings = OrigamiParticleSettings(birthrate: 20, lifetime: 3, velocity: 100, velocityVariance: 40, angle: 0, angleRange: 30, accelerationY: 0, randomSeed: 7)
        let first = settings.particles(at: 1)
        let again = settings.particles(at: 1)
        #expect(first == again)
        var other = settings
        other.randomSeed = 8
        #expect(first != other.particles(at: 1))
        var negative = settings
        negative.randomSeed = -1
        var wrapped = settings
        wrapped.randomSeed = 4_294_967_295
        #expect(negative.unsignedSeed == wrapped.unsignedSeed)
        #expect(negative.particles(at: 1) == wrapped.particles(at: 1))
        // With no variance every particle follows the same ray; with variance they do not.
        var straight = settings
        straight.velocityVariance = 0
        straight.angleRange = 0
        let onRay = straight.particles(at: 1)
        #expect(onRay.count > 2)
        // The newborn is at the emitter; each older particle has moved velocity × age along +x.
        #expect(onRay.first { $0.age == 0 }?.position == .zero)
        let onRayMoving = onRay.filter { $0.age > 0 }
        #expect(onRayMoving.count > 1)
        #expect(onRayMoving.allSatisfy { abs($0.position.x - 100 * $0.age) < 0.000001 && abs($0.position.y) < 0.000001 })
        #expect(first.contains { abs($0.position.y) > 0.000001 })
    }

    @Test func controlsDriveDirectionAccelerationSizeAndColor() throws {
        var settings = OrigamiParticleSettings(
            birthrate: 1, lifetime: 2, velocity: 100, velocityVariance: 0,
            angle: 0, angleRange: 0, accelerationX: 0, accelerationY: 0,
            sizeDelta: 0.4,
            colorStart: ColorValue(red: 1, green: 1, blue: 1, alpha: 1),
            colorEnd: ColorValue(red: 0, green: 0, blue: 0, alpha: 0)
        )
        var particles = settings.particles(at: 1.5)
        #expect(particles.count == 1)
        let p = try #require(particles.first)
        #expect(abs(p.age - 0.5) < 0.000001)
        #expect(abs(p.position.x - 50) < 0.000001)
        #expect(abs(p.position.y) < 0.000001)
        #expect(abs(p.scale - 1.2) < 0.000001)
        #expect(abs(p.color.red - 0.75) < 0.000001)
        #expect(abs(p.color.alpha - 0.75) < 0.000001)
        settings.accelerationY = 100
        particles = settings.particles(at: 1.5)
        #expect(abs((particles.first?.position.y ?? 0) - 12.5) < 0.000001)
        settings.angle = 90
        particles = settings.particles(at: 1.5)
        #expect(abs((particles.first?.position.x ?? 1)) < 0.000001)
        #expect(abs((particles.first?.position.y ?? 0) - 62.5) < 0.000001)
    }

    @Test func sizeRangeAndScaleHaveNoEffect() {
        let base = OrigamiParticleSettings(birthrate: 5, lifetime: 2, randomSeed: 3)
        var changed = base
        changed.sizeRange = 9
        changed.scale = 4
        #expect(base.particles(at: 1) == changed.particles(at: 1))
    }

    @Test func zeroBirthrateLifetimeAndTimeEmitNothingAndHugeCountsAreBounded() {
        var settings = OrigamiParticleSettings.defaults
        #expect(settings.particles(at: 0).isEmpty)
        #expect(settings.particles(at: -1).isEmpty)
        settings.birthrate = 0
        #expect(settings.particles(at: 10).isEmpty)
        settings = .defaults
        settings.lifetime = 0
        #expect(settings.particles(at: 10).isEmpty)
        settings = OrigamiParticleSettings(birthrate: 10_000, lifetime: 100, velocity: 0, velocityVariance: 0, angleRange: 0, accelerationY: 0)
        #expect(settings.particles(at: 100).count == OrigamiParticleSettings.mostParticles)
    }

    // Component_Particles: Interaction Down drives Birthrate, so it is 0 until the press and 1 while it lasts.
    @Test func birthrateThatSwitchesOnStartsBirthsThenWithNoneBackdated() throws {
        let idle = OrigamiParticleSettings(birthrate: 0, lifetime: 4, velocity: 150, angle: 275, angleRange: 30, accelerationY: 150)
        var held = idle
        held.birthrate = 1
        // Read as if it had always been on, two particles born at 1 s and 2 s would appear at once.
        #expect(held.particles(at: 2.7).count == 2)
        let pressed = held.emitting(after: idle.emitting(after: nil, at: 0), at: 2.65)
        #expect(pressed.particles(at: 2.65).isEmpty)
        #expect(pressed.particles(at: 3.6).isEmpty)
        let first = pressed.particles(at: 3.7)
        #expect(first.count == 1)
        let newborn = try #require(first.first)
        #expect(abs(newborn.age - 0.05) < 0.000001)
        // Released before its first birth, the emitter never shows a particle.
        let released = idle.emitting(after: pressed, at: 2.95)
        #expect([2.95, 3.7, 8.0].allSatisfy { released.particles(at: $0).isEmpty })
    }

    @Test func stoppingLetsParticlesLiveOutTheirLifetimeUnchanged() {
        let running = OrigamiParticleSettings(birthrate: 10, lifetime: 2, randomSeed: 5)
        var stopped = running
        stopped.birthrate = 0
        let history = stopped.emitting(after: running.emitting(after: nil, at: 0), at: 1)
        let kept = history.particles(at: 1.5)
        let steady = running.particles(at: 1.5).filter { $0.age >= 0.5 - 0.000001 }
        #expect(kept.count == 10)
        #expect(kept.count == steady.count)
        for (a, b) in zip(kept, steady) {
            #expect(abs(a.age - b.age) < 0.000001)
            #expect(abs(a.position.x - b.position.x) < 0.000001 && abs(a.position.y - b.position.y) < 0.000001)
            #expect(abs(a.scale - b.scale) < 0.000001 && abs(a.color.alpha - b.color.alpha) < 0.000001)
        }
        #expect(history.particles(at: 3.01).isEmpty)
    }

    @Test func changesReachOnlyParticlesBornAfterThem() {
        let slow = OrigamiParticleSettings(birthrate: 4, lifetime: 3, velocity: 50, velocityVariance: 0, angle: 0, angleRange: 0, accelerationY: 0)
        var fast = slow
        fast.velocity = 200
        let history = fast.emitting(after: slow.emitting(after: nil, at: 0), at: 1)
        // Born at 0.25 … 1 s at Velocity 50, then 1.25 … 2 s at 200: births keep counting across the change.
        let particles = history.particles(at: 2)
        #expect(particles.count == 8)
        #expect(particles.allSatisfy { abs($0.position.x - ($0.age > 1 - 0.000001 ? 50 : 200) * $0.age) < 0.000001 })
        // A second change at the same moment replaces the first instead of adding a stretch.
        let replaced = slow.emitting(after: history, at: 1)
        #expect(replaced.emission?.count == 1)
        #expect(replaced.particles(at: 2).allSatisfy { abs($0.position.x - 50 * $0.age) < 0.000001 })
    }

    @Test func historyDropsWhatHasDiedAndStaysBounded() throws {
        var settings = OrigamiParticleSettings(birthrate: 5, lifetime: 1)
        var live: OrigamiParticleSettings?
        for frame in 0..<600 {
            settings.birthrate = Double(frame % 7)
            live = settings.emitting(after: live, at: Double(frame) / 60)
        }
        // A new stretch every frame, a one-second lifetime: about a second of stretches remains.
        let recent = try #require(live?.emission)
        #expect(recent.count <= 62)
        settings.lifetime = 86_400
        for frame in 600..<1_400 {
            settings.birthrate = Double(frame % 7)
            live = settings.emitting(after: live, at: Double(frame) / 60)
        }
        let emission = try #require(live?.emission)
        #expect(emission.count == OrigamiParticleSettings.mostEmissions)
        #expect(emission.first?.look != nil)
        #expect(!(live?.particles(at: 1_399.0 / 60).isEmpty ?? true))
        // A clock that went back, as on a replay, starts the history over.
        let replay = settings.emitting(after: live, at: 0)
        #expect(replay.emission == [OrigamiParticleEmission(start: 0, births: 0, rate: settings.birthrate, look: settings.appearance)])
    }

    @Test func patchKeepsItsHistoryAcrossFramesAndStartsOverOnRestart() throws {
        var graph = Graph()
        let node = graph.add(PatchNode(kind: "origamiParticleSettings", inputs: [
            "birthrate": .number(0), "lifetime": .number(4),
        ]))
        var document = Document(graph: graph)
        let runtime = Runtime(document: document)
        func emitted() throws -> OrigamiParticleSettings {
            let text = try #require(runtime.outputValue(.init(node: node, port: "settings"))?.textValue)
            return try #require(OrigamiParticleSettings(encoded: text))
        }
        runtime.tick(dt: 0.5)
        #expect(try emitted().particles(at: runtime.time).isEmpty)
        document.graph.update(node) { $0.inputs["birthrate"] = .number(2) }
        runtime.update(document: document)
        runtime.tick(dt: 0.5)
        let pressed = try emitted()
        #expect(pressed.particles(at: runtime.time).isEmpty)
        #expect(pressed.particles(at: 1.4).isEmpty)
        #expect(pressed.particles(at: 1.6).count == 1)
        runtime.restart()
        runtime.tick(dt: 0.25)
        let replayed = try emitted()
        #expect(replayed.particles(at: runtime.time).isEmpty)
        runtime.tick(dt: 0.25)
        #expect(try emitted().particles(at: runtime.time).map(\.age) == [0])
    }

    @Test func settingsRoundTripAndPatchProducesThem() throws {
        var settings = OrigamiParticleSettings.defaults
        settings.birthrate = 12
        settings.colorEnd = ColorValue(red: 0, green: 0, blue: 0, alpha: 0)
        settings.accelerationX = 4
        settings.accelerationY = -20
        let decoded = try #require(OrigamiParticleSettings(encoded: settings.encoded))
        #expect(decoded == settings)
        #expect(OrigamiParticleSettings(encoded: "not json") == nil)

        var graph = Graph()
        let node = graph.add(PatchNode(kind: "origamiParticleSettings", inputs: [
            "birthrate": .number(12),
            "colorEnd": .color(ColorValue(red: 0, green: 0, blue: 0, alpha: 0)),
            "acceleration": .point(Point2(x: 4, y: -20)),
        ]))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 0)
        let text = try #require(runtime.outputValue(.init(node: node, port: "settings"))?.textValue)
        let produced = try #require(OrigamiParticleSettings(encoded: text))
        #expect(produced.birthrate == 12)
        #expect(produced.colorEnd.alpha == 0)
        #expect(produced.accelerationX == 4 && produced.accelerationY == -20)
    }
}
