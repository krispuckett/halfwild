import Foundation
import Testing
import UIKit
@testable import Agent

private func said(_ id: String, _ words: String, at date: Date = .now) -> Message {
    Message(id: id, role: .agent, via: .app, at: date, markdown: words)
}

/// A reply's stream as the app reads it off the wire.
struct StreamReadingTests {
    /// A share waits for the server to take it, and not for good: a sleeping Mac says nothing at all, and the
    /// island stayed up over the page with nothing to tap.
    @Test(.timeLimit(.minutes(1)))
    func aShareStopsWaitingForAMacThatSaysNothing() async throws {
        let client = StandInClient(), share = SendRequest(text: "https://example.com", clientId: "share-1")
        // Taken, it's over at once, with the reply still on its way.
        for send in [StandInClient.Send.accepts, .answers([])] {
            await client.set(send: send)
            try await client.deliver(share, threadID: "messages", within: .seconds(30))
        }
        await client.set(send: .hangs)
        let error = await #expect(throws: URLError.self) {
            try await client.deliver(share, threadID: "messages", within: .milliseconds(50))
        }
        #expect(error?.code == .timedOut)
        await client.set(send: .fails(URLError(.cannotConnectToHost)))
        await #expect(throws: URLError.self) { try await client.deliver(share, threadID: "messages", within: .seconds(30)) }
    }

    /// Photos still going up on a weak signal aren't a Mac that says nothing: the wait counts from the last
    /// of them to go. It ran out under them, and each Try again started them over.
    @Test(.timeLimit(.minutes(1)))
    func aShareStillGoingUpIsntCutOff() async throws {
        let client = StandInClient(), share = SendRequest(text: "", clientId: "share-2"), upload = UploadWatch()
        await client.set(send: .hangs)
        let start = ContinuousClock.now
        let going = Task {
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(50))
                upload.moved(counted: 0)
            }
        }
        let error = await #expect(throws: URLError.self) {
            try await client.deliver(share, threadID: "messages", within: .milliseconds(400), upload: upload)
        }
        #expect(error?.code == .timedOut)
        #expect(ContinuousClock.now - start > .milliseconds(1300))
        going.cancel()
    }

    /// The system counts up to 1.5 MB as sent before it leaves the phone, then says nothing: three photos on
    /// a slow signal were cut off a minute after the last word of them, with most of them still to go.
    @Test func aShareWaitsForWhatIsStillOnThePhone() {
        let upload = UploadWatch(), start = ContinuousClock.now
        #expect(upload.end(after: .seconds(30)) < start + .seconds(31))
        upload.moved(counted: 2_021_043)
        #expect(upload.end(after: .seconds(30)) > start + .seconds(105))
        upload.moved(counted: 9_000_000)
        #expect(upload.end(after: .seconds(30)) < .now + .seconds(110))
    }

    private final class Recorded: URLProtocol {
        nonisolated(unsafe) static var body = ""
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "text/event-stream"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(Self.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    /// One event with a field missing, one that isn't an object: each is skipped, and the reply goes on.
    @Test func anEventItCantReadIsSkipped() async throws {
        Recorded.body = """
        event: accepted
        data: {"id":"m_1"}

        event: delta
        data: {"markdown":"Hello"}

        event: status
        data: {"tool":"read"}

        event: delta
        data: [1]

        event: delta
        data: {"markdown":" there"}

        event: done
        data: {"id":"m_2","durationMs":900}


        """
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Recorded.self]
        let client = LiveBrainClient(base: URL(string: "https://a.b/app/v1/")!, token: "t",
                                     session: URLSession(configuration: configuration))
        var events: [StreamEvent] = []
        for try await event in client.send(SendRequest(text: "Hi", clientId: "c"), threadID: "messages") { events.append(event) }
        #expect(events == [.accepted(id: "m_1"), .delta(markdown: "Hello", replace: false),
                           .delta(markdown: " there", replace: false), .done(id: "m_2", durationMs: 900)])
    }
}

/// Sending, and what becomes of a message that didn't go.
@MainActor
@Suite(.serialized)
struct SendingTests {
    /// Out of background time before the server took it: back in the outbox, and there until the app
    /// is opened again. Sent again at once, it was hung up again, over and over.
    @Test func aSendOutOfBackgroundTimeWaitsForTheApp() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        await client.set(send: .hangs)
        let model = AppModel(client: client, offlineFolder: folder)
        model.send("Water the beans")
        let conversation = model.currentConversation
        await until { await client.sent.count == 1 }
        #expect(conversation.isResponding)
        conversation.hangUp()
        try await Task.sleep(for: .milliseconds(200))
        #expect(await client.sent.count == 1)
        #expect(model.queuedAsks[AppModel.messagesThreadID]?.first?.text == "Water the beans")

        await client.set(send: .answers([.done(id: "m_reply", durationMs: 10)]))
        await model.cameBack()
        await until { await client.sent.count == 2 }
        #expect(Set(await client.sent.map(\.clientId)).count == 1)
        #expect(await client.sent.count == 2)
        #expect(model.queuedAsks[AppModel.messagesThreadID] == nil)
    }

    /// The server closed the stream with nothing in it: the message didn't go, and says so with Try
    /// again. Put in the outbox instead, with the server up, it was sent again at once, over and over.
    @Test func aStreamThatEndsEmptyIsAFailedSend() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        await client.set(send: .closes)
        let model = AppModel(client: client, offlineFolder: folder)
        let conversation = model.currentConversation
        model.heard(nil)
        model.send("Water the beans")
        await until { !conversation.isResponding }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await client.sent.count == 1)
        #expect(model.queuedAsks.isEmpty)
        #expect(conversation.entries.last?.turn?.phase == .failed(message: "Didn't send. The connection closed.", retryable: true))

        await client.set(send: .answers([.done(id: "m_reply", durationMs: 10)]))
        conversation.retry(replyID: try #require(conversation.entries.last?.id))
        await until { await client.sent.count == 2 && !conversation.isResponding }
        #expect(Set(await client.sent.map(\.clientId)).count == 1)
    }

    /// A server that answers everything but the send: the message waits longer each time before it goes
    /// again. The thread list said the server was back, and it went round and round with no pause.
    @Test func aMessageThatComesStraightBackRests() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        await client.set(send: .fails(URLError(.networkConnectionLost)))
        let model = AppModel(client: client, offlineFolder: folder)
        model.heard(nil)
        model.send("Water the beans")
        await until { await client.sent.count == 2 }
        try await Task.sleep(for: .seconds(1))
        #expect(await client.sent.count == 2)
        #expect(model.queuedAsks[AppModel.messagesThreadID]?.first?.text == "Water the beans")

        await client.set(send: .answers([.done(id: "m_reply", durationMs: 10)]))
        await until { await client.sent.count == 3 }
        #expect(await client.sent.count == 3)
        #expect(Set(await client.sent.map(\.clientId)).count == 1)
        #expect(model.queuedAsks[AppModel.messagesThreadID] == nil)
    }

    /// A reply typed on a notification with the Mac out of reach is on disk before anything is asked of
    /// the Mac: a Mac asleep held the question longer than iOS lets the app run, and the words were lost.
    @Test func aNotificationsReplyIsKeptBeforeTheMacIsAsked() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        await client.set(silent: true)
        let model = AppModel(client: client, offlineFolder: folder)
        model.heard(URLError(.cannotConnectToHost))
        let answering = Task {
            await NotificationActions.perform(.reply(threadID: "t_1", text: "Water the beans", quote: nil), model: model)
        }
        await until { await client.log.contains("health") }
        #expect(model.queuedAsks["t_1"]?.map(\.text) == ["Water the beans"])
        #expect(OfflineStore(folder: folder).outbox()["t_1"]?.map(\.text) == ["Water the beans"])
        answering.cancel()
        await answering.value
    }

    /// Everything that starts a reply says which zone it was written in, by name: typed, on a notification,
    /// a card's answer, a memo. "Remind me at 6" was 6 on the Mac's clock while its person was away from it.
    @Test func whatIsSentSaysItsZone() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient(), here = TimeZone.current.identifier
        let model = AppModel(client: client, offlineFolder: folder)
        let conversation = Conversation(threadID: "t_2", client: client, offline: OfflineStore(folder: folder))
        conversation.send("Remind me at 6 to water the beans", spoken: false, clientID: "typed")
        await until { !conversation.isResponding }
        model.heard(URLError(.cannotConnectToHost))
        await NotificationActions.perform(.reply(threadID: "t_1", text: "At 6", quote: nil), model: model)
        await until { await client.sent.count == 2 }
        #expect(await client.sent.map(\.timeZone) == [here, here])
        let wire = try JSONEncoder.brain.encode(SendRequest(text: "Hi", clientId: "c"))
        #expect((try JSONSerialization.jsonObject(with: wire) as? [String: Any])?["timeZone"] as? String == here)
    }

    /// Written before a flight and sent after it: it goes with the zone it was written in, from the outbox
    /// on disk, and after a send that failed. One from a build that kept no zone goes with the phone's own.
    @Test func aWaitingMessageKeepsItsOwnZone() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let zones = ["Asia/Tokyo", "Asia/Kathmandu", "America/St_Johns"]
        let store = OfflineStore(folder: folder)
        store.save(outbox: ["t_1": zones.map { QueuedMessage(text: $0, timeZone: $0) }])
        #expect(OfflineStore(folder: folder).outbox()["t_1"]?.map(\.timeZone) == zones)

        let client = StandInClient()
        let model = AppModel(client: client, offlineFolder: folder)
        await model.probe()
        await until { await client.sent.count == zones.count }
        #expect(await client.sent.map(\.timeZone) == zones)
        #expect(await client.sent.map(\.text) == zones)

        // A send that failed keeps its request, and Try again sends it from the outbox.
        let failed = SendRequest(text: "At 6", clientId: "failed", timeZone: "Asia/Tokyo")
        let kept = try JSONDecoder.brain.decode(SendRequest.self, from: JSONEncoder.brain.encode(failed))
        #expect(kept.timeZone == "Asia/Tokyo")
        #expect(QueuedMessage(unsent: kept, spoken: false).timeZone == "Asia/Tokyo")

        // An older build's: no zone in the file. In a folder of its own: the app above may still be writing its
        // outbox, and wrote over this one.
        let before = scratchFolder(), file = before.appending(path: "outbox.json")
        defer { try? FileManager.default.removeItem(at: before) }
        try FileManager.default.createDirectory(at: before, withIntermediateDirectories: true)
        let older = [["id": UUID().uuidString, "clientId": "old", "text": "Water the beans", "spoken": false, "photos": [], "files": []] as [String: Any]]
        try JSONSerialization.data(withJSONObject: ["t_2": older]).write(to: file)
        #expect(OfflineStore(folder: before).outbox()["t_2"]?.map(\.timeZone) == [TimeZone.current.identifier])
        let request = try JSONDecoder.brain.decode(SendRequest.self, from: Data(#"{"text":"Hi","clientId":"c"}"#.utf8))
        #expect(request.timeZone == nil && QueuedMessage(unsent: request, spoken: false).timeZone == TimeZone.current.identifier)
    }

    /// The Mac is back by then: the reply goes now, once, though the app isn't open.
    @Test func aNotificationsReplyGoesOnceTheMacIsBack() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        let model = AppModel(client: client, offlineFolder: folder)
        model.heard(URLError(.cannotConnectToHost))
        await NotificationActions.perform(.reply(threadID: "t_1", text: "Water the beans", quote: nil), model: model)
        #expect(await client.sent.map(\.text) == ["Water the beans"])
        #expect(model.queuedAsks.isEmpty)
    }

    /// The Mac gets that long to say how it is, and no longer.
    @Test(.timeLimit(.minutes(1))) func aMacThatSaysNothingIsOutOfReach() async {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        await client.set(silent: true)
        let model = AppModel(client: client, offlineFolder: folder)
        await model.probe(within: .milliseconds(50))
        #expect(model.reach == .unreachable)
        await client.set(silent: false)
        await model.probe(within: .seconds(30))
        #expect(model.reach == .up)
    }

    /// A message the server turned down is still there, with its photo and Try again, after the app
    /// closed. One it can never take isn't kept.
    @Test func aMessageTurnedDownOutlivesTheApp() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let offline = OfflineStore(folder: folder)
        let client = StandInClient()
        await client.set(send: .fails(BrainError.server(status: 500, message: "It broke")))
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        let jpeg = try #require(picture.jpegData(compressionQuality: 0.8))
        let photo = PendingAttachment(kind: .photo(jpeg: jpeg), preview: picture)
        let first = Conversation(threadID: "t_1", client: client, offline: offline)
        first.send("What bird is this?", attachments: [photo], clientID: "kept")
        await until { !first.isResponding }

        // The preview lived in memory only.
        for n in 0..<40 { LocalImageStore.put(UIImage(), key: "local://filler/\(n)") }
        #expect(LocalImageStore.get("local://kept/0") == nil)
        let second = Conversation(threadID: "t_1", client: client, offline: offline)
        #expect(second.entries.map(\.id) == ["local-kept", "pending-kept"])
        let mine = try #require(second.entries.first)
        #expect(mine.message.text == "What bird is this?" && mine.request?.images?.count == 1)
        #expect(mine.message.images?.first.flatMap(LocalImageStore.get) != nil)
        #expect(second.entries.last?.turn?.phase == .failed(message: "Didn't send. It broke", retryable: true))
        #expect(await client.sent.count == 1)

        await client.set(send: .answers([.done(id: "m_reply", durationMs: 10)]))
        second.retry(replyID: "pending-kept")
        await until { !second.isResponding }
        let third = Conversation(threadID: "t_1", client: client, offline: offline)
        #expect(!third.entries.contains { $0.id.hasPrefix("local-") })

        await client.set(send: .fails(BrainError.server(status: 413, message: "Too big")))
        third.send("Everything I own", clientID: "never")
        await until { !third.isResponding }
        #expect(!Conversation(threadID: "t_1", client: client, offline: offline).entries.contains { $0.id == "local-never" })
    }

    /// Turned down, sent on past, tried again and turned down again: still there with its Try again,
    /// after a refresh and after the app closed. Its reply's row is at the end of the thread by then.
    @Test func aSecondRefusalOutlivesTheApp() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let offline = OfflineStore(folder: folder)
        let client = StandInClient()
        await client.set(send: .fails(BrainError.server(status: 500, message: "It broke")))
        let conversation = Conversation(threadID: "t_1", client: client, offline: offline)
        for id in ["one", "two"] {
            conversation.send(id, clientID: id)
            await until { !conversation.isResponding }
        }
        conversation.retry(replyID: "pending-one")
        await until { !conversation.isResponding }
        #expect(await client.sent.map(\.clientId) == ["one", "two", "one"])

        let rows = ["local-one", "pending-one", "local-two", "pending-two"]
        let reopened = Conversation(threadID: "t_1", client: client, offline: offline)
        #expect(reopened.entries.map(\.id) == rows)
        await conversation.reload()
        #expect(conversation.entries.map(\.id) == rows)
        #expect(conversation.entries[1].turn?.phase == .failed(message: "Didn't send. It broke", retryable: true))
    }

    /// A file with no words of yours: its name alone in the bubble, as the server keeps it. Two blank
    /// lines stood above it.
    @Test func aFileWithNoWordsHasNoBlankLines() async throws {
        let conversation = Conversation(threadID: "t_1", client: StandInClient())
        let file = PendingAttachment(kind: .file(name: "notes.txt", data: Data("Bread".utf8)), preview: nil)
        for (words, shown) in [("", "Attached: notes.txt"), ("Read this", "Read this\n\nAttached: notes.txt")] {
            conversation.send(words, attachments: [file])
            #expect(conversation.entries.last { $0.message.role == .person }?.message.text == shown)
            await until { !conversation.isResponding }
        }
    }

    /// The server took it and then broke, and the next message was answered: what went wrong and its Try
    /// again are still under the one it was about. Its own reply landing takes them away.
    @Test func aFailedReplyOutlivesTheNextOne() async throws {
        let client = StandInClient()
        let now = Date.now
        func mine(_ id: String, _ words: String, _ after: Double) -> Message {
            Message(id: id, role: .person, via: .app, at: now.addingTimeInterval(after), text: words)
        }
        let failure = StreamEvent.error(message: "Out of credit.", retryable: true)
        await client.set(send: .answers([failure]))
        let conversation = Conversation(threadID: "t_1", client: client)
        conversation.send("One", clientID: "one")
        await until { !conversation.isResponding }
        let page = [mine("m_one", "One", 0), mine("m_two", "Two", 1), said("m_3", "To two", at: now.addingTimeInterval(2))]
        await client.set(page: page, in: "t_1")
        await client.set(send: .answers([.done(id: "m_3", durationMs: 10)]))
        conversation.send("Two", clientID: "two")
        await until { !conversation.isResponding }

        for _ in 0..<2 {
            await conversation.reload()
            #expect(conversation.entries.map(\.message.id) == ["m_one", "pending-one", "m_two", "m_3"])
            #expect(conversation.entries.dropFirst().first?.turn?.phase == .failed(message: "Out of credit.", retryable: true))
        }

        conversation.retry(replyID: "pending-one")
        await until { !conversation.isResponding }
        #expect(await client.sent.map(\.clientId) == ["one", "two", "one"])

        // The same one answered late, after a drop the app gave up on.
        await client.set(send: .answers([failure]))
        conversation.send("Four", clientID: "four")
        await until { !conversation.isResponding }
        await client.set(page: page + [mine("m_four", "Four", 3), said("m_5", "To four", at: now.addingTimeInterval(4))], in: "t_1")
        await conversation.reload()
        #expect(!conversation.entries.contains { $0.id == "pending-four" })
    }

    /// The app closed while a Try again was on its way: the message is still there. Taken by the server,
    /// put in the outbox or stopped, it isn't kept beside that.
    @Test func aTryAgainCutShortKeepsTheMessage() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let offline = OfflineStore(folder: folder)
        let client = StandInClient()
        func kept() -> [String] { offline.failed("t_1").map(\.request.clientId) }
        func turnedDown(_ id: String) async -> Conversation {
            await client.set(send: .fails(BrainError.server(status: 500, message: "It broke")))
            let conversation = Conversation(threadID: "t_1", client: client, offline: offline)
            conversation.send(id, clientID: id)
            await until { !conversation.isResponding }
            #expect(kept() == [id])
            return conversation
        }
        let first = await turnedDown("one")
        await client.set(send: .hangs)
        first.retry(replyID: "pending-one")
        await until { await client.sent.count == 2 }
        #expect(kept() == ["one"])
        #expect(Conversation(threadID: "t_1", client: client, offline: offline).entries.map(\.id) == ["local-one", "pending-one"])
        first.stop()
        #expect(kept().isEmpty)

        // The server has it once it says so, long before the reply is done.
        let second = await turnedDown("two")
        await client.set(send: .accepts)
        second.retry(replyID: "pending-two")
        await until { second.activeTurn?.phase == .working }
        #expect(kept().isEmpty)
        second.leave()

        let third = await turnedDown("three")
        third.onUnsent = { _, _ in }
        await client.set(send: .fails(URLError(.cannotConnectToHost)))
        third.retry(replyID: "pending-three")
        await until { !third.isResponding }
        #expect(kept().isEmpty)
    }

    /// Sent into an empty thread with the Mac out of reach, known before the tap or found out by it:
    /// the thread shows it waiting. It showed the empty screen, with the message nowhere.
    @Test(arguments: [true, false])
    func aWaitingMessageIsntAnEmptyThread(_ known: Bool) async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        let model = AppModel(client: client, offlineFolder: folder)
        await model.currentConversation.loadIfNeeded()
        #expect(model.showsEmptyThread)
        await client.set(send: .fails(URLError(.cannotConnectToHost)))
        await client.set(away: true)
        if known { model.heard(URLError(.cannotConnectToHost)) }
        model.send("Water the beans")
        await until { model.queuedAsks[AppModel.messagesThreadID] != nil && !model.currentConversation.isResponding }
        let waiting = try #require(model.queuedAsks[AppModel.messagesThreadID]?.first)
        #expect(!model.showsEmptyThread)
        model.cancelQueued(waiting.id, in: AppModel.messagesThreadID)
        #expect(model.showsEmptyThread)
    }

    /// The Mac's port went to another program, whose certificate isn't the server's: the message waits, as
    /// it does with the Mac asleep, and the words send you to the Mac. It failed, under iOS's warning
    /// about confidential information.
    @Test(arguments: [URLError.Code.serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate])
    func aStrangerAtTheMacsAddressGetsNothing(_ code: URLError.Code) async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        let model = AppModel(client: client, offlineFolder: folder)
        await client.set(send: .fails(URLError(code)))
        await client.set(away: true, as: code)
        model.send("Water the beans")
        await until { model.queuedAsks[AppModel.messagesThreadID] != nil }
        #expect(model.queuedAsks[AppModel.messagesThreadID]?.map(\.text) == ["Water the beans"])
        #expect(model.standing == "On your Mac, run ./halfwild.")
    }

    /// The words send you to the command this Mac said to type, after a relaunch too. `./halfwild` alone works only
    /// from inside its folder.
    @Test func aStrangersWordsNameTheMacsOwnCommand() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        let model = AppModel(client: client, offlineFolder: folder)
        await client.set(mac: MacInfo(name: "Studio", command: "~/halfwild/halfwild"))
        await model.probe()
        await client.set(away: true, as: .serverCertificateUntrusted)
        await model.probe()
        #expect(model.standing == "On your Mac, run ~/halfwild/halfwild.")
        let conversation = model.conversation(for: "t_new")
        await conversation.loadIfNeeded()
        #expect(conversation.loadError == "Something's wrong at your Mac's address. On your Mac, run ~/halfwild/halfwild.")
        // A long one doesn't fit the message field, so only the thread says it.
        #expect(Reach.elsewhere.words(command: "~/Developer/agents/halfwild/halfwild") == "Something's wrong on your Mac.")

        let defaults = try #require(UserDefaults(suiteName: "mac-command-\(UUID())"))
        MacInfo(name: "Studio", command: "~/halfwild/halfwild").keepCommand(for: "studio.local", in: defaults)
        #expect(MacInfo.keptCommand(for: "studio.local", in: defaults) == "~/halfwild/halfwild")
        #expect(MacInfo.keptCommand(for: "air.local", in: defaults) == nil)
    }

    /// A new thread with the Mac asleep says so, short enough for the message field.
    @Test func aThreadThatCantStartSaysWhy() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        let model = AppModel(client: client, offlineFolder: folder)
        await client.set(away: true)
        await model.newThread()
        #expect(model.notice == "No new thread: can't reach your Mac.")
    }

    /// A new thread shows its empty screen at once: blank until its first page came in, it flashed.
    @Test func aNewThreadIsEmptyAtOnce() async {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel(client: FixtureBrainClient(), offlineFolder: folder)
        await model.newThread()
        #expect(!model.isOnMessages && model.showsEmptyThread)
    }

    /// A card answered with the Mac out of reach, then cancelled, can be answered again, known before the tap
    /// or found out by it, and after a relaunch. Its options stayed dead for good, and a checklist said Sent.
    @Test(arguments: [true, false], [true, false])
    func aCancelledAnswerFreesItsCard(_ known: Bool, _ relaunched: Bool) async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient(), home = AppModel.messagesThreadID
        func opened() -> AppModel { AppModel(client: client, offlineFolder: folder) }
        var model = opened()
        await model.currentConversation.loadIfNeeded()
        await client.set(send: .fails(URLError(.cannotConnectToHost)))
        await client.set(away: true)
        // As the cards do it: one kept, and one taken back.
        for (key, words) in [("m_1#0", "Two"), ("m_2#0", "Three things, checked:\n- One")] {
            if known || key == "m_2#0" { model.heard(URLError(.cannotConnectToHost)) }
            model.cardMemory.picked[key] = words
            model.cardMemory.sent.insert(key)
            model.send(words, card: key)
            await until { !model.currentConversation.isResponding }
        }
        await until { model.queuedAsks[home]?.count == 2 }
        if relaunched {
            model.currentConversation.leave()
            model = opened()
            model.heard(URLError(.cannotConnectToHost))
        }
        let waiting = try #require(model.queuedAsks[home])
        #expect(waiting.map(\.text) == ["Two", "Three things, checked:\n- One"])
        model.cancelQueued(try #require(waiting.first).id, in: home)
        #expect(model.cardMemory.picked["m_1#0"] == nil && !model.cardMemory.sent.contains("m_1#0"))
        #expect(model.cardMemory.picked["m_2#0"] != nil && model.cardMemory.sent.contains("m_2#0"))
        // And it's still free the next time the app opens.
        #expect(opened().cardMemory.picked["m_1#0"] == nil)
    }

    /// The server took it and couldn't answer, or the connection went mid-reply: what went wrong and its
    /// Try again are still under it after the app closed, with its photo and what the reply had said.
    /// Only the message came back, alone.
    @Test(arguments: [true, false])
    func aFailedAnswerOutlivesTheApp(_ dropped: Bool) async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let offline = OfflineStore(folder: folder)
        let client = StandInClient()
        func opened() -> Conversation { Conversation(threadID: "t_1", client: client, offline: offline) }
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        let photo = PendingAttachment(kind: .photo(jpeg: try #require(picture.jpegData(compressionQuality: 0.8))), preview: picture)
        let mine = Message(id: "m_one", role: .person, via: .app, at: .now, text: "One", images: ["/app/v1/uploads/one.jpg"])
        await client.set(page: [mine], in: "t_1")
        let said = StreamEvent.delta(markdown: "First, the", replace: true)
        await client.set(send: dropped ? .drops([said]) : .answers([said, .error(message: "Out of credit.", retryable: true)]))
        let first = opened()
        first.send("One", attachments: [photo], clientID: "one")
        await until { !first.isResponding }
        first.leave()

        // Before the server answers, and after.
        let second = opened()
        for _ in 0..<2 {
            #expect(second.entries.map(\.message.id) == ["m_one", "pending-one"])
            #expect(second.entries.last?.message.markdown == "First, the")
            // Nothing is checking for it by itself any more, so it doesn't say so.
            let why = dropped ? "The connection dropped and no reply has arrived yet. Pull to refresh, or try again." : "Out of credit."
            #expect(second.entries.last?.turn?.phase == .failed(message: why, retryable: true))
            await second.reload()
        }
        #expect(offline.failedCount() == 0)

        await client.set(send: .answers([.done(id: "m_two", durationMs: 10)]))
        second.retry(replyID: "pending-one")
        await until { !second.isResponding }
        #expect(await client.sent.map(\.clientId) == ["one", "one"])
        #expect(await client.sent.last?.images?.count == 1)
        #expect(opened().entries.map(\.message.id) == ["m_one", "m_two"])
    }

    /// A reason the server gave is shown while it can still be so. Once something sent later is answered, or
    /// the next day, the row says only that this one wasn't, after a relaunch too, and Try again still goes.
    @Test func anOldReasonIsntShownAsTrueStill() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient(), why = "Claude is signed out on your Mac. Run claude auth login there."
        func opened() -> Conversation { Conversation(threadID: "t_1", client: client, offline: OfflineStore(folder: folder)) }
        func words(_ conversation: Conversation, now: Date = .now) -> String? {
            conversation.entries.first { $0.id == "pending-one" }.flatMap { Conversation.failureWords($0, in: conversation.entries, now: now) }
        }
        await client.set(send: .answers([.error(message: why, retryable: true)]))
        let first = opened()
        first.send("One", clientID: "one")
        await until { !first.isResponding }
        #expect(words(first) == why && words(opened()) == why)
        #expect(words(opened(), now: .now.addingTimeInterval(86400)) == "This one wasn't answered.")

        // Signed in on the Mac, and the next one is answered. The phone keeps times to the second.
        try await Task.sleep(for: .seconds(1.1))
        await client.set(send: .answers([.done(id: "m_reply", durationMs: 10)]))
        first.send("Two", clientID: "two")
        await until { !first.isResponding }
        #expect(words(first) == "This one wasn't answered.")
        let second = opened()
        #expect(words(second) == "This one wasn't answered.")

        // Tried again and failed for a reason of now: that one shows, and so it does after a relaunch.
        try await Task.sleep(for: .seconds(1.1))
        await client.set(send: .answers([.delta(markdown: "The", replace: true), .error(message: why, retryable: true)]))
        second.retry(replyID: "pending-one")
        await until { !second.isResponding }
        #expect(words(second) == why && words(opened()) == why)
        #expect(words(second, now: .now.addingTimeInterval(86400)) == "This one wasn't finished.")
        await client.set(send: .answers([.done(id: "m_last", durationMs: 10)]))
        second.retry(replyID: "pending-one")
        await until { !second.isResponding }
        #expect(await client.sent.map(\.clientId) == ["one", "two", "one", "one"])
        #expect(words(second) == nil && second.entries.contains { $0.message.id == "m_last" })
    }

    /// One the same message would meet again says why for as long as it's there: it has no Try again.
    @Test func aReasonThatIsThatRepliesOwnStays() async {
        let client = StandInClient(), why = "This thread has grown too long for one reply. Start a new thread."
        await client.set(send: .answers([.error(message: why, retryable: false)]))
        let conversation = Conversation(threadID: "t_1", client: client)
        conversation.send("One", clientID: "one")
        await until { !conversation.isResponding }
        #expect(conversation.entries.last.flatMap { Conversation.failureWords($0, in: conversation.entries, now: .now.addingTimeInterval(86400)) } == why)
    }

    /// Its reply came after all, while the app was closed: the reply alone.
    @Test func aFailedAnswerGoesOnceItsAnswered() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let offline = OfflineStore(folder: folder)
        let client = StandInClient()
        await client.set(send: .drops([]))
        func opened() -> Conversation { Conversation(threadID: "t_1", client: client, offline: offline) }
        let first = opened()
        first.send("One", clientID: "one")
        await until { !first.isResponding }
        first.leave()
        #expect(opened().entries.map(\.message.id) == ["m_one", "pending-one"])
        let mine = Message(id: "m_one", role: .person, via: .app, at: .now, text: "One")
        await client.set(page: [mine, said("m_two", "Two")], in: "t_1")
        let second = opened()
        await second.reload()
        #expect(second.entries.map(\.message.id) == ["m_one", "m_two"])
        #expect(opened().entries.map(\.message.id) == ["m_one", "m_two"])
        #expect(offline.stopped("t_1").isEmpty)
    }

    /// Try again on one of those, and the app closed before it was answered: still there. With the Mac
    /// out of reach it waits in the outbox, and nowhere else.
    @Test func aFailedAnswerTriedAgainIsInOnePlace() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let offline = OfflineStore(folder: folder)
        let client = StandInClient()
        await client.set(send: .answers([.error(message: "Out of credit.", retryable: true)]))
        let model = AppModel(client: client, offlineFolder: folder)
        let first = model.currentConversation, home = AppModel.messagesThreadID
        model.send("One")
        await until { !first.isResponding }
        let clientID = try #require(await client.sent.first?.clientId)
        func opened() -> [String] { Conversation(threadID: home, client: client, offline: offline).entries.map(\.message.id) }
        #expect(opened() == ["m_\(clientID)", "pending-\(clientID)"])

        await client.set(send: .accepts)
        first.retry(replyID: "pending-\(clientID)")
        await until { first.activeTurn?.phase == .working }
        #expect(opened() == ["m_\(clientID)", "pending-\(clientID)"])
        // The server is on it again, so it no longer says why the first try failed, and the answer
        // comes in as they watch.
        let watching = Conversation(threadID: home, client: client, offline: offline)
        guard case .failed(let why, retryable: true) = watching.entries.last?.turn?.phase else { throw CancellationError() }
        #expect(why.hasPrefix("The connection dropped"))
        let mine = Message(id: "m_\(clientID)", role: .person, via: .app, at: .now.addingTimeInterval(-3600), text: "One")
        await client.set(page: [mine], in: home)
        await watching.loadIfNeeded()
        let following = Task { await watching.follow(always: false, every: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(60))
        await client.set(page: [mine, said("m_late", "Here it is")], in: home)
        await until { watching.entries.count == 2 && watching.entries.last?.message.id == "m_late" }
        #expect(watching.entries.map(\.message.id) == ["m_\(clientID)", "m_late"])
        following.cancel()
        await client.set(page: [], in: home)
        first.stop()
        #expect(first.entries.last?.turn?.phase == .stopped)

        await client.set(send: .answers([.error(message: "Out of credit.", retryable: true)]))
        model.send("Two")
        await until { await client.sent.count == 3 && !first.isResponding }
        let second = try #require(await client.sent.last?.clientId)
        await client.set(send: .fails(URLError(.cannotConnectToHost)))
        await client.set(away: true)
        first.retry(replyID: "pending-\(second)")
        await until { model.queuedAsks[home] != nil }
        #expect(model.queuedAsks[home]?.map(\.clientId) == [second])
        #expect(!opened().contains { $0.hasSuffix(second) })

        // The next launch, with the server back: its page has the message already, and it goes once.
        let theirs = Message(id: "m_\(second)", role: .person, via: .app, at: .now, text: "Two")
        await client.set(away: false)
        await client.set(page: [theirs], in: home)
        await client.set(send: .answers([.done(id: "m_reply", durationMs: 10)]))
        let next = AppModel(client: client, offlineFolder: folder)
        await next.currentConversation.reload()
        await until { await client.sent.count == 5 && !next.currentConversation.isResponding }
        #expect(next.currentConversation.entries.map(\.message.id).filter { $0 == "m_\(second)" }.count == 1)
        #expect(Set(next.currentConversation.entries.map(\.id)).count == next.currentConversation.entries.count)
        #expect(next.queuedAsks[home] == nil)
    }

    /// The server took it and answered, and the phone never heard: sent again from the outbox beside the
    /// server's own copy, the message and its answer are each there once. Both showed twice.
    @Test func whatTheServerHadAlreadyShowsOnce() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient(), home = AppModel.messagesThreadID
        await client.set(send: .fails(URLError(.networkConnectionLost)))
        await client.set(away: true)
        let first = AppModel(client: client, offlineFolder: folder)
        first.send("One")
        await until { first.queuedAsks[home] != nil }
        let clientID = try #require(await client.sent.first?.clientId)

        let page = [Message(id: "m_\(clientID)", role: .person, via: .app, at: .now, text: "One"), said("m_reply", "Two")]
        await client.set(page: page, in: home)
        await client.set(away: false)
        await client.set(send: .answers([.delta(markdown: "Two", replace: true), .done(id: "m_reply", durationMs: 10)]))
        let second = AppModel(client: client, offlineFolder: folder)
        let conversation = second.currentConversation
        await conversation.reload()
        await until { await client.sent.count == 2 && !conversation.isResponding }
        #expect(conversation.entries.map(\.message.id) == page.map(\.id))
        #expect(Conversation(threadID: home, client: client, offline: OfflineStore(folder: folder)).entries.map(\.message.id) == page.map(\.id))
    }

    /// Turned down and kept for a Try again, it goes with the pairing too, so it counts among what
    /// hasn't got there.
    @Test func whatWasTurnedDownCountsBeforeUnpairing() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        await client.set(send: .fails(BrainError.server(status: 500, message: "It broke")))
        let model = AppModel(client: client, offlineFolder: folder)
        #expect(model.unsentBeforeUnpair == nil)
        model.send("Water the beans")
        await until { !model.currentConversation.isResponding }
        #expect(model.unsentBeforeUnpair == "1 message hasn't reached \(Brand.name)")
    }

    /// Try again tapped while another reply is on its way waits its turn, once.
    @Test func tryAgainWaitsBehindAReply() async throws {
        let client = StandInClient()
        await client.set(send: .fails(BrainError.server(status: 500, message: "It broke")))
        let conversation = Conversation(threadID: "t_1", client: client)
        conversation.send("First", clientID: "one")
        await until { !conversation.isResponding }
        await client.set(send: .hangs)
        conversation.send("Second", clientID: "two")
        await until { await client.sent.count == 2 }
        conversation.retry(replyID: "pending-one")
        conversation.retry(replyID: "pending-one")
        #expect(await client.sent.count == 2)

        await client.set(send: .answers([.done(id: "m_reply", durationMs: 10)]))
        conversation.stop()
        await until { await client.sent.count == 3 && !conversation.isResponding }
        #expect(await client.sent.map(\.clientId) == ["one", "two", "one"])
    }

    /// Tried again with the Mac away, then Cancel on its Queued bubble: it's back under the message as it
    /// was, photo, reason and Try again, in that run and the next. They were gone for good.
    @Test(arguments: [true, false])
    func aTryAgainTakenBackIsStillFailed(_ relaunched: Bool) async throws {
        let folder = scratchFolder(), home = AppModel.messagesThreadID
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { $0.fill(CGRect(x: 0, y: 0, width: 40, height: 40)) }
        let photo = PendingAttachment(kind: .photo(jpeg: try #require(picture.jpegData(compressionQuality: 0.8))), preview: picture)
        await client.set(send: .answers([.delta(markdown: "A wr", replace: true), .error(message: "Out of credit.", retryable: true)]))
        var model = AppModel(client: client, offlineFolder: folder)
        model.send("What bird is this?", attachments: [photo])
        await until { !model.currentConversation.isResponding }
        let clientID = try #require(await client.sent.first?.clientId)
        let mine = Message(id: "m_\(clientID)", role: .person, via: .app, at: .now, text: "What bird is this?", images: ["/app/v1/uploads/bird.jpg"])
        let rows = [mine.id, "pending-\(clientID)"]

        await client.set(send: .fails(URLError(.cannotConnectToHost)))
        await client.set(away: true)
        model.currentConversation.retry(replyID: "pending-\(clientID)")
        await until { model.queuedAsks[home] != nil }
        if relaunched {
            model.currentConversation.leave()
            model = AppModel(client: client, offlineFolder: folder)
            model.heard(URLError(.cannotConnectToHost))
        }
        // Waiting, it shows as Queued and nowhere else.
        #expect(model.currentConversation.entries.isEmpty)
        model.cancelQueued(try #require(model.queuedAsks[home]?.first).id, in: home)

        func isBack(_ conversation: Conversation) {
            #expect(conversation.entries.map(\.message.id) == rows)
            #expect(conversation.entries.last?.message.markdown == "A wr")
            #expect(conversation.entries.last?.turn?.phase == .failed(message: "Out of credit.", retryable: true))
            #expect(conversation.entries.first?.request?.images?.count == 1)
        }
        let conversation = model.currentConversation
        isBack(conversation)
        #expect(conversation.entries.first?.message.images?.first.flatMap(LocalImageStore.get) != nil)
        isBack(Conversation(threadID: home, client: client, offline: OfflineStore(folder: folder)))

        // The Mac back, with its own copy of the message; and Try again still goes.
        await client.set(away: false)
        await client.set(page: [mine], in: home)
        await conversation.reload()
        isBack(conversation)
        await client.set(send: .answers([.done(id: "m_reply", durationMs: 10)]))
        conversation.retry(replyID: "pending-\(clientID)")
        await until { !conversation.isResponding }
        #expect(await client.sent.last?.images?.count == 1)
        #expect(Conversation(threadID: home, client: client, offline: OfflineStore(folder: folder)).entries.map(\.message.id) == [mine.id, "m_reply"])
    }

    /// Waiting in the outbox to be tried again, then sent from there: the phone keeps nothing of it once
    /// it's answered, or stopped before the server had it.
    @Test(arguments: [true, false])
    func aTryAgainSentFromTheOutboxLeavesNothing(_ stopped: Bool) async throws {
        let folder = scratchFolder(), home = AppModel.messagesThreadID
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient(), offline = OfflineStore(folder: folder)
        await client.set(send: .answers([.error(message: "Out of credit.", retryable: true)]))
        let model = AppModel(client: client, offlineFolder: folder), conversation = model.currentConversation
        model.send("One")
        await until { !conversation.isResponding }
        let reply = try #require(conversation.entries.last?.id)
        await client.set(send: .fails(URLError(.cannotConnectToHost)))
        await client.set(away: true)
        conversation.retry(replyID: reply)
        await until { model.queuedAsks[home] != nil }
        #expect(offline.stopped(home).map(\.reply.id) == [reply])
        await client.set(send: stopped ? .hangs : .answers([.done(id: "m_reply", durationMs: 10)]))
        await client.set(away: false)
        model.heard(nil)
        await until { await client.sent.count == 3 }
        if stopped { conversation.stop() }
        await until { !conversation.isResponding }
        #expect(offline.stopped(home).isEmpty)
    }

    /// A reply that failed and was never tried again doesn't cost you the older pages each time the next
    /// one ends. One cut off is still looked for, and comes in with them there.
    @Test(arguments: [true, false])
    func anOldFailureKeepsTheOlderPages(_ dropped: Bool) async throws {
        let client = StandInClient(), start = Date.now.addingTimeInterval(-60)
        let old = said("m_old", "Older", at: start), new = said("m_new", "Newer", at: start.addingTimeInterval(1))
        await client.set(page: [new], in: "t_1")
        await client.set(older: [old], in: "t_1")
        let conversation = Conversation(threadID: "t_1", client: client)
        await conversation.reload()
        await conversation.loadOlder()
        await client.set(send: dropped ? .drops([]) : .answers([.error(message: "The limit for today.", retryable: false)]))
        conversation.send("One", clientID: "one")
        await until { !conversation.isResponding }
        let one = try #require(conversation.entries.first { $0.id == "local-one" }?.message)
        let late = said("m_late", "To one", at: one.at.addingTimeInterval(0.001))
        await client.set(page: [new, one] + (dropped ? [late] : []), in: "t_1")
        await client.set(send: .answers([.done(id: "m_reply", durationMs: 10)]))
        await client.forgetLog()
        conversation.send("Two", clientID: "two")
        await until { !conversation.isResponding }
        if dropped { await until { conversation.entries.contains { $0.id == "m_late" } } } else { try await Task.sleep(for: .milliseconds(100)) }
        #expect(conversation.entries.map(\.message.id) == ["m_old", "m_new", "m_one", dropped ? "m_late" : "pending-one", "m_two", "m_reply"])
        #expect(await client.log.contains("page t_1") == dropped)
    }

    /// The server keeps nothing of a reply you stopped, so its words stay with the phone: through a
    /// refresh, and the app closing. The whole reply, when the server had it after all, takes their place.
    @Test func whatAStoppedReplySaidStays() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let offline = OfflineStore(folder: folder)
        let client = StandInClient()
        let mine = Message(id: "m_one", role: .person, via: .app, at: .now, text: "Plan Saturday")
        await client.set(send: .begins([.status(text: "Reading", tool: nil), .delta(markdown: "First, the beans", replace: false)]))
        func opened() -> Conversation { Conversation(threadID: "t_1", client: client, offline: offline) }
        func rows(_ conversation: Conversation) -> [String] { conversation.entries.map { $0.message.text ?? $0.message.markdown ?? "" } }

        let first = opened()
        first.send("Plan Saturday", clientID: "one")
        await until { first.activeTurn?.phase == .writing }
        first.stop()
        await client.set(page: [mine], in: "t_1")
        await first.reload()
        #expect(rows(first) == ["Plan Saturday", "First, the beans"])

        // The next launch, before the server answers and after.
        let second = opened()
        #expect(rows(second) == ["Plan Saturday", "First, the beans"])
        #expect(second.entries.last?.turn?.phase == .stopped)
        #expect(second.entries.last?.turn?.steps.map(\.text) == ["Reading"])
        #expect(!second.isResponding)
        await second.reload()
        #expect(rows(second) == ["Plan Saturday", "First, the beans"])
        let later = [Message(id: "m_two", role: .person, via: .app, at: .now, text: "And Sunday?"),
                     Message(id: "m_three", role: .agent, via: .app, at: .now, markdown: "Rest.")]
        await client.set(page: [mine] + later, in: "t_1")
        await second.refreshLatest()
        #expect(rows(opened()) == ["Plan Saturday", "First, the beans", "And Sunday?", "Rest."])

        let whole = Message(id: "m_whole", role: .agent, via: .app, at: mine.at, markdown: "First, the beans, then lunch.")
        await client.set(page: [mine, whole] + later, in: "t_1")
        await second.refreshLatest()
        #expect(rows(second) == ["Plan Saturday", "First, the beans, then lunch.", "And Sunday?", "Rest."])
        #expect(rows(opened()) == rows(second))
    }

    /// They stay however much is said after: past the page the phone keeps, they're back under your message
    /// as its page comes in, in that run and the next. They were written over by the page without them.
    @Test func whatAStoppedReplySaidOutlastsItsPage() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let offline = OfflineStore(folder: folder)
        let client = StandInClient()
        let start = Date(timeIntervalSinceNow: -3600)
        let mine = Message(id: "m_one", role: .person, via: .app, at: start, text: "Plan Saturday")
        await client.set(send: .begins([.delta(markdown: "First, the beans", replace: false)]))
        func rows(_ conversation: Conversation) -> [String] { conversation.entries.prefix(3).map { $0.message.text ?? $0.message.markdown ?? "" } }

        let first = Conversation(threadID: "t_1", client: client, offline: offline)
        first.send("Plan Saturday", clientID: "one")
        await until { first.activeTurn?.phase == .writing }
        first.stop()
        await client.set(page: [mine], in: "t_1")
        await first.reload()

        // Fifty more: yours and the agent's, by turns.
        let later = (0..<50).map { (n: Int) -> Message in
            let at = start.addingTimeInterval(TimeInterval(n + 1))
            guard n % 2 == 0 else { return Message(id: "m_later_\(n)", role: .agent, via: .app, at: at, markdown: "\(n)") }
            return Message(id: "m_later_\(n)", role: .person, via: .app, at: at, text: "\(n)")
        }
        await client.set(page: later, in: "t_1")
        await client.set(older: [mine], in: "t_1")
        for conversation in [first, Conversation(threadID: "t_1", client: client, offline: offline),
                             Conversation(threadID: "t_1", client: client, offline: offline)] {
            await conversation.reload()
            #expect(rows(conversation) == ["0", "1", "2"])
            await conversation.loadOlder()
            #expect(rows(conversation) == ["Plan Saturday", "First, the beans", "0"])
            #expect(conversation.entries.dropFirst().first?.turn?.phase == .stopped)
        }

        // The whole reply was there after all: it's shown alone, and the kept words go.
        let whole = Message(id: "m_whole", role: .agent, via: .app, at: start, markdown: "First, the beans, then lunch.")
        await client.set(older: [mine, whole], in: "t_1")
        let last = Conversation(threadID: "t_1", client: client, offline: offline)
        await last.reload()
        await last.loadOlder()
        #expect(rows(last) == ["Plan Saturday", "First, the beans, then lunch.", "0"])
        #expect(offline.stopped("t_1").isEmpty)
    }

    /// What the agent says next by itself, on a server that does that, isn't the reply you stopped: a
    /// follow-up's answer, or a message of its own. The words kept went for good as either came in.
    @Test(arguments: [true, false])
    func whatAStoppedReplySaidOutlastsWhatTheAgentSaysByItself(_ followUp: Bool) async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let offline = OfflineStore(folder: folder)
        let client = StandInClient()
        let mine = Message(id: "m_one", role: .person, via: .app, at: .now, text: "Plan Saturday")
        var own = Message(id: "m_own", role: .agent, via: followUp ? .app : .system, at: .now.addingTimeInterval(60), markdown: "It's Saturday.")
        if followUp { own.followUpOf = "m_zero" }
        await client.set(send: .begins([.delta(markdown: "First, the beans", replace: false)]))
        func opened() -> Conversation { Conversation(threadID: "t_1", client: client, offline: offline) }
        func rows(_ conversation: Conversation) -> [String] { conversation.entries.map { $0.message.text ?? $0.message.markdown ?? "" } }

        let first = opened()
        first.send("Plan Saturday", clientID: "one")
        await until { first.activeTurn?.phase == .writing }
        first.stop()
        await client.set(page: [mine], in: "t_1")
        await first.reload()
        await client.set(page: [mine, own], in: "t_1")
        await first.refreshLatest()
        let all = ["Plan Saturday", "First, the beans", "It's Saturday."]
        #expect(rows(first) == all)
        await first.reload()
        #expect(rows(first) == all)
        let second = opened()
        #expect(rows(second) == all)
        await second.reload()
        #expect(rows(second) == all)

        // The reply itself still takes their place.
        let whole = Message(id: "m_whole", role: .agent, via: .app, at: mine.at, markdown: "First, the beans, then lunch.")
        await client.set(page: [mine, whole, own], in: "t_1")
        await second.refreshLatest()
        #expect(rows(second) == ["Plan Saturday", "First, the beans, then lunch.", "It's Saturday."])
        #expect(rows(opened()) == rows(second))
    }

    /// Back in the app after a reply ran out of background time, what waited goes in the order it was
    /// made: the words, then the memo recorded after them. A memo made before them goes first.
    @Test(arguments: [true, false])
    func whatWaitedGoesInOrder(_ wordsFirst: Bool) async throws {
        let client = StandInClient()
        await client.set(send: .accepts)
        let model = AppModel(client: client)
        let conversation = model.currentConversation
        model.send("First")
        await until { conversation.activeTurn?.phase == .working }
        let memo = MemoRecording(clientID: "memo", file: URL(filePath: "/dev/null"), transcript: "Beans", seconds: 2, voiced: 2)
        if wordsFirst { model.send("Words") }
        conversation.sendMemo(memo)
        if !wordsFirst { model.send("Words") }
        conversation.hangUp()
        await client.set(send: .answers([.done(id: "m_reply", durationMs: 10)]))
        await model.cameBack()
        await until { await client.sent.count == 3 && !conversation.isResponding }
        #expect(await client.sent.map { $0.memo == nil ? $0.text : "memo" } == (wordsFirst ? ["First", "Words", "memo"] : ["First", "memo", "Words"]))
    }

    /// A message that ran out of time before the server took it was ahead of a memo made meanwhile,
    /// and still is once it's back in the outbox.
    @Test func whatNeverGotThereGoesBeforeALaterMemo() async throws {
        let client = StandInClient()
        await client.set(send: .hangs)
        let model = AppModel(client: client)
        let conversation = model.currentConversation
        model.send("First")
        await until { await client.sent.count == 1 }
        conversation.sendMemo(MemoRecording(clientID: "memo", file: URL(filePath: "/dev/null"), transcript: "Beans", seconds: 2, voiced: 2))
        conversation.hangUp()
        await client.set(send: .answers([.done(id: "m_reply", durationMs: 10)]))
        await model.cameBack()
        await until { await client.sent.count == 3 && !conversation.isResponding }
        #expect(await client.sent.map { $0.memo == nil ? $0.text : "memo" } == ["First", "First", "memo"])
    }

    /// A message sent during a reply counts at the tap, when the thread goes to it, not as it goes.
    @Test func aQueuedMessageCountsWhenItsSent() async {
        let client = StandInClient()
        await client.set(send: .hangs)
        let model = AppModel(client: client)
        model.send("First")
        await until { await client.sent.count == 1 }
        model.send("Second")
        let conversation = model.currentConversation
        #expect(conversation.sendCount == 2)
        await client.set(send: .answers([.done(id: "m_reply", durationMs: 10)]))
        conversation.stop()
        await until { await client.sent.count == 2 }
        #expect(conversation.sendCount == 2)
    }
}

/// Loading a thread, and the thread list.
@MainActor
@Suite(.serialized)
struct LoadingTests {
    /// Leaving a thread as it loads lets the request go: nothing failed.
    @Test(arguments: [CancellationError() as any Error & Sendable, URLError(.cancelled)])
    func aLoadLetGoIsNoFailure(_ error: any Error & Sendable) async {
        let client = StandInClient()
        await client.set(pageFailure: error)
        let conversation = Conversation(threadID: "t_1", client: client)
        var heard = 0
        conversation.onReach = { _ in heard += 1 }
        await conversation.loadIfNeeded()
        #expect(conversation.loadError == nil && !conversation.loaded && heard == 0)
        await client.set(pageFailure: BrainError.badResponse)
        await conversation.loadIfNeeded()
        #expect(conversation.loadError != nil)
    }

    /// A search result opens a thread for the screen and for the jump at once. One of them let go
    /// left the thread empty, with nothing said and nothing to tap.
    @Test func aThreadLoadsWhoeverLetsGo() async throws {
        let client = StandInClient()
        await client.set(page: [said("m_1", "Beans are in.")], in: "t_1")
        for first in [true, false] {
            let conversation = Conversation(threadID: "t_1", client: client)
            for _ in 0..<2 { await client.nextPage(takes: .milliseconds(100)) }
            let screen = Task { await conversation.loadIfNeeded() }
            let jump = Task { await conversation.loadUntil(messageID: "m_1") }
            try await Task.sleep(for: .milliseconds(30))
            (first ? screen : jump).cancel()
            await screen.value
            await jump.value
            await until { conversation.loaded }
            #expect(conversation.entries.map(\.id) == ["m_1"])
        }
    }

    /// A search result in another thread is that thread's to go to, not the one they're leaving.
    @Test func aSearchResultBelongsToItsThread() {
        let model = AppModel(client: StandInClient())
        model.open(threadID: "t_1")
        model.open(threadID: "t_2", at: "m_1")
        #expect(model.messageTarget(in: "t_1") == nil)
        #expect(model.messageTarget(in: "t_2") == "m_1")
    }

    /// The app closed mid-reply and its thread opened again before the reply was stored: it comes in while
    /// they watch, and then the thread stops asking. It never showed. One that ends with an answer, or
    /// with a message from long ago, doesn't ask.
    @Test func aReplyStillOnItsWayComesIn() async throws {
        let client = StandInClient()
        func mine(_ ago: TimeInterval) -> Message {
            Message(id: "m_1", role: .person, via: .app, at: .now.addingTimeInterval(-ago), text: "Plan a trip")
        }
        await client.set(page: [mine(60)], in: "t_1")
        let conversation = Conversation(threadID: "t_1", client: client)
        // Asked for as the screen comes up, before the first page is in.
        let following = Task { await conversation.follow(always: false, every: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(60))
        await conversation.loadIfNeeded()
        try await Task.sleep(for: .milliseconds(60))
        await client.set(page: [mine(60), said("m_2", "Day one")], in: "t_1")
        await until { conversation.entries.count == 2 }
        #expect(conversation.entries.map(\.message.id) == ["m_1", "m_2"])
        // It ends by itself.
        await following.value

        for page in [[mine(60), said("m_2", "Day one")], [mine(3600)]] {
            await client.set(page: page, in: "t_1")
            let quiet = Conversation(threadID: "t_1", client: client)
            await quiet.loadIfNeeded()
            await client.forgetLog()
            await quiet.follow(always: false, every: .milliseconds(20))
            #expect(await client.log.isEmpty)
        }
    }

    /// What the agent says by itself while yours is still being answered isn't the answer: the thread goes on
    /// asking, and the answer comes in.
    @Test func whatTheAgentSaysByItselfIsntTheAnswer() async throws {
        let client = StandInClient()
        let mine = Message(id: "m_1", role: .person, via: .app, at: .now.addingTimeInterval(-60), text: "Plan a trip")
        var own = said("m_own", "How did the interview go?", at: .now.addingTimeInterval(-30))
        own.followUpOf = "m_zero"
        await client.set(page: [mine, own], in: "t_1")
        let conversation = Conversation(threadID: "t_1", client: client)
        await conversation.loadIfNeeded()
        let following = Task { await conversation.follow(always: false, every: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(60))
        await client.set(page: [mine, own, said("m_2", "Day one")], in: "t_1")
        await until { conversation.entries.count == 3 }
        #expect(conversation.entries.map(\.message.id) == ["m_1", "m_own", "m_2"])
        await following.value
    }

    /// The same, and they write again before it lands: once the second is answered, both answers are there.
    @Test func aReplyStillOnItsWaySurvivesTheNextMessage() async throws {
        let client = StandInClient()
        let mine = Message(id: "m_1", role: .person, via: .app, at: .now.addingTimeInterval(-60), text: "Plan a trip")
        await client.set(page: [mine], in: "t_1")
        let conversation = Conversation(threadID: "t_1", client: client)
        await conversation.loadIfNeeded()
        let next = Message(id: "m_two", role: .person, via: .app, at: .now, text: "And a train?")
        await client.set(page: [mine, said("m_2", "Day one"), next, said("m_3", "The 9:40")], in: "t_1")
        await client.set(send: .answers([.done(id: "m_3", durationMs: 10)]))
        conversation.send("And a train?", clientID: "two")
        await until { conversation.entries.count == 4 }
        #expect(conversation.entries.map(\.message.id) == ["m_1", "m_2", "m_two", "m_3"])
    }

    /// A push for the thread on screen brings its words in, and reads them. For another thread, or
    /// with the app away, nothing is asked.
    @Test func aPushBringsTheOpenThreadsWordsIn() async {
        let client = StandInClient()
        await client.set(page: [said("m_1", "Morning", at: .now.addingTimeInterval(-60))], in: "t_1")
        let model = AppModel(client: client)
        model.open(threadID: "t_1")
        await model.currentConversation.loadIfNeeded()
        await client.set(page: [said("m_1", "Morning", at: .now.addingTimeInterval(-60)), said("m_2", "The beans are up")], in: "t_1")
        await client.forgetLog()
        await model.pushLanded(in: "t_2", active: { true })
        await model.pushLanded(in: "t_1", active: { false })
        #expect(await client.log.isEmpty)
        await model.pushLanded(in: "t_1", active: { true })
        #expect(model.currentConversation.entries.map(\.id) == ["m_1", "m_2"])
        #expect(await client.log.contains("read t_1"))
    }

    /// They moved to another thread while the page was on its way: it isn't marked read for them.
    @Test func aPageThatLandsBehindThemStaysUnread() async throws {
        let client = StandInClient()
        let model = AppModel(client: client)
        model.open(threadID: "t_1")
        await model.currentConversation.loadIfNeeded()
        await client.set(page: [said("m_2", "The beans are up")], in: "t_1")
        await client.forgetLog()
        await client.nextPage(takes: .milliseconds(200))
        let landing = Task { await model.pushLanded(in: "t_1", active: { true }) }
        await until { await client.log.contains("page t_1") }
        model.open(threadID: "t_2")
        await landing.value
        #expect(model.conversation(for: "t_1").entries.map(\.id) == ["m_2"])
        #expect(await !client.log.contains("read t_1"))
    }

    /// A push landed during a reply, so the page is asked for once it's done. They've gone to another
    /// thread by then: it isn't marked read for them.
    @Test func aReplyThatEndsBehindThemStaysUnread() async {
        let client = StandInClient()
        await client.set(send: .accepts)
        let model = AppModel(client: client)
        for stays in [true, false] {
            model.open(threadID: "t_1")
            let conversation = model.currentConversation
            await conversation.loadIfNeeded()
            model.send("Are the beans up?")
            await until { conversation.activeTurn?.phase == .working }
            await model.pushLanded(in: "t_1", active: { true })
            if !stays { model.open(threadID: "t_2") }
            await client.forgetLog()
            conversation.stop()
            await until { await client.log.contains("page t_1") }
            try? await Task.sleep(for: .milliseconds(100))
            #expect(await client.log.contains("read t_1") == stays)
        }
    }

    private func thread(_ id: String) -> ThreadSummary {
        ThreadSummary(id: id, kind: .work, title: id, updatedAt: .now, preview: "", unread: 0)
    }

    /// A slow answer never lands over a newer one, and its timeout says nothing about the Mac.
    @Test func anOlderListIsDropped() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        let model = AppModel(client: client, offlineFolder: folder)
        for failure in [nil, URLError(.timedOut)] as [URLError?] {
            await client.set(list: [thread("old")])
            await client.nextList(takes: .milliseconds(200), failure: failure)
            await client.forgetLog()
            let slow = Task { await model.loadThreads() }
            await until { await client.log.contains("list") }
            await client.set(list: [thread("new")])
            await model.loadThreads()
            await slow.value
            #expect(model.threads.map(\.id) == ["new"])
            #expect(model.reach == .up && !model.threadsFailed)
        }
    }

    /// Paired with another Mac while the old one's answers were on their way: they're dropped.
    @Test func theOldMacsListsDontLandOnTheNewOne() async throws {
        let old = StandInClient(), new = StandInClient()
        await old.set(list: [thread("old")])
        await old.set(todos: [AgentReminder(id: "old", title: "Old")])
        await new.set(list: [thread("new")])
        await new.set(todos: [AgentReminder(id: "new", title: "New")])
        let model = AppModel(client: old)
        await old.nextList(takes: .milliseconds(200))
        await old.nextList(takes: .milliseconds(200))
        let lists = Task { await model.loadThreads() }
        await until { await old.log.contains("list") }
        let todos = Task { await model.refreshTodos() }
        await until { await old.log.contains("todos") }
        model.connect(new)
        await model.refreshTodos()
        await until { model.threads.map(\.id) == ["new"] }
        await lists.value
        await todos.value
        #expect(model.threads.map(\.id) == ["new"])
        #expect(model.agentReminders?.map(\.id) == ["new"])
    }

    /// Opening a thread and coming back to the app wait only for writes of the files they read: here
    /// the writer is stuck on another one until they're done, or for three seconds at most.
    @Test func openingAThreadWaitsOnlyForItsOwnPage() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = OfflineStore(folder: folder)
        store.save(page: MessagePage(messages: [said("m_1", "Morning")], before: nil), for: "t_1")
        #expect(store.page("t_1")?.messages.count == 1)
        let client = StandInClient()
        // Out of reach, so what's queued stays queued.
        await client.set(away: true)
        let model = AppModel(client: client, offlineFolder: folder)
        model.queue("Later", in: "t_2")
        let gate = DispatchSemaphore(value: 0)
        OfflineWrites.write(to: folder.appending(path: "busy.json"), in: folder) { () -> [String] in
            _ = gate.wait(timeout: .now() + 3)
            return []
        }
        let start = ContinuousClock.now
        #expect(store.page("t_1")?.messages.map(\.id) == ["m_1"])
        await model.cameBack()
        #expect(ContinuousClock.now - start < .seconds(3))
        gate.signal()
        store.save(page: MessagePage(messages: [said("m_1", "Morning"), said("m_2", "Hi")], before: nil), for: "t_1")
        #expect(store.page("t_1")?.messages.count == 2)
    }

    /// Back in the app, the thread on screen comes first, and it's read before the list counts it.
    @Test func comingBackStartsWithTheOpenThread() async {
        let client = StandInClient()
        await client.set(list: [ThreadSummary(id: "t_1", kind: .work, title: "Garden", updatedAt: .now, preview: "", unread: 2)])
        let model = AppModel(client: client)
        await model.currentConversation.loadIfNeeded()
        await client.forgetLog()
        await model.cameBack()
        #expect(await client.log.filter { $0 != "health" } == ["page messages", "read messages", "list"])
        #expect(model.iconCount == 2)
    }

    private func summary(_ id: String, unread: Int) -> ThreadSummary {
        ThreadSummary(id: id, kind: .work, title: id, updatedAt: .now, preview: "", unread: unread)
    }

    /// A reply lands while the threads are open over its thread: its row says it's unread, and closing them
    /// back onto it reads it. Nobody had seen it, and it counted as read.
    @Test func aReplyUnderTheOpenThreadsStaysUnread() async throws {
        let client = StandInClient()
        await client.set(list: [summary("t_1", unread: 0), summary("t_2", unread: 0)])
        let model = AppModel(client: client)
        model.open(threadID: "t_1")
        await model.currentConversation.loadIfNeeded()
        await model.loadThreads()
        await client.forgetLog()
        model.showsThreads = true
        model.send("Are the beans up?")
        await until { await client.sent.count == 1 && !model.currentConversation.isResponding }
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.threads.map(model.unread) == [1, 0])
        #expect(await !client.log.contains("read t_1"))
        // Still up, as after a drag let go too soon: nothing's read.
        await model.chatUncovered()
        #expect(model.threads.map(model.unread) == [1, 0])

        model.showsThreads = false
        await model.chatUncovered()
        #expect(model.threads.map(model.unread) == [0, 0])
        #expect(await client.log.contains("read t_1"))
        // Read once: closing them again asks nothing.
        await client.forgetLog()
        await model.chatUncovered()
        #expect(await client.log.isEmpty)
    }

    /// A send that didn't go while the threads were open brought nothing to read, so its row says nothing.
    @Test(arguments: [URLError.Code.badServerResponse, .cannotConnectToHost])
    func aFailedSendUnderTheOpenThreadsIsntUnread(_ why: URLError.Code) async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        await client.set(list: [summary("t_1", unread: 0), summary("t_2", unread: 0)])
        await client.set(send: .fails(URLError(why)))
        let model = AppModel(client: client, offlineFolder: folder)
        model.open(threadID: "t_1")
        await model.currentConversation.loadIfNeeded()
        await model.loadThreads()
        // Out of reach is out of reach for the list too, so nothing sends it again.
        if why == .cannotConnectToHost { await client.set(away: true) }
        model.showsThreads = true
        model.send("Are the beans up?")
        await until { await client.sent.count == 1 && !model.currentConversation.isResponding }
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.threads.map(model.unread) == [0, 0])
    }

    /// The threads opened before a thread's first page is in: nobody has seen it, so it isn't read.
    @Test(arguments: ["row", "link"])
    func aPageThatLandsUnderTheOpenThreadsStaysUnread(_ way: String) async throws {
        let client = StandInClient()
        await client.set(list: [summary("t_1", unread: 1)])
        let model = AppModel(client: client)
        await model.loadThreads()
        if way == "link" {
            model.open(threadID: "t_1")
            await model.currentConversation.loadIfNeeded()
            await until { !model.currentConversation.isLoading }
            model.open(threadID: AppModel.messagesThreadID)
        }
        await client.set(page: [said("m_1", "The beans are up")], in: "t_1")
        try await Task.sleep(for: .milliseconds(100))
        await client.forgetLog()
        await client.nextPage(takes: .milliseconds(200))
        if way == "link" { model.perform(.openThread("t_1")) } else { model.open(threadID: "t_1") }
        model.showsThreads = true
        await until { !model.currentConversation.entries.isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.currentConversation.entries.map(\.id) == ["m_1"])
        #expect(await !client.log.contains("read t_1"))
        model.showsThreads = false
        await model.chatUncovered()
        #expect(await client.log.contains("read t_1"))
    }

    /// Read on the way back into the app, a thread isn't read again when the threads next close.
    @Test func aThreadReadOnComingBackIsReadOnce() async {
        let client = StandInClient()
        await client.set(list: [summary("t_1", unread: 0)])
        let model = AppModel(client: client)
        model.open(threadID: "t_1")
        await model.currentConversation.loadIfNeeded()
        await client.set(page: [said("m_1", "The beans are up")], in: "t_1")
        await model.currentConversation.refreshLatest(readable: { false })
        await model.cameBack()
        #expect(await client.log.contains("read t_1"))
        try? await Task.sleep(for: .milliseconds(100))
        await client.forgetLog()
        await model.chatUncovered()
        #expect(await client.log.isEmpty)
    }

    /// The same for words brought in by a push, by the thread's own regular check, and by the Mac coming
    /// back: they're in the thread, and unread until it's there to be seen.
    @Test(arguments: ["push", "check", "back"])
    func whatComesInUnderTheOpenThreadsStaysUnread(_ way: String) async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        let model = AppModel(client: client, offlineFolder: folder)
        model.open(threadID: "t_1")
        let conversation = model.currentConversation
        await conversation.loadIfNeeded()
        model.heard(nil)
        if way == "back" { model.heard(URLError(.cannotConnectToHost)) }
        await client.set(page: [said("m_1", "The beans are up")], in: "t_1")
        await client.forgetLog()
        model.showsThreads = true
        switch way {
        case "push": await model.pushLanded(in: "t_1", active: { true })
        case "check":
            let following = Task { await conversation.follow(always: true, every: .milliseconds(10)) }
            await until { !conversation.entries.isEmpty }
            following.cancel()
        default: model.heard(nil)
        }
        await until { !conversation.entries.isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        #expect(conversation.entries.map(\.id) == ["m_1"])
        #expect(await !client.log.contains("read t_1"))
        model.showsThreads = false
        await model.chatUncovered()
        #expect(await client.log.contains("read t_1"))
    }

    /// Back in the app with the threads open: the thread under them is still unread, and the icon counts
    /// it. Closing them onto it reads it, and the number drops to what's unread elsewhere.
    @Test func comingBackToTheOpenThreadsReadsNothing() async {
        let client = StandInClient()
        await client.set(list: [summary("t_1", unread: 2), summary("t_2", unread: 1)])
        let model = AppModel(client: client)
        model.open(threadID: "t_1")
        await model.currentConversation.loadIfNeeded()
        model.showsThreads = true
        await client.forgetLog()
        await model.cameBack()
        #expect(await !client.log.contains("read t_1"))
        #expect(model.iconCount == 3)

        await client.set(list: [summary("t_1", unread: 0), summary("t_2", unread: 1)])
        model.showsThreads = false
        await model.chatUncovered()
        #expect(await client.log.contains("read t_1"))
        #expect(model.iconCount == 1)
    }

    /// Two returns, the first one's page slow: only the second sets the icon's number.
    @Test func anOlderReturnLeavesTheIconAlone() async {
        let client = StandInClient()
        await client.set(list: [ThreadSummary(id: "t_1", kind: .work, title: "Garden", updatedAt: .now, preview: "", unread: 2)])
        let model = AppModel(client: client)
        await model.currentConversation.loadIfNeeded()
        await client.forgetLog()
        await client.nextPage(takes: .milliseconds(200))
        let first = Task { await model.cameBack() }
        await until { await client.log.contains("page messages") }
        model.open(threadID: "t_1")
        await model.currentConversation.loadIfNeeded()
        await model.cameBack()
        #expect(model.iconCount == 0)
        await first.value
        #expect(model.iconCount == 0)
    }

    /// A silent wake loads the thread behind them: it stays theirs to read.
    @Test func aThreadLoadedInTheBackgroundStaysUnread() async {
        let client = StandInClient()
        let conversation = Conversation(threadID: "t_1", client: client)
        await conversation.loadIfNeeded(readable: { false })
        #expect(conversation.loaded)
        #expect(await client.log == ["page t_1"])
    }
}

@MainActor
struct TurnIslandTests {
    /// Each update waits for the one before it, and nothing goes after the answer.
    @Test func updatesGoInTheOrderAsked() async {
        let turn = TurnLiveActivity(question: "Are the beans up?", threadID: "t_1")
        let first = Task { await turn.status("Reading the garden notes") }
        let second = Task { await turn.status("Checking the bed") }
        let answer = Task { await turn.finish(reply: "They are.", failed: false, lingering: false) }
        let late = Task { await turn.status("A line after the answer") }
        for task in [first, second, answer, late] { await task.value }
        #expect(turn.sent == ["Reading the garden notes", "Checking the bed", "ended"])
    }
}

@MainActor
struct LaunchTests {
    /// What waits for the app to be in front goes once it is, and not for a launch let go of.
    @Test func theGateOpensOnce() async {
        let gate = LaunchGate()
        var went: [String] = []
        let kept = Task { if await gate.opened() { went.append("kept") } }
        let dropped = Task { if await gate.opened() { went.append("dropped") } }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(went.isEmpty)
        dropped.cancel()
        gate.open()
        await kept.value
        await dropped.value
        #expect(went == ["kept"])
        #expect(await gate.opened())
    }

    /// Each token is told once to each pairing, and again only if that failed.
    @Test func aPushTokenIsToldOnce() async {
        let tokens = TokensSent()
        var told = 0
        await tokens.once("mac key token") { throw BrainError.badResponse }
        for _ in 0..<2 { await tokens.once("mac key token") { told += 1 } }
        #expect(told == 1)
        await tokens.once("mac newkey token") { told += 1 }
        #expect(told == 2)
    }

    /// Whoever opens the app says where they are, each time. Woken by iOS on a phone left at home, it doesn't.
    @Test func onlyAnOpenAppSaysWhereItIs() {
        #expect(Push.zone(for: .active) == TimeZone.current.identifier && Push.zone(for: .inactive) != nil)
        #expect(Push.zone(for: .background) == nil)
    }

    /// Written before a flight and sent after it, a message says both places. Tried again at home, only the one.
    @Test func aMessageThatWaitedSaysWhereThePhoneIsNow() async throws {
        var request = SendRequest(text: "pay the rent on the 6th", clientId: "c-1")
        request.timeZone = "America/Denver"
        let landed = request.sent(from: "Asia/Tokyo")
        #expect(landed.timeZone == "America/Denver" && landed.phoneZone == "Asia/Tokyo")
        #expect(landed.sent(from: "America/Denver").phoneZone == nil)
        #expect(!String(decoding: try JSONEncoder.brain.encode(request.sent(from: "America/Denver")), as: UTF8.self).contains("phoneZone"))
        // And that's what goes out.
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [Devices.self]
        let mac = LiveBrainClient(base: URL(string: "https://sends.test/app/v1/")!, token: "one", session: URLSession(configuration: settings))
        request.timeZone = "Antarctica/Troll"
        for try await _ in mac.send(request, threadID: "messages") {}
        #expect(Devices.told["sends.test"] == ["Antarctica/Troll \(TimeZone.current.identifier)"])
    }

    /// With where it is, the phone's token goes every time: another phone may have said another place since.
    /// Without, it goes once.
    @Test func whereThePhoneIsGoesEachTime() async {
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [Devices.self]
        let mac = LiveBrainClient(base: URL(string: "https://devices.test/app/v1/")!, token: "one", session: URLSession(configuration: settings))
        let sent = TokensSent()
        for zone in [nil, nil, "America/Denver", "America/Denver", nil] { await Push.tell(mac, "ab12", zone: zone, sent: sent) }
        #expect(Devices.told["devices.test"] == ["", "America/Denver", "America/Denver"])
    }

    /// A Mac that keeps the zones it was told, by its name.
    private final class Devices: URLProtocol {
        nonisolated(unsafe) static var told: [String: [String]] = [:]
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            var body = Data(), bytes = [UInt8](repeating: 0, count: 4096)
            if let stream = request.httpBodyStream {
                stream.open()
                while case let count = stream.read(&bytes, maxLength: bytes.count), count > 0 { body.append(contentsOf: bytes[..<count]) }
            }
            let sent = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            let zones = ["timeZone", "phoneZone"].compactMap { sent?[$0] as? String }.joined(separator: " ")
            Self.told[request.url!.host()!, default: []].append(zones)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"ok":true}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    /// A Mac that can be asleep, and keeps what start tokens it was told, and by which phone.
    private final class Asleep: URLProtocol {
        nonisolated(unsafe) static var asleep = true
        nonisolated(unsafe) static var told: [String] = []
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            if Self.asleep {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
                return
            }
            let url = request.url!
            if url.path().hasSuffix("start-token") { Self.told.append(url.host()! + " " + (request.value(forHTTPHeaderField: "Authorization") ?? "")) }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"ok":true,"threads":[]}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    /// A phone paired after launch, or whose Mac slept through it, still tells it the start token, once. It was
    /// told only at launch, and a share showed no island until the next one.
    @Test func theStartTokenReachesAMacPairedLater() async {
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [Asleep.self]
        func mac(_ token: String) -> LiveBrainClient {
            LiveBrainClient(base: URL(string: "https://asleep.test/app/v1/")!, token: token, session: URLSession(configuration: settings))
        }
        defer { OfflineStore.for(mac("one"))?.erase() }
        let model = AppModel(client: UnpairedBrainClient(), offlineFolder: nil)
        model.startToken = StartToken()
        await model.startToken.arrived("ab12", for: UnpairedBrainClient())
        model.connect(mac("one"))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(Asleep.told.isEmpty)
        Asleep.asleep = false
        await model.cameBack()
        await until { !Asleep.told.isEmpty }
        for _ in 0..<2 { await model.cameBack() }
        #expect(Asleep.told == ["asleep.test Bearer one"])
        // Paired again, it's another phone to the Mac.
        model.connect(mac("two"))
        await until { Asleep.told.count == 2 }
        #expect(Asleep.told.last == "asleep.test Bearer two")
        model.connect(UnpairedBrainClient())
    }
}

@MainActor
struct LinkTests {
    /// A link from outside opens a thread by a real id, or one on the list. Anything else stays put.
    @Test func aLinkOpensOnlyAThread() async throws {
        let client = StandInClient()
        await client.set(list: [ThreadSummary(id: "odd.one", kind: .work, title: "Odd", updatedAt: .now, preview: "", unread: 0)])
        let model = AppModel(client: client)
        await model.loadThreads()
        func follow(_ rest: String) throws -> String {
            model.open(threadID: "t_here")
            model.handle(try #require(URL(string: "\(Brand.scheme)://\(rest)")))
            return model.currentThreadID
        }
        #expect(try follow("thread/t_garden") == "t_garden")
        #expect(try follow("thread/odd.one") == "odd.one")
        for bad in ["thread/..%2Fsettings", "thread/a%20b", "thread/", "thread/" + String(repeating: "a", count: 65)] {
            #expect(try follow(bad) == "t_here", "\(bad)")
        }
        #expect(try follow("reminder/r_1?thread=t_garden") == "t_garden")
        #expect(try follow("reminder/r_1?thread=..%2Fsettings") == AppModel.messagesThreadID)
    }
}

@MainActor
struct DrawnOnceTests {
    /// Your bubble draws again only when something it shows changed.
    @Test func aBubbleIsTheSameWhenItsDataIs() {
        func bubble(_ words: String, reply: Bool = true, still: Bool = false) -> PersonBubble {
            PersonBubble(message: Message(id: "m_1", role: .person, via: .app, at: .distantPast, text: words), rowID: "m_1",
                         via: nil, reply: reply ? {} : nil, reduceMotion: still)
        }
        #expect(bubble("Hi") == bubble("Hi"))
        #expect(bubble("Hi") != bubble("Hi there"))
        #expect(bubble("Hi") != bubble("Hi", reply: false))
        #expect(bubble("Hi") != bubble("Hi", still: true))
    }

    /// Words kept from the first time are the words made fresh, and new words are made anew.
    @Test func keptWordsAreTheSameWords() {
        for _ in 0..<2 {
            let linked = PlainText.linked("Read https://example.com/garden tonight")
            #expect(linked.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.com/garden"])
            #expect(MessageQuote.whole(said("m_1", "**Two** beds\n\n- beans")) == "Two beds\nbeans")
        }
        #expect(MessageQuote.whole(said("m_1", "Three beds")) == "Three beds")
    }

    /// A finished reply keeps the parse it streamed with, until iOS asks for memory back.
    @Test func aParseIsKeptThenLetGo() {
        let words = "A **finished** reply."
        let streamed = ParsedMarkdown.of(words, message: "pending-1")
        ParsedMarkdown.carry(from: "pending-1", to: "m_1")
        #expect(ParsedMarkdown.of(words, message: "m_1") === streamed)
        let model = AppModel(client: StandInClient())
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #expect(ParsedMarkdown.of(words, message: "m_1") !== streamed)
        withExtendedLifetime(model) {}
    }

    /// A pick is told to the paragraph it lands on and the one it leaves, and to no other.
    @Test func aPickTellsOnlyItsOwnParagraphs() {
        let ask = InlineAsk()
        let scope = InlineAskScope(message: said("m_1", "One. Two."), threadID: "t_1")
        func pick(_ key: String) { ask.pick(key: key, scope: scope, range: NSRange(location: 0, length: 3), words: "One") }
        let first = ask.pick(of: "m_1#0"), second = ask.pick(of: "m_1#1")
        pick("m_1#0")
        #expect(first.on && !second.on)
        pick("m_1#1")
        #expect(!first.on && second.on && ask.pick(of: "m_1#1") === second)
        ask.end()
        #expect(!first.on && !second.on)
        pick("m_1#2")
        #expect(ask.pick(of: "m_1#2").on)
    }

    @Test func aCleanedPreviewStaysTheSame() {
        for _ in 0..<2 {
            #expect(PreviewText.clean("**The call** and [notes](a.md)") == "The call and notes")
            #expect(PreviewText.clean("Beds: 1. Beans") == "Beds:, Beans")
            #expect(PreviewText.clean("Beds: 1. Beans", numbersMidLine: false) == "Beds: 1. Beans")
        }
    }
}

/// What a thread is called before anyone names it.
@MainActor
@Suite(.serialized)
struct ThreadNameTests {
    /// The server names a new thread as it stores its first message, so the list is asked again then
    /// and not only when the reply is done. A thread that has its name isn't asked about.
    @Test func aNewThreadsNameShowsWhileItsReplyIsStillComing() async throws {
        let client = StandInClient()
        func listed(_ title: String) -> ThreadSummary { ThreadSummary(id: "t_1", kind: .work, title: title, updatedAt: .now, preview: "", unread: 0) }
        await client.set(list: [listed("New thread")])
        let model = AppModel(client: client)
        await model.loadThreads()
        await client.set(send: .accepts)
        await client.set(list: [listed("Where the beans go")])
        model.send("Where do the beans go?", in: "t_1")
        await until { model.threads.first?.title == "Where the beans go" }
        #expect(model.threads.first?.title == "Where the beans go" && model.conversation(for: "t_1").isResponding)

        let named = AppModel(client: client)
        await named.loadThreads()
        await client.forgetLog()
        named.send("And the peas?", in: "t_1")
        await until { await client.sent.count == 2 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await !client.log.contains("list"))
    }

    /// Practice names one the way the server does: up to six of the first words, less a hello.
    @Test func practiceNamesAThreadByItsFirstWords() async throws {
        let client = FixtureBrainClient()
        for (words, name) in [("Hi \(Brand.name), can you find a dentist near the school today", "Find a dentist near the school"),
                              ("Hey can you plan the week.", "Plan the week"),
                              ("Hi \(Brand.name) can you find a dentist near the school. Thanks", "Find a dentist near the school"),
                              ("Hey \(Brand.name) what is a good soup, something warm", "What is a good soup, something"),
                              ("Hi there! Hiking boots, which ones?", "Hiking boots, which ones"),
                              ("Hello!", "Hello"),
                              ("Plan the garden", "Plan the garden")] {
            let thread = try await client.createThread(title: nil)
            #expect(thread.title == "New thread")
            for try await event in client.send(SendRequest(text: words, clientId: UUID().uuidString), threadID: thread.id) {
                if case .accepted = event { break }
            }
            #expect(try await client.threads().first { $0.id == thread.id }?.title == name)
        }
        let kept = try await client.createThread(title: "Errands")
        for try await event in client.send(SendRequest(text: "Buy the milk", clientId: "c"), threadID: kept.id) {
            if case .accepted = event { break }
        }
        #expect(try await client.threads().first { $0.id == kept.id }?.title == "Errands")
    }

    /// Undo on a changed to-do's card puts back only what that change touched, as the server does: a
    /// rename taken back leaves a to-do that's been done since done.
    @Test func practiceUndoLeavesWhatCameAfter() async throws {
        let client = FixtureBrainClient()
        let made = try #require(try await client.createReminder(clientId: "c-undo", title: "Call the dentist", due: nil, notes: nil))
        let card = Card.ReminderUpdate(match: made.title, id: made.id, action: .rename, title: "Call Dr. Chen")
        #expect(try await client.reminderUpdate(card: card, op: .state).reminder?.title == "Call Dr. Chen")
        _ = try await client.reminderDone(id: made.id)
        let undone = try await client.reminderUpdate(card: card, op: .undo)
        #expect(undone.state == .undone && undone.reminder?.title == "Call the dentist" && undone.reminder?.isDone == true)
    }
}

/// The long-press menu on a message, and what it does when the server hasn't one of its routes.
@MainActor
@Suite(.serialized)
struct MessageActionsTests {
    /// Each of the four hides by itself: a server with branching and no tapbacks keeps Branch.
    @Test func a404HidesOnlyItsOwnAction() async throws {
        let client = StandInClient()
        await client.set(features: Features.messageActions.map(\.rawValue))
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel(client: client, offlineFolder: folder)
        await until { await model.probe(); return model.features.actions.count == 4 }
        let conversation = model.conversation(for: "messages")
        await model.followUp(conversation, messageID: "m_1", moment: .tomorrow)
        #expect(model.features.actions == [.reactions, .branch, .move])
        await model.branch(conversation, messageID: "m_1")
        #expect(model.features.actions == [.reactions, .move])
        await model.move(conversation, messageID: "m_1", to: ThreadSummary(id: "t_1", kind: .work, title: "Plans", updatedAt: .now, preview: "", unread: 0))
        #expect(model.features.actions == [.reactions])
        // Heard through the one closure every model sets, so it's set again until the tapback answers.
        await client.set(page: [said("m_1", "Hello")], in: "messages")
        await conversation.reload()
        var reported: Set<Features.Name> = []
        await until {
            Features.report = { reported.insert($0) }
            conversation.react(messageID: "m_1", reaction: "love")
            try? await Task.sleep(for: .milliseconds(20))
            return !reported.isEmpty
        }
        #expect(reported.intersection(Features.messageActions) == [.reactions])
    }

    /// Moving several is the same feature as moving one: a 404 there hides both, and the thread stops selecting.
    @Test func a404OnMovingSeveralHidesMove() async throws {
        let client = StandInClient()
        await client.set(features: Features.messageActions.map(\.rawValue))
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel(client: client, offlineFolder: folder)
        await until { await model.probe(); return model.has(.move) }
        let conversation = model.conversation(for: "messages")
        conversation.beginSelecting(with: "m_1")
        await model.moveSelected(conversation, to: ThreadSummary(id: "t_1", kind: .work, title: "Plans", updatedAt: .now, preview: "", unread: 0))
        #expect(!model.has(.move) && !conversation.selecting && model.notice == nil)
    }

    /// Rows are compared on their data, so what the menu shows has to count: left out, a message kept
    /// the menu it was first drawn with.
    @Test func aRowDrawsAgainWhenItsMenuChanges() {
        func bubble(_ on: Set<Features.Name>?) -> PersonBubble {
            PersonBubble(message: said("m_1", "Hello", at: .distantPast), rowID: "m_1", via: nil, actions: on.map { MessageActions(threadID: "t_1", on: $0) })
        }
        func reply(_ on: Set<Features.Name>?) -> ReplyView {
            ReplyView(entry: ChatEntry(id: "m_1", message: said("m_1", "Hello", at: .distantPast)), isMessages: false, cardContext: CardContext(), retry: {},
                      actions: on.map { MessageActions(threadID: "t_1", on: $0) })
        }
        #expect(reply([.branch]) == reply([.branch]))
        #expect(reply([.branch]) != reply([]) && reply([]) != reply(nil) && reply([.branch]) != reply([.reactions]))
        #expect(bubble([.branch]) == bubble([.branch]))
        #expect(bubble([.branch]) != bubble(nil) && bubble([.branch]) != bubble([.branch, .move]))
    }
}

@MainActor
struct WordsTests {
    /// A reply that's only a card the app doesn't know names it; with words beside it, they're enough.
    @Test func aReplyOfOnlyAnUnknownCardNamesIt() {
        func reply(_ words: String, _ cards: [Card]) -> Message {
            Message(id: "m_1", role: .agent, via: .app, at: .now, markdown: words, cards: cards)
        }
        #expect(reply("", [.unknown(type: "recipe")]).onlyUnknownCard == "recipe")
        #expect(reply("Here it is.", [.unknown(type: "recipe")]).onlyUnknownCard == nil)
        #expect(reply("", []).onlyUnknownCard == nil)
    }

    /// Only a turn they stopped says so; a failed one leaves the reason to the row under it.
    @Test func aFailedReplyIsntCalledStopped() {
        var turn = Turn()
        turn.steps = [.init(text: "Reading", tool: nil, at: .now), .init(text: "Writing", tool: nil, at: .now)]
        turn.phase = .failed(message: "It broke", retryable: true)
        let trail = StatusTrail(turn: turn, hasText: false)
        #expect(trail.summary == "2 steps" && trail.shortSummary == "2 steps")
        turn.phase = .stopped
        #expect(StatusTrail(turn: turn, hasText: true).summary == "Stopped.")
    }

    /// A search says nothing matches only once it has answered for the words in the field.
    @Test func searchWaitsToSayNothingMatches() {
        #expect(ThreadsPanel.emptySearch("beans ", searchedFor: nil, shut: false) == nil)
        #expect(ThreadsPanel.emptySearch("beans ", searchedFor: "bean", shut: false) == nil)
        #expect(ThreadsPanel.emptySearch("beans ", searchedFor: "beans", shut: false) == "Nothing matches.")
        #expect(ThreadsPanel.emptySearch("beans ", searchedFor: "beans", shut: true) == "Can't search right now.")
        // One letter isn't asked for, and says so: the page was blank.
        for shut in [true, false] {
            #expect(ThreadsPanel.emptySearch("q ", searchedFor: nil, shut: shut) == "Type one more letter to search messages.")
        }
        #expect(ThreadsPanel.emptySearch("\u{8336}", searchedFor: nil, shut: false) == nil)
        #expect(ThreadsPanel.emptySearch("  ", searchedFor: nil, shut: false) == nil)
    }

    /// A list goes by its first letter, whatever number, mark or later word comes with it.
    @Test func aListKnowsItsDirection() {
        for words in ["\u{0645}\u{0631}\u{062D}\u{0628}\u{0627}", "**\u{05E9}\u{05DC}\u{05D5}\u{05DD}** hello", "3 \u{062E}\u{0628}\u{0632} Halfwild"] {
            #expect(words.readsRightToLeft, "\(words)")
        }
        for words in ["Bread", "Say \u{05E9}\u{05DC}\u{05D5}\u{05DD}", "", "12", "\u{8336}"] { #expect(!words.readsRightToLeft, "\(words)") }
    }

    /// The dot is between the number and the words, whichever side they're on.
    @Test(arguments: [3, 12])
    func aListNumbersDotIsByTheWords(_ number: Int) {
        for rightToLeft in [true, false] {
            let text = MarkdownView.marker(number, rightToLeft: rightToLeft)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 17)]))
            var glyphs: [(at: CGFloat, index: Int)] = []
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let count = CTRunGetGlyphCount(run)
                var places = [CGPoint](repeating: .zero, count: count), indices = [CFIndex](repeating: 0, count: count)
                CTRunGetPositions(run, CFRange(), &places)
                CTRunGetStringIndices(run, CFRange(), &indices)
                glyphs += zip(places, indices).map { ($0.x, $1) }
            }
            let shown = glyphs.sorted { $0.at < $1.at }.compactMap { glyph in
                let letter = Array(text.utf16)[glyph.index]
                return letter == 0x200F ? nil : Character(UnicodeScalar(letter)!)
            }
            #expect(String(shown) == (rightToLeft ? ".\(number)" : "\(number)."))
        }
    }

    /// A tap finds the word drawn there on every line of an item in a list laid out from the right.
    @Test func aWordIsPickedOnALineFromTheRight() {
        let words = "\u{062E}\u{0628}\u{0632} \u{0648}\u{0632}\u{064A}\u{062A} \u{0632}\u{064A}\u{062A}\u{0648}\u{0646} \u{0634}\u{0627}\u{064A}"
        let text = PickedText.make(AttributedString(words), size: 17, lineSpacing: 4, rightToLeft: true)
        // Wide enough for all but the last word, which starts the second line, at the right.
        let last = (words as NSString).range(of: "\u{0634}\u{0627}\u{064A}")
        let width = ceil(text.attributedSubstring(from: NSRange(location: 0, length: last.location - 1)).size().width) + 1
        #expect(WordHit.at(CGPoint(x: width - 5, y: 35), in: text, width: width) == .word(last))
        #expect(WordHit.at(CGPoint(x: 5, y: 35), in: text, width: width) == nil)
        #expect(WordHit.at(CGPoint(x: width - 5, y: 10), in: text, width: width) == .word(NSRange(location: 0, length: 3)))
    }

    /// One character is a whole word in Chinese, Japanese and Thai, and is searched for. It said
    /// "Nothing matches." without asking.
    @Test func oneCharacterCanBeAWord() {
        for word in ["\u{8336}", "\u{5BB6}", "\u{304B}", "\u{30AB}", "\u{0E0A}", "te", "\u{533B}\u{751F}"] {
            #expect(ThreadsPanel.asksServer(word), "\(word)")
        }
        for short in ["", "t", "7", "\u{E9}", "\u{0438}"] { #expect(!ThreadsPanel.asksServer(short), "\(short)") }
    }
}
