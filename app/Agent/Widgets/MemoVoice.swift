import SwiftUI

/// The memo island hearing you: three bars, like the Talk button's waveform, rising with your
/// voice. Silence is three short bars in a row; a word lifts the middle bar, and the bars
/// beside it follow a beat later, so a sentence ripples out from the middle; a full voice is
/// 3, 5, 3.
/// It's only worth having if the quality is high and the cost is low, so the island hears only
/// a handful of shapes, and only when one changes.
enum MemoVoice {
    /// Rows in the tallest bar.
    static let rows = 5
    /// Silence: one row in each column, level with the middle.
    static let calm = [1, 1, 1]

    /// Loudness (Listener.level, 0 to 1) smoothed for the island: it rises at once with a
    /// word and falls away over about a third of a second, so the bars hold through the
    /// gaps between syllables instead of flickering.
    struct Envelope {
        private(set) var value = 0.0
        /// How much is left after each second of quiet.
        var fall = 0.03

        mutating func hear(_ level: Double, after seconds: Double) {
            let kept = value * pow(fall, max(0, seconds))
            value = max(min(1, max(0, level)), kept)
        }
    }

    /// The middle bar for a smoothed level: 1 in a quiet room, 3 for a voice, 5 for a
    /// clear one. A quiet room sits near 0.1 (Listener maps -50 dB to 0 and -10 dB to 1).
    static func middle(_ level: Double) -> Int {
        level < 0.3 ? 1 : level < 0.55 ? 3 : 5
    }

    /// The three bars: the middle now, the sides two rows under the middle, and only once
    /// the middle has held a beat. So a word rises in the middle and spreads (1 5 1, then
    /// 3 5 3), and every shape is one of four: 1 1 1, 1 3 1, 1 5 1, 3 5 3.
    static func bars(middle: Int, before: Int) -> [Int] {
        let side = max(1, min(middle, before) - 2)
        return [side, middle, side]
    }
}

/// The three bars as lines at the wave's line weight (Theme.Wave), round capped: odd heights on a five-row
/// grid, so every bar ends on the same rows whatever the voice does. Stop motion, as the island
/// takes it.
struct MemoVoiceMeter: View {
    var bars: [Int] = MemoVoice.calm
    /// Bar to bar: a grid step (3 points is a 9 px step at 3x).
    var pitch: CGFloat = 3

    var body: some View {
        MeterLines(bars: bars, pitch: pitch)
            // Quiet rests a shade down, so three short bars in a row read as a hush, not as waiting.
            .opacity(bars.allSatisfy { $0 <= 1 } ? 0.5 : 1)
            .frame(width: 5 * pitch - pitch * 0.22, height: CGFloat(MemoVoice.rows) * pitch - pitch * 0.22)
            .contentTransition(.identity)
            .transaction { $0.animation = nil }
            .accessibilityHidden(true)
    }
}

private struct MeterLines: Shape {
    let bars: [Int]
    let pitch: CGFloat

    func path(in rect: CGRect) -> Path {
        // The wave's line, in whole pixels at 3x.
        let width = max(1, (Theme.Wave.line * 3).rounded()) / 3
        // A grid step is 78% mark: the bars keep that middle.
        let cell = pitch * 0.78
        let middle = CGFloat(MemoVoice.rows / 2) * pitch + cell / 2
        var lines = Path()
        for (i, height) in bars.prefix(3).enumerated() {
            let x = CGFloat(i * 2) * pitch + cell / 2
            // Half a bar: whole rows out from the middle, and never shorter than a short dash.
            let half = max(CGFloat(max(0, min(MemoVoice.rows, height) - 1) / 2) * pitch, pitch * 0.4)
            lines.move(to: CGPoint(x: x, y: middle - half))
            lines.addLine(to: CGPoint(x: x, y: middle + half))
        }
        return lines.strokedPath(StrokeStyle(lineWidth: width, lineCap: .round))
    }
}
