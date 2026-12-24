import ActivityKit
import SwiftUI
import WidgetKit

/// The world's island scene in the Dynamic Island while the server works, as the in-app thinking
/// island shows it (a still the app rendered, WorldStill); the Lock Screen shows the status line
/// and then the answer. A tap opens the thread.
struct TurnActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentTurnAttributes.self) { context in
            // Night glass on the Lock Screen too: the paper tint turned mustard over
            // the wallpaper while the words resolved to cream.
            TurnLockScreen(context: context)
                .activityBackgroundTint(Island.night.opacity(0.78))
                .activitySystemActionForegroundColor(Island.cream)
                .widgetURL(TurnActivityWidget.url(context))
        } dynamicIsland: { context in
            let island = DynamicIsland {
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 6) {
                        // Done: the check in the accent beside the time it took.
                        if context.state.finishedAt != nil, !context.state.failed {
                            Image(systemName: "checkmark")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Island.sage)
                        }
                        TurnClock(context: context)
                            .font(.system(size: 15, weight: .medium).monospacedDigit())
                            .foregroundStyle(Island.cream.opacity(0.7))
                    }
                    .padding(.trailing, 6)
                    .padding(.top, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if let reply = context.state.heldOpen, TurnActivityWidget.answered(context) {
                        // Held open on an answer, the full message opens up with a way to reply inline:
                        // as much of it as the island holds, then Open and Reply, which answers by voice in
                        // this thread.
                        ExpandedReply(reply: reply, failed: context.state.failed, fourLines: TurnActivityWidget.fourLines(context),
                                      threadID: context.attributes.threadID, activityID: context.activityID)
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(context.state.reply ?? context.state.status)
                                .font(.system(size: 15))
                                .foregroundStyle(Island.cream)
                                .lineLimit(context.state.reply == nil ? 1 : 3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            // The mountains, as a still (WorldStill).
                            WorldStillImage()
                                .frame(height: 52)
                                .frame(maxWidth: .infinity)
                                .clipShape(.rect(cornerRadius: 12, style: .continuous))
                        }
                        .padding(.horizontal, 6)
                        .padding(.top, 6)
                    }
                }
            } compactLeading: {
                // The scene runs through both windows with the camera between them. Without a
                // still (no App Group), a plain island: a mark here and the clock on the other side.
                if StillWindow.hasStill {
                    StillWindow(side: .leading)
                } else {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Island.cream)
                        .frame(width: StillWindow.width)
                        .accessibilityHidden(true)
                }
            } compactTrailing: {
                // "!" only when a turn really failed. Stale means the app was suspended
                // mid-reply while the server finished it; that read as an error.
                if context.state.finishedAt != nil {
                    Image(systemName: context.state.failed ? "exclamationmark" : "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(context.state.failed ? Island.cream : Island.sage)
                        .frame(width: StillWindow.width)
                } else if context.isStale {
                    Color.clear.frame(width: StillWindow.width)
                } else if StillWindow.hasStill {
                    StillWindow(side: .trailing)
                } else {
                    TurnClock(context: context)
                        .font(.system(size: 14, weight: .medium).monospacedDigit())
                        .foregroundStyle(Island.cream.opacity(0.7))
                        .frame(maxWidth: 44)
                }
            } minimal: {
                WorldStillImage(pixelHeight: 72)
                    .frame(width: 24, height: 24)
                    .clipShape(Circle())
            }
            .keylineTint(Island.sage)
            .widgetURL(TurnActivityWidget.url(context))
            // Answered, the reply runs wider, and a long one reaches nearer the island's foot for a
            // fourth line (ExpandedReply.fillsIsland).
            guard TurnActivityWidget.answered(context) else { return island }
            let wide = island.contentMargins(.horizontal, 12, for: .expanded)
            return TurnActivityWidget.fourLines(context) ? wide.contentMargins(.bottom, ExpandedReply.footMargin, for: .expanded) : wide
        }
    }

    static func url(_ context: ActivityViewContext<AgentTurnAttributes>) -> URL? {
        URL(string: "\(Brand.scheme)://thread/\(context.attributes.threadID)")
    }

    /// Held open, the answer takes four lines: the server's island version, written to fit them,
    /// or a reply long enough to fill them.
    static func fourLines(_ context: ActivityViewContext<AgentTurnAttributes>) -> Bool {
        guard let shown = context.state.heldOpen else { return false }
        return shown != context.state.reply || shown.count > ExpandedReply.fillsIsland
    }

    /// The answer has landed: the expanded island gives it the room.
    static func answered(_ context: ActivityViewContext<AgentTurnAttributes>) -> Bool {
        context.state.finishedAt != nil && context.state.reply != nil
    }
}

/// One window of the closed island: its half of the world's island scene, the camera between
/// the two. Its edges fade at the island's rounded end and softer at the camera.
private struct StillWindow: View {
    enum Side { case leading, trailing }

    let side: Side

    static let width: CGFloat = 28
    static let height: CGFloat = 20

    /// The app has rendered the world's still for this hour's light.
    static var hasStill: Bool { WorldStill.load(light: WorldStill.light(at: .now)) != nil }

    var body: some View {
        // The scene laid across both windows, each showing its own half.
        WorldStillImage(pixelHeight: Self.height * 3)
            .frame(width: Self.width * 2, height: Self.height)
            .frame(width: Self.width, height: Self.height, alignment: side == .leading ? .leading : .trailing)
            .clipped()
            .clipShape(.rect(cornerRadius: 5, style: .continuous))
            .mask {
                LinearGradient(stops: side == .leading
                               ? [.init(color: .clear, location: 0), .init(color: .black, location: 0.25),
                                  .init(color: .black, location: 0.9), .init(color: .clear, location: 1)]
                               : [.init(color: .clear, location: 0), .init(color: .black, location: 0.1),
                                  .init(color: .black, location: 0.75), .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .accessibilityHidden(true)
    }
}

/// The answer, held open: as many lines of it as the island holds, in the reply's own
/// type, cut with an ellipsis where it runs out, then the card's footer words. Open goes to the
/// thread; Reply records a memo in the island for the thread (ReplyByVoiceIntent). A failed turn
/// offers Open alone.
private struct ExpandedReply: View {
    /// Past this many characters (three full lines) an answer opens the island to its tallest
    /// for a fourth line; a shorter one takes the island its own lines need.
    static let fillsIsland = 150
    /// The foot margin for four lines. At 2 points the words were laid out past the island's
    /// visible foot and the footer words sat under its edge; at 14 a fourth line didn't fit.
    static let footMargin: CGFloat = 6

    let reply: String
    let failed: Bool
    var fourLines = false
    let threadID: String
    let activityID: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // As many lines as the island holds above the footer words: four on an iPhone 18 Pro for
            // the server's island version or a long answer, a short one its own.
            Text(reply)
                .font(.system(size: 15))
                .lineSpacing(2)
                .foregroundStyle(Island.cream)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .layoutPriority(-1)
            if fourLines {
                // Asks for more than the island has, so it opens to its tallest and the words take
                // what's left above the footer: sized by words that fit, the island came up short
                // of the footer words. Gives way first, so it's only ever the room left over.
                Color.clear
                    .frame(minHeight: 0, idealHeight: 400)
                    .layoutPriority(-2)
            }
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                if let url = URL(string: "\(Brand.scheme)://thread/\(threadID)") {
                    Link(destination: url) { IslandWord(title: "Open") }
                }
                if !failed {
                    Button(intent: ReplyByVoiceIntent(threadID: threadID, activityID: activityID)) {
                        IslandWord(title: "Reply")
                    }
                    .buttonStyle(.plain)
                }
            }
            // Clear of the island's rounded corner, at a height the island can count on.
            .padding(.trailing, 16)
            .frame(height: IslandWord.height)
        }
        .padding(.horizontal, 6)
    }
}

/// A footer word in the island: the card's caption weight, in the night's cream, with a tap
/// that reaches past its line.
private struct IslandWord: View {
    static let height: CGFloat = 26
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Island.cream)
            .padding(.horizontal, 10)
            .frame(minWidth: 52, minHeight: Self.height)
            .contentShape(Rectangle())
    }
}

/// The island is always night: the palette after dark.
private enum Island {
    static var night: Color { Palette.current.night(\.paper) }
    static var cream: Color { Palette.current.night(\.ink) }
    static var quiet: Color { Palette.current.night(\.quiet) }
    static var sage: Color { Palette.current.night(\.accent) }
}

/// Time taken: counting while the server works, fixed once the answer lands.
private struct TurnClock: View {
    let context: ActivityViewContext<AgentTurnAttributes>

    var body: some View {
        if let end = context.state.finishedAt {
            Text(Duration.seconds(end.timeIntervalSince(context.attributes.startedAt)),
                 format: .time(pattern: .minuteSecond))
        } else if context.isStale {
            Text("Away")
        } else {
            Text(timerInterval: context.attributes.startedAt...Date.distantFuture, countsDown: false)
                .multilineTextAlignment(.trailing)
        }
    }
}

private struct TurnLockScreen: View {
    let context: ActivityViewContext<AgentTurnAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                // The mountains, small, as a still (WorldStill).
                WorldStillImage()
                    .frame(width: 72, height: 24)
                    .clipShape(.rect(cornerRadius: 6, style: .continuous))
                Spacer(minLength: 8)
                TurnClock(context: context)
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(Island.quiet)
            }
            if let reply = context.state.reply {
                Text(reply)
                    .font(.system(size: 15))
                    .foregroundStyle(Island.cream)
                    .lineLimit(4)
            } else {
                // Stale: the phone put the app to sleep mid-reply, so the island stopped hearing
                // from it; the server finishes regardless (an earlier "Stopped updating" line that
                // pointed at Messages read as broken, and at the wrong place for an app turn).
                Text(context.isStale ? "Still working. The answer lands in the app." : context.state.status)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Island.cream)
                    .lineLimit(1)
                Text(context.attributes.question)
                    .font(.system(size: 13))
                    .foregroundStyle(Island.quiet)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }
}
