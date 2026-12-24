import Foundation
import Testing
import UIKit
@testable import Agent

/// The app's own client against a running server on the fake model. Runs only when the test
/// runner is given an address and a token:
///   TEST_RUNNER_HALFWILD_LIVE_HOST=localhost:8787 TEST_RUNNER_HALFWILD_LIVE_TOKEN=<token> xcodebuild test ...
/// TEST_RUNNER_HALFWILD_FIXTURES points at server/test/fixtures for the voice memo.
private enum LiveServer {
    static let env = ProcessInfo.processInfo.environment
    static let client: LiveBrainClient? = {
        guard let host = env["HALFWILD_LIVE_HOST"], let token = env["HALFWILD_LIVE_TOKEN"],
              let base = URL(string: "https://\(host)/app/v1/") else { return nil }
        return LiveBrainClient(base: base, token: token)
    }()
}

@Suite(.serialized, .enabled(if: LiveServer.client != nil))
struct LiveServerTests {
    var client: LiveBrainClient { LiveServer.client! }

    private func turn(_ body: SendRequest, in thread: String = "messages") async throws -> [StreamEvent] {
        var events: [StreamEvent] = []
        for try await event in client.send(body, threadID: thread) { events.append(event) }
        return events
    }

    private func reply(_ events: [StreamEvent]) -> String {
        var text = ""
        for case let .delta(markdown, replace) in events { text = replace ? markdown : text + markdown }
        return text
    }

    private func clientID() -> String { "live-\(UUID().uuidString)" }

    @Test func healthListsTheFeatures() async throws {
        let health = try await client.health()
        #expect(health.ok)
        #expect(health.model == "fake")
        let features = Features(health: health)
        #expect(features.has(.threadsManage) && features.has(.search) && features.has(.todos))
        #expect(features.has(.images) && features.has(.files) && features.has(.memos))
        #expect(features.has(.branch))
    }

    /// The token gets a phone in, by `connect` or, on a server from before it, by health.
    @Test func theTokenConnects() async throws {
        let host = try #require(LiveServer.env["HALFWILD_LIVE_HOST"]), token = try #require(LiveServer.env["HALFWILD_LIVE_TOKEN"])
        let link = PairingLink(host: host, proof: .token(token))
        let connect = LiveConnectClient()
        var connecting = Connecting()
        do {
            for try await event in connect.connect(link) { connecting.take(event) }
        } catch ConnectFailure.unknownCode {
            connecting.takeOlderServer(try await connect.health(link))
        }
        #expect(connecting.paired && connecting.stage == .ready && connecting.trouble == nil)
    }

    /// A one time code from the Mac, traded for a token of this phone's own. Only with the Mac's key
    /// (HALFWILD_LIVE_MAC_TOKEN), from a server that has `connect`.
    @Test(.enabled(if: LiveServer.env["HALFWILD_LIVE_MAC_TOKEN"] != nil))
    func aCodeConnectsOnePhone() async throws {
        let host = try #require(LiveServer.env["HALFWILD_LIVE_HOST"]), key = try #require(LiveServer.env["HALFWILD_LIVE_MAC_TOKEN"])
        var ask = URLRequest(url: try #require(URL(string: "https://\(host)/app/v1/connect/code")))
        ask.httpMethod = "POST"
        ask.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        ask.setValue("application/json", forHTTPHeaderField: "Content-Type")
        ask.httpBody = Data("{}".utf8)
        struct Made: Decodable { let code: String }
        let code = try JSONDecoder().decode(Made.self, from: try await URLSession.shared.data(for: ask).0).code

        let link = try #require(PairingLink("\(Brand.scheme)://pair?host=\(host)&code=\(code)"))
        var connecting = Connecting(), token: String?
        for try await event in LiveConnectClient().connect(link) {
            if case .hello(_, _, _, let mine) = event { token = mine }
            connecting.take(event)
        }
        #expect(connecting.paired && connecting.stage == .ready && connecting.trouble == nil && connecting.mac != nil)
        let base = try #require(link.base)
        let mine = LiveBrainClient(base: base, token: try #require(token))
        #expect(try await mine.health().ok)
        // Read again it makes another retry key, and the code is spent.
        await #expect(throws: ConnectFailure.self) {
            for try await _ in LiveConnectClient().connect(PairingLink("\(Brand.scheme)://pair?host=\(host)&code=\(code)")!) {}
        }
        try await mine.disconnect()
        await #expect(throws: BrainError.self) { try await mine.health() }
    }

    @Test func textStreamsAReplyThatIsStored() async throws {
        let id = clientID()
        let events = try await turn(SendRequest(text: "Hello from the live test", clientId: id))
        #expect(events.contains { if case .accepted = $0 { true } else { false } })
        guard case .done(let replyID, _, _, _) = try #require(events.last) else { Issue.record("no done: \(events)"); return }
        #expect(!reply(events).isEmpty)
        let page = try await client.messages(threadID: "messages", before: nil, limit: 20)
        #expect(page.messages.contains { $0.id == replyID && $0.role == .agent })
        #expect(page.messages.contains { $0.role == .person && $0.body.contains("Hello from the live test") })
    }

    @Test func aPhotoIsEchoedAndServedBack() async throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        let jpeg = try #require(image.jpegData(compressionQuality: 0.8))
        var body = SendRequest(text: "What is this?", clientId: clientID())
        body.images = [jpeg.base64EncodedString()]
        body.imageText = ["SKY"]
        body.files = [.init(name: "notes.txt", data: Data("a note".utf8).base64EncodedString())]
        let events = try await turn(body)
        let text = reply(events)
        #expect(text.contains("1 photo"), "reply: \(text)")
        #expect(text.contains("notes.txt"), "reply: \(text)")
        let page = try await client.messages(threadID: "messages", before: nil, limit: 20)
        let sent = try #require(page.messages.last { $0.role == .person })
        let ref = try #require(sent.images?.first)
        let back = try await client.attachment(path: ref)
        #expect(UIImage(data: back) != nil)
    }

    @Test func aVoiceMemoUploadsAndItsWordsReachTheTurn() async throws {
        let folder = try #require(LiveServer.env["HALFWILD_FIXTURES"])
        let file = URL(filePath: folder).appending(path: "hello.m4a")
        let id = clientID()
        let ref = try await client.uploadAudio(clientID: id, file: file)
        #expect(ref.hasPrefix("/app/v1/uploads/"))
        var body = SendRequest(text: "", clientId: id)
        body.memo = .init(ref: ref, transcript: "pick up the bread", seconds: 1.2)
        let text = reply(try await turn(body))
        #expect(text.contains("pick up the bread"), "reply: \(text)")
        let page = try await client.messages(threadID: "messages", before: nil, limit: 20)
        let memo = try #require(page.messages.last { $0.role == .person })
        #expect(memo.audio == ref)
        #expect(try await client.attachment(path: ref).count > 1000)
    }

    @Test func remindMeAddsAToDo() async throws {
        let events = try await turn(SendRequest(text: "remind me to water the ferns in 2 hours", clientId: clientID()))
        let card = events.compactMap { event -> Card.Reminder? in
            if case .card(.reminder(let reminder)) = event { reminder } else { nil }
        }.first
        let added = try #require(card, "events: \(events)")
        let list = try await client.reminders()
        let todo = try #require(list.first { $0.id == added.id })
        #expect(todo.title.localizedCaseInsensitiveContains("water the ferns"))
        #expect(todo.moment?.date != nil)
        #expect(!todo.later.isEmpty)
        // A Later choice the push offers goes back as the server wrote it.
        let later = try #require(todo.later.first)
        let moved = try await client.reminderLater(id: todo.id, moment: later.moment)
        #expect(moved?.moment?.date != nil)
        // A new time picked on the to-do's page, as the app writes it.
        var tomorrow = Calendar.current.dateComponents([.year, .month, .day], from: .now.addingTimeInterval(86_400))
        tomorrow.hour = 8
        tomorrow.minute = 15
        let due = try #require(TodoDue.string(tomorrow))
        let patched = try await client.patchReminder(id: todo.id, title: "Water the ferns", notes: nil, nextStep: nil, due: due)
        #expect(patched?.title == "Water the ferns")
        let at = try #require(patched?.moment?.date)
        #expect(Calendar.current.component(.hour, from: at) == 8 && Calendar.current.component(.minute, from: at) == 15)
        let done = try await client.reminderDone(id: todo.id)
        #expect(done?.isDone == true)
    }

    @Test func aTypedToDoIsKeptOnce() async throws {
        let id = clientID()
        let first = try await client.createReminder(clientId: id, title: "Call the bank", due: nil, notes: nil)
        let again = try await client.createReminder(clientId: id, title: "Call the bank", due: nil, notes: nil)
        #expect(first?.id == again?.id)
        let list = try await client.reminders()
        #expect(list.filter { $0.id == first?.id }.count == 1)
    }

    /// A to-do card's Undo, then its Add: the server has it again, as it was.
    @Test func aToDoTakenBackCanBeAddedAgain() async throws {
        let made = try #require(try await client.createReminder(clientId: clientID(), title: "Oil the gate", due: "2030-11-12T09:00", notes: nil))
        try await client.removeReminder(id: made.id)
        #expect(try await !client.reminders().contains { $0.id == made.id })
        let back = try #require(try await client.reopenReminder(id: made.id, moment: nil))
        #expect(back.id == made.id && back.title == made.title && back.moment == made.moment && back.state == .open)
        #expect(try await client.reminders().contains { $0.id == made.id })
    }

    @Test func aThreadIsRenamedPinnedArchivedAndRead() async throws {
        let thread = try await client.createThread(title: "Garden plans")
        _ = try await turn(SendRequest(text: "Tomatoes or peppers this spring?", clientId: clientID()), in: thread.id)
        let renamed = try await client.updateThread(id: thread.id, patch: ThreadPatch(title: "Spring garden"))
        #expect(renamed.title == "Spring garden")
        let pinned = try await client.updateThread(id: thread.id, patch: ThreadPatch(pinned: true))
        #expect(pinned.isPinned)
        try await client.markRead(threadID: thread.id)
        let archived = try await client.updateThread(id: thread.id, patch: ThreadPatch(archived: true))
        #expect(archived.isArchived)
        let list = try await client.threads()
        #expect(list.first { $0.id == thread.id }?.isArchived == true)
        // Archiving home is refused.
        await #expect(throws: BrainError.self) {
            _ = try await client.updateThread(id: "messages", patch: ThreadPatch(archived: true))
        }
    }

    /// A branch opens on a copy of the message and both sides say so; a message that isn't there is
    /// refused in words, never with the 404 that would hide Branch.
    @Test func aMessageBranchesIntoItsOwnThread() async throws {
        let thread = try await client.createThread(title: "Garden plans")
        _ = try await turn(SendRequest(text: "Where should the beans go this year?", clientId: clientID()), in: thread.id)
        let page = try await client.messages(threadID: thread.id, before: nil, limit: 20)
        let mine = try #require(page.messages.first { $0.role == .person })
        let branch = try await client.branch(threadID: thread.id, messageID: mine.id)
        #expect(branch.id != thread.id && branch.title == "Where should the beans go")
        let copy = try #require(try await client.messages(threadID: branch.id, before: nil, limit: 20).messages.first)
        #expect(copy.id != mine.id && copy.body == mine.body && copy.branchedFrom == .init(threadId: thread.id, title: "Garden plans"))
        let after = try await client.messages(threadID: thread.id, before: nil, limit: 20)
        #expect(after.messages.first { $0.id == mine.id }?.branches == [.init(threadId: branch.id, title: branch.title)])
        await #expect { _ = try await client.branch(threadID: thread.id, messageID: "m_gone") } throws: { ($0 as? BrainError) != .notFound }
    }

    /// A share's wait hears its photos going up, from the real request.
    @Test func aSendTellsAsItGoesUp() async throws {
        var client = client
        let upload = UploadWatch(), made = upload.end(after: .zero)
        client.upload = upload
        let photo = await UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).jpegData(withCompressionQuality: 0.8) { $0.fill(CGRect(x: 0, y: 0, width: 40, height: 40)) }
        let request = SendRequest(text: "A photo", images: [photo.base64EncodedString()], clientId: clientID())
        try await client.deliver(request, threadID: "messages", within: .seconds(30), upload: upload)
        #expect(upload.end(after: .zero) > made)
    }

    @Test func searchFindsAWordFromATurn() async throws {
        let word = "zucchini\(Int.random(in: 1000...9999))"
        _ = try await turn(SendRequest(text: "Thinking about \(word) bread", clientId: clientID()))
        let hits = try await client.searchMessages(word, limit: 20)
        #expect(!hits.isEmpty)
        #expect(hits.allSatisfy { $0.snippet.localizedCaseInsensitiveContains(word) || !$0.snippet.isEmpty })
    }

    /// Written with no spaces between words: one of them, or one character, is found inside a sentence.
    @Test(arguments: [("我明天下午要去看牙医", "牙医"), ("我明天下午要去看牙医", "牙"), ("明日の朝は歯医者に行きます", "歯医者"), ("明日の朝は歯医者に行きます", "歯")])
    @MainActor func searchFindsAWordInsideASentence(_ sentence: String, _ word: String) async throws {
        _ = try await turn(SendRequest(text: sentence, clientId: clientID()))
        #expect(ThreadsPanel.asksServer(word))
        let hits = try await client.searchMessages(word, limit: 20)
        #expect(hits.contains { $0.role == .person && $0.snippet.contains(sentence) }, "hits: \(hits)")
    }

    /// Later on a ping hours old: the phone asks for a time still ahead, and one that passed while the
    /// change waited in the outbox becomes an hour from now on the server.
    @Test func laterOnAPassedToDoLandsAhead() async throws {
        let passed = ReminderMoment.time(.now.addingTimeInterval(-7200))
        let choices = [ReminderLater(label: ReminderLater.inAnHour, moment: passed)]
        for moment in [ReminderLater.next(in: choices), passed] {
            let made = try #require(try await client.createReminder(clientId: clientID(), title: "Take the bins out", due: "2026-01-05T09:00", notes: nil))
            let moved = try #require(try await TodoChange.later(moment).send(made.id, client: client))
            let wait = try #require(moved.moment?.date).timeIntervalSinceNow
            #expect(moved.state == .open && wait > 3500 && wait < 3600 + 360, "\(wait) seconds")
            _ = try await client.reminderDone(id: made.id)
        }
    }

    /// The server took a message and answered it, and the phone lost the whole answer. Sent again from the
    /// outbox it's the same message: one turn, and each shows once.
    @Test @MainActor func aLostAcceptedIsReplayedAndShowsOnce() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [LosesAnswers.self]
        let words = "Did this one get there \(Int.random(in: 1000...9999))", home = AppModel.messagesThreadID
        let first = AppModel(client: LiveBrainClient(base: client.base, token: client.token, session: URLSession(configuration: settings)), offlineFolder: folder)
        first.send(words)
        await until { first.queuedAsks[home] != nil }
        #expect(first.queuedAsks[home] != nil)

        let stored = try await client.messages(threadID: home, before: nil, limit: 20).messages
        let mine = try #require(stored.last { $0.body == words })
        let second = AppModel(client: client, offlineFolder: folder)
        let conversation = second.currentConversation
        await conversation.reload()
        await until { second.queuedAsks[home] == nil && !conversation.isResponding && conversation.entries.last?.message.role == .agent }
        #expect(second.queuedAsks[home] == nil)
        #expect(conversation.entries.filter { $0.message.body == words }.map(\.message.id) == [mine.id])
        let after = try await client.messages(threadID: home, before: nil, limit: 20).messages
        #expect(after.map(\.id) == stored.map(\.id))
        #expect(conversation.entries.suffix(2).map(\.message.id) == after.suffix(2).map(\.id))
    }

    @Test func stopEndsASlowTurn() async throws {
        let id = clientID()
        let stream = client.send(SendRequest(text: "a slow one please", clientId: id), threadID: "messages")
        var iterator = stream.makeAsyncIterator()
        _ = try await iterator.next()
        #expect(try await client.stop(threadID: "messages", clientId: id))
    }
}

/// A phone that loses its signal as it sends: the server gets the message and answers all of it, and none
/// of that comes back. Every other call fails.
private final class LosesAnswers: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard request.httpMethod == "POST", request.url?.path().hasSuffix("/messages") == true else { return lose() }
        var whole = request
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var body = Data(), piece = [UInt8](repeating: 0, count: 4096)
            while case let read = stream.read(&piece, maxLength: piece.count), read > 0 { body.append(contentsOf: piece[..<read]) }
            whole.httpBody = body
        }
        let answered = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: whole) { _, _, _ in answered.signal() }.resume()
        answered.wait()
        lose()
    }
    private func lose() { client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)) }
}
