import os
import SwiftUI
import UIKit
import UserNotifications

/// Push: when a reply lands after the app went away, the server sends one quiet alert
/// (no sound, ever) that opens its thread. The token goes to the server's /devices.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Which build this is, where an install script can read it off the phone.
        BuildStamp.current?.write()
        UNUserNotificationCenter.current().delegate = self
        // A voice note's long-press view answers to its category, which the app declares.
        // Replies and reminders answer from the banner (NotificationActions).
        UNUserNotificationCenter.current().setNotificationCategories(NotificationActions.categories.union([
            UNNotificationCategory(identifier: "AGENT_VOICE", actions: [], intentIdentifiers: []),
        ]))
        // The threads search field says "Search"; no glass needed.
        UISearchBar.appearance().setImage(UIImage(), for: .search, state: .normal)
        // A fix for the world's sky, when Settings > Location is on.
        if LocationReporter.isOn { LocationReporter.shared.start() }
        // The server starts a share's island by push, and the system may launch the app in the
        // background just to hand over that activity's token.
        PushStartedActivities.observe()
        return true
    }

    /// Closed from the app switcher while a memo records with the app away: its island goes too.
    func applicationWillTerminate(_ application: UIApplication) {
        MemoRecorder.shared.endIslandBeforeExit()
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        guard let client = LiveBrainClient.paired() else { return }
        let zone = Push.zone(for: application.applicationState)
        Task { await Push.tell(client, hex, zone: zone) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Logger(subsystem: Brand.appID, category: "Push").failed("registration failed", error)
    }

    /// The server's silent wake: your to-dos changed on the server ("reminders"), or your threads
    /// did ("threads"), so the phone catches up even with the app closed. Never asks for access
    /// from here.
    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        let wake = userInfo["wake"] as? String
        switch wake {
        case "reminders":
            // The server's list changed (a card, a catch, a Done, Later or Undo on any device): what waits
            // goes, and the list catches up.
            guard let model = IntentInbox.model else { return .noData }
            await model.flushTodos()
            let before = model.agentReminders
            await model.refreshTodos()
            return model.agentReminders != before ? .newData : .noData
        // A thread was made, renamed or moved on the server: the list catches up.
        case "threads":
            guard let model = IntentInbox.model else { return .noData }
            let before = model.threads
            await model.loadThreads()
            return model.threads != before ? .newData : .noData
        default: return .noData
        }
    }

    // The system calls these on its own thread and expects its completion back on
    // that thread. So: nonisolated, the completion called at once, and only the
    // thread id (a plain string) handed to the main actor. (An async version
    // finished on a background executor and UIKit asserted on the tap; a main-actor
    // version can't take the non-Sendable notification under Swift 6.)

    /// The server only pushes after the app went away, so a banner in the app is rare; show it, and
    /// bring its words into the thread when that's the one on screen.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let threadID = notification.request.content.userInfo["threadId"] as? String
        completionHandler([.banner, .list])
        guard let threadID else { return }
        Task { @MainActor in
            await IntentInbox.model?.pushLanded(in: threadID, active: { UIApplication.shared.applicationState == .active })
        }
    }

    /// A tap opens the thread the reply landed in. A button (Reply, Done, Later) answers
    /// without opening the app, and the system's completion waits until it's on its way.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let userInfo = response.notification.request.content.userInfo
        if let request = NotificationActions.request(action: response.actionIdentifier, userInfo: userInfo,
                                                     text: (response as? UNTextInputNotificationResponse)?.userText,
                                                     body: response.notification.request.content.body) {
            let done = NotificationCompletion(completionHandler)
            Task { @MainActor in
                await NotificationActions.perform(request)
                done()
            }
            return
        }
        // A to-do's: its own page.
        if let opens = NotificationActions.tapOpens(userInfo) {
            completionHandler()
            Task { @MainActor in IntentInbox.post(opens) }
            return
        }
        let threadID = userInfo["threadId"] as? String
        completionHandler()
        guard let threadID else { return }
        Task { @MainActor in IntentInbox.post(.openThread(threadID)) }
    }
}

/// The push tokens told to a server since launch. iOS hands over the same one each time the app
/// asks, and the server heard it each time.
@MainActor
final class TokensSent {
    static let shared = TokensSent()
    private var sent: Set<String> = []

    /// Sends it unless it went, or is on its way. One that failed goes next time.
    func once(_ key: String, _ send: () async throws -> Void) async {
        guard sent.insert(key).inserted else { return }
        do { try await send() } catch { sent.remove(key) }
    }
}

enum Push {
    /// On: Xcode signs with a managed profile for the app's own App ID, which carries
    /// aps-environment. Off when Brand.xcconfig sets BRAND_PUSH = NO (a free Apple Account).
    static let entitled = Brand.push

    /// Where the phone is, for the to-dos that ping at 9 in the morning, when someone has the app open. iOS
    /// starts it by itself too, on a phone left at home, and that one says nothing of where they are.
    @MainActor
    static func zone(for state: UIApplication.State) -> String? {
        state == .background ? nil : TimeZone.current.identifier
    }

    /// Tells the server this phone's push token: with its `zone` every time, since another phone may have said
    /// another one since, and without one once. By this pairing's token too: the server forgets the phone's
    /// pushes as it unpairs.
    @MainActor
    static func tell(_ client: LiveBrainClient, _ hex: String, zone: String?, sent: TokensSent = .shared) async {
        if let zone {
            try? await client.registerDevice(apnsToken: hex, timeZone: zone)
            return
        }
        await sent.once("\(client.base.absoluteString) \(client.token) \(hex)") {
            try await client.registerDevice(apnsToken: hex, timeZone: nil)
        }
    }

    /// Registers with APNs when notifications are allowed already, which tells the server the phone's token and
    /// where it is. Never asks: the thread does, after the agent's first words (NotifyCard).
    @MainActor
    static func register() async {
        guard entitled, await status() == .authorized else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }

    static func status() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// Asks once (alerts, the icon's unread number and sounds) and registers with APNs when
    /// allowed. Permission given to an older build that asked for less leaves badges and sounds
    /// to Settings, since iOS asks only once.
    @MainActor
    static func enable() async {
        guard entitled else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            // Sounds too: the server's pings ring.
            guard (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) == true else { return }
        case .denied:
            return
        default:
            break
        }
        UIApplication.shared.registerForRemoteNotifications()
    }
}

/// The number on the app icon: the unread count the app shows, kept by the server.
enum AppBadge {
    static func set(_ count: Int) async {
        try? await UNUserNotificationCenter.current().setBadgeCount(max(0, count))
    }
}

