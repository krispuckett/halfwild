import os
import UIKit
import UserNotifications

/// Answering from the banner, without opening the app. The server's replies carry
/// `aps.category = "AGENT_REPLY"`: a long press offers Reply, whose words go into the thread the
/// way the composer sends them, marked `fromNotification` so the server pushes the answer rather
/// than keep it to a stream nobody watches. It carries `threadId`, and `messageId` too, so Reply
/// quotes that message.
enum NotificationActions {
    static let replyCategory = "AGENT_REPLY"
    static let replyAction = "AGENT_REPLY_TEXT"
    /// A reminder from your agent: `reminderId`, `threadId?`,
    /// `why`, `moment`, `title` and `later: [{label, moment}]`. Done, Later (its first next
    /// moment still ahead; the long-press view offers each) and Reply, none opening the app.
    static let reminderCategory = "AGENT_REMINDER"
    static let reminderDoneAction = "AGENT_REMINDER_DONE"
    static let reminderLaterAction = "AGENT_REMINDER_LATER"
    static let reminderReplyAction = "AGENT_REMINDER_REPLY"

    /// Registered at launch. Sending words asks for Face ID from the Lock Screen.
    static var categories: Set<UNNotificationCategory> {
        let reply = UNTextInputNotificationAction(identifier: replyAction, title: "Reply", options: [.authenticationRequired],
                                                  textInputButtonTitle: "Send", textInputPlaceholder: "")
        return [
            UNNotificationCategory(identifier: replyCategory, actions: [reply], intentIdentifiers: []),
            reminder,
        ]
    }

    /// The plain banner's buttons for a reminder: Done and Later need no Face ID; words do.
    static var reminder: UNNotificationCategory {
        let done = UNNotificationAction(identifier: reminderDoneAction, title: "Done", options: [])
        let later = UNNotificationAction(identifier: reminderLaterAction, title: "Later", options: [])
        let reply = UNTextInputNotificationAction(identifier: reminderReplyAction, title: "Reply", options: [.authenticationRequired],
                                                  textInputButtonTitle: "Send", textInputPlaceholder: "")
        return UNNotificationCategory(identifier: reminderCategory, actions: [done, later, reply], intentIdentifiers: [])
    }

    /// What a button asked for, read off the response while the system holds it: plain values
    /// that can cross to the main actor.
    enum Request: Equatable, Sendable {
        case reply(threadID: String, text: String, quote: MessageQuote? = nil)
        case reminderDone(id: String)
        case reminderLater(id: String, moment: ReminderMoment)
    }

    /// Nil for a plain tap (it opens the thread, as before) and for a button missing what it needs.
    /// `body`: the notification's words, the quote's excerpt when Reply quotes the message.
    static func request(action: String, userInfo: [AnyHashable: Any], text: String?, body: String? = nil) -> Request? {
        let threadID = (userInfo["threadId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let words = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch action {
        case replyAction:
            guard let threadID, !words.isEmpty else { return nil }
            // A reply's push is the agent's message; its words are on the notification.
            let messageID = (userInfo["messageId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let quote = messageID.map { id in
                MessageQuote(id: id, role: .agent,
                             excerpt: MessageQuote.excerpt(Message(id: id, role: .agent, via: .app, at: .now, text: body ?? "")))
            }
            return .reply(threadID: threadID, text: words, quote: quote)
        case reminderDoneAction:
            return reminderID(userInfo).map { .reminderDone(id: $0) }
        case reminderLaterAction:
            let choices = ReminderLater.list(userInfo["later"], pinged: ReminderMoment(payload: userInfo["moment"])?.date)
            return reminderID(userInfo).map { .reminderLater(id: $0, moment: ReminderLater.next(in: choices)) }
        case reminderReplyAction:
            guard let id = reminderID(userInfo), !words.isEmpty else { return nil }
            // Into its thread, or Messages, quoting the reminder: the server knows it by the quote's
            // "reminder:<id>" and keeps your words as your message.
            let title = (userInfo["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? body ?? ""
            return .reply(threadID: threadID ?? AppModel.messagesThreadID, text: words,
                          quote: MessageQuote(id: MessageQuote.reminderPrefix + id, role: .agent, excerpt: title))
        default:
            return nil
        }
    }

    static func reminderID(_ userInfo: [AnyHashable: Any]) -> String? {
        (userInfo["reminderId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Where a plain tap goes for a to-do: its own page. A to-do had opened its thread, Messages
    /// when it had none, where nothing of it shows. Nil for the rest, which open their thread.
    static func tapOpens(_ userInfo: [AnyHashable: Any]) -> IntentAction? {
        if let id = reminderID(userInfo) { return .openTodo(id) }
        return nil
    }

    /// Does it, inside background time of its own. A reply goes through the app's send path:
    /// the running app's model when there is one (its outbox, its queue behind a reply in
    /// flight), else a conversation of its own for the thread. Done and Later go to the server
    /// alone: the running app's model when there is one, else the server straight, and what
    /// doesn't reach it waits in the to-dos' outbox for the app to come back.
    @MainActor
    static func perform(_ request: Request, model: AppModel? = IntentInbox.model, client given: (any BrainClient)? = nil) async {
        // Given back when iOS asks for it too: held on past its time, iOS ended the app.
        let hold = BackgroundHold("Agent notification answer")
        defer { hold.end() }
        let client = given ?? model?.client ?? BrainSource.makeClient()
        switch request {
        case .reminderDone(let id):
            await change(id, .done(at: .now), model: given == nil ? model : nil, client: client)
        case .reminderLater(let id, let moment):
            await change(id, .later(moment), model: given == nil ? model : nil, client: client)
        case .reply(let threadID, let text, let quote):
            log.notice("reply in \(threadID, privacy: .public): sending, app \(model == nil ? "woken" : "running", privacy: .public)")
            let conversation: Conversation
            var earlier: Set<String> = []
            if let model {
                conversation = model.conversation(for: threadID)
                earlier = Set(conversation.entries.map(\.id))
                // Sent first: with the server out of reach the words go into the outbox, on disk. Asked
                // about the server before that, a sleeping Mac took longer to say nothing than iOS gives,
                // and the words went with the app.
                model.send(text, in: threadID, fromNotification: true, quote: quote)
                // The reply's push says the server may be back: when it answers, the outbox goes now
                // instead of waiting until you open the app.
                if !model.reach.sends { await model.probe(within: .seconds(10)) }
            } else {
                conversation = Self.send(text, in: threadID, quote: quote, client: client)
            }
            // Held until the server has it or it's kept to go later, so the phone can't put the
            // app to sleep between your Send and the server, and a reply that didn't go says so.
            let delivery = await Self.delivery(of: text, in: threadID, conversation: conversation, earlier: earlier,
                                               model: model, client: client)
            log.notice("reply in \(threadID, privacy: .public): \(String(describing: delivery), privacy: .public)")
            if delivery == .failed {
                await sayReplyDidntGo(text, threadID: threadID)
            }
        }
    }

    /// Through the model's outbox when the app is running; else the server once, and kept in the
    /// outbox for the next time the app comes back when it doesn't reach it.
    @MainActor
    private static func change(_ id: String, _ change: TodoChange, model: AppModel?, client: any BrainClient) async {
        if let model {
            _ = await model.changeTodo(id, change).value
            return
        }
        do {
            _ = try await change.send(id, client: client)
        } catch BrainError.notFound {
            // The server no longer has it: nothing to keep.
        } catch {
            // Not which change: one can hold the to-do's words.
            log.failed("a to-do's change didn't reach the server, kept to go", error)
            ReminderHandover.hold(ReminderHandover.Pending(id: id, change: change))
        }
    }

    /// Each reply and its delivery, in the device log (Console: the subsystem is Brand.appID).
    static let log = Logger(subsystem: Brand.appID, category: "NotificationActions")

    /// Waits, a quarter second at a time and twenty seconds at most, for a reply to reach the server
    /// or the outbox. Still on its way after that, it's left to the conversation's own retries.
    @MainActor
    private static func delivery(of text: String, in threadID: String, conversation: Conversation, earlier: Set<String>,
                                 model: AppModel?, client: any BrainClient) async -> ReplyDelivery {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let offline = OfflineStore.for(client)
        let keptBefore = OfflineStore.keptAway
        for _ in 0..<80 {
            // The running model holds what waits; without one, the file, read only once a reply
            // was kept there, so its photos aren't read four times a second.
            let kept = model == nil && OfflineStore.keptAway != keptBefore ? offline?.outbox()[threadID] ?? [] : []
            let queued = (model?.queuedAsks[threadID] ?? []) + kept
            let fresh = conversation.entries.filter { !earlier.contains($0.id) }
            let state = ReplyDelivery.state(of: words, entries: fresh, queued: queued)
            if state != .pending { return state }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return .pending
    }

    /// A quiet note when a reply didn't reach the server and isn't kept to go later; a tap opens
    /// the thread.
    @MainActor
    private static func sayReplyDidntGo(_ text: String, threadID: String) async {
        let content = UNMutableNotificationContent()
        content.title = Brand.name
        content.body = "Your reply didn't reach \(Brand.name): \(text)"
        content.userInfo = ["threadId": threadID]
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content,
                                                                                trigger: nil))
    }

    /// Conversations sending with no app on screen, held until their turn is done.
    @MainActor private static var away: [String: Conversation] = [:]

    /// The app launched in the background for this alone: a conversation of its own sends it,
    /// with its own background time and island. Out of reach, it waits in the phone's outbox
    /// for the next launch, as a send from the composer would.
    @MainActor
    private static func send(_ text: String, in threadID: String, quote: MessageQuote?, client: any BrainClient) -> Conversation {
        let offline = OfflineStore.for(client)
        let key = UUID().uuidString
        let conversation = Conversation(threadID: threadID, client: client, offline: offline)
        conversation.onUnsent = { request, spoken in
            guard let offline else { return }
            var outbox = offline.outbox()
            outbox[threadID, default: []].append(QueuedMessage(unsent: request, spoken: spoken))
            offline.save(outbox: outbox)
        }
        conversation.onTurnFinished = { away[key] = nil }
        away[key] = conversation
        conversation.send(text, fromNotification: true, quote: quote)
        return conversation
    }
}

/// Where a notification's Reply stands: the server has it, it waits in the outbox (behind a
/// reply in flight, or for the server to be reachable), it failed, or it's still on its way.
enum ReplyDelivery: Equatable {
    case accepted, queued, failed, pending

    /// `entries`: its thread's conversation since the send; `queued`: what waits to go in that thread.
    static func state(of text: String, entries: [ChatEntry], queued: [QueuedMessage]) -> ReplyDelivery {
        if queued.contains(where: { $0.text == text }) { return .queued }
        guard let index = entries.lastIndex(where: { $0.message.role == .person && $0.message.text == text }) else {
            return .pending
        }
        // The server's id replaces the phone's own once the server has it.
        if !entries[index].message.id.hasPrefix("local-") { return .accepted }
        if index + 1 < entries.count, case .failed = entries[index + 1].turn?.phase { return .failed }
        return .pending
    }
}

/// The system's completion for a response, handed to the main actor and called once the
/// answer is on its way (the system keeps the app awake until then).
final class NotificationCompletion: @unchecked Sendable {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) { self.handler = handler }

    func callAsFunction() { handler() }
}
