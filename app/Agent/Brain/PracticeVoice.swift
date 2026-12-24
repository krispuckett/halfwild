import Foundation

/// The practice voice: a tone whose loudness moves like speech. Practice data's voice memos
/// and spoken replies, and the simulator's voice note push, which can't reach a server while
/// unpaired. Its own file so the notification extensions share it.
enum PracticeVoice {
    /// A 16 kHz mono WAV of a tone whose loudness moves like speech.
    static func wav(seconds: Double) -> Data {
        let rate = 16_000
        let count = Int(seconds * Double(rate))
        var samples = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / Double(rate)
            let envelope = max(0, sin(t * 2.1) * 0.6 + sin(t * 5.3) * 0.3 + 0.2)
            samples[i] = Int16(max(-1, min(1, sin(t * 2 * .pi * 220) * envelope * 0.5)) * Double(Int16.max))
        }
        var data = Data()
        func append<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + count * 2).littleEndian)
        data.append(contentsOf: Array("WAVE".utf8)); data.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16).littleEndian); append(UInt16(1).littleEndian); append(UInt16(1).littleEndian)
        append(UInt32(rate).littleEndian); append(UInt32(rate * 2).littleEndian)
        append(UInt16(2).littleEndian); append(UInt16(16).littleEndian)
        data.append(contentsOf: Array("data".utf8)); append(UInt32(count * 2).littleEndian)
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}
