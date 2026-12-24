import SwiftUI

/// The done mark on to-dos and closed questions: the system's circle, filled with a check when
/// done, quiet while open and the accent once done. Shared with the reminder's rich notification.
struct DoneMark: View {
    var done: Bool
    /// Sized with the words beside it: the to-do rows' title3, a step larger in the notification.
    var font: Font = .title3

    /// How long a check takes, and its curve: quick, and settling without a bounce.
    static let animation = Animation.easeOut(duration: 0.42)

    var body: some View {
        Image(systemName: done ? "checkmark.circle.fill" : "circle")
            .font(font)
            .foregroundStyle(done ? Theme.accent : Theme.quiet)
            .contentTransition(.symbolEffect(.replace))
            .accessibilityHidden(true)
    }
}

// The item's words with the strike drawn across them like a pen, left to right,
// the words going quiet behind it; `progress` 0 is plain, 1 struck.
struct StruckText: View, Animatable {
    let text: String
    var progress: Double
    /// The To-dos rows strike their titles in the Upcoming rows' weight.
    var font: Font = .body
    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let words = Text(text).font(font)
        words
            .foregroundStyle(Theme.ink)
            .mask { wipe(from: progress, to: 1) }
            .overlay(alignment: .topLeading) {
                words
                    .foregroundStyle(Theme.quiet)
                    .strikethrough(color: Theme.quiet)
                    .mask { wipe(from: 0, to: progress) }
                    // The same words drawn twice; VoiceOver reads them once.
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func wipe(from start: Double, to end: Double) -> some View {
        GeometryReader { geo in
            Rectangle()
                .frame(width: max(0, geo.size.width * (end - start)))
                .offset(x: geo.size.width * start)
        }
    }
}
