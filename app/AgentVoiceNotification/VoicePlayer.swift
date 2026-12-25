import AVFoundation
import SwiftUI

// The house voice player, copied from Agent/Chat/AudioBubble.swift so the
// long-press view plays a note the way the thread does. The app's copy carries talk mode
// (the mic, a conversation's session), which a notification has none of; what's left is
// the same drawing and the same player. A change to the bubble belongs here too.

/// Play and pause, a waveform in the house's lines that fills as it plays and scrubs under a
/// finger, and the time left.
struct VoiceBubble: View {
    let clip: AudioClip?
    /// The note's length from the server, for the time left before the audio is read.
    let duration: Double
    var failed = false
    let playback: AudioPlayback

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
                    .contentShape(Circle())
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
                .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                    guard let clip else { return }
                    playback.seek(clip, to: value.location.x / LineWave.width)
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
    }

    private var isPlaying: Bool { playback.isPlaying && playback.current == clip?.id }

    private var progress: Double {
        guard let clip, playback.current == clip.id, clip.duration > 0 else { return 0 }
        return playback.elapsed / clip.duration
    }

    private var secondsLeft: Int? {
        let total = clip?.duration ?? duration
        guard total > 0 else { return nil }
        let left = clip.map { playback.current == $0.id ? max(0, $0.duration - playback.elapsed) : $0.duration } ?? total
        return Int(left.rounded(.up))
    }

    private var timeLeft: String {
        secondsLeft.map { String(format: "%d:%02d", $0 / 60, $0 % 60) } ?? ""
    }

    private var spokenTimeLeft: String {
        secondsLeft.map { Duration.seconds($0).formatted(.units(allowed: [.minutes, .seconds], width: .wide)) + " left" } ?? ""
    }
}

/// The waveform as upright lines at the wave's weight (Theme.Wave) with round caps, loudest tallest,
/// the played part in the voice's ink.
struct LineWave: View {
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

    /// The length and the waveform, read off the main actor (where LineWave.columns can't be
    /// read; VoiceLevels.columns is the same 34).
    @concurrent
    static func read(id: String, url: URL) async throws -> AudioClip {
        let read = try VoiceLevels.read(url, columns: VoiceLevels.columns)
        return AudioClip(id: id, url: url, duration: read.duration, levels: read.levels)
    }
}

/// The one player. It plays through the silent switch, like a voice memo.
@MainActor
@Observable
final class AudioPlayback: NSObject, AVAudioPlayerDelegate {
    private(set) var current: String?
    private(set) var isPlaying = false
    private(set) var elapsed: Double = 0
    private var player: AVAudioPlayer?
    private var ticker: Task<Void, Never>?

    override init() {
        super.init()
        Self.watchForInterruptions(of: self)
    }

    /// A call, Siri or an alarm takes the audio and the player stops under it; the button
    /// showed Pause over silence after. Off the main actor on purpose: these
    /// arrive on whatever queue posted them.
    nonisolated private static func watchForInterruptions(of playback: AudioPlayback) {
        let center = NotificationCenter.default
        // iOS 27 reports an interruption as the session going inactive; the older notice
        // is watched too.
        for name in [AVAudioSession.didBecomeInactiveNotification, AVAudioSession.interruptionNotification] {
            _ = center.addObserver(forName: name, object: nil, queue: nil) { [weak playback] _ in
                Task { @MainActor in playback?.interrupted() }
            }
        }
    }

    /// Only when the player really stopped. Play picks up where it stopped.
    private func interrupted() {
        guard isPlaying, player?.isPlaying != true else { return }
        isPlaying = false
        ticker?.cancel()
    }

    func toggle(_ clip: AudioClip) {
        if current == clip.id, player != nil {
            isPlaying ? pause() : resume()
        } else {
            play(clip)
        }
    }

    func play(_ clip: AudioClip, from time: Double = 0) {
        halt()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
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
            if current == clip.id { stop() }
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

    /// Leaving it: the voice stops, and music it paused picks up again, also when the view
    /// closes mid-play.
    func stop() {
        let was = player != nil
        halt()
        if was { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    /// The voice stops, the session kept: the next clip plays straight on.
    private func halt() {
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
        Task { @MainActor in self.stop() }
    }
}
