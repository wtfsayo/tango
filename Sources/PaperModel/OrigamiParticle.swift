import Foundation

/// One particle of an imported Origami Particle System at a moment in its life.
public struct OrigamiParticle: Hashable, Sendable {
    /// Offset from the emitter, in points, with y down as on the canvas.
    public var position: Point2
    /// The tint at this age, before clamping for display.
    public var color: ColorValue
    /// Scale from the particle's birth size: `1 + sizeDelta * age`.
    public var scale: Double
    /// Seconds since this particle was born.
    public var age: Double
}

/// The inputs of Origami's `builtin.layer.particle`, as a value the renderer can read.
///
/// Origami configures a Core Animation emitter with these settings. Tango evaluates them as
/// a deterministic function of time so playback can be scrubbed, paused and edited. The
/// random variation is a hash of the seed and birth index, not Core Animation's generator.
public struct OrigamiParticleSettings: Codable, Hashable, Sendable {
    /// Stored on the scene object to mark an emitter rendered by this model.
    public static let markerKey = "origamiParticle"
    /// The most copies evaluated at once. Origami has no such cap; this keeps a huge
    /// birthrate and lifetime from stalling a frame.
    public static let mostParticles = 4_000

    public var birthrate: Double
    public var lifetime: Double
    public var velocity: Double
    public var velocityVariance: Double
    public var angle: Double
    public var angleRange: Double
    public var accelerationX: Double
    public var accelerationY: Double
    /// Has no effect, as in Origami; kept so the control and its cable remain editable.
    public var sizeRange: Double
    /// Scale change per second: negative shrinks, positive grows.
    public var sizeDelta: Double
    public var colorStart: ColorValue
    public var colorEnd: ColorValue
    public var randomSeed: Double
    /// Has no effect, as in Origami; kept so the control and its cable remain editable.
    public var scale: Double

    public init(
        birthrate: Double = 50,
        lifetime: Double = 2,
        velocity: Double = 200,
        velocityVariance: Double = 50,
        angle: Double = 90,
        angleRange: Double = 45,
        accelerationX: Double = 0,
        accelerationY: Double = 100,
        sizeRange: Double = 0.5,
        sizeDelta: Double = -0.01,
        colorStart: ColorValue = ColorValue(red: 1, green: 1, blue: 1, alpha: 1),
        colorEnd: ColorValue = ColorValue(red: 0, green: 0, blue: 0, alpha: -1),
        randomSeed: Double = 0,
        scale: Double = 1
    ) {
        self.birthrate = birthrate
        self.lifetime = lifetime
        self.velocity = velocity
        self.velocityVariance = velocityVariance
        self.angle = angle
        self.angleRange = angleRange
        self.accelerationX = accelerationX
        self.accelerationY = accelerationY
        self.sizeRange = sizeRange
        self.sizeDelta = sizeDelta
        self.colorStart = colorStart
        self.colorEnd = colorEnd
        self.randomSeed = randomSeed
        self.scale = scale
    }

    public static let defaults = OrigamiParticleSettings()

    /// A stable text form for passing the settings through the view's scene ports.
    public var encoded: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }

    public init?(encoded: String) {
        guard let data = encoded.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = decoded
    }

    /// Origami converts the seed to an unsigned 32-bit whole number, wrapping negatives.
    public var unsignedSeed: UInt32 {
        guard randomSeed.isFinite else { return 0 }
        let whole = randomSeed.rounded(.towardZero)
        let clamped = min(max(whole, -9_007_199_254_740_992), 9_007_199_254_740_992)
        return UInt32(truncatingIfNeeded: Int64(clamped))
    }

    /// Every particle alive at `time` seconds since the emitter started, oldest first.
    ///
    /// Births are evenly spaced at `1 / birthrate` seconds. Speed and direction vary by up to
    /// `velocityVariance` and `angleRange` on each side, chosen from `randomSeed` and the
    /// particle's birth number. Acceleration is constant, colour and scale change linearly
    /// over the lifetime, and a zero or negative lifetime emits nothing.
    public func particles(at time: Double, limit: Int = OrigamiParticleSettings.mostParticles) -> [OrigamiParticle] {
        guard time.isFinite, time >= 0,
              birthrate.isFinite, birthrate > 0,
              lifetime.isFinite, lifetime > 0,
              limit > 0 else { return [] }
        let rate = min(birthrate, 1_000_000)
        let life = min(lifetime, 86_400)
        let phase = time * rate
        guard phase.isFinite, phase >= 1 else { return [] }
        let latest = phase.rounded(.down)
        let fraction = phase - latest
        let alive = min(limit, max(1, Int(min(1_000_000, (rate * life).rounded(.up)))))
        let seed = unsignedSeed
        var result: [OrigamiParticle] = []
        result.reserveCapacity(alive)
        for offset in 0..<alive {
            let birth = latest - 1 - Double(offset)
            guard birth >= 0 else { break }
            let age = (fraction + Double(offset)) / rate
            guard age >= 0, age < life else { continue }
            let index = Self.index(birth)
            let speed = velocity + (Self.random(seed, index, 0) * 2 - 1) * velocityVariance
            let direction = (angle + (Self.random(seed, index, 1) * 2 - 1) * angleRange) * .pi / 180
            let vx = cos(direction) * speed
            let vy = sin(direction) * speed
            let x = vx * age + 0.5 * accelerationX * age * age
            let y = vy * age + 0.5 * accelerationY * age * age
            let progress = min(max(age / life, 0), 1)
            let color = ColorValue(
                red: colorStart.red + (colorEnd.red - colorStart.red) * progress,
                green: colorStart.green + (colorEnd.green - colorStart.green) * progress,
                blue: colorStart.blue + (colorEnd.blue - colorStart.blue) * progress,
                alpha: colorStart.alpha + (colorEnd.alpha - colorStart.alpha) * progress
            )
            result.append(OrigamiParticle(
                position: Point2(x: x.isFinite ? x : 0, y: y.isFinite ? y : 0),
                color: color,
                scale: 1 + sizeDelta * age,
                age: age
            ))
        }
        return result
    }

    private static func index(_ value: Double) -> UInt64 {
        guard value.isFinite, value >= 0 else { return 0 }
        return UInt64(min(value, 9_007_199_254_740_992))
    }

    /// A number in [0, 1) from the seed, a particle's birth index and a use.
    private static func random(_ seed: UInt32, _ index: UInt64, _ channel: UInt64) -> Double {
        var value = UInt64(seed) &+ index &* 0x9E3779B97F4A7C15 &+ channel &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        value ^= value >> 31
        return Double(value >> 11) / 9_007_199_254_740_992
    }
}

/// An imported particle emitter ready to draw.
public struct OrigamiParticleEmitter: Hashable, Sendable {
    public var object: SceneObject
    public var settings: OrigamiParticleSettings
    public var time: Double
}

public extension SceneUse {
    /// The first Origami particle emitter in the scene, with the settings and time its
    /// cables brought this frame.
    var origamiParticle: OrigamiParticleEmitter? {
        for object in objects where object.values[OrigamiParticleSettings.markerKey] != nil {
            let settings = OrigamiParticleSettings(encoded: object.value("scatterMask").textValue) ?? .defaults
            return OrigamiParticleEmitter(object: object, settings: settings, time: object.number("time"))
        }
        return nil
    }
}
