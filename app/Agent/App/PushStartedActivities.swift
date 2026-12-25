import ActivityKit
import Foundation
import os

/// The phone's push-to-start token, which iOS hands over once a launch. Kept, so a server paired since, or
/// one asleep at launch, still gets it: a share showed no island until the app had been closed and opened.
@MainActor
final class StartToken {
    static let shared = StartToken()
    private var token: String?
    private let sent = TokensSent()

    func arrived(_ token: String, for client: any BrainClient) async {
        self.token = token
        await offer(to: client)
    }

    /// To a paired server that hasn't taken it yet: after pairing, as the app comes back, and as the
    /// server does.
    func offer(to client: any BrainClient) async {
        guard let token, let live = client as? LiveBrainClient else { return }
        await sent.once("\(live.base.absoluteString) \(live.token) \(token)") { try await live.registerStartToken(token) }
    }
}

/// Turn Live Activities the server starts itself, by push, the moment a share lands:
/// the share sheet can't draw in the real Dynamic Island, so the island takes it up there. The app hands the server its push-to-start token (StartToken), and adopts each activity
/// the server starts by sending that activity's update token under the turn's clientID, the way
/// the app's own turns do (TurnLiveActivity), so the server's status lines and the end reach it.
///
/// Started from the app delegate, so it runs on every launch, including the background
/// launch the system makes to hand over a pushed activity's token.
@MainActor
enum PushStartedActivities {
    private static let log = Logger(subsystem: Brand.appID, category: "PushStartedActivities")

    private static var observing = false
    /// Activities whose update tokens are already going to the server, by activity id.
    private static var adopted: Set<String> = []

    static func observe() {
        guard !observing else { return }
        observing = true
        Task {
            for await data in Activity<AgentTurnAttributes>.pushToStartTokenUpdates {
                await StartToken.shared.arrived(data.map { String(format: "%02x", $0) }.joined(), for: BrainSource.makeClient())
            }
        }
        Task {
            // Any the system started before the app was up to hear about it.
            for activity in Activity<AgentTurnAttributes>.activities { adopt(activity) }
            for await activity in Activity<AgentTurnAttributes>.activityUpdates { adopt(activity) }
        }
    }

    /// Only the server's own carry a clientID; the app's turns send their tokens themselves.
    private static func adopt(_ activity: Activity<AgentTurnAttributes>) {
        guard let clientID = activity.attributes.clientID, adopted.insert(activity.id).inserted else { return }
        let updates = activity.pushTokenUpdates
        Task {
            for await data in updates {
                let hex = data.map { String(format: "%02x", $0) }.joined()
                // Tried three times 3 s apart, inside background time of its own:
                // the system hands the token over once, in a short background launch, and one failed
                // POST left the server no way to update the island, which rode on until stale.
                let hold = BackgroundHold("Share island token")
                _ = await retrying("the token for \(clientID)") {
                    try await BrainSource.makeClient().registerActivity(token: hex, clientId: clientID)
                }
                hold.end()
            }
        }
    }

    /// Posts until the server takes it, `tries` times `pause` apart. False when it never did.
    static func retrying(_ what: String, tries: Int = 3, pause: Duration = .seconds(3),
                         _ post: () async throws -> Void) async -> Bool {
        for attempt in 1...tries {
            do {
                try await post()
                return true
            } catch {
                log.failed("the server didn't take \(what) (try \(attempt) of \(tries))", error)
                if attempt < tries { try? await Task.sleep(for: pause) }
            }
        }
        return false
    }
}
