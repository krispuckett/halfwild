import AVFoundation
import os

/// A voice memo's audio, written as it's heard, so even a memo of five minutes and more keeps
/// its sound. The mic's buffers arrive in whatever format the route
/// gives (48 kHz from the phone, something else from AirPods), so each is converted to one
/// fixed format first: 24 kHz mono, 16-bit PCM in a CAF file. PCM in CAF stays readable up
/// to the last buffer written even if the app dies mid-memo, where a compressed file would
/// be lost. MemoRecorder turns it into AAC for sending.
final class MemoAudioWriter: @unchecked Sendable {
    let url: URL
    static let sampleRate: Double = 24_000

    private let lock = NSLock()
    private var file: AVAudioFile?
    private let target: AVAudioFormat
    private var converter: AVAudioConverter?
    private var source: AVAudioFormat?
    private var frames: AVAudioFramePosition = 0
    /// Frames loud enough to be your voice (MemoTake.voiceDecibels), for the island memo's
    /// silent-take rule.
    private var voicedFrames: AVAudioFramePosition = 0
    /// Buffers are dropped while paused, so a pause leaves no gap of silence in the file.
    private var paused = false
    /// Said once a memo, not once for each buffer of it.
    private var saidFailed = false

    init(url: URL) throws {
        self.url = url
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        self.file = file
        target = file.processingFormat
    }

    /// Seconds written so far.
    var seconds: Double {
        lock.withLock { Double(frames) / Self.sampleRate }
    }

    /// Seconds of it that were your voice, not the room.
    var voiced: Double {
        lock.withLock { Double(voicedFrames) / Self.sampleRate }
    }

    func setPaused(_ value: Bool) {
        lock.withLock { paused = value }
    }

    /// Called from the mic tap. Converts and appends; a buffer that won't convert is skipped.
    func write(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let file, !paused, buffer.frameLength > 0 else { return }
        if source != buffer.format {
            // A new route mid-memo: a new converter from its format.
            source = buffer.format
            converter = AVAudioConverter(from: buffer.format, to: target)
        }
        guard let converter else { return }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var given = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given {
                status.pointee = .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0 else { return }
        do {
            try file.write(from: out)
            frames += AVAudioFramePosition(out.frameLength)
            if MemoTake.isVoice(decibels: Self.decibels(of: out)) { voicedFrames += AVAudioFramePosition(out.frameLength) }
        } catch {
            if !saidFailed { Logger(subsystem: Brand.appID, category: "MemoAudioWriter").failed("couldn't write the memo", error) }
            saidFailed = true
        }
    }

    /// A buffer's loudness, RMS in decibels (silence reads -100).
    static func decibels(of buffer: AVAudioPCMBuffer) -> Double {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return -100 }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<count { sum += samples[i] * samples[i] }
        return Double(20 * log10(max(sqrt(sum / Float(count)), 0.000_01)))
    }

    /// Closes the file; the URL is complete after this.
    func close() {
        lock.withLock {
            file?.close()
            file = nil
        }
    }

    /// Closes and deletes it (a take that wasn't a memo, or one discarded).
    func discard() {
        close()
        try? FileManager.default.removeItem(at: url)
    }
}
