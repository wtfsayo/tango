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
///
/// A running prototype also carries `emission`, the emitter's recent history. Core Animation
/// samples a cell's settings when it emits a particle: a birthrate that rises starts births
/// from that moment, one that falls to zero lets the particles already out live their
/// lifetime, and other changes reach only particles born after them.
public struct OrigamiParticleSettings: Codable, Hashable, Sendable {
    /// Stored on the scene object to mark an emitter rendered by this model.
    public static let markerKey = "origamiParticle"
    /// The most copies evaluated at once. Origami has no such cap; this keeps a huge
    /// birthrate and lifetime from stalling a frame.
    public static let mostParticles = 4_000
    /// The most stretches of history kept. Past it the oldest go, with their particles; this
    /// bounds the history when the settings change on every frame of a long lifetime.
    public static let mostEmissions = 512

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
    /// What the emitter did since it started, oldest first, on the clock `particles(at:)`
    /// reads. Nil for settings that have always been as they are since time zero.
    public var emission: [OrigamiParticleEmission]?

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
        scale: Double = 1,
        emission: [OrigamiParticleEmission]? = nil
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
        self.emission = emission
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

    /// These settings as they affect a particle once born: everything but the birthrate.
    public var appearance: OrigamiParticleSettings {
        var look = self
        look.birthrate = 0
        look.emission = nil
        return look
    }

    /// Births per second for a birthrate, or zero when it emits nothing.
    private static func rate(_ birthrate: Double) -> Double {
        birthrate.isFinite && birthrate > 0 ? min(birthrate, 1_000_000) : 0
    }

    /// These settings taking effect at `time` on an emitter whose last settings were
    /// `previous`, with the history that carries forward.
    ///
    /// Fractional progress toward the next birth survives a pause. A change at
    /// the moment the last one began replaces it. A clock that went back (a replay) starts
    /// the history over. Stretches whose particles have all died are dropped, and at most
    /// `mostEmissions` are kept.
    public func emitting(after previous: OrigamiParticleSettings?, at time: Double) -> OrigamiParticleSettings {
        var result = self
        result.emission = nil
        guard time.isFinite else { return result }
        let rate = Self.rate(birthrate)
        let look = appearance
        var spans = previous?.emission ?? []
        if let last = spans.last, time < last.start { spans = [] }
        guard let last = spans.last else {
            result.emission = [OrigamiParticleEmission(start: time, births: 0, rate: rate, look: look)]
            return result
        }
        if let previous, previous.birthrate == birthrate, previous.appearance == look { return previous }
        var looks = Self.looks(spans, fallback: previous?.appearance ?? look)
        if time == last.start {
            // The stretch has not emitted yet: it takes the new settings instead.
            spans.removeLast()
            looks.removeLast()
            // Back to what the stretch before it was doing, it is no stretch at all.
            if let before = spans.last, looks.last != look || before.rate != rate {
                spans.append(OrigamiParticleEmission(start: last.start, births: last.births, rate: rate, look: looks.last == look ? nil : look))
                looks.append(look)
            } else if spans.isEmpty {
                spans.append(OrigamiParticleEmission(start: last.start, births: last.births, rate: rate, look: look))
                looks.append(look)
            }
        } else if looks.last != look || last.rate != rate {
            let births = last.births + last.rate * (time - last.start)
            spans.append(OrigamiParticleEmission(
                start: time, births: births.isFinite ? births : last.births, rate: rate,
                look: looks.last == look ? nil : look
            ))
            looks.append(look)
        }
        var drop = 0
        while drop < spans.count - 1 {
            let life = looks[drop].lifetime
            let lasting = life.isFinite && life > 0 ? min(life, 86_400) : 0
            guard time - spans[drop + 1].start >= lasting else { break }
            drop += 1
        }
        drop = max(drop, spans.count - Self.mostEmissions)
        if drop > 0 {
            spans.removeFirst(drop)
            spans[0].look = looks[drop]
        }
        result.emission = spans
        return result
    }

    /// The settings each stretch's particles are born with, filling in the ones it inherits.
    private static func looks(_ spans: [OrigamiParticleEmission], fallback: OrigamiParticleSettings) -> [OrigamiParticleSettings] {
        var current = fallback
        return spans.map { span in
            if let look = span.look { current = look }
            return current
        }
    }

    /// Every particle alive at `time` seconds since the emitter started, youngest first.
    ///
    /// Births are evenly spaced at `1 / birthrate` seconds. Speed and direction vary by up to
    /// `velocityVariance` and `angleRange` on each side, chosen from `randomSeed` and the
    /// particle's birth number. Acceleration is constant, colour and scale change linearly
    /// over the lifetime, and a zero or negative lifetime emits nothing. With `emission`,
    /// each particle is born when its stretch's birthrate reaches it and keeps that
    /// stretch's settings for its whole life.
    public func particles(at time: Double, limit: Int = OrigamiParticleSettings.mostParticles) -> [OrigamiParticle] {
        if let emission, !emission.isEmpty {
            return Self.particles(of: emission, at: time, limit: limit, fallback: appearance)
        }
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
            result.append(particle(index: Self.index(birth), age: age, life: life, seed: seed))
        }
        return result
    }

    /// The particles of an emitter's history alive at `time`, youngest first.
    private static func particles(
        of spans: [OrigamiParticleEmission], at time: Double, limit: Int, fallback: OrigamiParticleSettings
    ) -> [OrigamiParticle] {
        guard time.isFinite, limit > 0 else { return [] }
        let looks = Self.looks(spans, fallback: fallback)
        var result: [OrigamiParticle] = []
        for index in spans.indices.reversed() where result.count < limit {
            let span = spans[index]
            let look = looks[index]
            let rate = Self.rate(span.rate)
            guard rate > 0, span.start.isFinite, span.births.isFinite, span.births >= 0,
                  look.lifetime.isFinite, look.lifetime > 0 else { continue }
            let life = min(look.lifetime, 86_400)
            let end = index + 1 < spans.count ? min(spans[index + 1].start, time) : time
            // A stretch that ended a lifetime ago has nothing left; one not begun, nothing yet.
            guard end > span.start, time - end < life else { continue }
            let reached = span.births + rate * (end - span.start)
            guard reached.isFinite else { continue }
            let first = span.births.rounded(.down) + 1
            let seed = look.unsignedSeed
            var count = reached.rounded(.down)
            while count >= first, result.count < limit {
                // Birth number `count` came when the stretch's births reached it.
                let age = (reached - count) / rate + (time - end)
                guard age < life else { break }
                result.append(look.particle(index: Self.index(count - 1), age: age, life: life, seed: seed))
                count -= 1
            }
        }
        return result
    }

    /// Birth number `index` at `age` seconds, moving and fading as these settings say.
    private func particle(index: UInt64, age: Double, life: Double, seed: UInt32) -> OrigamiParticle {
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
        return OrigamiParticle(
            position: Point2(x: x.isFinite ? x : 0, y: y.isFinite ? y : 0),
            color: color,
            scale: 1 + sizeDelta * age,
            age: age
        )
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

/// A stretch of an emitter's life with one birthrate and one set of particle settings.
public struct OrigamiParticleEmission: Codable, Hashable, Sendable {
    /// Clock seconds when the stretch began.
    public var start: Double
    /// Births counted before `start`, with the fraction toward the next.
    public var births: Double
    /// Births per second through the stretch; zero emits nothing.
    public var rate: Double
    /// The `appearance` particles born in the stretch keep; nil keeps the previous stretch's.
    public var look: OrigamiParticleSettings?

    public init(start: Double, births: Double, rate: Double, look: OrigamiParticleSettings? = nil) {
        self.start = start
        self.births = births
        self.rate = rate
        self.look = look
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
