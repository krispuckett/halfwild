import CryptoKit
import Foundation
import UIKit

/// Bundled JSON shaped exactly like the contract, held in memory so creates,
/// renames and sends behave for the session. Streaming replays scripted SSE
/// events with realistic delays through the same decoder the live client uses.
actor FixtureBrainClient: BrainClient {
    static let shared = FixtureBrainClient()

    /// Fixture timestamps are written relative to this moment and shifted to now on load.
    private static let anchor = try! Date("2026-09-22T19:00:00-07:00", strategy: .iso8601)

    private var threadList: [ThreadSummary] = []
    private var store: [String: [Message]] = [:]
    private var loaded = false
    private var sendsByThread: [String: Int] = [:]
    /// Scale for every scripted delay. Tests set it to 0.
    var speed: Double = 1

    init() {
        #if DEBUG
        // -fixtureSpeed 4: practice replies take four times as long, to outlast the ~30s
        // of background time and exercise the Live Activity letting go.
        let scale = UserDefaults.standard.double(forKey: "fixtureSpeed")
        if scale > 0 { speed = scale }
        #endif
    }

    #if DEBUG
    /// A server just paired, for the welcome's launch arguments: one thread, empty until the
    /// agent's hello.
    init(newlyPaired: Void) {
        threadList = [ThreadSummary(id: "messages", kind: .home, title: Brand.name, updatedAt: .now, preview: "", unread: 0)]
        store = ["messages": []]
        loaded = true
    }

    func greet(id: String, words: String) {
        store["messages"] = [Message(id: id, role: .agent, via: .app, at: .now, text: nil, markdown: words, durationMs: 2100)]
        threadList[0].preview = words
    }
    #endif

    // MARK: Threads

    func health() async throws -> Health {
        Health(ok: true, name: "Practice (fixtures)", model: "claude-opus-5-5", now: .now,
               features: Features.practice.listed.map(Array.init))
    }

    func threads() async throws -> [ThreadSummary] {
        try load()
        try await pause(0.25)
        return threadList.sorted { $0.updatedAt > $1.updatedAt }
    }

    func react(threadID: String, messageID: String, reaction: String?) async throws {
        try await pause(0.2)
        guard let index = store[threadID]?.firstIndex(where: { $0.id == messageID }) else { throw BrainError.notFound }
        store[threadID]?[index].reaction = reaction
    }

    /// A branch, as the server makes one: a work thread named from the message's first words,
    /// opening on a copy of it, and the message marked with where it went.
    func branch(threadID: String, messageID: String) async throws -> ThreadSummary {
        try load()
        try await pause(0.3)
        guard let index = store[threadID]?.firstIndex(where: { $0.id == messageID }),
              let original = store[threadID]?[index] else { throw BrainError.notFound }
        var thread = try await createThread(title: Self.firstWords(original.body))
        let from = threadList.first { $0.id == threadID }?.title ?? Brand.name
        var copy = original.withID("m_" + UUID().uuidString.prefix(8).lowercased())
        copy.reaction = nil
        copy.suggestions = nil
        copy.branches = nil
        copy.branchedFrom = Message.Branch(threadId: threadID, title: from)
        append(copy, to: thread.id)
        store[threadID]?[index].branches = (original.branches ?? []) + [Message.Branch(threadId: thread.id, title: thread.title)]
        thread.preview = String(copy.body.prefix(140))
        return thread
    }

    // MARK: Message actions

    /// Where each moved exchange was, by the row that marks it: its thread, ids and times.
    private var moves: [String: (threadID: String, ids: [String], ats: [Date])] = [:]

    /// The exchange a message belongs to, as the server finds it: the person's message and the run
    /// of answers after it; an answer brings the message before it; a system line goes alone.
    private func exchange(_ threadID: String, _ messageID: String) -> [Int]? {
        guard let all = store[threadID], let index = all.firstIndex(where: { $0.id == messageID }),
              all[index].moved == nil else { return nil }
        func answers(after person: Int) -> [Int] {
            var run: [Int] = []
            var next = person + 1
            while next < all.count, all[next].role == .agent, all[next].via != .system, all[next].moved == nil, run.count < 6 {
                run.append(next)
                next += 1
            }
            return run
        }
        if all[index].role == .person { return [index] + answers(after: index) }
        if all[index].via == .system { return [index] }
        var back = index - 1
        while back >= 0, all[back].role == .agent, all[back].via != .system, all[back].moved == nil { back -= 1 }
        guard back >= 0, all[back].role == .person else { return [index] }
        return [back] + answers(after: back)
    }

    func move(threadID: String, messageID: String, to: String) async throws -> MoveResult {
        try load()
        try await pause(0.3)
        guard let target = threadList.first(where: { $0.id == to }) else {
            throw BrainError.server(status: 400, message: "There's no thread to move it to.")
        }
        guard to != threadID else { throw BrainError.server(status: 400, message: "It's already in that thread.") }
        guard let indices = exchange(threadID, messageID), let all = store[threadID] else { throw BrainError.notFound }
        let source = threadList.first { $0.id == threadID }
        let picked = indices.map { all[$0] }
        let marker = Message(id: "m_" + UUID().uuidString.prefix(10).lowercased(), role: .agent, via: .system,
                             at: picked[0].at, markdown: "",
                             moved: Message.Moved(threadId: target.id, title: target.title, count: picked.count))
        moves[marker.id] = (threadID, picked.map(\.id), picked.map(\.at))
        let from = Message.Branch(threadId: threadID, title: source?.title ?? Brand.name)
        // At the time they were said, among the other thread's own.
        let moved = picked.map { $0.retimed($0.at, movedFrom: from) }
        store[threadID]?.removeAll { message in picked.contains { $0.id == message.id } }
        let left = store[threadID]?.count ?? 0
        store[threadID]?.insert(marker, at: min(indices[0], left))
        for message in moved { insertByTime(message, into: target.id) }
        settle(target.id, arrived: true)
        settle(threadID, arrived: false)
        return MoveResult(marker: marker, moved: moved, to: threadList.first { $0.id == target.id } ?? target)
    }

    /// Into a thread by when it was said, as the server reads a thread.
    private func insertByTime(_ message: Message, into threadID: String) {
        let index = store[threadID]?.firstIndex { $0.at > message.at } ?? store[threadID]?.count ?? 0
        store[threadID, default: []].insert(message, at: index)
    }

    /// A thread's last line and time from its newest message with words, as the server keeps them
    /// after a move: a thread messages left sorts by what it has left, and one they arrived in
    /// moves up only when they're newer than its own.
    private func settle(_ threadID: String, arrived: Bool) {
        guard let index = threadList.firstIndex(where: { $0.id == threadID }),
              let newest = store[threadID]?.last(where: { $0.moved == nil }) else { return }
        threadList[index].preview = String(newest.body.prefix(140))
        threadList[index].updatedAt = arrived ? max(threadList[index].updatedAt, newest.at) : newest.at
    }

    /// Several at once, as the server does it: each with its exchange, every message once,
    /// in the order said, all or none; one row for the batch where the first one was.
    func moveMessages(threadID: String, messageIDs: [String], to: String) async throws -> MoveResult {
        try load()
        try await pause(0.35)
        guard let target = threadList.first(where: { $0.id == to }) else {
            throw BrainError.server(status: 400, message: "There's no thread to move them to.")
        }
        guard to != threadID else { throw BrainError.server(status: 400, message: "They're already in that thread.") }
        guard !messageIDs.isEmpty, messageIDs.count <= 200 else { throw BrainError.server(status: 400, message: "Up to 200 at a time.") }
        guard let all = store[threadID] else { throw BrainError.notFound }
        var indices: [Int] = []
        for id in messageIDs {
            guard let exchange = exchange(threadID, id) else {
                throw MoveBlocked(error: "That message isn't in this thread anymore.", messageId: id)
            }
            for index in exchange where !indices.contains(index) { indices.append(index) }
        }
        indices.sort()
        let source = threadList.first { $0.id == threadID }
        let picked = indices.map { all[$0] }
        let marker = Message(id: "m_" + UUID().uuidString.prefix(10).lowercased(), role: .agent, via: .system,
                             at: picked[0].at, markdown: "",
                             moved: Message.Moved(threadId: target.id, title: target.title, count: picked.count, batch: true))
        moves[marker.id] = (threadID, picked.map(\.id), picked.map(\.at))
        let from = Message.Branch(threadId: threadID, title: source?.title ?? Brand.name)
        let moved = picked.map { $0.retimed($0.at, movedFrom: from) }
        store[threadID]?.removeAll { message in picked.contains { $0.id == message.id } }
        let left = store[threadID]?.count ?? 0
        store[threadID]?.insert(marker, at: min(indices[0], left))
        for message in moved { insertByTime(message, into: target.id) }
        settle(target.id, arrived: true)
        settle(threadID, arrived: false)
        return MoveResult(marker: marker, moved: moved, to: threadList.first { $0.id == target.id } ?? target)
    }

    func undoMove(threadID: String, markerID: String) async throws -> [Message] {
        try load()
        try await pause(0.25)
        guard let move = moves.removeValue(forKey: markerID),
              let at = store[threadID]?.firstIndex(where: { $0.id == markerID }) else { throw BrainError.notFound }
        var back: [Message] = []
        var left: Set<String> = []
        for (id, time) in zip(move.ids, move.ats) {
            for (thread, messages) in store {
                guard let index = messages.firstIndex(where: { $0.id == id }) else { continue }
                store[thread]?.remove(at: index)
                back.append(messages[index].retimed(time, movedFrom: nil))
                left.insert(thread)
                break
            }
        }
        store[threadID]?.remove(at: at)
        // Each at its own time: a batch's messages were spread among others.
        for message in back { insertByTime(message, into: threadID) }
        settle(threadID, arrived: true)
        for thread in left where thread != threadID { settle(thread, arrived: false) }
        return back
    }

    /// The moment's time as the server picks it, on the phone's clock, without the calendar.
    nonisolated static func followUpDate(_ moment: FollowUpMoment, now: Date = .now, calendar: Calendar = .current) -> Date? {
        let today = calendar.startOfDay(for: now)
        let weekday = calendar.component(.weekday, from: now)
        func at(_ days: Int, _ hour: Int, _ minute: Int) -> Date? {
            calendar.date(byAdding: .day, value: days, to: today)
                .flatMap { calendar.date(bySettingHour: hour, minute: minute, second: 0, of: $0) }
        }
        switch moment {
        case .tonight:
            return FollowUpMoment.open(at: now, calendar: calendar).contains(.tonight) ? at(0, 19, 30) : nil
        case .tomorrow:
            let weekend = weekday == 6 || weekday == 7
            return weekend ? at(1, 9, 0) : at(1, 8, 0)
        case .weekend:
            if weekday == 1 { return nil }
            return at(weekday == 7 ? 1 : 7 - weekday, 9, 30)
        case .nextWeek:
            return at((9 - weekday) % 7 == 0 ? 7 : (9 - weekday) % 7, 8, 0)
        }
    }

    func followUp(threadID: String, messageID: String, moment: FollowUpMoment) async throws -> Message.FollowUp {
        try load()
        try await pause(0.25)
        guard let index = store[threadID]?.firstIndex(where: { $0.id == messageID }) else { throw BrainError.notFound }
        guard let at = Self.followUpDate(moment) else {
            throw BrainError.server(status: 400, message: "\(moment.label) has passed.")
        }
        let followUp = Message.FollowUp(id: "followup-" + UUID().uuidString.prefix(8).lowercased(), at: at)
        store[threadID]?[index].followUp = followUp
        return followUp
    }

    func cancelFollowUp(threadID: String, messageID: String) async throws {
        try load()
        try await pause(0.2)
        guard let index = store[threadID]?.firstIndex(where: { $0.id == messageID }) else { throw BrainError.notFound }
        store[threadID]?[index].followUp = nil
    }

    func createThread(title: String?) async throws -> ThreadSummary {
        try load()
        let thread = ThreadSummary(id: "t_" + UUID().uuidString.prefix(8).lowercased(), kind: .work,
                                   title: title ?? ThreadSummary.unnamed, updatedAt: .now, preview: "",
                                   unread: 0, pinned: false, archived: false)
        threadList.append(thread)
        store[thread.id] = []
        return thread
    }

    /// A thread's name from its first message: up to six words, less an opening like "can you" and a
    /// hello to the agent, unless that's all there is. Nil without words. The server's own is more
    /// careful (server/names.ts).
    private static func firstWords(_ text: String) -> String? {
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let agent = NSRegularExpression.escapedPattern(for: Brand.name)
        let hello = "^((hi|hey|hello)(,? (\(agent)|there))?([\\s,.!]+|$)|\(agent),\\s*)"
        let asked = said.replacingOccurrences(of: hello, with: "", options: [.regularExpression, .caseInsensitive])
        let words = (asked.isEmpty ? said : asked)
            .replacing(/^(please |(can|could|would|will) you )+/.ignoresCase(), with: "")
            .split(whereSeparator: \.isWhitespace).prefix(6).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!? "))
        return words.isEmpty ? nil : words.prefix(1).uppercased() + words.dropFirst()
    }

    func updateThread(id: String, patch: ThreadPatch) async throws -> ThreadSummary {
        try load()
        guard let index = threadList.firstIndex(where: { $0.id == id }) else { throw BrainError.notFound }
        if let title = patch.title { threadList[index].title = title }
        if let pinned = patch.pinned { threadList[index].pinned = pinned }
        if let archived = patch.archived { threadList[index].archived = archived }
        return threadList[index]
    }

    func markRead(threadID: String) async throws {
        try load()
        if let index = threadList.firstIndex(where: { $0.id == threadID }) { threadList[index].unread = 0 }
    }

    func markUnseen(threadID: String, message: String?) async throws -> Int {
        try load()
        if let index = threadList.firstIndex(where: { $0.id == threadID }) { threadList[index].unread += 1 }
        return threadList.filter { $0.archived != true }.map(\.unread).reduce(0, +)
    }

    // MARK: Messages

    func messages(threadID: String, before: String?, limit: Int) async throws -> MessagePage {
        try load()
        try await pause(0.3)
        let all = store[threadID] ?? []
        let end = before.flatMap { cursor in all.firstIndex { $0.id == cursor } } ?? all.count
        let start = max(0, end - limit)
        let page = Array(all[start..<end])
        return MessagePage(messages: page, before: start > 0 ? all[start].id : nil)
    }

    nonisolated func send(_ request: SendRequest, threadID: String) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.play(request, threadID: threadID) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Cancelling the stream already ends the scripted turn before its reply is stored.
    nonisolated func stop(threadID: String, clientId: String) async throws -> Bool { true }

    private func play(_ request: SendRequest, threadID: String, emit: @escaping @Sendable (StreamEvent) -> Void) async throws {
        try load()
        let thread = threadList.first { $0.id == threadID }
        let count = sendsByThread[threadID, default: 0]
        sendsByThread[threadID] = count + 1
        let script = FixtureScripts.script(for: request, isMessages: thread?.isMessages ?? false, sendIndex: count)

        let messageID = "m_" + UUID().uuidString.prefix(10).lowercased()
        let replyID = "m_" + UUID().uuidString.prefix(10).lowercased()
        let started = Date.now
        var person = Message(id: messageID, role: .person, via: .app, at: started, text: request.text,
                           images: nil, cards: nil)
        // A quote is kept only when it names a message in this thread, as the server keeps it; the
        // words the person asked about in it, when there are some.
        if let quote = request.quote, let quoted = store[threadID]?.first(where: { $0.id == quote.id }) {
            person.quote = quote.isPassage ? MessageQuote.passage(quote.excerpt, in: quoted) : MessageQuote.of(quoted)
        }
        // A practice memo is stored the way the server stores one.
        if let memo = request.memo {
            person.text = "Voice memo: \(memo.transcript)"
            person.audio = memo.ref
            person.audioSeconds = memo.seconds
            person.gist = Self.practiceGist
        }
        append(person, to: threadID)
        // A new thread takes its name from its first message, as the server names one.
        if count == 0, thread?.title == ThreadSummary.unnamed, let name = Self.firstWords(request.text),
           let index = threadList.firstIndex(where: { $0.id == threadID }) {
            threadList[index].title = name
        }

        var markdown = ""
        var cards: [Card] = []
        #if DEBUG
        // -fixtureThink 98: the reply holds on its first status that long before answering, a long
        // task to watch the island through; the rest keeps its own pace.
        let think = UserDefaults.standard.double(forKey: "fixtureThink")
        #endif
        var queue = ArraySlice(script.steps)
        var index = -1
        while let step = queue.popFirst() {
            index += 1
            #if DEBUG
            if index == 2, think > 0 { try await Task.sleep(for: .seconds(think)) }
            #endif
            try await pause(step.after)
            var payload = step.data
            switch step.event {
            case "accepted": payload = ["id": messageID]
            // The agent's tapback goes on the person's message, under the id it was stored with.
            case "reaction":
                payload["id"] = messageID
                if let index = store[threadID]?.firstIndex(where: { $0.id == messageID }) {
                    store[threadID]?[index].reaction = payload["reaction"] as? String
                }
            case "done":
                // A script's own fields (a reply's images) ride along with the real ids.
                payload["id"] = replyID
                payload["durationMs"] = Int(Date.now.timeIntervalSince(started) * 1000)
            default: break
            }
            // Round-trip through JSON so fixtures exercise the real event decoder.
            let data = try JSONSerialization.data(withJSONObject: payload)
            for event in try StreamEvent.decodeAll(event: step.event, data: data) {
                switch event {
                case .delta(let chunk, let replace): markdown = replace ? chunk : markdown + chunk
                case .card(let card):
                    cards.append(card)
                    // The server changes the thread before the card goes out.
                    if case .threadUpdate(let update) = card { apply(update) }
                case .done(_, _, let images, let suggestions):
                    // A post card's message lands in its thread, the agent's and unread.
                    for (id, text) in script.posts {
                        append(Message(id: "m_" + UUID().uuidString.prefix(10).lowercased(), role: .agent, via: .system,
                                       at: .now, markdown: text), to: id)
                        if let index = threadList.firstIndex(where: { $0.id == id }) { threadList[index].unread += 1 }
                    }
                    append(Message(id: replyID, role: .agent, via: .app, at: .now, markdown: markdown,
                                   images: images, cards: cards.isEmpty ? nil : cards, suggestions: suggestions), to: threadID)
                default: break
                }
                emit(event)
                // A practice memo's gist arrives a beat after it's taken, as the server's does.
                if case .accepted = event, request.memo != nil {
                    try await pause(1.2)
                    emit(.gist(id: messageID, gist: Self.practiceGist))
                }
            }
        }
    }

    /// A practice memo's one line, as the server writes it after the memo lands.
    private static let practiceGist = "the field trip forms, the staff meeting, more coffee filters"

    private func apply(_ update: Card.ThreadUpdate) {
        guard let index = threadList.firstIndex(where: { $0.id == update.id }) else { return }
        if update.renamed, let title = update.title { threadList[index].title = title }
        if let pinned = update.pinned { threadList[index].pinned = pinned }
        if let archived = update.archived { threadList[index].archived = archived }
    }

    private func append(_ message: Message, to threadID: String) {
        store[threadID, default: []].append(message)
        if let index = threadList.firstIndex(where: { $0.id == threadID }) {
            threadList[index].updatedAt = message.at
            threadList[index].preview = String(message.body.prefix(140))
        }
    }

    // MARK: Search

    func searchMessages(_ query: String, limit: Int) async throws -> [MessageHit] {
        try load()
        let terms = query.lowercased().split(separator: " ").map(String.init)
        guard !terms.isEmpty else { return [] }
        var hits: [MessageHit] = []
        for thread in threadList {
            for message in store[thread.id] ?? [] where terms.allSatisfy({ message.body.lowercased().contains($0) }) {
                hits.append(MessageHit(threadId: thread.id, threadTitle: thread.title, messageId: message.id,
                                       role: message.role, at: message.at, snippet: String(message.body.prefix(160))))
            }
        }
        return Array(hits.sorted { $0.at > $1.at }.prefix(limit))
    }

    /// Practice memos stay on the phone; the upload only names them the way the server does.
    nonisolated func uploadAudio(clientID: String, file: URL) async throws -> String {
        try await Task.sleep(for: .milliseconds(600))
        return "/app/v1/uploads/\(clientID)-memo.\(file.pathExtension)"
    }

    nonisolated func attachment(path: String) async throws -> Data {
        // A reply's chart, the way the server hands over a picture it drew.
        if path.hasPrefix("/app/v1/uploads/reply-fixture") { return Self.practiceChart() }
        // The long thread's photos, at a phone camera's size (-fixtureLongThread).
        if path.hasPrefix("/app/v1/attachments/fixture-photo") { return Self.practicePhoto }
        // Practice voice memos: a tone that swells and falls, so the player has a shape.
        guard path.hasPrefix("/app/v1/attachments/fixture-voice") else { throw BrainError.notFound }
        return Self.practiceVoice(seconds: path.hasSuffix("person") ? 6 : 11)
    }

    /// A week of to-dos done as a bar chart PNG, like the charts the server draws for a reply.
    nonisolated static func practiceChart() -> Data {
        let size = CGSize(width: 900, height: 560)
        let hours: [CGFloat] = [1, 0, 1, 2, 0, 3, 4].map { $0 * 0.75 }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(red: 0.97, green: 0.96, blue: 0.93, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let floor: CGFloat = 480
            let slot = (size.width - 120) / CGFloat(hours.count)
            for (i, value) in hours.enumerated() {
                let height = value / 3.5 * 380
                let rect = CGRect(x: 60 + CGFloat(i) * slot + slot * 0.2, y: floor - height, width: slot * 0.6, height: height)
                UIColor(red: 0.36, green: 0.46, blue: 0.33, alpha: 1).setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: 8).fill()
            }
            UIColor(red: 0.38, green: 0.42, blue: 0.36, alpha: 1).setFill()
            context.fill(CGRect(x: 60, y: floor, width: size.width - 120, height: 2))
        }
        return image.pngData() ?? Data()
    }

    /// A 12 MP JPEG, as a phone camera takes one: what a photo in the long thread loads. Drawn
    /// once and kept in Caches, so its 48 MB of drawing never counts in a later launch's memory.
    nonisolated static let practicePhoto: Data = {
        let kept = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "practice-photo.jpg")
        if let data = try? Data(contentsOf: kept), !data.isEmpty { return data }
        let size = CGSize(width: 4032, height: 3024)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            for band in 0..<24 {
                let t = CGFloat(band) / 23
                UIColor(red: 0.3 + 0.5 * t, green: 0.55 - 0.2 * t, blue: 0.45 + 0.3 * (1 - t), alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: CGFloat(band) * size.height / 24, width: size.width, height: size.height / 24 + 1))
            }
            for ring in 0..<40 {
                UIColor(white: CGFloat(ring % 5) / 5, alpha: 0.35).setFill()
                UIBezierPath(ovalIn: CGRect(x: CGFloat(ring * 97 % 3600), y: CGFloat(ring * 211 % 2700), width: 420, height: 420)).fill()
            }
        }
        let data = image.jpegData(compressionQuality: 0.85) ?? Data()
        try? data.write(to: kept, options: .atomic)
        return data
    }()

    nonisolated func speak(text: String) async throws -> Data {
        try await Task.sleep(for: .seconds(1.2 * speedScale))
        return Self.practiceVoice(seconds: min(20, max(3, Double(text.count) / 18)))
    }

    private nonisolated var speedScale: Double { 1 }

    nonisolated func registerActivity(token: String, clientId: String) async throws {}

    nonisolated func registerStartToken(_ token: String) async throws {}

    // MARK: To-dos

    /// Practice reminders, seeded on first ask; nil again starts over.
    var reminderList: [AgentReminder]?
    /// A server before the reminders routes, for the fallback.
    var remindersMissing = false
    /// To-dos on the agent's own list: each create's clientId, the rows taken back (so reopen
    /// brings them back), and each update card applied.
    var createdReminders: [String] = []
    var removedReminders: [String: AgentReminder] = [:]
    var updatesApplied: [String: (id: String, before: AgentReminder, undone: Bool)] = [:]

    func practiceReminders() -> [AgentReminder] {
        let list = reminderList ?? FixtureReminders.seed(now: .now) + practiceCardRows()
        reminderList = list
        return list
    }

    /// Where a to-do from a reply card came from: the thread the card is in, by the name the
    /// panel shows it under.
    private func cardOrigin(threadID: String?) -> TodoOrigin {
        guard let threadID else { return TodoOrigin(kind: "card", label: Brand.name) }
        let title = threadList.first { $0.id == threadID }?.title ?? Brand.name
        return TodoOrigin(kind: "card", label: MoveTargets.name(threadID, title: title), threadId: threadID)
    }

    /// As the server keeps every reminder card it sends as a row: the practice replies' cards on
    /// the list too, so each card finds its row; one whose time has long passed reads as done.
    private func practiceCardRows() -> [AgentReminder] {
        try? load()
        var rows: [String: AgentReminder] = [:]
        for (threadID, messages) in store {
            for message in messages where message.role == .agent {
                for case .reminder(let card) in message.cards ?? [] where rows[card.id] == nil {
                    let moment = card.moment ?? Self.moment(due: card.due)
                    let past = (moment?.date).map { $0 < Date.now.addingTimeInterval(-86400) } ?? false
                    rows[card.id] = AgentReminder(id: card.id, title: card.title, due: card.due, notes: card.notes,
                                                      moment: moment, why: card.why,
                                                      caught: card.caught, threadId: threadID,
                                                      state: past ? .done : .open, at: message.at, doneAt: past ? message.at : nil,
                                                      origin: cardOrigin(threadID: threadID), firstSeen: message.at)
                }
            }
        }
        return rows.values.sorted { ($0.at ?? .distantPast, $0.id) < ($1.at ?? .distantPast, $1.id) }
    }

    func changeReminder(_ id: String, _ change: (inout AgentReminder) -> Void) throws -> AgentReminder {
        if remindersMissing { throw BrainError.notFound }
        var list = practiceReminders()
        guard let index = list.firstIndex(where: { $0.id == id }) else { throw BrainError.notFound }
        change(&list[index])
        reminderList = list
        return list[index]
    }

    /// A 16 kHz mono WAV of a tone whose loudness moves like speech (PracticeVoice.swift).
    nonisolated static func practiceVoice(seconds: Double) -> Data {
        PracticeVoice.wav(seconds: seconds)
    }

    // MARK: Loading

    /// The practice cards' times, a whole number of days later, as the messages around them move.
    private static func moved(_ cards: [Card], days: Int) -> [Card] {
        cards.map { card in
            switch card {
            case .reminder(var reminder):
                reminder.due = reminder.due.flatMap { moved($0, days: days) } ?? reminder.due
                return .reminder(reminder)
            case .reminderUpdate(var update):
                update.due = update.due.flatMap { moved($0, days: days) } ?? update.due
                return .reminderUpdate(update)
            default:
                return card
            }
        }
    }

    private static func moved(_ due: String, days: Int) -> String? {
        guard var parts = TodoDue.parts(due), let day = parts.day else { return nil }
        parts.day = day + days
        guard let date = TodoDue.calendar().date(from: parts) else { return nil }
        var next = TodoDue.calendar().dateComponents([.year, .month, .day], from: date)
        if parts.hour != nil {
            next.hour = parts.hour
            next.minute = parts.minute
        }
        return TodoDue.string(next)
    }

    private func load() throws {
        guard !loaded else { return }
        let decoder = JSONDecoder.brain
        let shift = Date.now.timeIntervalSince(Self.anchor)
        // The cards' times move by whole days, so 8 PM stays 8 PM.
        let days = Int((shift / 86400).rounded())

        threadList = try decoder.decode(ThreadList.self, from: Self.bundled("threads")).threads
        for index in threadList.indices { threadList[index].updatedAt += shift }

        for thread in threadList {
            guard let data = try? Self.bundled("messages.\(thread.id)") else { store[thread.id] = []; continue }
            let messages = try decoder.decode(MessagePage.self, from: data).messages
            store[thread.id] = messages.map { message in
                Message(id: message.id, role: message.role, via: message.via, at: message.at + shift,
                        text: message.text, markdown: message.markdown, images: message.images,
                        cards: message.cards.map { Self.moved($0, days: days) },
                        audio: message.audio, quote: message.quote)
            }
        }

        // A day planned in one reply: six reminder cards, for the reminder deck.
        let day = FixtureDay.seed(now: .now)
        threadList.append(day.thread)
        store[day.thread.id] = day.messages
        #if DEBUG
        // -demoPins N: the newest N work threads pinned and the rest not, for the panel's stills.
        if UserDefaults.standard.object(forKey: "demoPins") != nil {
            let pinned = Set(threadList.filter { !$0.isMessages && $0.archived != true }
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(UserDefaults.standard.integer(forKey: "demoPins")).map(\.id))
            for index in threadList.indices where !threadList[index].isMessages {
                threadList[index].pinned = pinned.contains(threadList[index].id)
            }
        }
        #endif

        // -fixtureLongThread 600: the Messages thread that long, for measuring a long scroll.
        // Off unless asked for.
        let long = UserDefaults.standard.integer(forKey: "fixtureLongThread")
        if long > 0 { store[AppModel.messagesThreadID] = longThread(long) }

        loaded = true
    }

    /// `count` messages from the practice threads over again: every third one of the work
    /// threads' (markdown and cards), the rest the Messages thread's, nine minutes apart up to now.
    private func longThread(_ count: Int) -> [Message] {
        let plain = store[AppModel.messagesThreadID] ?? []
        let rich = store.filter { $0.key != AppModel.messagesThreadID }
            .sorted { $0.key < $1.key }
            .flatMap(\.value)
            .filter { $0.markdown?.isEmpty == false || $0.cards?.isEmpty == false }
        guard !plain.isEmpty else { return [] }
        let now = Date.now
        return (0..<count).map { i in
            let source = i % 3 == 2 && !rich.isEmpty ? rich[(i / 3) % rich.count] : plain[i % plain.count]
            let at = now.addingTimeInterval(-Double(count - i) * 9 * 60)
            var message = source.retimed(at, movedFrom: nil).withID(String(format: "long_%05d", i))
            // Every tenth of the person's carries a photo.
            if i % 10 == 4, message.role == .person { message.images = ["/app/v1/attachments/fixture-photo-\(i)"] }
            return message
        }
    }

    private static func bundled(_ name: String) throws -> Data {
        let bundle = Bundle(for: BundleToken.self)
        guard let url = bundle.url(forResource: name, withExtension: "json") ?? Bundle.main.url(forResource: name, withExtension: "json")
        else { throw BrainError.notFound }
        return try Data(contentsOf: url)
    }

    private static func snippet(_ markdown: String, _ terms: [String]) -> String {
        let plain = markdown.replacingOccurrences(of: "\n", with: " ")
        guard let term = terms.first, let range = plain.range(of: term, options: .caseInsensitive) else {
            return String(plain.prefix(120))
        }
        let start = plain.index(range.lowerBound, offsetBy: -50, limitedBy: plain.startIndex) ?? plain.startIndex
        let end = plain.index(range.upperBound, offsetBy: 90, limitedBy: plain.endIndex) ?? plain.endIndex
        return (start == plain.startIndex ? "" : "…") + plain[start..<end].trimmingCharacters(in: .whitespaces) + "…"
    }

    func pause(_ seconds: Double) async throws {
        guard seconds > 0, speed > 0 else { return }
        try await Task.sleep(for: .seconds(seconds * speed))
    }
}

private final class BundleToken {}

private extension Message {
    /// The same message at another time, from where it was moved (or from nowhere, put back).
    func retimed(_ at: Date, movedFrom: Branch?) -> Message {
        Message(id: id, role: role, via: via, at: at, text: text, markdown: markdown, images: images, cards: cards,
                steps: steps, durationMs: durationMs, audio: audio, reaction: reaction,
                suggestions: suggestions, branches: branches, branchedFrom: branchedFrom, gist: gist,
                audioSeconds: audioSeconds, quote: quote, moved: moved, movedFrom: movedFrom, followUp: followUp,
                followUpOf: followUpOf)
    }
}
