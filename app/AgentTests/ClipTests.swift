import AVFoundation
import Foundation
import Testing
@testable import Agent

/// Voice clips from the server, kept on the phone.
@MainActor
struct ClipTests {
    /// A clip played on an earlier launch still has its file: it plays with no signal, where it was
    /// fetched again each launch. One whose file came out empty is fetched.
    @Test func aClipOnThePhoneNeedsNoServer() async throws {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Audio", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = UUID().uuidString.filter(\.isLetter)
        let file = folder.appending(path: "pathappv1attachments\(name).wav")
        defer { try? FileManager.default.removeItem(at: file) }

        try Data().write(to: file)
        await #expect(throws: BrainError.notFound) {
            try await AudioClips.load(.path("/app/v1/attachments/\(name)"), client: QuietServer())
        }

        try Self.tone(seconds: 1, to: file)
        let clip = try await AudioClips.load(.path("/app/v1/attachments/\(name)"), client: QuietServer())
        #expect(abs(clip.duration - 1) < 0.01)
        #expect(clip.url.lastPathComponent == file.lastPathComponent)
    }

    /// A soft tone, as a WAV file, or a CAF one by its name.
    static func tone(seconds: Double, to url: URL) throws {
        let rate = 24_000.0
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                                               AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
        let frames = AVAudioFrameCount(rate * seconds)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        for i in 0..<Int(frames) { buffer.floatChannelData![0][i] = Float(0.2 * sin(2 * .pi * 220 * Double(i) / rate)) }
        try file.write(from: buffer)
        file.close()
    }
}
