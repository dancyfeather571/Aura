import Accelerate
import AppKit
import CoreAudio
import os

// MARK: - Features

/// What the music sounds like at one moment, measured from the player's audio. Every level is 0...1 relative to the
/// song's own recent loudest, so a quiet master and a loud one react alike. None of it says what an instrument or the
/// voice is doing: `vocal` is only energy in the voice's frequency band that sits in the center of the stereo image,
/// where lead vocals usually are (and so are kick, snare and bass).
struct AudioFeatures: Equatable {
    /// Overall loudness (RMS, 24 dB below the recent peak = 0).
    var level: Float = 0
    /// Below 200 Hz: kick and bass.
    var low: Float = 0
    /// 200 Hz to 2 kHz.
    var mid: Float = 0
    /// 2 to 10 kHz: cymbals, sibilance, air.
    var high: Float = 0
    /// Spectral flux: how much the spectrum just changed (0 = steady, 1 = the recent biggest change).
    var flux: Float = 0
    /// Center-panned energy in the voice's band (250 Hz to 3.5 kHz). A proxy for the singer, never proof.
    var vocal: Float = 0
    /// Onsets (sudden rises in flux) per second over the last 4 s.
    var onsetRate: Float = 0
    /// When the latest onset is heard (host seconds, `CACurrentMediaTime`'s clock) and how strong it was.
    var onsetTime: CFTimeInterval = -.infinity
    var onsetStrength: Float = 0
    /// When this moment reaches the listener's ears (host seconds).
    var heard: CFTimeInterval = 0

    static let silent = AudioFeatures()

    /// A transient's envelope at `time`: jumps to its strength at the onset, then decays at `recovery` per second.
    func impact(at time: CFTimeInterval, recovery: Double) -> Float {
        let age = time - onsetTime
        guard age >= 0, age < 3 else { return 0 }
        return onsetStrength * Float(exp(-age * recovery))
    }
}

// MARK: - Analyzer

/// Turns stereo audio into `AudioFeatures`, a hop at a time. Pure DSP with vDSP: no allocation-heavy work, no models.
final class AudioFeatureAnalyzer {
    static let size = 1024
    static let hop = 512

    let sampleRate: Double
    private let dft: vDSP.DiscreteFourierTransform<Float>
    private let window: [Float]
    private var left: [Float] = []
    private var right: [Float] = []
    private var previous: [Float]
    private var features = AudioFeatures()
    private var onsets: [CFTimeInterval] = []
    private var recentFlux: [Float] = []
    private var lastOnset: CFTimeInterval = -.infinity
    /// The song's recent loudest, per measure; each decays over ~10 s so a quiet passage after a loud one still moves.
    private var peaks = [String: Float]()
    private let decay: Float
    private let bins: (low: Range<Int>, mid: Range<Int>, high: Range<Int>, vocal: Range<Int>)

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        dft = try! vDSP.DiscreteFourierTransform(count: Self.size, direction: .forward, transformType: .complexReal, ofType: Float.self)
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: Self.size, isHalfWindow: false)
        previous = [Float](repeating: 0, count: Self.size / 2)
        decay = Float(exp(-Double(Self.hop) / (sampleRate * 10)))
        let bin = { (hz: Double) in min(Self.size / 2, max(1, Int((hz / sampleRate * Double(Self.size)).rounded()))) }
        bins = (bin(20)..<bin(200), bin(200)..<bin(2000), bin(2000)..<bin(10_000), bin(250)..<bin(3500))
    }

    /// Adds samples; returns the features of every hop completed, `heard` placed by `heardEnd`: when the last sample
    /// given reaches the listener.
    func process(left l: UnsafeBufferPointer<Float>, right r: UnsafeBufferPointer<Float>, heardEnd: CFTimeInterval) -> [AudioFeatures] {
        left.append(contentsOf: l)
        right.append(contentsOf: r)
        var out: [AudioFeatures] = []
        while left.count >= Self.size {
            // The hop's end sample, relative to the newest sample given.
            let behind = Double(left.count - Self.size) / sampleRate
            out.append(analyze(heard: heardEnd - behind))
            left.removeFirst(Self.hop)
            right.removeFirst(Self.hop)
        }
        return out
    }

    private func analyze(heard: CFTimeInterval) -> AudioFeatures {
        let n = Self.size
        let l = left[0..<n], r = right[0..<n]
        let mid = vDSP.multiply(vDSP.multiply(0.5, vDSP.add(l, r)), window)
        let side = vDSP.multiply(vDSP.multiply(0.5, vDSP.subtract(l, r)), window)
        let midPower = power(mid), sidePower = power(side)
        let magnitudes = vForce.sqrt(midPower)

        let rms = vDSP.rootMeanSquare(vDSP.multiply(0.5, vDSP.add(l, r)))
        func band(_ p: [Float], _ range: Range<Int>) -> Float { range.isEmpty ? 0 : vDSP.sum(p[range]) }
        // Below about -70 dBFS is silence (or a muted tap): no movement at all.
        let silent = rms < 3e-4
        var f = features
        f.heard = heard
        // Bands share one reference, the recent loudest band, so they can be compared with each other.
        let low = band(midPower, bins.low).squareRoot(), middle = band(midPower, bins.mid).squareRoot()
        let high = band(midPower, bins.high).squareRoot(), voice = band(midPower, bins.vocal).squareRoot()
        let reference = track("bands", max(low, middle, high))
        let target = AudioFeatures(
            level: silent ? 0 : relative("level", rms),
            low: silent ? 0 : decibels(low, reference),
            mid: silent ? 0 : decibels(middle, reference),
            high: silent ? 0 : decibels(high, reference))
        // Fast attack, slower release: punchy but not flickering.
        func follow(_ old: Float, _ new: Float) -> Float { old + (new - old) * (new > old ? 0.6 : 0.12) }
        f.level = follow(f.level, target.level)
        f.low = follow(f.low, target.low)
        f.mid = follow(f.mid, target.mid)
        f.high = follow(f.high, target.high)

        // Flux on log magnitudes, rising energy only.
        let logs = vForce.log(vDSP.add(1, vDSP.multiply(100, magnitudes)))
        let rise = vDSP.clip(vDSP.subtract(logs, previous), to: 0...Float.greatestFiniteMagnitude)
        previous = logs
        let flux = silent ? 0 : normalized("flux", vDSP.sum(rise))
        f.flux = follow(f.flux, flux)

        // Center-panned vocal-band energy: what's in the middle and not also in the sides.
        let center = band(midPower, bins.vocal), sides = band(sidePower, bins.vocal)
        let centered = center > 0 ? max(0, center - sides) / center : 0
        let vocal = silent ? 0 : decibels(voice, reference) * centered
        f.vocal = follow(f.vocal, vocal)

        // An onset: flux well above its recent average, not too soon after the last one, and loud enough to matter.
        recentFlux.append(flux)
        if recentFlux.count > 16 { recentFlux.removeFirst() }
        let average = vDSP.mean(recentFlux)
        if flux > 0.3, flux > average * 1.5 + 0.1, heard - lastOnset > 0.12, target.level > 0.25 {
            lastOnset = heard
            onsets.append(heard)
            f.onsetTime = heard
            f.onsetStrength = min(1, flux)
        }
        onsets.removeAll { heard - $0 > 4 }
        f.onsetRate = Float(onsets.count) / 4
        features = f
        return f
    }

    private func power(_ samples: [Float]) -> [Float] {
        let evens = stride(from: 0, to: samples.count, by: 2).map { samples[$0] }
        let odds = stride(from: 1, to: samples.count, by: 2).map { samples[$0] }
        let (re, im) = dft.transform(real: evens, imaginary: odds)
        var p = vDSP.add(vDSP.square(re), vDSP.square(im))
        p[0] = re[0] * re[0] // the packed Nyquist term isn't part of bin 0
        return p
    }

    /// `value` in dB against its own recent peak: 0 at 24 dB below it, 1 at it.
    private func relative(_ key: String, _ value: Float) -> Float { decibels(value, track(key, value)) }

    private func decibels(_ value: Float, _ reference: Float) -> Float {
        guard value > 0, reference > 0 else { return 0 }
        return min(max(1 + 20 * log10(value / reference) / 24, 0), 1)
    }

    /// `value` as a share of the recent peak.
    private func normalized(_ key: String, _ value: Float) -> Float {
        let peak = track(key, value)
        return peak > 0 ? min(value / peak, 1) : 0
    }

    private func track(_ key: String, _ value: Float) -> Float {
        let peak = max(value, (peaks[key] ?? 0) * decay)
        peaks[key] = peak
        return peak
    }
}

// MARK: - Simulated

/// Made-up features following a 24 s script (quiet verse, build, loud chorus at 120 bpm, a held note), for the
/// settings preview and for trying the effects without music. Never shown as live audio.
enum SimulatedAudio {
    static let loop = 24.0

    static func features(song time: TimeInterval, host: CFTimeInterval) -> AudioFeatures {
        let t = time.truncatingRemainder(dividingBy: loop), beat = 0.5
        let section: (level: Float, low: Float, rate: Float, onsets: Bool)
        switch t {
        case ..<6: section = (0.3, 0.2, 0, false) // quiet
        case ..<10: section = (0.3 + Float(t - 6) * 0.12, 0.5, 2, true) // build
        case ..<18: section = (0.95, 0.95, 4, true) // loud, aggressive
        default: section = (0.6, 0.3, 0, false) // sustained
        }
        let sinceBeat = t.truncatingRemainder(dividingBy: beat)
        let pulse = section.onsets ? Float(exp(-sinceBeat * 8)) : 0
        var f = AudioFeatures()
        f.level = min(1, section.level + 0.05 * pulse)
        f.low = min(1, section.low * (0.6 + 0.4 * pulse))
        f.mid = section.level * 0.8
        f.high = section.onsets ? 0.4 + 0.4 * pulse : 0.2
        f.flux = section.onsets ? 0.2 + 0.7 * pulse : 0.05
        f.vocal = t >= 18 ? 0.8 : section.level * 0.6
        f.onsetRate = section.rate
        if section.onsets {
            f.onsetTime = host - sinceBeat
            f.onsetStrength = t >= 10 ? 1 : 0.6
        }
        f.heard = host
        return f
    }
}

// MARK: - Capture

/// Listens to one app's audio output through a Core Audio process tap (macOS 14.2+, "System Audio Recording"
/// permission), analyzes it in memory and keeps only the last second of features. No microphone, no other apps, no
/// audio kept, written or sent: samples are dropped as soon as each hop is analyzed.
final class LyricAudioCapture {
    enum Failure: Error, Equatable {
        case unsupported
        case noAudioProcess
        case tap(OSStatus)
        case device(OSStatus)
    }

    let bundleID: String
    /// Features by the time they're heard, oldest first; at most ~1 s.
    private let recent = OSAllocatedUnfairLock(initialState: [AudioFeatures]())
    private let queue = DispatchQueue(label: "com.alemartinez.Auralis.lyric-audio", qos: .userInteractive)
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private var analyzer: AudioFeatureAnalyzer?
    private var interleaved = true
    private var channels = 2
    /// Measured: what's tapped reaches the listener after the output device's latency.
    private(set) var outputLatency: TimeInterval = 0
    /// Measured: from a buffer's capture time to its features being ready (running average, seconds).
    private let lag = OSAllocatedUnfairLock(initialState: (average: 0.0, count: 0, digitalSilence: 0.0))

    init(bundleID: String) { self.bundleID = bundleID }

    func start() throws {
        guard #available(macOS 14.2, *) else { throw Failure.unsupported }
        let processes = Self.processes(bundleID)
        guard !processes.isEmpty else { throw Failure.noAudioProcess }
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.name = "Auralis lyrics"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr else { throw Failure.tap(status) }
        guard let format = Self.read(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription()) else { stop(); throw Failure.tap(-1) }
        channels = Int(format.mChannelsPerFrame)
        interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        analyzer = AudioFeatureAnalyzer(sampleRate: format.mSampleRate)
        outputLatency = Self.outputLatency()
        // Only the tap: no sub-devices, so no input device (and no microphone) can be part of it.
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Auralis lyrics",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [] as [Any],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        status = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &aggregate)
        guard status == noErr else { stop(); throw Failure.device(status) }
        status = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, queue) { [weak self] _, input, inputTime, _, _ in
            self?.receive(input, at: inputTime.pointee)
        }
        guard status == noErr else { stop(); throw Failure.device(status) }
        status = AudioDeviceStart(aggregate, proc)
        guard status == noErr else { stop(); throw Failure.device(status) }
    }

    func stop() {
        if aggregate != kAudioObjectUnknown {
            if let proc {
                AudioDeviceStop(aggregate, proc)
                AudioDeviceDestroyIOProcID(aggregate, proc)
            }
            AudioHardwareDestroyAggregateDevice(aggregate)
        }
        if tap != kAudioObjectUnknown, #available(macOS 14.2, *) { AudioHardwareDestroyProcessTap(tap) }
        proc = nil
        aggregate = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
        recent.withLock { $0 = [] }
    }

    deinit { stop() }

    /// The features being heard at host time `time`, or nil when nothing recent has been measured.
    func features(at time: CFTimeInterval) -> AudioFeatures? {
        recent.withLock { list in
            // Measured ahead of being heard: wait for it. Behind by more than a moment: capture stalled.
            guard let f = list.last(where: { $0.heard <= time }) ?? list.first, abs(f.heard - time) < 0.3 else { return nil }
            return f
        }
    }

    /// Capture-to-analysis lag (seconds, averaged) and how long the tap has delivered nothing but exact zeros.
    var measurements: (analysisLag: TimeInterval, digitalSilence: TimeInterval) {
        lag.withLock { ($0.average, $0.digitalSilence) }
    }

    private func receive(_ input: UnsafePointer<AudioBufferList>, at time: AudioTimeStamp) {
        guard let analyzer else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = buffers.first, let data = first.mData else { return }
        let floats = data.assumingMemoryBound(to: Float.self)
        let frames: Int
        var left: [Float], right: [Float]
        if interleaved {
            frames = Int(first.mDataByteSize) / (4 * max(channels, 1))
            left = (0..<frames).map { floats[$0 * channels] }
            right = channels > 1 ? (0..<frames).map { floats[$0 * channels + 1] } : left
        } else {
            frames = Int(first.mDataByteSize) / 4
            left = Array(UnsafeBufferPointer(start: floats, count: frames))
            right = buffers.count > 1 ? Array(UnsafeBufferPointer(start: buffers[1].mData!.assumingMemoryBound(to: Float.self), count: frames)) : left
        }
        let captured = Self.seconds(hostTime: time.mHostTime)
        let duration = Double(frames) / analyzer.sampleRate
        let zeros = vDSP.maximumMagnitude(left) == 0 && vDSP.maximumMagnitude(right) == 0
        let heardEnd = captured + duration + outputLatency
        let new = left.withUnsafeBufferPointer { l in right.withUnsafeBufferPointer { r in analyzer.process(left: l, right: r, heardEnd: heardEnd) } }
        let done = CACurrentMediaTime()
        lag.withLock {
            $0.count = min($0.count + 1, 200)
            $0.average += ((done - captured - duration) - $0.average) / Double($0.count)
            $0.digitalSilence = zeros ? $0.digitalSilence + duration : 0
        }
        guard !new.isEmpty else { return }
        recent.withLock { list in
            list.append(contentsOf: new)
            if let newest = list.last?.heard { list.removeAll { newest - $0.heard > 1 } }
        }
    }

    // MARK: Core Audio

    static func processes(_ bundleID: String) -> [AudioObjectID] {
        readArray(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList).filter { process in
            (read(process, kAudioProcessPropertyBundleID, "" as CFString) as String?)?.hasPrefix(bundleID) == true
        }
    }

    /// The default output device's reported latency plus safety offset, in seconds (Bluetooth devices often report
    /// less than they add).
    static func outputLatency() -> TimeInterval {
        let device = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)) ?? 0
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyLatency, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var latency: UInt32 = 0, safety: UInt32 = 0, size = UInt32(4)
        AudioObjectGetPropertyData(device, &a, 0, nil, &size, &latency)
        a.mSelector = kAudioDevicePropertySafetyOffset
        AudioObjectGetPropertyData(device, &a, 0, nil, &size, &safety)
        let rate = read(device, kAudioDevicePropertyNominalSampleRate, Float64(0)) ?? 48_000
        return Double(latency + safety) / max(rate, 1)
    }

    static func seconds(hostTime: UInt64) -> CFTimeInterval { Double(AudioConvertHostTimeToNanos(hostTime)) / 1e9 }

    private static func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
        var a = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size), value = initial
        return AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func readArray(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var a = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        return AudioObjectGetPropertyData(object, &a, 0, nil, &size, &ids) == noErr ? ids : []
    }
}

// MARK: - Shared

/// The one place lyric displays get audio features from. Capture runs only while some lyric line with reactive effects
/// is being sung and playing (`want`), for that song's app only, and stops a few seconds after the last one lets go.
@Observable
final class LyricAudio {
    static let shared = LyricAudio()

    enum Status: Equatable {
        /// Nothing needs audio.
        case idle
        /// Measuring `app`'s audio.
        case live(app: String)
        /// Capture couldn't start or isn't receiving anything; effects aren't reacting.
        case inactive(String)
    }

    private(set) var status = Status.idle
    @ObservationIgnored private var capture: LyricAudioCapture?
    @ObservationIgnored private var holders: [ObjectIdentifier: (bundleID: String, app: String)] = [:]
    @ObservationIgnored private var stopTimer: Timer?
    @ObservationIgnored private var retry: (bundleID: String, at: Date)?
    @ObservationIgnored private var silenceCheck: Timer?
    @ObservationIgnored private let log = Logger(subsystem: "com.alemartinez.Auralis", category: "LyricAudio")

    /// `holder` (a line being sung) wants live features for `bundleID`'s audio.
    func want(_ holder: AnyObject, bundleID: String, app: String) {
        holders[ObjectIdentifier(holder)] = (bundleID, app)
        stopTimer?.invalidate()
        stopTimer = nil
        if capture?.bundleID == bundleID { return }
        // Don't hammer a capture that just failed: one attempt per app every few seconds.
        if let retry, retry.bundleID == bundleID, Date().timeIntervalSince(retry.at) < 5 { return }
        start(bundleID, app: app)
    }

    func release(_ holder: AnyObject) {
        holders[ObjectIdentifier(holder)] = nil
        guard holders.isEmpty, stopTimer == nil else { return }
        // Lines hand over to each other, and pauses are often brief: wait before tearing capture down.
        stopTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in self?.stopAll() }
    }

    /// Cost of posing reactive lines on the main thread: frames posed and the time they took (numbers only).
    @ObservationIgnored private(set) var frames = 0
    @ObservationIgnored private(set) var frameTime: TimeInterval = 0

    func posed(in seconds: TimeInterval) {
        frames += 1
        frameTime += seconds
    }

    var summary: String {
        var parts: [String] = []
        switch status {
        case .idle: parts.append("Not listening.")
        case .live(let app): parts.append("Listening to \(app).")
        case .inactive(let reason): parts.append("Inactive: \(reason)")
        }
        if let m = measurements {
            parts.append(String(format: "Output latency %.1f ms (device-reported), analysis lag %.1f ms.", m.outputLatency * 1000, m.analysisLag * 1000))
        }
        if frames > 0 {
            parts.append(String(format: "%d frames posed, %.3f ms each on average.", frames, frameTime / Double(frames) * 1000))
        }
        return parts.joined(separator: " ")
    }

    /// Live features heard at `time`, or nil (capture off, failed, or silent).
    func features(at time: CFTimeInterval) -> AudioFeatures? { capture?.features(at: time) }

    var measurements: (outputLatency: TimeInterval, analysisLag: TimeInterval)? {
        capture.map { ($0.outputLatency, $0.measurements.analysisLag) }
    }

    private func start(_ bundleID: String, app: String) {
        capture?.stop()
        capture = nil
        let new = LyricAudioCapture(bundleID: bundleID)
        do {
            try new.start()
            capture = new
            retry = nil
            status = .live(app: app)
            log.info("capture started for \(bundleID, privacy: .public); output latency \(new.outputLatency * 1000, format: .fixed(precision: 1), privacy: .public) ms")
            watchForSilence(app: app)
        } catch {
            retry = (bundleID, Date())
            status = .inactive(Self.explain(error, app: app))
            log.error("capture failed for \(bundleID, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    /// A tap the user hasn't allowed delivers exact zeros rather than failing; so does a muted or stalled one.
    private func watchForSilence(app: String) {
        silenceCheck?.invalidate()
        silenceCheck = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, let capture = self.capture else { return }
            let silent = capture.measurements.digitalSilence > 3
            let next: Status = silent ? .inactive("No sound is reaching Auralis from \(app). If you didn't allow it, turn on Auralis in System Settings › Privacy & Security › Screen & System Audio Recording.") : .live(app: app)
            if next != self.status { self.status = next }
        }
    }

    private func stopAll() {
        stopTimer = nil
        silenceCheck?.invalidate()
        silenceCheck = nil
        capture?.stop()
        capture = nil
        status = .idle
        log.info("capture stopped")
    }

    static func explain(_ error: Error, app: String) -> String {
        switch error as? LyricAudioCapture.Failure {
        case .unsupported: return "Listening to the music needs macOS 14.2 or later."
        case .noAudioProcess: return "\(app) isn't playing any audio Auralis can listen to yet."
        case .tap(let status): return "macOS didn't allow listening to \(app) (error \(status)). Check System Settings › Privacy & Security › Screen & System Audio Recording."
        case .device(let status): return "Couldn't start listening to \(app) (error \(status))."
        case nil: return error.localizedDescription
        }
    }
}
