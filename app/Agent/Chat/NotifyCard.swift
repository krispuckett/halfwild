import SwiftUI

/// Where the question about notifications stands. It waits for a quiet moment in the thread, and
/// goes back to waiting when a message is sent.
struct NotifyAsk: Equatable {
    private enum Stage { case none, waiting, up }
    private var stage = Stage.none

    var isWaiting: Bool { stage == .waiting }
    var isUp: Bool { stage == .up }

    mutating func want() { if stage == .none { stage = .waiting } }
    mutating func show() { if stage == .waiting { stage = .up } }
    mutating func setAside() { if stage == .up { stage = .waiting } }
}

/// Asks about notifications, once, in the thread and in plain words: after the agent's first words,
/// when there is something to be told about. iOS's own question comes only if they say yes here.
struct NotifyCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Card.dividedGap) {
            VStack(alignment: .leading, spacing: Theme.Card.gap) {
                Text("Know when \(Brand.name) replies")
                    .font(Theme.Card.title)
                    .tracking(Theme.Card.titleTracking)
                Text("Leave the app while \(Brand.name) works, and this iPhone tells you when the answer is in.")
                    .font(.subheadline)
                    .lineSpacing(3)
                    .foregroundStyle(Theme.quiet)
            }
            .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(Theme.line).frame(height: 0.5)
            HStack {
                Button { model.answerNotifications(false) } label: {
                    Text("Not now").font(.caption).foregroundStyle(Theme.quiet).frame(minWidth: 44, alignment: .leading).footerTap()
                }
                .buttonStyle(PressStyle())
                Spacer(minLength: 8)
                FooterWord("Turn on") { model.answerNotifications(true) }
            }
        }
        .cardSurface()
    }
}

/// A row that takes its room in the thread bit by bit as it fades in, so what's above it moves once.
struct UnfoldingRow: Transition {
    /// The list's gap above it, which opens with it.
    let gap: CGFloat

    func body(content: Content, phase: TransitionPhase) -> some View {
        Unfold(open: phase.isIdentity ? 1 : 0) { content }
            .padding(.top, phase.isIdentity ? 0 : -gap)
            .opacity(phase.isIdentity ? 1 : 0)
    }

    private struct Unfold: Layout {
        var open: CGFloat
        var animatableData: CGFloat {
            get { open }
            set { open = newValue }
        }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let whole = subviews.first?.sizeThatFits(.init(width: proposal.width, height: nil)) ?? .zero
            return CGSize(width: whole.width, height: whole.height * max(open, 0))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: .init(width: bounds.width, height: nil))
        }
    }
}
