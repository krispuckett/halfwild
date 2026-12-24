import ActivityKit
import AppIntents
import Foundation

/// A voice memo recording, in the Dynamic Island and on the Lock Screen, for long memos
/// recorded with the phone in a pocket. Your voice's bands sit in the island beside a
/// running time; held open, it offers Pause and Send, so a memo goes without unlocking.
struct AgentMemoAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// When the clock would have read 0:00 had it never paused; nil while paused.
        var runningSince: Date?
        /// Seconds recorded, shown as they are while paused.
        var seconds: Double
        /// Your voice as the island draws it: three dot bars (MemoVoice). Optional, so a memo
        /// begun by an older build still decodes.
        var voice: [Int]? = nil
    }
}

/// Pause or resume the memo from the island or the Lock Screen. Runs in the app, where the
/// recorder is; the widget extension only draws the button.
struct ToggleMemoPauseIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Pause or Resume Voice Memo"
    static let isDiscoverable = false
    /// Pinned to the app: without this the system ran the island's tap in the widget
    /// extension, where the recorder is compiled out, and the tap did nothing.
    static let supportedModes: IntentModes = .background
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await MemoRecorder.shared.togglePause()
        #endif
        return .result()
    }
}

/// Ends the memo and sends it, from the island or the Lock Screen.
struct SendMemoIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Send Voice Memo"
    static let isDiscoverable = false
    /// Pinned to the app: without this the system ran the island's tap in the widget
    /// extension, where the recorder is compiled out, and the tap did nothing.
    static let supportedModes: IntentModes = .background
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await MemoRecorder.shared.send()
        #endif
        return .result()
    }
}
