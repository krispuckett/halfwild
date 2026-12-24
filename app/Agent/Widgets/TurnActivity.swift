import ActivityKit
import AppIntents
import Foundation

/// A turn running away from the app (you left mid-reply, or the server started one for a
/// share), as a Live Activity: the world's island scene in the Dynamic Island, the server's
/// status line, the time it has taken, then the answer.
struct AgentTurnAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// The server's latest status line, in its own words.
        var status: String
        /// The answer in plain words, once it lands.
        var reply: String?
        var failed = false
        var finishedAt: Date?
        /// The whole answer restated by the server to fit the island held open, about 200 characters,
        /// since the island can't expand further or scroll. Only for an answer that landed while you
        /// were away; Open and the notification keep the reply whole. Optional, so an older server's
        /// update still decodes.
        var island: String? = nil

        /// What the island held open shows: the island version when there is one, else the reply,
        /// cut to fit. A failed turn's words are its own.
        var heldOpen: String? {
            guard !failed, let island, !island.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return reply }
            return island
        }
    }

    let question: String
    let threadID: String
    let startedAt: Date
    /// The turn the server runs this for, when the server started the activity itself by push (a
    /// share): the app sends this activity's update token under it (PushStartedActivities).
    /// Optional, so it decodes with decodeIfPresent and an activity started before it existed
    /// still decodes.
    var clientID: String? = nil
}

/// Reply by voice from a reply's island, so a reply can be answered inline rather than read
/// truncated: a memo recorded in the island, sent into this reply's thread. The reply's island goes as the memo's comes up. Runs in the app, where the recorder
/// is: an audio recording intent so the mic may start with the app away, a Live Activity intent
/// so its island may start there, and pinned to the app, or the system runs the tap in the
/// widget extension and nothing happens.
struct ReplyByVoiceIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Reply by Voice"
    static let isDiscoverable = false
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    @Parameter(title: "Thread")
    var threadID: String

    /// The reply's island, ended once the memo's is up.
    @Parameter(title: "Island")
    var activityID: String

    init() {}

    init(threadID: String, activityID: String) {
        self.threadID = threadID
        self.activityID = activityID
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        switch await IslandMemo.reply(in: threadID, island: activityID) {
        case .started, .stopped, .busy:
            break
        case .needsApp, .failed:
            // The mic couldn't start away from the app: the thread opens, recording a memo there.
            IslandMemo.log.notice("opening the app for the reply")
            if systemContext.currentMode.canContinueInForeground {
                try await continueInForeground(alwaysConfirm: false)
            } else {
                throw needsToContinueInForegroundError(alwaysConfirm: false)
            }
            IntentInbox.post(.memoIn(threadID))
        }
        #endif
        return .result()
    }
}
