import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// A voice memo recording: your voice's bands in the island beside the running time; held
/// open, and on the Lock Screen, Pause and Send, so a pocket memo goes without unlocking the
/// phone.
struct MemoActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentMemoAttributes.self) { context in
            MemoRow(state: context.state)
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .activityBackgroundTint(MemoIsland.night.opacity(0.78))
                .activitySystemActionForegroundColor(MemoIsland.cream)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    MemoRow(state: context.state)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 4)
                }
            } compactLeading: {
                // The Talk mark rises with your voice.
                MemoVoiceMeter(bars: context.state.voice ?? MemoVoice.calm, pitch: 3)
                    .foregroundStyle(context.state.runningSince == nil ? MemoIsland.quiet : MemoIsland.sage)
                    .padding(.leading, 2)
            } compactTrailing: {
                MemoClock(state: context.state)
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(context.state.runningSince == nil ? MemoIsland.quiet : MemoIsland.sage)
                    .frame(maxWidth: 44)
            } minimal: {
                MemoVoiceMeter(bars: context.state.voice ?? MemoVoice.calm, pitch: 2.4)
                    .foregroundStyle(context.state.runningSince == nil ? MemoIsland.quiet : MemoIsland.sage)
            }
        }
    }
}

/// The time recorded: counting while it records, still while paused.
private struct MemoClock: View {
    let state: AgentMemoAttributes.ContentState

    var body: some View {
        if let since = state.runningSince {
            // The island draws a running clock afresh with every update and fades it back in:
            // with your voice moving the meter it sat a quarter dimmer while you talked. Two
            // copies, one over the other, and the dip all but goes.
            ZStack {
                Text(timerInterval: since...Date.distantFuture, countsDown: false)
                Text(timerInterval: since...Date.distantFuture, countsDown: false)
            }
        } else {
            Text(Duration.seconds(state.seconds), format: .time(pattern: .minuteSecond))
        }
    }
}

/// Your voice, the time, and round Pause and Send: one row, in the island
/// held open and on the Lock Screen. The system's labeled capsules looked poor here.
private struct MemoRow: View {
    let state: AgentMemoAttributes.ContentState
    private var paused: Bool { state.runningSince == nil }

    var body: some View {
        HStack(spacing: 12) {
            // Your voice, in the Talk mark's bars.
            MemoVoiceMeter(bars: state.voice ?? MemoVoice.calm, pitch: 3.6)
                .foregroundStyle(paused ? MemoIsland.quiet : MemoIsland.sage)
            MemoClock(state: state)
                .font(.system(size: 30, weight: .semibold).monospacedDigit())
                .foregroundStyle(paused ? MemoIsland.quiet : MemoIsland.cream)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Spacer(minLength: 4)
            Button(intent: ToggleMemoPauseIntent()) {
                Image(systemName: paused ? "play.fill" : "pause.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(MemoIsland.cream)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(MemoIsland.cream.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(paused ? "Resume" : "Pause")
            Button(intent: SendMemoIntent()) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(MemoIsland.night)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(MemoIsland.sage))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Send memo")
        }
    }
}

/// The island's night palette, as the reply island wears it.
private enum MemoIsland {
    static var night: Color { Palette.current.night(\.paper) }
    static var cream: Color { Palette.current.night(\.ink) }
    static var quiet: Color { Palette.current.night(\.quiet) }
    static var sage: Color { Palette.current.night(\.accent) }
}
