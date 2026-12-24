import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import UserNotifications

/// A voice note from your agent as the server's push carries it: where the audio is,
/// how long it runs, and every word of it. Both notification extensions read it: the
/// service to dress the banner, the long-press view to play it.
struct VoiceNote: Sendable {
    static let category = "AGENT_VOICE"
    /// The attachment the service adds: the audio the long-press view plays. The waveform
    /// picture went: on the phone a long note filled its grid
    /// nearly solid, and where the long press fell back it showed as a giant block.
    static let audioID = "voice"

    let ref: String
    let duration: Double
    let text: String
    /// The simulator's demo (scripts/voice-push.apns): the practice clip instead of the server,
    /// which an unpaired simulator can't reach. The server never sends it.
    let sample: Bool

    init?(_ userInfo: [AnyHashable: Any]) {
        guard let voice = userInfo["voice"] as? [String: Any], let ref = voice["ref"] as? String else { return nil }
        self.ref = ref
        duration = (voice["duration"] as? NSNumber)?.doubleValue ?? 0
        text = voice["text"] as? String ?? ""
        sample = voice["sample"] as? Bool ?? false
    }

    /// The audio's bytes: from the paired server with the app's token, the way the app loads
    /// an upload, within `budget` seconds all told.
    func audio(budget: TimeInterval) async throws -> Data {
        if sample { return PracticeVoice.wav(seconds: max(3, duration)) }
        guard var client = LiveBrainClient.sharedPairing() else { throw BrainError.notPaired }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = budget
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        client.session = session
        return try await client.attachment(path: ref)
    }

    /// A file the service attaches.
    struct File: Sendable {
        let id: String
        let url: URL
        let type: UTType?
    }

    /// What the service attaches: the audio. Nil when it didn't arrive, so the notification
    /// goes out as the server sent it.
    func files(budget: TimeInterval) async -> [File]? {
        guard let audio = try? Self.file(try await audio(budget: budget)) else { return nil }
        return [File(id: Self.audioID, url: audio, type: nil)]
    }

    /// The files as attachments; one that won't attach (audio past the system's size limit)
    /// is left off, and the long-press view fetches the audio itself.
    static func attachments(_ files: [File]) -> [UNNotificationAttachment] {
        files.compactMap { file in
            try? UNNotificationAttachment(identifier: file.id, url: file.url,
                                          options: file.type.map { [UNNotificationAttachmentOptionsTypeHintKey: $0.identifier] })
        }
    }

    /// The bytes as a file named for what they are, so AVAudioFile and the attachment read them.
    static func file(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "voice-\(UUID().uuidString).\(kind(of: data))")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// The file extension its bytes call for (AudioClips.kind in AudioBubble.swift).
    static func kind(of data: Data) -> String {
        let head = [UInt8](data.prefix(4))
        if head == Array("caff".utf8) { return "caf" }
        if head == Array("RIFF".utf8) { return "wav" }
        if data.count > 8, [UInt8](data[4..<8]) == Array("ftyp".utf8) { return "m4a" }
        return "mp3"
    }
}

/// A note's length and loudness per column, loudest 1: the thread's measure (AudioClips.read
/// in AudioBubble.swift), read a second at a time. An extension is stopped past a small
/// memory ceiling, and a long note read whole in one buffer would pass it.
enum VoiceLevels {
    /// The thread's waveform width, LineWave.columns.
    static let columns = 34

    static func read(_ url: URL, columns: Int = columns) throws -> (duration: Double, levels: [Float]) {
        let file = try AVAudioFile(forReading: url)
        let count = Int(file.length)
        let duration = Double(file.length) / file.processingFormat.sampleRate
        let chunk = AVAudioFrameCount(max(1, min(count, Int(file.processingFormat.sampleRate))))
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else {
            return (duration, Array(repeating: 0.15, count: columns))
        }
        let per = max(1, count / columns)
        var sums = [Float](repeating: 0, count: columns)
        var frames = [Int](repeating: 0, count: columns)
        var position = 0
        while position < count {
            try file.read(into: buffer)
            let read = Int(buffer.frameLength)
            guard read > 0, let samples = buffer.floatChannelData?[0] else { break }
            for i in 0..<read {
                let column = (position + i) / per
                guard column < columns else { break }
                sums[column] += samples[i] * samples[i]
                frames[column] += 1
            }
            position += read
        }
        let levels = (0..<columns).map { frames[$0] > 0 ? (sums[$0] / Float(frames[$0])).squareRoot() : 0 }
        let loudest = max(levels.max() ?? 0, 0.0001)
        return (duration, levels.map { min(1, $0 / loudest) })
    }
}
