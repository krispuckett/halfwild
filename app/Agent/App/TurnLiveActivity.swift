import ActivityKit
import Foundation
import os
import UIKit

/// Which turn each of the app's islands is for, by activity id, kept across launches: the sweep
/// that ends an island tells the server which turn's it was, even after the process that
/// started it is gone.
enum IslandTurns {
    private static let key = "islandTurns"

    static func remember(_ clientID: String, for activityID: String, in defaults: UserDefaults = .standard) {
        var all = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        all[activityID] = clientID
        defaults.set(all, forKey: key)
    }

    static func clientID(for activityID: String, in defaults: UserDefaults = .standard) -> String? {
        (defaults.dictionary(forKey: key) as? [String: String])?[activityID]
    }

    /// Only these activities' turns stay; the rest have ended.
    static func keep(only activityIDs: Set<String>, in defaults: UserDefaults = .standard) {
        let all = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        defaults.set(all.filter { activityIDs.contains($0.key) }, forKey: key)
    }
}

/// The Live Activity for one turn. Quietly absent when Live Activities are off.
@MainActor
final class TurnLiveActivity {
    nonisolated private static let log = Logger(subsystem: Brand.appID, category: "TurnLiveActivity")

    /// ActivityKit's update and end are nonisolated and Activity isn't Sendable; this
    /// runner is the only place that ever touches its handle, one call at a time.
    nonisolated(unsafe) private let activity: Activity<AgentTurnAttributes>?
    private var state: AgentTurnAttributes.ContentState

    /// Every update promises the next within this; if the process dies mid-turn the
    /// island says so instead of counting forever.
    private static let heartbeat: TimeInterval = 90

    /// The activities this process started and hasn't finished. However late their last
    /// update (a suspended background task), they are never orphans.
    private static var running: Set<String> = []

    /// The server has this activity's push token and updates it itself, so it keeps going while
    /// the app sleeps.
    private(set) var brainUpdates = false
    private var tokenTask: Task<Void, Never>?

    /// The update on its way: each waits for the one before it. Sent side by side, a status line
    /// could land after the answer and leave the island working.
    private var updating: Task<Void, Never>?
    /// Let go of or finished: no status line goes after it.
    private var over = false
    #if DEBUG
    /// What went to the island, in the order it went, for the tests.
    private(set) var sent: [String] = []
    #endif

    /// `update` once every one before it has gone, with the state as it was when it was asked for.
    private func inOrder(_ name: String, _ update: @escaping @MainActor () async -> Void) async {
        let before = updating
        let next = Task {
            await before?.value
            await update()
            #if DEBUG
            sent.append(name)
            #endif
        }
        updating = next
        await next.value
    }

    /// `clientID` and `client`: the turn the server is running, so it can push the island's
    /// updates itself. Without them only the app updates it.
    init(question: String, threadID: String, clientID: String? = nil, client: (any BrainClient)? = nil) {
        state = .init(status: "Asking \(Brand.name)")
        // Capped like the status and reply: the island shows one line of it, so a long
        // dictation doesn't ride along whole in the activity's payload.
        let attributes = AgentTurnAttributes(question: String(question.prefix(Self.questionLimit)), threadID: threadID,
                                                 startedAt: .now)
        do {
            let started = try Activity.request(attributes: attributes,
                                               content: .init(state: state, staleDate: .now.addingTimeInterval(Self.heartbeat)),
                                               // Updated by push only from a server that does it.
                                               pushType: clientID == nil || !Push.entitled || !Features.current.has(.liveActivity) ? nil : .token)
            Self.running.insert(started.id)
            activity = started
            keepAliveTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(Self.keepAlive))
                    guard let self, !Task.isCancelled else { return }
                    if Date.now.timeIntervalSince(self.pushed) >= Self.keepAlive - 1 { await self.push() }
                }
            }
            if let clientID, let client {
                let updates = started.pushTokenUpdates
                tokenTask = Task { @MainActor [weak self] in
                    for await data in updates {
                        let hex = data.map { String(format: "%02x", $0) }.joined()
                        do {
                            try await client.registerActivity(token: hex, clientId: clientID)
                            self?.brainUpdates = true
                            IslandTurns.remember(clientID, for: started.id)
                        } catch BrainError.notFound {
                            Features.report(.liveActivity)
                        } catch {
                            Self.log.failed("the server didn't take the token", error)
                        }
                    }
                }
            }
        } catch {
            // No Live Activity (off in Settings, or the system said no): the Ask still runs.
            Self.log.failed("not started", error)
            activity = nil
        }
    }

    /// You're in the app, so nothing on the Lock Screen or in the island is news: every
    /// activity goes at once (answers already read, turns orphaned by a process that died),
    /// except turns this process is still running, which end themselves when the answer
    /// lands. Runs at launch and every return to the app, stale or not, so a frozen
    /// "Still working" never stays.
    nonisolated static func sweep() async {
        // A background launch doesn't mean you're in the app: the system wakes it to hand over the
        // token of an island the server just started for a share, which must stay up.
        guard await MainActor.run(body: { UIApplication.shared.applicationState != .background }) else { return }
        let mine = await MainActor.run { Self.running }
        let now = Date.now
        var swept = 0
        var ended: [String] = []
        var up: Set<String> = []
        for activity in Activity<AgentTurnAttributes>.activities {
            // One starting this instant may not be in `running` yet.
            guard !mine.contains(activity.id), now.timeIntervalSince(activity.attributes.startedAt) > 5 else {
                up.insert(activity.id)
                continue
            }
            await activity.end(nil, dismissalPolicy: .immediate)
            swept += 1
            if let clientID = activity.attributes.clientID ?? IslandTurns.clientID(for: activity.id) { ended.append(clientID) }
        }
        if swept > 0 { log.notice("swept \(swept), \(mine.count) still riding") }
        // The server counted these islands as up, and a turn's answer under one came quietly, with no
        // island to show it: told they're gone, the answer comes as a banner.
        IslandTurns.keep(only: up)
        guard !ended.isEmpty else { return }
        let client = BrainSource.makeClient()
        for clientID in ended { try? await client.endActivity(clientId: clientID) }
    }

    /// How long a finished turn's card stays on the Lock Screen when you're away. The
    /// answer also comes as a notification, so this is a glance, not a record.
    static let linger: TimeInterval = 2 * 60

    /// ActivityKit drops any update over 4 KB, so a long answer lost the final one.
    /// The island shows four lines at most; these caps are well past that.
    private static let replyLimit = 500
    private static let islandLimit = 300
    private static let statusLimit = 200
    private static let questionLimit = 200

    /// A new status line: the only update a running turn sends. The island shows a still, so the
    /// app sends it no frames.
    func status(_ text: String) async {
        state.status = String(text.prefix(Self.statusLimit))
        await push()
    }

    /// When the island was last sent anything.
    private var pushed = Date.now
    /// A turn gone quiet (a long tool call) is sent its state again
    /// this often, so the heartbeat holds while this process still runs it.
    private static let keepAlive: TimeInterval = 60
    private var keepAliveTask: Task<Void, Never>?

    /// The app is about to be suspended mid-reply and can't touch this again until you
    /// come back: it ends now with a word, leaving the island and, after `linger`, the
    /// Lock Screen. Resting it instead left a frozen island up for good. The server
    /// finishes the reply regardless and it arrives as a notification.
    func letGo(_ text: String) async {
        keepAliveTask?.cancel()
        over = true
        state.status = String(text.prefix(Self.statusLimit))
        if brainUpdates {
            // The server carries it from here: its status lines and then the answer arrive by
            // push, so the island stays up instead of letting go.
            let carried = ActivityContent(state: state, staleDate: .now.addingTimeInterval(15 * 60))
            await inOrder("carried") { await self.activity?.update(carried) }
            // The app hangs up on the turn now, so it no longer ends this itself: back in
            // the app, the sweep clears it like any other.
            if let id = activity?.id { Self.running.remove(id) }
            return
        }
        // Ended here, so its push token is no use to the server.
        tokenTask?.cancel()
        let last = ActivityContent(state: state, staleDate: nil)
        let gone = Date.now.addingTimeInterval(Self.linger)
        await inOrder("let go") { await self.activity?.end(last, dismissalPolicy: .after(gone)) }
        if let id = activity?.id { Self.running.remove(id) }
    }

    /// The answer stays up long enough to read, then the island lets go; `lingering`
    /// false lets go at once (a chat reply that landed while you were in the app). `island`: the
    /// answer restated to fit the island held open, when there is one.
    func finish(reply: String, failed: Bool, lingering: Bool = true, island: String? = nil) async {
        keepAliveTask?.cancel()
        over = true
        state.reply = String(reply.prefix(Self.replyLimit))
        state.island = island.map { String($0.prefix(Self.islandLimit)) }
        state.failed = failed
        state.finishedAt = .now
        defer {
            if let id = activity?.id { Self.running.remove(id) }
            tokenTask?.cancel()
        }
        guard lingering else {
            let last = ActivityContent(state: state, staleDate: nil)
            await inOrder("ended") { await self.activity?.end(last, dismissalPolicy: .immediate) }
            return
        }
        // Away from the app, the done state shows where you can see it: the island expands on the
        // answer and its check, and stays in the island (an ended activity leaves it at once) until
        // the app is opened and its sweep ends it. The server sends the same by push, for when the
        // app is asleep; awake, the app does it too. One update: a second one soon after cut the
        // alert's expanded view short, so the reply flashed and the island snapped to compact.
        let done = ActivityContent(state: state, staleDate: .now.addingTimeInterval(Self.doneStays))
        let alert = AlertConfiguration(title: failed ? "\(Brand.name) couldn't finish" : "\(Brand.name)",
                                       body: "\(state.reply ?? "Done.")", sound: .default)
        await inOrder("done") { await self.activity?.update(done, alertConfiguration: alert) }
    }

    /// How long a done island stays up when you're away and don't come back.
    static let doneStays: TimeInterval = 10 * 60

    /// Sends the state as it stands.
    private func push() async {
        guard !over else { return }
        pushed = .now
        let content = ActivityContent(state: state, staleDate: .now.addingTimeInterval(Self.heartbeat))
        await inOrder(state.status) { await self.activity?.update(content) }
    }
}
