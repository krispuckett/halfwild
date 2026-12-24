import Foundation
import Synchronization

/// The app's only door to your agent. Nothing in the app calls a model.
protocol BrainClient: Sendable {
    func health() async throws -> Health

    func threads() async throws -> [ThreadSummary]
    func createThread(title: String?) async throws -> ThreadSummary
    /// PATCH threads/:id: answers the thread as stored after the change.
    func updateThread(id: String, patch: ThreadPatch) async throws -> ThreadSummary
    func markRead(threadID: String) async throws
    /// A reply that streamed in while the app was in the background: unread, as one the server
    /// pushed would be. Returns every kept thread's unread total, the icon's number.
    /// `message`: the reply that landed, so a retried call counts it once.
    func markUnseen(threadID: String, message: String?) async throws -> Int

    func messages(threadID: String, before: String?, limit: Int) async throws -> MessagePage
    func send(_ request: SendRequest, threadID: String) -> AsyncThrowingStream<StreamEvent, Error>
    /// Your tapback on a message, or nil to take it back.
    func react(threadID: String, messageID: String, reaction: String?) async throws
    /// A work thread branched off a message and seeded with it, yours or the agent's.
    func branch(threadID: String, messageID: String) async throws -> ThreadSummary
    /// The exchange a message belongs to, moved to another thread (POST
    /// threads/:id/messages/:mid/move {to}): your message with its answer, or an answer with the
    /// message it answers. The thread keeps a row in their place that Undo reads.
    func move(threadID: String, messageID: String, to: String) async throws -> MoveResult
    /// Several messages moved at once (POST threads/:id/messages/move {ids, to}): each
    /// with its exchange, all or none, leaving one row for the batch that the same Undo reads.
    /// A refusal naming a message throws MoveBlocked.
    func moveMessages(threadID: String, messageIDs: [String], to: String) async throws -> MoveResult
    /// Undo on that row (POST threads/:id/messages/:markerId/unmove): the messages put back at
    /// their times, oldest first.
    func undoMove(threadID: String, markerID: String) async throws -> [Message]
    /// A follow-up turn on a message at one of the natural moments (POST .../follow-up {moment});
    /// one per message, so a new one replaces the last. 400 when the moment has passed.
    func followUp(threadID: String, messageID: String, moment: FollowUpMoment) async throws -> Message.FollowUp
    /// The follow-up let go (DELETE .../follow-up).
    func cancelFollowUp(threadID: String, messageID: String) async throws
    /// Stops the turn the server is running for this send: no reply stored, no push.
    /// True when the server stopped it.
    func stop(threadID: String, clientId: String) async throws -> Bool

    /// Every conversation, the home thread included.
    func searchMessages(_ query: String, limit: Int) async throws -> [MessageHit]

    /// A photo stored on the server, by the `/app/v1/attachments/…` path a message carries.
    func attachment(path: String) async throws -> Data
    /// A voice memo's audio, uploaded as the file itself before the message that carries
    /// it; returns its `/app/v1/uploads/…` ref.
    func uploadAudio(clientID: String, file: URL) async throws -> String

    /// Words in the agent's voice, spoken by the server, for talk mode's spoken replies.
    func speak(text: String) async throws -> Data

    /// A turn's Live Activity push token, so the server updates the island itself.
    func registerActivity(token: String, clientId: String) async throws
    /// The phone's push-to-start token for turn Live Activities, so the server can start the
    /// island itself the moment a share lands.
    func registerStartToken(_ token: String) async throws

    /// The app ended a turn's island (its sweep), so the server stops counting it as up and
    /// the turn's answer comes as a banner.
    func endActivity(clientId: String) async throws

    /// Your reminders as the server keeps them: open ones, and lately
    /// done ones marked done. Throws notFound from a server without the route.
    func reminders() async throws -> [AgentReminder]
    /// Done (POST reminders/:id/done); the reminder as the server kept it, when it says.
    func reminderDone(id: String) async throws -> AgentReminder?
    /// Moved to one of its next moments (POST reminders/:id/later {moment}).
    func reminderLater(id: String, moment: ReminderMoment) async throws -> AgentReminder?
    /// A catch taken back (POST reminders/:id/remove).
    func removeReminder(id: String) async throws
    /// The agent stops doing it itself; the to-do stays (POST reminders/:id/stop).
    func stopReminder(id: String) async throws
    // To-dos on the agent's own list: the server's table is the list.
    // One you typed (POST reminders {clientId, title, due?, notes?}):
    // its id comes from `clientId`, so the outbox can send it again safely. The row as the server
    // kept it.
    func createReminder(clientId: String, title: String, due: String?, notes: String?) async throws -> AgentReminder?
    /// Undo of Done or of Let go (POST reminders/:id/reopen {moment?}): open again at its moment, or this one.
    func reopenReminder(id: String, moment: ReminderMoment?) async throws -> AgentReminder?
    /// Let go (POST reminders/:id/letgo): never listed again.
    func letGoReminder(id: String) async throws -> AgentReminder?
    /// New words, a note, a next step or a new time (PATCH reminders/:id); only what's set is sent.
    func patchReminder(id: String, title: String?, notes: String?, nextStep: String?, due: String?) async throws
        -> AgentReminder?
    /// A reminder-update card's state, or its Undo and Redo (POST reminders/update {card, op}).
    func reminderUpdate(card: Card.ReminderUpdate, op: TodoUpdateOp) async throws -> TodoUpdateAnswer
}

/// Routes past the core, for stand-ins that never meet them: not there.
extension BrainClient {
    func endActivity(clientId: String) async throws {}
    // The message actions: an older server, or a stand-in, hasn't them.
    func move(threadID: String, messageID: String, to: String) async throws -> MoveResult { throw BrainError.notFound }
    func moveMessages(threadID: String, messageIDs: [String], to: String) async throws -> MoveResult { throw BrainError.notFound }
    func undoMove(threadID: String, markerID: String) async throws -> [Message] { throw BrainError.notFound }
    func followUp(threadID: String, messageID: String, moment: FollowUpMoment) async throws -> Message.FollowUp {
        throw BrainError.notFound
    }
    func cancelFollowUp(threadID: String, messageID: String) async throws { throw BrainError.notFound }
    // The reminders routes: an older server, or a stand-in, hasn't them.
    func reminders() async throws -> [AgentReminder] { throw BrainError.notFound }
    func reminderDone(id: String) async throws -> AgentReminder? { throw BrainError.notFound }
    func reminderLater(id: String, moment: ReminderMoment) async throws -> AgentReminder? { throw BrainError.notFound }
    func removeReminder(id: String) async throws { throw BrainError.notFound }
    func stopReminder(id: String) async throws { throw BrainError.notFound }
    // To-dos on the agent's own list: an older server, or a stand-in, hasn't them.
    func createReminder(clientId: String, title: String, due: String?, notes: String?) async throws -> AgentReminder? { throw BrainError.notFound }
    func reopenReminder(id: String, moment: ReminderMoment?) async throws -> AgentReminder? { throw BrainError.notFound }
    func letGoReminder(id: String) async throws -> AgentReminder? { throw BrainError.notFound }
    func patchReminder(id: String, title: String?, notes: String?, nextStep: String?, due: String?) async throws
        -> AgentReminder? { throw BrainError.notFound }
    func reminderUpdate(card: Card.ReminderUpdate, op: TodoUpdateOp) async throws -> TodoUpdateAnswer { throw BrainError.notFound }
}

extension BrainClient {
    /// Health, or a timeout when nothing has answered within `limit`: a sleeping Mac can hold the
    /// question for a minute.
    func health(within limit: Duration) async throws -> Health {
        try await withThrowingTaskGroup(of: Health.self) { group in
            defer { group.cancelAll() }
            group.addTask { try await health() }
            group.addTask {
                try await Task.sleep(for: limit)
                throw URLError(.timedOut)
            }
            guard let health = try await group.next() else { throw BrainError.badResponse }
            return health
        }
    }

    /// Sends, and waits only until the server has it: it finishes the turn on its own. Throws when it turns
    /// the message down, closes first, or says nothing within `limit`: a sleeping Mac answers nothing at all.
    /// `upload`: counted from the last of it to go, so photos on a weak signal get the time they take.
    func deliver(_ request: SendRequest, threadID: String, within limit: Duration, upload: UploadWatch? = nil) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                for try await event in send(request, threadID: threadID) {
                    if case .accepted = event { return }
                    if case .error = event { break }
                }
                throw BrainError.badResponse
            }
            group.addTask {
                var end = ContinuousClock.now + limit
                while ContinuousClock.now < end {
                    try await Task.sleep(until: end)
                    if let upload { end = max(end, upload.end(after: limit)) }
                }
                throw URLError(.timedOut)
            }
            try await group.next()
        }
    }
}

/// When a send's body last got further on its way, and how much of it may still be on the phone. The system
/// counts up to 1.5 MB as sent before any of it leaves, two or three photos' worth, and then says nothing more.
final class UploadWatch: NSObject, URLSessionTaskDelegate {
    private let last = Mutex((at: ContinuousClock.now, counted: Int64(0)))

    /// `limit` from the last of it to go, and time for what's still on the phone to leave at 20 KB a second.
    func end(after limit: Duration) -> ContinuousClock.Instant {
        last.withLock { $0.at + limit + .seconds(Double(min($0.counted, 1_572_864)) / 20_000) }
    }

    func moved(counted: Int64) { last.withLock { $0 = (.now, counted) } }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) { moved(counted: totalBytesSent) }
}

enum BrainError: LocalizedError, Equatable {
    case notPaired
    case unauthorized
    case notFound
    /// `message` is the server's own reason, from its `{error}` body, when it gave one.
    case server(status: Int, message: String? = nil)
    case badResponse

    /// The Mac let this phone go: the line over the message field (Reach.Refusal) says the same.
    static let unknownPhone = "The server doesn't know this phone"

    var errorDescription: String? {
        switch self {
        case .notPaired: "Not paired with the server yet."
        case .unauthorized: Self.unknownPhone + "."
        case .notFound: "The server didn't find that."
        case .server(let status, let message): message ?? "The server returned \(status)."
        case .badResponse: "The server sent something the app couldn't read."
        }
    }
}

