// The voice's physics: each buffer from the mic is FFT'd into a log-spaced band spectrum,
// fitted to 0...1 by a per-band adaptive window, then stepped at 30 Hz through
// springs with overshoot, a slow traveling wave, and a breathing shimmer so silence
// is calm but never dead. Transcription is not here; Listener owns the ear and feeds
// buffers in. The springs light the talk strip (VoiceField).

import Accelerate
import AVFoundation
import Observation
import os
import UIKit

@MainActor @Observable
final class VoiceBands {
    nonisolated static let bandCount = 64

    /// One spring position per channel, 0...~1.
    private(set) var heights = [Double](repeating: 0, count: VoiceBands.bandCount)
    /// True while the gate reads silence (the field rests in its idle motion).
    private(set) var silent = true

    /// Holds the field to its levels with no springs, under Reduce Motion.
    var frozen = false

    // The tuned values.
    private let gain = 1.0
    private let attack = 0.6
    private let release = 0.32
    private let spread = 1.0
    private let bounce = 0.55

    @ObservationIgnored private var level = [Double](repeating: 0, count: VoiceBands.bandCount)
    @ObservationIgnored private var vel = [Double](repeating: 0, count: VoiceBands.bandCount)
    @ObservationIgnored private var slew = [Double](repeating: 0, count: VoiceBands.bandCount)
    @ObservationIgnored private var born = Date.now
    @ObservationIgnored private var overallFloor = 0.0
    @ObservationIgnored private var silentFrames = 0
    @ObservationIgnored private var sampler: Task<Void, Never>?
    @ObservationIgnored private var demoTask: Task<Void, Never>?

    /// The app is away, where nobody sees the wave. A test's own.
    @ObservationIgnored var isAway: @MainActor () -> Bool = { UIApplication.shared.applicationState == .background }

    /// Written from the audio thread (or the practice driver), read by the simulation.
    @ObservationIgnored let rawBands = OSAllocatedUnfairLock(initialState: [Double](repeating: 0, count: VoiceBands.bandCount))
    /// The voice as the talk scene draws it (TalkStage.swift).
    @ObservationIgnored let trace = VoiceTrace()
    /// Whether the lines are on screen. With a scene in their place nothing here needs stepping.
    @ObservationIgnored var isDrawn = true
    /// Driven serially on the audio thread by the tap.
    @ObservationIgnored let spectrum = SpectrumAnalyzer(bandCount: VoiceBands.bandCount)

    private var stiffness: Double { 0.32 + bounce * 0.46 }
    private var damping: Double { 0.90 - bounce * 0.34 }
    private static let headroom = 0.82
    private static let gamma = 1.25
    private static let softKnee = 0.85
    private static let softCompress = 0.35
    private static let slewRise = 0.18
    private static let slewFall = 0.10
    private static let waveAmp = 0.22
    private static let wavePhase = 0.30
    private static let waveSpeed = 1.7
    private static let shimmerAmp = 0.13
    private static let shimmerSpeed = 0.9
    private static let shimmerPhase = 0.6
    private static let overallFloorRise = 0.011
    private static let overallFloorFall = 0.11
    private static let silenceHoldFrames = 5
    private static let silenceAbsFloor = 0.10

    // MARK: Lifecycle

    /// The field is alive from the first frame, before the mic wakes: the idle
    /// breathing renders at once and real levels blend in when the ear is running.
    func start(practice: Bool = false) {
        let zero = [Double](repeating: 0, count: Self.bandCount)
        level = zero
        vel = zero
        slew = zero
        heights = zero
        rawBands.withLock { $0 = zero }
        spectrum.reset()
        trace.clear()
        silent = true
        silentFrames = Self.silenceHoldFrames
        overallFloor = 0
        born = .now
        startSampler()
        if practice { startDemoBands() }
    }

    func stop() {
        sampler?.cancel()
        sampler = nil
        demoTask?.cancel()
        demoTask = nil
        rawBands.withLock { $0 = [Double](repeating: 0, count: Self.bandCount) }
        trace.clear()
    }

    // MARK: The 30 Hz simulation

    private func startSampler() {
        sampler?.cancel()
        sampler = Task { @MainActor in
            let count = Self.bandCount
            while !Task.isCancelled {
                // A memo goes on with the phone locked: the wave rests until the app is back, where it
                // woke the phone thirty times a second for the whole of it.
                if isAway() || !isDrawn {
                    try? await Task.sleep(for: .milliseconds(500))
                    continue
                }
                let t = born.distance(to: .now)
                let raw = rawBands.withLock { $0 }
                let k = stiffness
                let d = damping

                let overall = raw.max() ?? 0
                let fc = overall < overallFloor ? Self.overallFloorFall : Self.overallFloorRise
                overallFloor += (overall - overallFloor) * fc
                let silenceThreshold = max(overallFloor * 1.5, Self.silenceAbsFloor)
                if overall < silenceThreshold {
                    silentFrames = min(silentFrames + 1, Self.silenceHoldFrames)
                    if silentFrames >= Self.silenceHoldFrames { silent = true }
                } else {
                    silentFrames = 0
                    silent = false
                }

                var newHeights = heights
                for b in 0..<count {
                    let coeff = raw[b] > level[b] ? attack : release
                    level[b] += (raw[b] - level[b]) * coeff

                    let n = Double(b) / Double(count - 1)
                    let tilt = max(0.1, 1.0 + (spread - 1.0) * (n - 0.35))
                    let wave = 1 + Self.waveAmp * sin(t * Self.waveSpeed - Double(b) * Self.wavePhase)
                    let shimmer = Self.shimmerAmp * (0.5 + 0.5 * sin(t * Self.shimmerSpeed + Double(b) * Self.shimmerPhase))
                    var target: Double
                    if silent {
                        target = shimmer * wave
                    } else {
                        let shaped = pow(min(1.0, level[b] * gain * tilt), Self.gamma) * Self.headroom
                        target = max(shaped * wave, shimmer)
                    }
                    target = max(0, min(1.0, target))

                    let dTarget = target - slew[b]
                    slew[b] += min(Self.slewRise, max(-Self.slewFall, dTarget))
                    let springTarget = slew[b]

                    if frozen {
                        newHeights[b] = springTarget
                        vel[b] = 0
                        continue
                    }

                    vel[b] += (springTarget - newHeights[b]) * k
                    vel[b] *= d
                    var h = newHeights[b] + vel[b]
                    if h > Self.softKnee {
                        h = Self.softKnee + (h - Self.softKnee) * Self.softCompress
                    }
                    newHeights[b] = max(0, min(1.0, h))
                }
                heights = newHeights
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    // MARK: Practice driver (made-up bands, for the simulator)

    private func startDemoBands() {
        let box = rawBands
        let count = Self.bandCount
        demoTask = Task { @MainActor in
            let start = Date.now
            while !Task.isCancelled {
                let t = start.distance(to: Date.now)
                let env = Self.demoEnvelope(t)
                var targets = [Double](repeating: 0, count: count)
                for b in 0..<count { targets[b] = Self.demoBand(b, count: count, t: t, env: env) }
                let snapshot = targets
                box.withLock { $0 = snapshot }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private nonisolated static func demoEnvelope(_ t: Double) -> Double {
        let wordRate = 2.3
        let phase = (t * wordRate).truncatingRemainder(dividingBy: 1.0)
        let gate = phase < 0.56 ? pow(sin(.pi * phase / 0.56), 1.2) : 0.0
        let breath = 0.78 + 0.22 * sin(t * 0.5)
        let emphasis = 0.86 + 0.3 * pow(max(0, sin(t * 0.8 + 0.4)), 4)
        return max(0, min(1, gate * breath * emphasis))
    }

    private nonisolated static func demoBand(_ i: Int, count: Int, t: Double, env: Double) -> Double {
        let n = Double(i) / Double(max(count - 1, 1))
        let tilt = exp(-pow((n - 0.16) / 0.30, 2)) * 0.8 + 0.2
        let flutter = 0.5 + 0.5 * sin(t * (4 + 9 * n) + Double(i) * 1.7)
        let flutter2 = 0.5 + 0.5 * sin(t * (2.3 + 4 * n) - Double(i) * 0.7)
        let dance = 0.35 + 0.65 * (0.6 * flutter + 0.4 * flutter2)
        let pulse = 0.06 + 0.94 * env
        return max(0, min(1, tilt * dance * pulse))
    }
}

// MARK: - Spectrum + adaptive window

/// A real FFT that turns a buffer of samples into a log-spaced band spectrum,
/// then fits each band into 0...1 through its own adaptive window: a noise floor
/// that rises slowly and follows quiet down fast, and a peak that captures
/// transients instantly and decays over ~1.5 s. Whatever the device and mic
/// hand it, speech ends up using the full bar range. Driven serially on the
/// audio thread; the unchecked Sendable is that assertion.
final class SpectrumAnalyzer: @unchecked Sendable {
    private let n = 1024
    private let log2n = vDSP_Length(10)
    private let bandCount: Int
    private let setup: FFTSetup
    private let window: [Float]
    private let edges: [Int]
    private static let minRelSpan: Float = 0.35

    private var floorEnergy: [Float]
    private var peakEnergy: [Float]
    /// The first buffer seeds the window instead of rendering, so room tone never
    /// normalizes to full-scale bars on the mic tap.
    private var seeded = false
    private let lock = NSLock()

    init(bandCount: Int) {
        self.bandCount = bandCount
        self.setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        var w = [Float](repeating: 0, count: n)
        vDSP_hann_window(&w, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        self.window = w
        let maxBin = Double(n / 2)
        var e = [Int]()
        for b in 0...bandCount {
            let frac = Double(b) / Double(bandCount)
            e.append(min(n / 2, max(1, Int(pow(maxBin, frac).rounded()))))
        }
        self.edges = e
        self.floorEnergy = [Float](repeating: 0, count: bandCount)
        self.peakEnergy = [Float](repeating: 1e-4, count: bandCount)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Each take starts with a fresh window.
    func reset() {
        lock.lock()
        seeded = false
        floorEnergy = [Float](repeating: 0, count: bandCount)
        peakEnergy = [Float](repeating: 1e-4, count: bandCount)
        lock.unlock()
    }

    func analyze(_ src: UnsafePointer<Float>, count: Int, dt: Float) -> [Double] {
        lock.lock()
        defer { lock.unlock() }
        var out = [Double](repeating: 0, count: bandCount)
        let m = min(count, n)
        guard m > 0 else { return out }

        var windowed = [Float](repeating: 0, count: n)
        vDSP_vmul(src, 1, window, 1, &windowed, 1, vDSP_Length(m))

        var realp = [Float](repeating: 0, count: n / 2)
        var imagp = [Float](repeating: 0, count: n / 2)
        var energies = [Float](repeating: 0, count: bandCount)
        realp.withUnsafeMutableBufferPointer { rp in
            imagp.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { cp in
                        vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                var mags = [Float](repeating: 0, count: n / 2)
                vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(n / 2))
                for b in 0..<bandCount {
                    let lo = edges[b]
                    let hi = max(edges[b] + 1, edges[b + 1])
                    var sum: Float = 0
                    var cnt: Float = 0
                    for k in lo..<min(hi, n / 2) { sum += mags[k]; cnt += 1 }
                    energies[b] = cnt > 0 ? sqrt(sum / cnt) : 0
                }
            }
        }

        if !seeded {
            for b in 0..<bandCount {
                floorEnergy[b] = energies[b]
                peakEnergy[b] = max(energies[b], 1e-4)
            }
            seeded = true
            return out
        }
        let kFloorUp = 1 - exp(-dt / 3.0)
        let kFloorDown = 1 - exp(-dt / 0.3)
        let kPeakDown = 1 - exp(-dt / 1.5)
        for b in 0..<bandCount {
            let e = energies[b]
            if e < floorEnergy[b] {
                floorEnergy[b] += (e - floorEnergy[b]) * kFloorDown
            } else {
                floorEnergy[b] += (e - floorEnergy[b]) * kFloorUp
            }
            if e > peakEnergy[b] {
                peakEnergy[b] = e
            } else {
                peakEnergy[b] += (e - peakEnergy[b]) * kPeakDown
            }
            let denom = peakEnergy[b] - floorEnergy[b]
            if peakEnergy[b] > 1e-5, denom > peakEnergy[b] * Self.minRelSpan {
                out[b] = min(1, max(0, Double((e - floorEnergy[b]) / denom)))
            }
        }
        return out
    }
}
