import SwiftUI

/// Tapbacks, both ways: yours on the agent's replies, from the long-press menu's palette,
/// and the agent's on your messages. The iMessage six, by the names the server uses, drawn
/// as SF Symbols.
enum Reaction: String, CaseIterable, Identifiable, Sendable {
    case love, like, dislike, laugh, emphasize, question

    var id: String { rawValue }

    /// The ones in your menu: the heart, thumbs up and thumbs down. The agent still uses all
    /// six on your messages, and any of them still draws.
    static let palette: [Reaction] = [.love, .like, .dislike]

    /// The SF Symbol it shows.
    var systemImage: String {
        switch self {
        case .love: "heart.fill"
        case .like: "hand.thumbsup.fill"
        case .dislike: "hand.thumbsdown.fill"
        case .laugh: "face.smiling"
        case .emphasize: "exclamationmark.2"
        case .question: "questionmark"
        }
    }

    var name: String {
        switch self {
        case .love: "Love"
        case .like: "Like"
        case .dislike: "Dislike"
        case .laugh: "Laugh"
        case .emphasize: "Emphasize"
        case .question: "Question"
        }
    }
}

/// A tapback on a message: its symbol in a small glass circle.
struct ReactionBadge: View {
    let reaction: Reaction

    /// A tapback in the long-press menu: ink, or the accent for the one already on the
    /// message (a menu tints its images, so the accent is baked into the chosen one).
    @MainActor
    static func icon(_ reaction: Reaction, chosen: Bool) -> Image {
        guard chosen, let image = UIImage(systemName: reaction.systemImage) else { return Image(systemName: reaction.systemImage) }
        return Image(uiImage: image.withTintColor(UIColor(Theme.accent), renderingMode: .alwaysOriginal))
    }

    var body: some View {
        Image(systemName: reaction.systemImage)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.accent)
            .frame(width: 30, height: 30)
            .glassEffect(.regular, in: .circle)
            .accessibilityLabel(reaction.name)
    }
}

/// Replies you might send next, under the agent's latest reply: each one, tapped,
/// is sent as it is. Drawn as the choice card's options are, dashed until chosen.
struct SuggestionRow: View {
    let suggestions: [String]
    let send: (String) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(suggestions, id: \.self) { text in
                    Button { send(text) } label: {
                        Text(text)
                            .font(.subheadline)
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .background(Theme.highlight, in: .capsule)
                            .fingerTap(height: 36)
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityHint("Sends it")
                }
            }
            .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        // The app's fade at the scroll's end, the Upcoming tabs', at the screen's edge
        // the chips run past the column to: the last chip fades there instead of a hard cut.
        .mask {
            HStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: edgeFade)
            }
            .padding(.horizontal, -Theme.Message.horizontalPadding)
        }
    }

    /// The tabs' fade: 28 points, grown with the text.
    @ScaledMetric(relativeTo: .headline) private var edgeFade: CGFloat = 28
}
