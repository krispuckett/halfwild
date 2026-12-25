import AVFoundation
import os
import SwiftUI

/// Audio in the thread: the agent's voice memos and yours, and talk-mode replies spoken aloud,
/// in one player. Play and pause, a waveform in the app's lines that fills as it plays and scrubs
/// under a finger, and the time left. It plays through the silent switch, like a voice memo.
struct AudioBubble: View {
    enum Source: Hashable {
        /// A voice memo stored on the server, by its /app/v1/attachments path.
        case path(String)
        /// A reply voiced for talk mode, by its message id (SpokenAudio).
        case spoken(String)
        /// A voice memo recorded here, by its file name in MemoRecorder's folder.
        case local(String)

        /// A message's audio: "local:<name>" is a memo still on its way from this phone.
        init(audio: String) {
            self = audio.hasPrefix("local:") ? .local(String(audio.dropFirst("local:".count))) : .path(audio)
        }

        var id: String {
            switch self {
            case .path(let path): "path:" + path
            case .spoken(let id): "spoken:" + id
            case .local(let name): "local:" + name
            }
        }
    }

    @Environment(AppModel.self) private var model
    let source: Source
    var autoplay = false
    @State private var clip: AudioClip?
    @State private var failed = false

    private struct Look: Equatable {
        let source: Source
        let reachable: Bool
    }

    private var playback: AudioPlayback { .shared }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                guard let clip else { return }
                playback.toggle(clip)
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 36, height: 36)
                    .fingerTap(width: 36, height: 36)
            }
            .buttonStyle(PressStyle())
            .disabled(clip == nil)
            .accessibilityLabel(isPlaying ? "Pause" : "Play")
            // The waveform is a finger's to scrub: VoiceOver swipes up or down here.
            .accessibilityValue(spokenTimeLeft)
            .accessibilityAdjustableAction { direction in
                guard let clip else { return }
                switch direction {
                case .increment: playback.skip(clip, by: 10)
                case .decrement: playback.skip(clip, by: -10)
                @unknown default: break
                }
            }

            LineWave(levels: clip?.levels ?? AudioClip.placeholder, progress: progress)
                .opacity(clip == nil ? 0.4 : 1)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    guard let clip else { return }
                    playback.seek(clip, to: tap.location.x / LineWave.width)
                })
                .gesture(WaveScrub(enabled: clip != nil) { x in
                    guard let clip else { return }
                    playback.scrub(clip, to: x / LineWave.width)
                } ended: {
                    guard let clip else { return }
                    playback.endScrub(clip)
                })
                .accessibilityHidden(true)

            Text(failed ? "Couldn't load" : timeLeft)
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.quiet)
                .frame(minWidth: 34, alignment: .trailing)
        }
        .padding(.leading, 4)
        .padding(.trailing, 14)
        .padding(.vertical, 4)
        .background(Theme.bubble, in: .capsule)
        // Asked for again once the server is back, as a photo is (MessagePhoto): one that failed with no
        // signal said "Couldn't load" for as long as its row was there.
        .task(id: Look(source: source, reachable: model.reach.sends)) {
            guard clip?.id != source.id else { return }
            // A memo's audio moved to the server's path loads afresh: otherwise "Couldn't load" from the
            // phone's path never cleared.
            failed = false
            do {
                let loaded = try await AudioClips.load(source, client: model.client)
                guard !Task.isCancelled else { return }
                clip = loaded
                if autoplay {
                    playback.autoplay(loaded)
                    // Once: coming back to the thread doesn't start it again.
                    if case .spoken = source { SpokenAudio.shared.autoplay = nil }
                }
            } catch {
                // Let go of for another try, whose answer it is now.
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private var isPlaying: Bool { playback.isPlaying && playback.current == clip?.id }

    private var progress: Double {
        guard let clip, playback.current == clip.id, clip.duration > 0 else { return 0 }
        return playback.elapsed / clip.duration
    }

    private var secondsLeft: Int? {
        guard let clip else { return nil }
        let left = playback.current == clip.id ? max(0, clip.duration - playback.elapsed) : clip.duration
        return Int(left.rounded(.up))
    }

    private var timeLeft: String {
        secondsLeft.map { String(format: "%d:%02d", $0 / 60, $0 % 60) } ?? ""
    }

    private var spokenTimeLeft: String {
        secondsLeft.map { Duration.seconds($0).formatted(.units(allowed: [.minutes, .seconds], width: .wide)) + " left" } ?? ""
    }
}

/// A finger moving along the waveform: a pan that begins only for a mostly sideways move, so a swipe up
/// or down that starts here is the thread's scroll. A SwiftUI drag held the scroll from the first touch.
struct WaveScrub: UIGestureRecognizerRepresentable {
    let enabled: Bool
    /// Where the finger is, from the waveform's left.
    let moved: (CGFloat) -> Void
    let ended: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        pan.isEnabled = enabled
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed: moved(context.converter.localLocation.x)
        case .ended, .cancelled, .failed: ended()
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            return WaveScrub.isSideways(pan.velocity(in: nil))
        }
    }

    nonisolated static func isSideways(_ velocity: CGPoint) -> Bool { abs(velocity.x) > abs(velocity.y) * 1.2 }
}

/// The waveform as upright lines at the wave's weight (Theme.Wave) with round caps, loudest tallest,
/// the played part in the voice's ink.
private struct LineWave: View {
    let levels: [Float]
    let progress: Double
    static let columns = 34
    static let rows = 7
    static let pitch: CGFloat = 3
    static var width: CGFloat { CGFloat(columns) * pitch }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Canvas { ctx, _ in
            let scale = max(displayScale, 1)
            // The wave's line in whole pixels, each line's middle placed so its edges fall on
            // pixel boundaries (VoiceField).
            let px = max(1, (Theme.Wave.line * scale).rounded())
            let weight = px / scale
            let offset: CGFloat = Int(px) % 2 == 1 ? 0.5 : 0
            // The rows a column fills are the grid's: a step of 3 points, 76% of it mark.
            let cell = Self.pitch * 0.76
            let played = Int((progress * Double(Self.columns)).rounded(.down))
            var heard = Path()
            var ahead = Path()
            for c in 0..<Self.columns {
                let level = c < levels.count ? Double(levels[c]) : 0
                let tall = max(1, Int((level * Double(Self.rows)).rounded()))
                let top = (Self.rows - tall) / 2
                // From the column's top row to its foot, the round caps inside, never shorter
                // than a dash.
                let y0 = CGFloat(top) * Self.pitch
                let y1 = CGFloat(top + tall - 1) * Self.pitch + cell
                let middle = (y0 + y1) / 2
                let half = max((y1 - y0) / 2 - weight / 2, weight)
                let x = (((CGFloat(c) * Self.pitch + cell / 2) * scale - offset).rounded() + offset) / scale
                var line = Path()
                line.move(to: CGPoint(x: x, y: middle - half))
                line.addLine(to: CGPoint(x: x, y: middle + half))
                if c < played { heard.addPath(line) } else { ahead.addPath(line) }
            }
            let style = StrokeStyle(lineWidth: weight, lineCap: .round)
            // The voice's ink, as VoiceField draws it: the accent deepened toward ink by day,
            // white at night. What's still to play stays quiet.
            let voice = scheme == .light ? Theme.accent.mix(with: Theme.ink, by: 0.45) : Color.white
            ctx.stroke(ahead, with: .color(Theme.quiet.opacity(0.55)), style: style)
            ctx.stroke(heard, with: .color(voice), style: style)
        }
        .frame(width: Self.width, height: CGFloat(Self.rows) * Self.pitch)
    }
}

/// One playable piece of audio: its file, length, and loudness per column.
struct AudioClip: Sendable, Equatable {
    let id: String
    let url: URL
    let duration: Double
    let levels: [Float]

    static let placeholder: [Float] = (0..<34).map { _ in 0.15 }
}

/// Loads and keeps clips: the bytes from the server as a file in Caches (or SpokenAudio's own
/// file), and the waveform read from it off the main actor.
@MainActor
enum AudioClips {
    private static var cache: [String: AudioClip] = [:]

    static func load(_ source: AudioBubble.Source, client: any BrainClient) async throws -> AudioClip {
        if let clip = cache[source.id] { return clip }
        let clip: AudioClip
        switch source {
        case .path(let path):
            // A memo recorded on this phone plays from its own file, no download.
            if let url = localMemo(for: path) {
                clip = try await read(id: source.id, url: url)
            } else if let kept = await kept(id: source.id) {
                clip = kept
            } else {
                clip = try await make(id: source.id, data: try await client.attachment(path: path))
            }
        case .local(let name):
            clip = try await read(id: source.id, url: MemoRecorder.folder.appending(path: name))
        case .spoken(let id):
            // Already a file: SpokenAudio keeps its clips on disk.
            guard let url = SpokenAudio.shared.url(for: id) else { throw BrainError.notFound }
            clip = try await read(id: source.id, url: url)
        }
        cache[source.id] = clip
        return clip
    }

    /// Where the server's clips are kept, and a clip's file name there without its extension.
    nonisolated private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "Audio", directoryHint: .isDirectory)

    nonisolated private static func stem(_ id: String) -> String {
        String(id.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.suffix(60))
    }

    @concurrent
    private static func make(id: String, data: Data) async throws -> AudioClip {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "\(stem(id)).\(kind(of: data))")
        try data.write(to: url, options: .atomic)
        return try await read(id: id, url: url)
    }

    /// A clip fetched on an earlier launch, if its file is still there and reads as audio: it plays
    /// with no signal, and isn't downloaded again.
    @concurrent
    private static func kept(id: String) async -> AudioClip? {
        for kind in ["m4a", "caf", "wav", "mp3"] {
            let url = folder.appending(path: "\(stem(id)).\(kind)")
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            if let clip = try? await read(id: id, url: url), clip.duration > 0 { return clip }
        }
        return nil
    }

    /// "/app/v1/uploads/<clientId>-memo.m4a" is a memo this phone recorded, if its file is here.
    private static func localMemo(for path: String) -> URL? {
        guard path.hasPrefix("/app/v1/uploads/"), let name = path.split(separator: "/").last,
              let stem = name.split(separator: ".").first, stem.hasSuffix("-memo") else { return nil }
        return MemoRecorder.localFile(clientID: String(stem.dropLast("-memo".count)))
    }

    /// The length and the waveform's loudness per column, from a file. Read a slice at a
    /// time: a half-hour memo read whole was about 300 MB of samples.
    @concurrent
    private static func read(id: String, url: URL) async throws -> AudioClip {
        let file = try AVAudioFile(forReading: url)
        let total = file.length
        let duration = Double(total) / file.processingFormat.sampleRate
        let columns = LineWaveColumns.count
        let chunk: AVAudioFrameCount = 32_768
        guard total > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else {
            return AudioClip(id: id, url: url, duration: duration, levels: AudioClip.placeholder)
        }
        let per = max(1, Double(total) / Double(columns))
        var sums = [Float](repeating: 0, count: columns)
        var counts = [Int](repeating: 0, count: columns)
        var position: AVAudioFramePosition = 0
        while position < total {
            buffer.frameLength = 0
            try file.read(into: buffer, frameCount: chunk)
            let count = Int(buffer.frameLength)
            guard count > 0, let samples = buffer.floatChannelData?[0] else { break }
            for i in 0..<count {
                let column = min(columns - 1, Int(Double(position + AVAudioFramePosition(i)) / per))
                sums[column] += samples[i] * samples[i]
                counts[column] += 1
            }
            position += AVAudioFramePosition(count)
        }
        let levels = (0..<columns).map { counts[$0] > 0 ? (sums[$0] / Float(counts[$0])).squareRoot() : 0 }
        let loudest = max(levels.max() ?? 0, 0.0001)
        return AudioClip(id: id, url: url, duration: duration, levels: levels.map { min(1, $0 / loudest) })
    }

    /// The file extension its bytes call for, so AVAudioFile reads it.
    nonisolated static func kind(of data: Data) -> String {
        let head = [UInt8](data.prefix(4))
        if head == Array("caff".utf8) { return "caf" }
        if head == Array("RIFF".utf8) { return "wav" }
        if data.count > 8, [UInt8](data[4..<8]) == Array("ftyp".utf8) { return "m4a" }
        return "mp3"
    }
}

/// The waveform's column count, where the loader can read it off the main actor.
private enum LineWaveColumns {
    static let count = 34
}

/// The one player: a new clip stops the last, and the thread's bubbles follow it.
@MainActor
@Observable
final class AudioPlayback: NSObject, AVAudioPlayerDelegate {
    static let shared = AudioPlayback()

    private(set) var current: String?
    private(set) var isPlaying = false
    private(set) var elapsed: Double = 0
    private var player: AVAudioPlayer?
    private var ticker: Task<Void, Never>?

    /// The mic is taking your words. A spoken reply that lands meanwhile waits for the take
    /// to end: playing switched the audio session under the mic and cut the take off.
    var listening = false {
        didSet { playWaiting() }
    }
    private(set) var waiting: AudioClip?

    /// The mic let go, the composer's or a voice memo's: a reply that waited for it plays now.
    func playWaiting() {
        guard !listening, !MemoRecorder.shared.isOn, let clip = waiting else { return }
        waiting = nil
        play(clip)
    }

    /// A talk conversation holds the audio session for its whole length (TalkLoop):
    /// clips play inside it, and it stays up when one ends, so the mic under it keeps going.
    var conversing = false

    /// A mic has the audio session, so a clip that ends leaves it on: off, it ended the memo or the take.
    var sessionIsTaken: Bool { conversing || listening || MemoRecorder.shared.isOn }

    override init() {
        super.init()
        Self.watchForInterruptions(of: self)
    }

    /// A call, Siri or an alarm takes the audio and the player stops under it; the button
    /// showed Pause over silence after. Off the main actor on purpose, like
    /// Listener's watchers: these arrive on whatever queue posted them.
    nonisolated private static func watchForInterruptions(of playback: AudioPlayback) {
        let center = NotificationCenter.default
        // iOS 27 reports an interruption as the session going inactive; the older notice
        // is watched too, as Listener does.
        for name in [AVAudioSession.didBecomeInactiveNotification, AVAudioSession.interruptionNotification] {
            _ = center.addObserver(forName: name, object: nil, queue: nil) { [weak playback] _ in
                Task { @MainActor in playback?.interrupted() }
            }
        }
    }

    /// Only when the player really stopped: the mic's own session letting go, or an
    /// interruption ending, leaves a playing clip alone. Play picks up where it stopped.
    private func interrupted() {
        guard isPlaying, player?.isPlaying != true else { return }
        isPlaying = false
        ticker?.cancel()
    }

    /// A reply starting by itself: now, or once the mic lets go. A memo's mic counts too:
    /// one from the island isn't the composer's, so a reply landing under it went to play, which
    /// a memo refuses, and was never spoken.
    func autoplay(_ clip: AudioClip) {
        if listening || MemoRecorder.shared.isOn { waiting = clip } else { play(clip) }
    }

    func toggle(_ clip: AudioClip) {
        if current == clip.id, player != nil {
            isPlaying ? pause() : resume()
        } else {
            // Scrubbed before it ever played, it starts from there.
            play(clip, from: current == clip.id ? elapsed : 0)
        }
    }

    func play(_ clip: AudioClip, from time: Double = 0) {
        // Not while a memo records: playing took the audio session from its mic, pausing a memo
        // from the field and ending one from the island as a call does.
        guard !MemoRecorder.shared.isOn else { return }
        stop()
        let session = AVAudioSession.sharedInstance()
        // A conversation's session plays and records at once; playback-only would stop its mic.
        if !conversing { try? session.setCategory(.playback, mode: .spokenAudio) }
        try? session.setActive(true)
        guard let next = try? AVAudioPlayer(contentsOf: clip.url) else { return }
        next.delegate = self
        next.currentTime = time
        // Playing only if it plays: with the audio taken (a call) it doesn't.
        guard next.play() else { return }
        player = next
        current = clip.id
        isPlaying = true
        elapsed = time
        tick()
    }

    /// To its end, it's over: a player put exactly there and told to play starts again from the top.
    func seek(_ clip: AudioClip, to fraction: Double) {
        let time = max(0, min(1, fraction)) * clip.duration
        guard time < clip.duration - 0.05 else {
            if current == clip.id { finished() }
            return
        }
        if current == clip.id, let player {
            player.currentTime = time
            elapsed = time
            if !isPlaying { resume() }
        } else {
            play(clip, from: time)
        }
    }

    /// A finger moving along it: the played part goes where the finger is. Its sound holds still until the
    /// finger lifts, and one that wasn't playing stays quiet.
    func scrub(_ clip: AudioClip, to fraction: Double) {
        if current != clip.id {
            // A reply waiting for the mic is still said once it's free.
            let next = waiting
            stop()
            waiting = next
            current = clip.id
        }
        ticker?.cancel()
        player?.pause()
        elapsed = max(0, min(1, fraction)) * clip.duration
    }

    /// The finger lifted: on from there if it was playing.
    func endScrub(_ clip: AudioClip) {
        guard current == clip.id else { return }
        guard elapsed < clip.duration - 0.05 else { return finished() }
        player?.currentTime = elapsed
        if isPlaying {
            isPlaying = false
            resume()
        }
    }

    /// Forward or back from where it is, held to its ends.
    func skip(_ clip: AudioClip, by seconds: Double) {
        guard clip.duration > 0 else { return }
        seek(clip, to: ((current == clip.id ? elapsed : 0) + seconds) / clip.duration)
    }

    func pause() {
        player?.pause()
        isPlaying = false
        ticker?.cancel()
    }

    func resume() {
        guard player?.play() == true else { return }
        isPlaying = true
        tick()
    }

    /// Talking over it, or leaving it: the voice stops.
    func stop() {
        waiting = nil
        player?.stop()
        player = nil
        ticker?.cancel()
        isPlaying = false
        current = nil
        elapsed = 0
    }

    private func tick() {
        ticker?.cancel()
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let player = self.player else { return }
                self.elapsed = player.currentTime
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.finished() }
    }

    private func finished() {
        stop()
        guard !sessionIsTaken else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Replies voiced for talk mode, by message id. The latest 30 are kept as files in Caches,
/// so a spoken reply still plays after a relaunch (kept in memory, they went with the app).
/// iOS may clear Caches when space runs short; the words stay regardless.
@MainActor
@Observable
final class SpokenAudio {
    static let shared = SpokenAudio()
    static let keep = 30

    /// Each clip's file in `folder`, by message id.
    private var files: [String: String] = [:]
    /// Message ids, oldest first, so the oldest goes when there are too many.
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private let folder: URL
    /// The one that should start by itself when it appears.
    var autoplay: String?
    /// When it was voiced: it starts by itself only while that's recent.
    @ObservationIgnored var autoplayAt = Date.distantPast

    /// Whether this reply's voice starts by itself as its bubble appears: only within a minute of
    /// arriving. Without that, a reply voiced in a thread you'd left played by itself whenever you
    /// next opened that thread, much later.
    func startsByItself(_ id: String, now: Date = .now) -> Bool {
        autoplay == id && now.timeIntervalSince(autoplayAt) < 60
    }
    /// Replies the server is voicing right now, so a talk conversation knows one is coming.
    var voicing = 0

    init(folder: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "Spoken", directoryHint: .isDirectory)) {
        self.folder = folder
        let kept = (try? Data(contentsOf: folder.appending(path: "index.json")))
            .flatMap { try? JSONDecoder().decode([Kept].self, from: $0) } ?? []
        // Only what's still there: iOS may have cleared Caches since.
        for clip in kept where FileManager.default.fileExists(atPath: folder.appending(path: clip.file).path) {
            files[clip.id] = clip.file
            order.append(clip.id)
        }
    }

    func has(_ messageID: String) -> Bool { files[messageID] != nil }

    func url(for messageID: String) -> URL? { files[messageID].map { folder.appending(path: $0) } }

    func store(_ data: Data, for messageID: String, play: Bool) {
        // Percent-escaped, so any id makes a safe file name and no two share one.
        let name = messageID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? UUID().uuidString
        let file = name + "." + AudioClips.kind(of: data)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appending(path: file), options: .atomic)
        } catch {
            Logger(subsystem: Brand.appID, category: "SpokenAudio").failed("couldn't keep the clip", error)
            return
        }
        if let old = files[messageID], old != file { try? FileManager.default.removeItem(at: folder.appending(path: old)) }
        files[messageID] = file
        order.removeAll { $0 == messageID }
        order.append(messageID)
        while order.count > Self.keep {
            let oldest = order.removeFirst()
            if let gone = files.removeValue(forKey: oldest) { try? FileManager.default.removeItem(at: folder.appending(path: gone)) }
        }
        let index = order.compactMap { id in files[id].map { Kept(id: id, file: $0) } }
        try? JSONEncoder().encode(index).write(to: folder.appending(path: "index.json"), options: .atomic)
        // A talk conversation waiting for it plays it itself, so the bubble doesn't too.
        if play, !TalkLoop.shared.claim(messageID) {
            autoplay = messageID
            autoplayAt = .now
        }
    }

    private struct Kept: Codable {
        let id: String
        let file: String
    }
}
