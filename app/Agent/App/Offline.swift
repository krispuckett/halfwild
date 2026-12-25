import Foundation
import Network
import UIKit

/// The phone's copy of what the server last said: the thread list, the newest page of each
/// thread opened, and the outbox. A cold launch shows them before the server answers, and
/// with no signal at all. Application Support, one folder per server. Live only:
/// practice data is bundled and never out of reach.
struct OfflineStore: Sendable {
    let folder: URL

    static func `for`(_ client: any BrainClient) -> OfflineStore? {
        guard let live = client as? LiveBrainClient, let host = live.base.host(),
              let name = host.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return OfflineStore(folder: root.appending(path: "Offline", directoryHint: .isDirectory)
            .appending(path: name, directoryHint: .isDirectory))
    }

    func threads() -> [ThreadSummary]? { read(ThreadList.self, from: "threads.json")?.threads }

    func save(threads: [ThreadSummary]) { write(ThreadList(threads: threads), to: "threads.json") }

    /// The server's to-dos as last fetched, so the To-dos page draws offline.
    func todos() -> [AgentReminder]? { read(RemindersResponse.self, from: "todos.json")?.reminders }

    func save(todos: [AgentReminder]) { write(RemindersResponse(reminders: todos), to: "todos.json") }

    func page(_ threadID: String) -> MessagePage? { read(MessagePage.self, from: file(for: threadID)) }

    func save(page: MessagePage, for threadID: String) { write(page, to: file(for: threadID)) }

    /// The thread's messages the server turned down, which wait for a Try again.
    func failed(_ threadID: String) -> [FailedSend] { read([FailedSend].self, from: "failed-" + file(for: threadID)) ?? [] }

    /// How many there are in every thread, for what goes with the pairing.
    func failedCount() -> Int {
        OfflineWrites.settle()
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return files.filter { $0.hasPrefix("failed-") }.reduce(0) { $0 + (read([FailedSend].self, from: $1)?.count ?? 0) }
    }

    func save(failed: [FailedSend], for threadID: String) { write(failed, to: "failed-" + file(for: threadID)) }

    /// The thread's replies you stopped or that failed, as far as they got.
    func stopped(_ threadID: String) -> [StoppedReply] { read([StoppedReply].self, from: "stopped-" + file(for: threadID)) ?? [] }

    func save(stopped: [StoppedReply], for threadID: String) { write(stopped, to: "stopped-" + file(for: threadID)) }

    /// Messages waiting to go, by thread, in order, photos and files included.
    @MainActor
    func outbox() -> [String: [QueuedMessage]] {
        let kept = read([String: [Outgoing]].self, from: "outbox.json") ?? [:]
        return kept.compactMapValues { items in items.isEmpty ? nil : items.map(\.queued) }
    }

    /// The photos' bytes are shared, not copied, on the way to the writer. Made beside the app's
    /// model (a notification's Reply kept while the app was away), so it's counted.
    @MainActor
    func save(outbox: [String: [QueuedMessage]]) {
        Self.keptAway += 1
        write(outbox.mapValues { $0.map(Outgoing.init) }, to: "outbox.json")
    }

    /// Outbox writes made beside the app's model, counted so the model reads the file for them only
    /// after one.
    @MainActor static private(set) var keptAway = 0

    /// The model's outbox to disk, with what the file holds that `held` never had: a notification's
    /// Reply written there while the app was away. Merged on the writer's queue: read back on
    /// the main thread at every change to the queues, the file kept you waiting on its last write
    /// and had every queued photo decoded again, and Send hitched.
    @MainActor
    func keep(outbox: [String: [QueuedMessage]], beside held: Set<String>) {
        let file = folder.appending(path: "outbox.json")
        let mine = outbox.mapValues { $0.map(Outgoing.init) }
        OfflineWrites.write(to: file, in: folder) {
            var merged = mine
            let kept = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder.brain.decode([String: [Outgoing]].self, from: $0) }
            for (threadID, items) in kept ?? [:] {
                let unheld = items.filter { !held.contains($0.clientId) }
                if !unheld.isEmpty { merged[threadID, default: []].append(contentsOf: unheld) }
            }
            return merged
        }
    }

    /// Unpairing lets go of everything kept from that server, after what was queued for it.
    func erase() { OfflineWrites.erase(folder) }

    /// Percent-escaped, so any thread id makes a safe file name and no two share one.
    private func file(for threadID: String) -> String {
        "thread-" + (threadID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "unnamed") + ".json"
    }

    /// Waits for what's queued for this file first, so a read never finds an older copy.
    private func read<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        let file = folder.appending(path: name)
        OfflineWrites.settle(file)
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder.brain.decode(type, from: data)
    }

    private func write<T: Encodable & Sendable>(_ value: T, to name: String) {
        OfflineWrites.write(value, to: folder.appending(path: name), in: folder)
    }
}

/// A message the server turned down before taking it: what was sent, and why it didn't go.
struct FailedSend: Codable, Sendable {
    let message: Message
    let request: SendRequest
    let reason: String
}

/// A reply that ended without its answer: the server's id for your message, and what it had said. One you
/// stopped, or with a `reason`, one that failed once the server had the message.
struct StoppedReply: Codable, Equatable, Sendable {
    let sent: String
    let reply: Message
    var reason: String?
    /// What Try again sends, photos and all; nil when it can't be tried again.
    var request: SendRequest?
    /// Your message, kept while its Try again waits in the outbox, which shows it: Cancel there puts it back
    /// with why it failed. Nil otherwise.
    var waiting: Message?

    /// The request never changes for a message, so its photos aren't compared.
    static func == (lhs: StoppedReply, rhs: StoppedReply) -> Bool {
        lhs.sent == rhs.sent && lhs.reply == rhs.reply && lhs.reason == rhs.reason && (lhs.request == nil) == (rhs.request == nil)
            && lhs.waiting == rhs.waiting
    }
}

/// A queued message as the outbox file keeps it: its words, and its photos and files as bytes.
private struct Outgoing: Codable {
    let id: UUID
    let clientId: String
    let text: String
    let spoken: Bool
    let photos: [Data]
    let files: [File]
    /// What the phone read off each photo, in their order (PhotoWords); nil in outboxes
    /// kept by older builds, and where no photo had words on it.
    let photoWords: [String]?
    /// Outboxes kept by older builds read it as nil.
    let fromNotification: Bool?
    /// The message it replies to; nil in older outboxes.
    let quote: MessageQuote?
    /// The zone it was written in; nil in older outboxes.
    let timeZone: String?

    struct File: Codable {
        let name: String
        let data: Data
    }

    init(_ message: QueuedMessage) {
        id = message.id
        clientId = message.clientId
        text = message.text
        spoken = message.spoken
        photos = message.attachments.compactMap { if case .photo(let jpeg) = $0.kind { jpeg } else { nil } }
        files = message.attachments.compactMap { if case .file(let name, let data) = $0.kind { File(name: name, data: data) } else { nil } }
        let read = message.attachments.filter(\.isPhoto).map { $0.readText ?? "" }
        photoWords = read.contains(where: { !$0.isEmpty }) ? read : nil
        fromNotification = message.fromNotification ? true : nil
        quote = message.quote
        timeZone = message.timeZone
    }

    /// The words read off the photo in this place, when there were any.
    private func words(at index: Int) -> String? {
        guard let photoWords, index < photoWords.count, !photoWords[index].isEmpty else { return nil }
        return photoWords[index]
    }

    var queued: QueuedMessage {
        let attachments = photos.enumerated().map { index, jpeg in
            PendingAttachment(kind: .photo(jpeg: jpeg), preview: UIImage(data: jpeg), readText: words(at: index))
        }
            + files.map { PendingAttachment(kind: .file(name: $0.name, data: $0.data), preview: nil) }
        return QueuedMessage(id: id, text: text, attachments: attachments, spoken: spoken, clientId: clientId,
                             fromNotification: fromNotification ?? false, quote: quote,
                             timeZone: timeZone ?? TimeZone.current.identifier)
    }
}

extension QueuedMessage {
    /// A send the server never got, back as a queued message with the same retry key.
    init(unsent request: SendRequest, spoken: Bool) {
        // A send the server never got keeps what the phone read off its pictures: the words
        // go back out with it.
        let read = request.imageText ?? []
        let photos = (request.images ?? []).enumerated().compactMap { index, encoded -> PendingAttachment? in
            guard let jpeg = Data(base64Encoded: encoded) else { return nil }
            let words = index < read.count && !read[index].isEmpty ? read[index] : nil
            return PendingAttachment(kind: .photo(jpeg: jpeg), preview: UIImage(data: jpeg), readText: words)
        }
        let files = (request.files ?? []).compactMap { file in
            Data(base64Encoded: file.data).map { PendingAttachment(kind: .file(name: file.name, data: $0), preview: nil) }
        }
        self.init(text: request.text, attachments: photos + files, spoken: spoken,
                  clientId: request.clientId, fromNotification: request.fromNotification ?? false, quote: request.shownQuote,
                  timeZone: request.timeZone ?? TimeZone.current.identifier)
    }
}

/// Watches the network, so its return is noticed at once. Off the main actor on purpose:
/// the monitor answers on its own queue, and each answer hops over explicitly.
enum NetworkWatch {
    nonisolated static func start(_ changed: @escaping @Sendable (Bool) -> Void) -> NWPathMonitor {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in changed(path.status == .satisfied) }
        monitor.start(queue: DispatchQueue(label: "\(Brand.appID).network"))
        return monitor
    }
}
