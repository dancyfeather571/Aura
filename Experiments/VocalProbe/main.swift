// VocalProbe: an isolated experiment, not part of Auralis. Taps one app's audio output with a Core Audio process tap
// (System Audio Recording permission), analyzes it in memory and prints numbers only. No audio is written, kept past
// the current analysis window, or sent anywhere.
//
//   open build/VocalProbe.app --args -target com.apple.Music -seconds 60 -out /path/rows.tsv
//
// Two signals, neither a volume meter:
// - SoundAnalysis' built-in classifier: confidence that the last 1 s contains "singing".
// - YIN pitch on the center (mid) channel, where lead vocals usually sit: is there one stable fundamental?
// A held note = singing confidence ≥ 0.5 and a voiced, stable pitch (within ±50 cents) for at least 0.4 s.

import AVFoundation
import CoreAudio
import Foundation
import SoundAnalysis

let defaults = UserDefaults.standard
let target = defaults.string(forKey: "target") ?? "com.apple.Music"
let seconds = defaults.double(forKey: "seconds") > 0 ? defaults.double(forKey: "seconds") : 60
let outPath = defaults.string(forKey: "out") ?? NSTemporaryDirectory() + "vocalprobe.tsv"
var report = ""
func say(_ line: String) { print(line); report += line + "\n" }
func finish(_ code: Int32) -> Never {
    try? report.write(toFile: outPath, atomically: true, encoding: .utf8)
    exit(code)
}

// MARK: Core Audio helpers

func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}

func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
    var a = address(selector), size = UInt32(MemoryLayout<T>.size), value = initial
    return AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr ? value : nil
}

func readArray(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
    var a = address(selector), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(object, &a, 0, nil, &size) == noErr else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    return AudioObjectGetPropertyData(object, &a, 0, nil, &size, &ids) == noErr ? ids : []
}

func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    read(object, selector, "" as CFString).map { $0 as String }
}

// MARK: Find the app's audio processes

let processes = readArray(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
var targets: [AudioObjectID] = []
for process in processes {
    guard let bundle = string(process, kAudioProcessPropertyBundleID), !bundle.isEmpty else { continue }
    let output = read(process, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0
    if output != 0 { say("# audio output running: \(bundle)") }
    if bundle.hasPrefix(target) { targets.append(process) }
}
guard !targets.isEmpty else { say("# no audio process for \(target)"); finish(1) }

// MARK: Tap it

let description = CATapDescription(stereoMixdownOfProcesses: targets)
description.uuid = UUID()
description.name = "VocalProbe"
description.isPrivate = true
description.muteBehavior = .unmuted
var tap = AudioObjectID(kAudioObjectUnknown)
let tapStatus = AudioHardwareCreateProcessTap(description, &tap)
guard tapStatus == noErr else { say("# tap failed: \(tapStatus) (permission denied or unsupported)"); finish(1) }
guard var format = read(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription()) else { say("# no tap format"); finish(1) }
let rate = format.mSampleRate
let channels = Int(format.mChannelsPerFrame)
let interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
say("# tap format: \(Int(rate)) Hz, \(channels) ch, \(interleaved ? "interleaved" : "planar") float32")

let outputDevice = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultSystemOutputDevice, AudioObjectID(0)) ?? 0
let outputUID = string(outputDevice, kAudioDevicePropertyDeviceUID) ?? ""
let aggregateDescription: [String: Any] = [
    kAudioAggregateDeviceNameKey: "VocalProbe",
    kAudioAggregateDeviceUIDKey: UUID().uuidString,
    kAudioAggregateDeviceMainSubDeviceKey: outputUID,
    kAudioAggregateDeviceIsPrivateKey: true,
    kAudioAggregateDeviceIsStackedKey: false,
    kAudioAggregateDeviceTapAutoStartKey: true,
    kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
    kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]],
]
var aggregate = AudioObjectID(kAudioObjectUnknown)
guard AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &aggregate) == noErr else { say("# aggregate failed"); finish(1) }
let outputLatency = (read(outputDevice, kAudioDevicePropertyLatency, UInt32(0)) ?? 0) + (read(outputDevice, kAudioDevicePropertySafetyOffset, UInt32(0)) ?? 0)
say("# output device latency+safety: \(String(format: "%.1f", Double(outputLatency) / rate * 1000)) ms (what's heard trails what's tapped by about this)")

// MARK: Analysis

/// 16 kHz mono mid channel for pitch; the classifier gets the same.
let analysisRate = 16_000.0
let decimate = max(1, Int((rate / analysisRate).rounded()))
let monoFormat = AVAudioFormat(standardFormatWithSampleRate: rate / Double(decimate), channels: 1)!
let analyzer = SNAudioStreamAnalyzer(format: monoFormat)

final class SingingObserver: NSObject, SNResultsObserving {
    var singing = 0.0
    var music = 0.0
    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        singing = result.classification(forIdentifier: "singing")?.confidence ?? 0
        music = result.classification(forIdentifier: "music")?.confidence ?? 0
    }
}
let observer = SingingObserver()
do {
    let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
    say("# classifier knows 'singing': \(request.knownClassifications.contains("singing")), window constraint: \(request.windowDurationConstraint)")
    request.windowDuration = CMTime(seconds: 1.0, preferredTimescale: 16_000)
    request.overlapFactor = 0.75
    try analyzer.add(request, withObserver: observer)
} catch { say("# classifier unavailable: \(error)"); finish(1) }

/// YIN: the fundamental of `frame` in Hz and its clarity (1 = perfectly periodic), or nil when unvoiced.
func yin(_ frame: [Float], sampleRate: Double) -> (f0: Double, clarity: Double)? {
    let half = frame.count / 2, minTau = Int(sampleRate / 1000), maxTau = min(half - 1, Int(sampleRate / 80))
    var d = [Float](repeating: 0, count: maxTau + 1)
    for tau in 1...maxTau {
        var sum: Float = 0
        for i in 0..<half { let x = frame[i] - frame[i + tau]; sum += x * x }
        d[tau] = sum
    }
    var running: Float = 0
    var cmnd = [Float](repeating: 1, count: maxTau + 1)
    for tau in 1...maxTau { running += d[tau]; cmnd[tau] = running > 0 ? d[tau] * Float(tau) / running : 1 }
    var tau = minTau
    while tau < maxTau {
        if cmnd[tau] < 0.2 {
            while tau + 1 < maxTau && cmnd[tau + 1] < cmnd[tau] { tau += 1 }
            let (a, b, c) = (cmnd[tau - 1], cmnd[tau], cmnd[tau + 1])
            let shift = (a - c) / (2 * (a - 2 * b + c))
            return (sampleRate / (Double(tau) + Double(shift.isFinite ? shift : 0)), Double(1 - b))
        }
        tau += 1
    }
    return nil
}

let queue = DispatchQueue(label: "VocalProbe.analysis")
var pending: [Float] = []
var framePosition: AVAudioFramePosition = 0
var pitches: [(time: Double, f0: Double?)] = []
var started = Date()
var heldStart: Double?
var heldPitches: [Double] = []
let frameSize = 1024, hop = 256
var pitchWork = 0.0

say("time_s\tsinging\tmusic\tvoiced\tf0_hz\tstable")
func analyze(_ mono: [Float]) {
    // Classifier.
    let buffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(mono.count))!
    buffer.frameLength = AVAudioFrameCount(mono.count)
    mono.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: mono.count) }
    analyzer.analyze(buffer, atAudioFramePosition: framePosition)
    framePosition += AVAudioFramePosition(mono.count)
    // Pitch, hop by hop.
    pending += mono
    let sr = monoFormat.sampleRate
    let clock = Date()
    while pending.count >= frameSize {
        let time = Date().timeIntervalSince(started) - Double(pending.count) / sr
        pitches.append((time, yin(Array(pending[0..<frameSize]), sampleRate: sr)?.f0))
        pending.removeFirst(hop)
    }
    pitchWork += Date().timeIntervalSince(clock)
}

/// Every 0.25 s: one row, and the held-note state machine.
func tick() {
    let now = Date().timeIntervalSince(started)
    let recent = pitches.filter { $0.time > now - 0.4 }
    let voiced = recent.compactMap(\.f0)
    let voicedShare = recent.isEmpty ? 0 : Double(voiced.count) / Double(recent.count)
    let median = voiced.sorted().dropFirst(voiced.count / 2).first
    // Stable: most voiced frames within ±50 cents of the median.
    let stable = median.map { m in voiced.filter { abs(1200 * log2($0 / m)) < 50 }.count >= max(8, recent.count * 6 / 10) } ?? false
    pitches.removeAll { $0.time < now - 2 }
    let holding = observer.singing >= 0.5 && stable
    if holding {
        if heldStart == nil { heldStart = now - 0.4 }
        if let median { heldPitches.append(median) }
    } else if let start = heldStart {
        let duration = now - start
        if duration >= 0.4 {
            let f0 = heldPitches.sorted()[heldPitches.count / 2]
            say(String(format: "# held note: %.2f-%.2f s (%.2f s), ~%.0f Hz", start, now, duration, f0))
        }
        heldStart = nil
        heldPitches = []
    }
    say(String(format: "%.2f\t%.2f\t%.2f\t%.2f\t%.0f\t%d", now, observer.singing, observer.music, voicedShare, median ?? 0, stable ? 1 : 0))
}

// MARK: Run

var procID: AudioDeviceIOProcID?
let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregate, queue) { _, input, _, _, _ in
    let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
    guard let first = buffers.first, let data = first.mData else { return }
    var mono: [Float] = []
    if interleaved {
        let samples = data.assumingMemoryBound(to: Float.self)
        let frames = Int(first.mDataByteSize) / (4 * channels)
        mono.reserveCapacity(frames / decimate)
        var i = 0
        while i + decimate <= frames {
            var sum: Float = 0
            for k in 0..<decimate { for c in 0..<min(channels, 2) { sum += samples[(i + k) * channels + c] } }
            mono.append(sum / Float(decimate * min(channels, 2)))
            i += decimate
        }
    } else {
        let left = data.assumingMemoryBound(to: Float.self)
        let right = buffers.count > 1 ? buffers[1].mData!.assumingMemoryBound(to: Float.self) : left
        let frames = Int(first.mDataByteSize) / 4
        var i = 0
        while i + decimate <= frames {
            var sum: Float = 0
            for k in 0..<decimate { sum += left[i + k] + right[i + k] }
            mono.append(sum / Float(decimate * 2))
            i += decimate
        }
    }
    analyze(mono)
}
guard status == noErr, AudioDeviceStart(aggregate, procID) == noErr else { say("# could not start capture"); finish(1) }
started = Date()
say(String(format: "# capture started at wall %.3f", started.timeIntervalSince1970))
let timer = DispatchSource.makeTimerSource(queue: queue)
timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
timer.setEventHandler(handler: tick)
timer.resume()
DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
    queue.sync {
        timer.cancel()
        AudioDeviceStop(aggregate, procID)
        AudioDeviceDestroyIOProcID(aggregate, procID!)
        AudioHardwareDestroyAggregateDevice(aggregate)
        AudioHardwareDestroyProcessTap(tap)
        var info = rusage()
        getrusage(RUSAGE_SELF, &info)
        let cpu = Double(info.ru_utime.tv_sec + info.ru_stime.tv_sec) + Double(info.ru_utime.tv_usec + info.ru_stime.tv_usec) / 1e6
        say(String(format: "# cpu: %.2f s over %.0f s (%.1f%% of one core); pitch tracking alone %.2f s", cpu, seconds, cpu / seconds * 100, pitchWork))
    }
    finish(0)
}
dispatchMain()
