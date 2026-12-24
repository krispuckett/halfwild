import AVFoundation
import Foundation
import os

/// A spoken reply made on the phone, for talk, whenever the server sends no voice of its own:
/// the words written to an audio file with the best voice installed for the phone's language
/// (Premium, then Enhanced, then the rest), so it plays, pauses and stops like the server's.
/// Works with any server and no account. Better voices download in Settings > Accessibility >
/// Read & Speak > Voices.
enum PhoneVoice {
    /// A reply's words as audio (a CAF file's bytes), or nil when the phone couldn't voice them.
    static func speak(_ text: String) async -> Data? {
        let url = FileManager.default.temporaryDirectory.appending(path: "phone-voice-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        guard await render(text, to: url) else { return nil }
        return try? Data(contentsOf: url)
    }

    /// The voice for `language` (a BCP 47 code such as "en-US"): its own region first, then any
    /// region of the same language, the best quality installed, never a novelty voice. Nil leaves
    /// the system's default.
    static func best(for language: String, among voices: [VoiceChoice]) -> String? {
        let base = language.split(separator: "-").first.map(String.init) ?? language
        let usable = voices.filter { !$0.novelty && ($0.language == language || $0.language.hasPrefix(base + "-") || $0.language == base) }
        return usable.max { a, b in
            (a.language == language ? 1 : 0, a.quality) < (b.language == language ? 1 : 0, b.quality)
        }?.identifier
    }

    /// What the choice needs to know about an installed voice.
    struct VoiceChoice: Equatable, Sendable {
        let identifier: String
        let language: String
        /// 1 default, 2 enhanced, 3 premium.
        let quality: Int
        let novelty: Bool
    }

    static let log = Logger(subsystem: Brand.appID, category: "PhoneVoice")

    // MARK: Rendering

    /// Off the main actor on purpose: the synthesizer hands over its audio on its own queue, and a
    /// callback formed in a main-actor context would trap there (Swift 6 checks).
    private nonisolated static func render(_ text: String, to url: URL) async -> Bool {
        let synthesizer = AVSpeechSynthesizer()
        let utterance = AVSpeechUtterance(string: text)
        let installed = AVSpeechSynthesisVoice.speechVoices().map {
            VoiceChoice(identifier: $0.identifier, language: $0.language, quality: $0.quality.rawValue,
                        novelty: $0.voiceTraits.contains(.isNoveltyVoice) || $0.voiceTraits.contains(.isPersonalVoice))
        }
        let language = AVSpeechSynthesisVoice.currentLanguageCode()
        if let id = best(for: language, among: installed) { utterance.voice = AVSpeechSynthesisVoice(identifier: id) }
        let writer = Writer(url: url)
        let done = await withCheckedContinuation { (finished: CheckedContinuation<Bool, Never>) in
            writer.onEnd = { finished.resume(returning: $0) }
            synthesizer.delegate = writer
            synthesizer.write(utterance) { buffer in writer.take(buffer) }
            // A voice that never answers: given up on after a minute, and the words stay as they are.
            Task {
                try? await Task.sleep(for: .seconds(60))
                writer.end(false)
            }
        }
        withExtendedLifetime(synthesizer) {}
        if !done { log.error("the phone couldn't voice a reply") }
        return done
    }

    /// Takes the synthesizer's buffers into one file, and says once when it's over.
    private final class Writer: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        private let url: URL
        private let lock = NSLock()
        private var file: AVAudioFile?
        private var ended = false
        var onEnd: ((Bool) -> Void)?

        init(url: URL) { self.url = url }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            end(lock.withLock { file != nil })
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
            end(false)
        }

        func take(_ buffer: AVAudioBuffer) {
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            // The last buffer is empty (one frame on the simulator): the end of the words. The
            // delegate's finish says so too, whichever comes first.
            guard pcm.frameLength > 1 else { return end(lock.withLock { file != nil }) }
            lock.lock()
            defer { lock.unlock() }
            guard !ended else { return }
            do {
                if file == nil {
                    file = try AVAudioFile(forWriting: url, settings: pcm.format.settings,
                                           commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved)
                }
                try file?.write(from: pcm)
            } catch {
                PhoneVoice.log.error("couldn't write the voice: \(String(describing: error), privacy: .public)")
            }
        }

        func end(_ ok: Bool) {
            let callback: ((Bool) -> Void)? = lock.withLock {
                guard !ended else { return nil }
                ended = true
                // Closed before it's read.
                file = nil
                return onEnd
            }
            callback?(ok)
        }
    }
}
