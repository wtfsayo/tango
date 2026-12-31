import Foundation
import PaperModel

// Product spec 7.4 and 7.7: particles are ordinary loop-driven views.
private enum ParticleSystem {
    static let limit = 512

    struct Particle: Sendable {
        var id: UInt64
        var x: Double
        var y: Double
        var vx: Double
        var vy: Double
        var age: Double
        var life: Double
        var sizeFactor: Double
    }

    struct State: Sendable {
        var particles: [Particle] = []
        var remainder = 0.0
        var nextID: UInt64 = 0
    }

    static func finite(_ value: Double, _ fallback: Double = 0) -> Double {
        guard value.isFinite else { return fallback }
        return min(1_000_000, max(-1_000_000, value))
    }

    static func random(_ seed: UInt64, _ id: UInt64, _ channel: UInt64) -> Double {
        var n = seed &+ id &* 0x9E3779B97F4A7C15 &+ channel &* 0xD1B54A32D192ED03
        n = (n ^ (n >> 30)) &* 0xBF58476D1CE4E5B9
        n = (n ^ (n >> 27)) &* 0x94D049BB133111EB
        n ^= n >> 31
        return Double(n >> 11) / 9_007_199_254_740_992
    }

    static func advance(_ p: inout Particle, by dt: Double, gx: Double, gy: Double) {
        p.x = finite(p.x + p.vx * dt + 0.5 * gx * dt * dt)
        p.y = finite(p.y + p.vy * dt + 0.5 * gy * dt * dt)
        p.vx = finite(p.vx + gx * dt)
        p.vy = finite(p.vy + gy * dt)
        p.age += dt
    }
}

extension StandardPatches {
    static let particlePatches: [PatchDefinition] = [
        PatchDefinition(kind: "particleEmitter", name: "Particle Emitter", category: .animation,
            summary: "Emits seeded particles as loops of position, size and opacity for repeated views.",
            inputs: [
                PortSpec("enabled", "Emit", .bool, .bool(false)),
                PortSpec("rate", "Rate", .number, .number(20)),
                PortSpec("burst", "Burst", .pulse),
                PortSpec("burstCount", "Burst Count", .number, .number(20)),
                PortSpec("reset", "Reset", .pulse),
                PortSpec("seed", "Seed", .number, .number(1)),
                PortSpec("lifetime", "Lifetime", .number, .number(2)),
                PortSpec("lifeVariation", "Lifetime Variation", .number),
                PortSpec("x", "Origin X", .number), PortSpec("y", "Origin Y", .number),
                PortSpec("shape", "Shape", .text, .text("Point"), options: ["Point", "Rectangle", "Ellipse"]),
                PortSpec("width", "Emitter Width", .number), PortSpec("height", "Emitter Height", .number),
                PortSpec("angle", "Angle", .number, .number(-90)),
                PortSpec("spread", "Angle Spread", .number, .number(30)),
                PortSpec("speed", "Speed", .number, .number(100)),
                PortSpec("speedVariation", "Speed Variation", .number),
                PortSpec("gravityX", "Gravity X", .number), PortSpec("gravityY", "Gravity Y", .number),
                PortSpec("startSize", "Start Size", .number, .number(10)),
                PortSpec("endSize", "End Size", .number, .number(0)),
                PortSpec("sizeVariation", "Size Variation", .number),
                PortSpec("startOpacity", "Start Opacity", .number, .number(1)),
                PortSpec("endOpacity", "End Opacity", .number, .number(0)),
            ],
            outputs: [PortSpec("x", "X", .number), PortSpec("y", "Y", .number),
                      PortSpec("size", "Size", .number), PortSpec("opacity", "Opacity", .number),
                      PortSpec("progress", "Life Progress", .number), PortSpec("id", "ID", .number)]
        ).wholeLoop { ctx in
            func number(_ i: Int, _ fallback: Double = 0) -> Double {
                ParticleSystem.finite(ctx.first(i)?.numberValue ?? fallback, fallback)
            }
            let dt = ctx.dt.isFinite ? min(3600, max(0, ctx.dt)) : 0
            let gx = number(17), gy = number(18)
            var state = ctx.state(as: ParticleSystem.State.self) ?? .init()
            if ctx.first(4)?.pulseValue == true { state = .init() }
            for i in state.particles.indices { ParticleSystem.advance(&state.particles[i], by: dt, gx: gx, gy: gy) }
            state.particles.removeAll { $0.age >= $0.life }

            let rate = max(0, min(10_000, number(1)))
            let emitting = ctx.first(0)?.boolValue == true && rate > 0
            let oldRemainder = state.remainder
            let expected = emitting ? oldRemainder + rate * dt : 0
            let births = emitting ? min(ParticleSystem.limit, Int(min(Double(ParticleSystem.limit), expected.rounded(.down)))) : 0
            state.remainder = emitting ? expected.truncatingRemainder(dividingBy: 1) : 0
            let burst = ctx.first(2)?.pulseValue == true ? Int(min(Double(ParticleSystem.limit), max(0, number(3)).rounded(.down))) : 0
            let seed = number(5, 1).bitPattern
            let shape = ctx.first(10)?.textValue ?? "Point"
            let width = abs(number(11)), height = abs(number(12))
            let baseLife = max(0, min(3600, number(6)))
            let lifeVariation = abs(number(7))
            let baseAngle = number(13), spread = abs(number(14))
            let speed = number(15), speedVariation = abs(number(16))
            let sizeVariation = abs(number(21))
            func spawn(age: Double) {
                guard state.particles.count < ParticleSystem.limit else { return }
                let id = state.nextID
                state.nextID &+= 1
                func r(_ channel: UInt64) -> Double { ParticleSystem.random(seed, id, channel) }
                let life = max(0, min(3600, baseLife + (r(0) * 2 - 1) * lifeVariation))
                guard life > age else { return }
                var x = number(8), y = number(9)
                if shape == "Rectangle" {
                    x += (r(1) - 0.5) * width; y += (r(2) - 0.5) * height
                } else if shape == "Ellipse" {
                    let radius = sqrt(r(1)), theta = 2 * Double.pi * r(2)
                    x += cos(theta) * radius * width * 0.5; y += sin(theta) * radius * height * 0.5
                }
                let angle = (baseAngle + (r(3) - 0.5) * spread) * .pi / 180
                let velocity = speed + (r(4) * 2 - 1) * speedVariation
                var particle = ParticleSystem.Particle(id: id, x: ParticleSystem.finite(x), y: ParticleSystem.finite(y),
                    vx: ParticleSystem.finite(cos(angle) * velocity), vy: ParticleSystem.finite(sin(angle) * velocity),
                    age: 0, life: life, sizeFactor: max(0, 1 + (r(5) * 2 - 1) * sizeVariation))
                ParticleSystem.advance(&particle, by: age, gx: gx, gy: gy)
                state.particles.append(particle)
            }
            for i in 0..<births {
                let birthTime = (Double(i + 1) - oldRemainder) / rate
                spawn(age: max(0, dt - birthTime))
            }
            for _ in 0..<burst { spawn(age: 0) }
            let startSize = max(0, number(19)), endSize = max(0, number(20))
            let startOpacity = min(1, max(0, number(22))), endOpacity = min(1, max(0, number(23)))
            ctx.outputs = state.particles.map { p in
                let t = min(1, max(0, p.age / p.life))
                return [.number(p.x), .number(p.y), .number(ParticleSystem.finite((startSize + (endSize - startSize) * t) * p.sizeFactor)),
                        .number(startOpacity + (endOpacity - startOpacity) * t), .number(t), .number(Double(p.id))]
            }
            ctx.wantsNextFrame = emitting || !state.particles.isEmpty
            ctx.state = state
        }
    ]
}
