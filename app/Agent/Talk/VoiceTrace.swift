import Foundation
import os

/// Your voice as the talk scene draws it: how loud you are, a hundred times a second, 0 to 1.
///
/// The mic hands its sound over a tenth of a second at a time, which is a syllable or so. Each
/// buffer is cut into slices here, and the scene takes them at the pace they were said, so the
/// waveform has the shape of the words. Filled on the audio thread and read on the scene's.
final class VoiceTrace: Sendable {
    /// Seconds to a slice.
    static let slice = 0.01
    /// Slices that may wait. When the scene falls behind (the app was away), older ones are skipped.
    static let most = 16

    private struct State {
        var waiting: [Float] = []
        var hearing = VoiceHearing()
        /// Time taken and not yet given out, less than one slice.
        var owed = 0.0
        /// How long nothing has come.
        var dry = 0.0
        var level: Float = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Sound from the mic: `count` samples at `rate` a second.
    func hear(_ samples: UnsafePointer<Float>, count: Int, rate: Double) {
        let size = max(Int(rate * Self.slice), 1)
        var loud: [Float] = []
        loud.reserveCapacity(count / size + 1)
        var at = 0
        while at < count {
            let end = min(at + size, count)
            var sum: Float = 0
            for i in at..<end { sum += samples[i] * samples[i] }
            loud.append((sum / Float(end - at)).squareRoot())
            at = end
        }
        add(loud.map { 20 * log10(max($0, 1e-6)) })
    }

    /// Slices of loudness, in decibels.
    func add(_ decibels: [Float]) {
        state.withLock { s in
            for d in decibels { s.waiting.append(s.hearing.word(d)) }
            if s.waiting.count > Self.most { s.waiting.removeFirst(s.waiting.count - Self.most) }
        }
    }

    /// Slices already between 0 and 1, for practice.
    func practice(_ levels: [Float]) {
        state.withLock { s in
            s.waiting += levels
            if s.waiting.count > Self.most { s.waiting.removeFirst(s.waiting.count - Self.most) }
        }
    }

    /// The voice `seconds` on from the last time this was asked.
    func take(_ seconds: Double) -> Float {
        state.withLock { s in
            s.owed += min(max(seconds, 0), 0.25)
            while s.owed >= Self.slice {
                s.owed -= Self.slice
                if s.waiting.isEmpty {
                    // A buffer a little late holds the last word; a mic that has stopped lets it go.
                    s.dry += Self.slice
                    if s.dry > 0.08 { s.level *= 0.8 }
                } else {
                    s.dry = 0
                    s.level = s.waiting.removeFirst()
                }
            }
            return s.level
        }
    }

    func clear() { state.withLock { $0 = State() } }
}

/// Tells a voice from the room it's in. A word is what stands out from the last few seconds: their
/// quietest and loudest are the two ends, so a soft voice fills the scene as a loud one does, and
/// wind or a fan on its own leaves it calm.
struct VoiceHearing {
    /// Decibels.
    private(set) var quietest: Float = -55
    private(set) var loudest: Float = -28
    /// The least there is between the two, so a quiet room is never a voice.
    static let span: Float = 18

    /// One slice's loudness, as 0 to 1.
    mutating func word(_ d: Float) -> Float {
        guard d.isFinite else { return 0 }
        let d = min(max(d, -80), 0)
        quietest += (d - quietest) * (d < quietest ? 0.12 : 0.0012)
        loudest += (d - loudest) * (d > loudest ? 0.25 : 0.0014)
        let span = max(loudest - quietest, Self.span)
        // Up from the quietest, so a hum that never stops is the room.
        let v = (d - quietest - span * 0.34) / (span * 0.62)
        // Speech is mostly near its loudest: bent down, so its syllables stand apart.
        return pow(min(max(v, 0), 1), 1.7)
    }
}
