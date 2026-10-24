import QuartzCore

// MARK: - Levels

/// How strongly each reactive effect applies at one moment, 0...1, after its settings and the mode.
struct ReactiveLevels: Equatable {
    var jitter: Float = 0
    var radiance: Float = 0
    var wave: Float = 0
    var impact: Float = 0
    var shimmer: Float = 0
    /// Center voice-band energy (a proxy for the singer); drives the swell when live audio is measured.
    var vocal: Float = 0

    var settled: Bool { max(jitter, radiance, wave, impact, shimmer, vocal) < 0.002 }

    /// Every effect scaled by `k`: a line's presence as it enters and leaves.
    func scaled(_ k: Float) -> ReactiveLevels {
        ReactiveLevels(jitter: jitter * k, radiance: radiance * k, wave: wave * k, impact: impact * k, shimmer: shimmer * k, vocal: vocal * k)
    }
}

enum LyricReactor {
    /// How far a letter may move, in text sizes, from Jitter, Wave and Impact together: past it, Dynamic scales the
    /// three down together, so a loud passage combines them instead of stacking each at full strength.
    static let motionBudget: Float = 0.16
    /// Each effect's reach at full strength, in text sizes (Impact's punch is a scale).
    static let jitterReach: CGFloat = 0.075, waveReach: CGFloat = 0.17, impactLift: CGFloat = 0.05, impactPunch: CGFloat = 0.15

    /// Dynamic's response to a drive `x` (feature × gain × intensity): follows it when quiet and saturates softly toward 1
    /// instead of clipping, so at high intensity loud and very loud still look different (a clip pinned both at full).
    static func knee(_ x: Float) -> Float { tanh(max(x, 0)) }

    static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// What the effects should be for `f` (nil: no live audio, so nothing audio-driven moves). Unsmoothed.
    static func target(_ f: AudioFeatures?, _ look: ReactiveLook, at host: CFTimeInterval) -> ReactiveLevels {
        guard let f else { return ReactiveLevels() }
        let e = look.effects
        // Nothing moves in silence or while paused.
        let gate = smoothstep(0.02, 0.15, f.level)
        let energy = min(1, 0.6 * f.level + 0.4 * f.low)
        func recovery(_ effect: LyricEffect) -> Double { 3 + 12 * effect.rate }
        var l = ReactiveLevels()
        l.vocal = f.vocal * gate
        switch look.mode {
        case .off:
            return ReactiveLevels()
        case .manual:
            func gain(_ effect: LyricEffect) -> Float { Float(0.4 + 2.4 * effect.sensitivity) }
            func on(_ effect: LyricEffect, _ value: Float) -> Float { effect.enabled ? Float(effect.amount) * min(max(value, 0), 1) : 0 }
            // Jitter only in intense passages: sensitivity lowers how intense they must be.
            let threshold = Float(0.85 - 0.6 * e.jitter.sensitivity)
            l.jitter = on(e.jitter, smoothstep(threshold, threshold + 0.3, energy))
            l.radiance = on(e.radiance, f.level * gain(e.radiance))
            let waveDrive = Float(e.wave.sensitivity)
            let wave: Float = (1 - waveDrive) * 0.35 + waveDrive * energy
            l.wave = on(e.wave, gate * wave)
            l.impact = on(e.impact, f.impact(at: host, recovery: recovery(e.impact)) * gain(e.impact))
            let shimmerDrive = Float(e.shimmer.sensitivity)
            let sparkle: Float = min(1, f.high * gain(e.shimmer))
            let shimmer: Float = (1 - shimmerDrive) * 0.3 + shimmerDrive * sparkle
            l.shimmer = on(e.shimmer, gate * shimmer)
        case .dynamic:
            // From measured features only: loudness, bass, flux, onset rate, high band. No genre or vocal guesses.
            let rhythm = min(1, f.onsetRate / 4)
            var jitter = smoothstep(0.65, 0.95, 0.5 * f.level + 0.5 * f.low) * (0.6 + 0.4 * f.flux)
            var impact = f.impact(at: host, recovery: recovery(e.impact)) * smoothstep(0.35, 0.8, f.level)
            let radiance = gate * (0.15 + 0.85 * pow(f.level, 1.5))
            var wave = rhythm * smoothstep(0.3, 0.7, f.level) * (1 - 0.5 * jitter)
            let shimmer = gate * 0.6 * rhythm * (0.5 + 0.5 * f.high)
            // Intensity drives every effect through the knee: each step up does more, and the top keeps its dynamics.
            let k = Float(look.intensity * 1.5)
            func on(_ effect: LyricEffect, _ value: Float) -> Float { effect.enabled ? Float(effect.amount) * knee(k * value) : 0 }
            l.jitter = on(e.jitter, jitter)
            l.radiance = on(e.radiance, radiance)
            l.wave = on(e.wave, wave)
            l.impact = on(e.impact, impact)
            l.shimmer = on(e.shimmer, shimmer)
            // Motion shares one budget, measured in how far letters actually move, after intensity: loud passages
            // combine the effects instead of running each at full strength at once.
            let reach = l.jitter * Float(jitterReach) + l.wave * Float(waveReach) + l.impact * Float(impactLift)
            if reach > Self.motionBudget {
                let scale = Self.motionBudget / reach
                (l.jitter, l.wave, l.impact) = (l.jitter * scale, l.wave * scale, l.impact * scale)
            }
        }
        return l
    }

    // MARK: Letters

    struct Letter {
        /// The letter's center in the line's coordinates (y up).
        var center: CGPoint
        var row: Int
        /// Index into the line's words, when the line has word timing.
        var word: Int?
    }

    struct Word {
        var start: TimeInterval
        var end: TimeInterval
        var held: Bool
        var row: Int
        var left: CGFloat
        var right: CGFloat
    }

    struct Pose {
        var transform = CATransform3DIdentity
        /// Drawn over its neighbors (a swelling word).
        var raised = false
    }

    /// The glow under a word (`word`) or a row: `left` is its frame's left edge, `anchor` where it swells from.
    struct Halo {
        var row: Int
        var left: CGFloat
        var anchor: CGFloat
        var word: Int?
    }

    struct HaloPose {
        var transform = CATransform3DIdentity
        var glow: Float = 0
        var sheen: Float = 0
        /// Where Shimmer's band is, in the line's coordinates.
        var sheenAt: CGFloat = 0
    }

    /// How far each word swells at song time `song`, 0...1 of Swell Size. With live audio (`vocal` not nil) any word
    /// being sung swells by how much voice-band energy there is; without, only notes the timing says are held.
    static func swells(_ words: [Word], look: LyricLook, song: TimeInterval, vocal: Float?) -> [CGFloat] {
        guard look.sustain, look.swell > 0 else { return words.map { _ in 0 } }
        let release = (0.4 + look.swell) * (0.5 + look.smoothness)
        return words.map { w in
            let duration = max(w.end - w.start, 0.01), t = song - w.start
            guard t >= 0, t < duration + release else { return 0 }
            let weight = min(1, (0.03 + 0.012 * duration) / 0.08)
            let rise = Double(smoothstep(0, Float(duration * 0.7), Float(t)))
            let fall = t <= duration ? 1 : 1 - Double(smoothstep(0, Float(release), Float(t - duration)))
            let drive = vocal.map(Double.init) ?? (w.held ? 1 : 0)
            return CGFloat(weight * rise * fall * drive)
        }
    }

    /// The swell at horizontal position `x` of `row`, for something belonging to `word` (nil: no word): its own word
    /// grows from that word's anchor (scale, lift, and the move that keeps `x` in place relative to the anchor); the
    /// rest of the row moves aside.
    private static func swell(at x: CGFloat, row: Int, word: Int?, words: [Word], swell: [CGFloat], look: LyricLook)
        -> (dx: CGFloat, dy: CGFloat, scale: CGFloat, raised: Bool) {
        let anchor: CGFloat = look.centered ? 0.5 : 0
        var dx: CGFloat = 0, dy: CGFloat = 0, scale: CGFloat = 1, raised = false
        for (w, item) in words.enumerated() where item.row == row && swell[w] > 0 {
            let grow = CGFloat(look.swell) * swell[w], width = item.right - item.left
            if word == w {
                dx += (x - (item.left + width * anchor)) * grow
                dy += look.size * 0.07 * CGFloat(min(1, look.swell / 0.08)) * swell[w]
                scale *= 1 + grow
                raised = true
            } else if x >= item.right {
                dx += width * grow * (1 - anchor)
            } else if x <= item.left {
                dx -= width * grow * anchor
            }
        }
        return (dx, dy, scale, raised)
    }

    /// Every letter's pose: one transform composed from swell, jitter, wave and impact, so no effect overwrites
    /// another.
    static func poses(_ letters: [Letter], words: [Word], look: LyricLook, levels l: ReactiveLevels, song: TimeInterval,
                      vocal: Float?) -> [Pose] {
        let effects = look.reactive?.effects ?? LyricEffects()
        let size = look.size
        let swelling = swells(words, look: look, song: song, vocal: vocal)
        let jitterHz = 2 + 8 * effects.jitter.rate, waveHz = 0.5 + 1.5 * effects.wave.rate
        return letters.enumerated().map { i, letter in
            var (dx, dy, scale, raised) = Self.swell(at: letter.center.x, row: letter.row, word: letter.word, words: words, swell: swelling, look: look)
            var angle: CGFloat = 0
            // Jitter: each letter its own smooth, deterministic path (no random flicker).
            if l.jitter > 0 {
                let h = hash(i), a = CGFloat(l.jitter) * size * jitterReach, t = song * jitterHz * 2 * .pi
                dx += a * CGFloat(0.6 * sin(t + h * 6.28) + 0.4 * sin(t * 1.73 + h * 17))
                dy += a * CGFloat(0.6 * sin(t * 1.21 + h * 11) + 0.4 * sin(t * 2.07 + h * 3))
                angle += CGFloat(l.jitter) * 0.07 * CGFloat(sin(t * 0.87 + h * 23))
            }
            // Wave: a swell of height traveling along the line.
            if l.wave > 0 {
                dy += CGFloat(l.wave) * size * waveReach * CGFloat(sin(song * waveHz * 2 * .pi - Double(letter.center.x / (size * 2.2))))
            }
            // Impact: a punch up and out on each strong transient, recovering at its own speed. On a word already
            // swelling it punches less, so the two never multiply into a jump.
            if l.impact > 0 {
                let swollen = min(1, max(0, (scale - 1) / max(CGFloat(look.swell), 0.01)))
                scale *= 1 + CGFloat(l.impact) * impactPunch * (1 - 0.6 * swollen)
                dy += CGFloat(l.impact) * size * impactLift
            }
            var transform = CATransform3DMakeTranslation(dx, dy, 0)
            if angle != 0 { transform = CATransform3DRotate(transform, angle, 0, 0, 1) }
            if scale != 1 { transform = CATransform3DScale(transform, scale, scale, 1) }
            return Pose(transform: transform, raised: raised)
        }
    }

    /// Every glow's pose: its word's swell; Radiance brightens it with loudness and widens it (spread); Shimmer moves
    /// a soft band of extra glow along the line.
    static func halos(_ halos: [Halo], words: [Word], look: LyricLook, levels l: ReactiveLevels, song: TimeInterval,
                      vocal: Float?, lineWidth: CGFloat) -> [HaloPose] {
        let effects = look.reactive?.effects ?? LyricEffects()
        let swelling = swells(words, look: look, song: song, vocal: vocal)
        let base = Float(look.glow > 0 ? min(1, look.glow * 1.25) : 0)
        let glow = min(1, effects.radiance.enabled ? base * (0.6 + 0.8 * l.radiance) + 0.35 * l.radiance : base)
        let spread = 1 + CGFloat(l.radiance) * 0.4 * CGFloat(effects.radiance.rate)
        let band = look.size * 2.5
        let travel = (song * (0.15 + 0.5 * effects.shimmer.rate)).truncatingRemainder(dividingBy: 1)
        let sheenAt = CGFloat(travel) * (lineWidth + 2 * band) - band
        return halos.map { halo in
            let s = swell(at: halo.anchor, row: halo.row, word: halo.word, words: words, swell: swelling, look: look)
            var transform = CATransform3DMakeTranslation(s.dx, s.dy, 0)
            if s.scale != 1 || spread != 1 { transform = CATransform3DScale(transform, s.scale * spread, s.scale * spread, 1) }
            return HaloPose(transform: transform, glow: glow, sheen: min(1, l.shimmer * 0.8), sheenAt: sheenAt)
        }
    }

    /// 0..<1, fixed per letter index.
    static func hash(_ i: Int) -> Double {
        let x = sin(Double(i) * 12.9898 + 78.233) * 43758.5453
        return x - x.rounded(.down)
    }
}

// MARK: - Mixer

/// Smooths levels over time so effects ease between behaviors instead of jumping. One per feed, shared by every
/// display, so the Lyrics Window and Edge Lyrics move together and a new line doesn't start from rest.
final class ReactiveMixer {
    static let live = ReactiveMixer()
    static let simulated = ReactiveMixer()

    private var last: CFTimeInterval?
    private(set) var levels = ReactiveLevels()

    func update(_ target: ReactiveLevels, at host: CFTimeInterval) -> ReactiveLevels {
        let dt = min(max(host - (last ?? host), 0), 0.1)
        last = host
        guard dt > 0 else { return levels }
        func follow(_ old: Float, _ new: Float, rise: Double, fall: Double) -> Float {
            old + (new - old) * Float(1 - exp(-dt / (new > old ? rise : fall)))
        }
        levels.jitter = follow(levels.jitter, target.jitter, rise: 0.15, fall: 0.4)
        levels.radiance = follow(levels.radiance, target.radiance, rise: 0.1, fall: 0.35)
        levels.wave = follow(levels.wave, target.wave, rise: 0.4, fall: 0.6)
        levels.shimmer = follow(levels.shimmer, target.shimmer, rise: 0.4, fall: 0.6)
        levels.vocal = follow(levels.vocal, target.vocal, rise: 0.06, fall: 0.25)
        // The transient envelope has its own recovery; a short attack keeps its punch without a one-frame jump.
        levels.impact = target.impact > levels.impact ? follow(levels.impact, target.impact, rise: 0.035, fall: 0) : target.impact
        return levels
    }

    func reset() {
        last = nil
        levels = ReactiveLevels()
    }
}
