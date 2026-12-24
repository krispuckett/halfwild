import Foundation
import Testing
@testable import Agent

/// What the app reads off the server: health, the thread list, dates and the stream.
struct DecodingTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder.brain.decode(type, from: Data(json.utf8))
    }

    @Test func healthWithFeatures() throws {
        let health = try decode(Health.self, #"{"ok":true,"name":"Halfwild","model":"fake","now":"2026-12-16T09:30:00Z","features":["search","todos"]}"#)
        #expect(health.ok)
        #expect(health.name == "Halfwild")
        #expect(health.features == ["search", "todos"])
    }

    @Test func healthWithoutFeatures() throws {
        let health = try decode(Health.self, #"{"ok":true,"name":"Halfwild","model":"fake","now":"2026-12-16T09:30:00.123Z"}"#)
        #expect(health.features == nil)
    }

    @Test func threadListSkipsAnOddRow() throws {
        let list = try decode(ThreadList.self, """
        {"threads":[
          {"id":"messages","kind":"home","title":"Halfwild","updatedAt":"2026-12-16T09:30:00Z","preview":"","unread":0},
          {"id":"t1","kind":"garden","title":"Rain barrels","updatedAt":"2026-12-15T18:00:00+02:00","preview":"Buy two","unread":1,"pinned":true},
          {"id":"t2","title":"No kind or date"}
        ]}
        """)
        #expect(list.threads.map(\.id) == ["messages", "t1"])
        #expect(list.threads[0].isMessages)
        // An unknown kind reads as a work thread.
        #expect(list.threads[1].kind == .work)
        #expect(list.threads[1].isPinned)
        #expect(!list.threads[1].isArchived)
    }

    @Test func datesWithAndWithoutFractions() throws {
        struct Stamp: Decodable { let at: Date }
        let plain = try decode(Stamp.self, #"{"at":"2026-12-16T09:30:00Z"}"#).at
        let fraction = try decode(Stamp.self, #"{"at":"2026-12-16T09:30:00.500Z"}"#).at
        let offset = try decode(Stamp.self, #"{"at":"2026-12-16T11:30:00+02:00"}"#).at
        #expect(fraction.timeIntervalSince(plain) == 0.5)
        #expect(offset == plain)
        #expect(throws: DecodingError.self) { try decode(Stamp.self, #"{"at":"yesterday"}"#) }
    }

    @Test func reminderMomentReadsLocalTimeWithoutOffset() throws {
        let date = try #require(ReminderMoment.date("2026-12-16T09:30"))
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        #expect(parts.year == 2026 && parts.month == 12 && parts.day == 16)
        #expect(parts.hour == 9 && parts.minute == 30)
        #expect(ReminderMoment.date("2026-12-16T09:30:00Z") != nil)
        #expect(ReminderMoment.date("soon") == nil)
    }

    @Test func streamEvents() throws {
        func event(_ name: String, _ json: String) throws -> StreamEvent? {
            try StreamEvent.decode(event: name, data: Data(json.utf8))
        }
        #expect(try event("accepted", #"{"id":"m1"}"#) == .accepted(id: "m1"))
        #expect(try event("delta", #"{"markdown":"Hi"}"#) == .delta(markdown: "Hi", replace: false))
        #expect(try event("done", #"{"id":"m2","durationMs":1200,"images":[""],"suggestions":["Thanks"]}"#)
                == .done(id: "m2", durationMs: 1200, images: nil, suggestions: ["Thanks"]))
        #expect(try event("error", #"{"message":"Busy"}"#) == .error(message: "Busy", retryable: false))
        #expect(try event("something-new", #"{}"#) == nil)
    }

    @Test func cardsKeepTheGoodAndDropTheRest() throws {
        // A server that still sends the old `alarm` flag: the card reads the same without it.
        let old = try decode(Card.self, #"{"type":"reminder","id":"r1","title":"Call the dentist","alarm":false}"#)
        guard case .reminder(let reminder) = old else { Issue.record("expected a reminder card"); return }
        #expect(reminder.id == "r1" && reminder.title == "Call the dentist")
        #expect(!String(decoding: try JSONEncoder().encode(old), as: UTF8.self).contains("alarm"))
        // A type the app doesn't know, and a known type missing a required field, draw nothing.
        #expect(try decode(Card.self, #"{"type":"not-a-card-type","city":"Oslo"}"#) == .unknown(type: "not-a-card-type"))
        #expect(try decode(Card.self, #"{"type":"reminder","title":"No id"}"#) == .unknown(type: "reminder"))
        #expect(try decode(Card.self, #"{"type":"choice","question":"Which?","options":["A","B"]}"#)
                == .choice(.init(question: "Which?", options: ["A", "B"])))
    }

    /// A server from before some fields and cards went still sends them. Every message is read, and what
    /// the app no longer knows draws nothing and isn't kept.
    @Test func whatAnOlderServerStillSendsIsReadPast() throws {
        let page = try decode(MessagePage.self, """
        {"messages":[
          {"id":"m1","role":"person","via":"app","at":"2026-12-16T09:30:00Z","text":"Main Street","context":{"loop":"find a dentist"}},
          {"id":"m2","role":"agent","via":"app","at":"2026-12-16T09:31:00Z","markdown":"Two places.","cards":[
            {"type":"decision","question":"Which one?","options":[{"label":"Main Street"},{"label":"Riverside"}],"loop":"find a dentist"},
            {"type":"loop","text":"Is the bus free?","state":"closed","why":"The office said yes."},
            {"type":"checklist","title":"Pack","items":["Socks"]}
          ]}
        ],"before":null}
        """)
        #expect(page.messages.map(\.id) == ["m1", "m2"])
        let cards = try #require(page.messages[1].cards)
        #expect(cards.count == 3)
        #expect(cards[1] == .unknown(type: "loop") && !cards[1].isRenderable)
        #expect(cards[0].isRenderable && cards[2].isRenderable)
        #expect(!String(decoding: try JSONEncoder.brain.encode(page.messages), as: UTF8.self).contains("find a dentist"))

        let todo = try decode(AgentReminder.self, """
        {"id":"r1","title":"Call the dentist","actingGoalId":"g1","tried":[{"kind":"research","label":"Looked at three places","goalId":"g1"}]}
        """)
        #expect(todo.title == "Call the dentist" && todo.tried.map(\.label) == ["Looked at three places"])
        #expect(!String(decoding: try JSONEncoder.brain.encode(todo), as: UTF8.self).contains("g1"))
    }
}

/// The SSE lines and the events they make.
struct SSETests {
    @Test func eventsEndOnABlankLine() {
        var parser = SSEParser()
        #expect(parser.feed("event: delta") == nil)
        #expect(parser.feed("data: {\"markdown\":\"a\"}") == nil)
        #expect(parser.feed("") == .init(event: "delta", data: "{\"markdown\":\"a\"}"))
    }

    @Test func commentsAndUnknownFieldsAreSkipped() {
        var parser = SSEParser()
        #expect(parser.feed(": keep-alive") == nil)
        #expect(parser.feed("id: 7") == nil)
        #expect(parser.feed("retry: 1000") == nil)
        #expect(parser.feed("") == nil)
    }

    @Test func dataLinesJoinAndNameDefaultsToMessage() {
        var parser = SSEParser()
        _ = parser.feed("data: one")
        _ = parser.feed("data:two")
        #expect(parser.flush() == .init(event: "message", data: "one\ntwo"))
        #expect(parser.flush() == nil)
    }

    @Test func splitterKeepsBlankLinesAndOddSeparators() {
        var splitter = SSELineSplitter()
        let bytes = Array("data: a\u{2028}b\r\n\nx".utf8)
        let lines = bytes.compactMap { splitter.push($0) }
        #expect(lines == ["data: a\u{2028}b", ""])
        #expect(splitter.finish() == "x")
        #expect(splitter.finish() == nil)
    }
}

/// Which features the app shows for what the server says.
struct FeaturesTests {
    @Test func noListMeansTheCoreAndNoMessageActions() {
        let features = Features.unknown
        #expect(features.has(.search))
        #expect(features.has(.memos))
        #expect(features.actions.isEmpty)
    }

    /// Each of the four shows by its own name, and a server from before they were split, which lists
    /// the one name, still shows them all.
    @Test func messageActionsShowOneByOneOrAllByTheOldName() {
        for name in Features.messageActions { #expect(Features(listed: [name.rawValue]).actions == [name]) }
        #expect(Features(listed: ["search"]).actions.isEmpty)
        let older = Features(listed: ["messageActions"])
        #expect(older.actions == [.reactions, .branch, .move, .followUp])
        #expect(!older.has(.search))
    }

    @Test func aListShowsOnlyWhatItNames() {
        let features = Features(listed: ["search", "threads.manage"])
        #expect(features.has(.search))
        #expect(features.has(.threadsManage))
        #expect(!features.has(.todos))
        #expect(!features.has(.images))
    }

    @Test func a404HidesAFeatureEvenWhenListed() {
        var features = Features(listed: ["todos"])
        features.missing.insert(.todos)
        #expect(!features.has(.todos))
        // A fresh health keeps what answered 404.
        let health = Health(ok: true, name: "Halfwild", model: "fake", now: .now, features: ["todos", "search"])
        let updated = features.updated(from: health)
        #expect(!updated.has(.todos))
        #expect(updated.has(.search))
    }

    @Test func practiceDataListsWhatTheServerAnswers() {
        for name in Features.Name.allCases where !Features.messageActions.contains(name) { #expect(Features.practice.has(name)) }
        #expect(Features.practice.actions == [.branch])
    }

    @Test func practiceHealthListsWhatPracticeShows() async throws {
        #expect(Features(health: try await FixtureBrainClient().health()) == .practice)
    }
}

/// The phone's own voice for a reply.
struct PhoneVoiceTests {
    private let voices: [PhoneVoice.VoiceChoice] = [
        .init(identifier: "gb.premium", language: "en-GB", quality: 3, novelty: false),
        .init(identifier: "us.compact", language: "en-US", quality: 1, novelty: false),
        .init(identifier: "us.enhanced", language: "en-US", quality: 2, novelty: false),
        .init(identifier: "us.novelty", language: "en-US", quality: 3, novelty: true),
        .init(identifier: "fr.premium", language: "fr-FR", quality: 3, novelty: false),
    ]

    @Test func sameRegionFirstThenTheBestQuality() {
        #expect(PhoneVoice.best(for: "en-US", among: voices) == "us.enhanced")
        #expect(PhoneVoice.best(for: "fr-FR", among: voices) == "fr.premium")
    }

    @Test func anotherRegionOfTheLanguageWhenNoneMatch() {
        #expect(PhoneVoice.best(for: "en-AU", among: voices) == "gb.premium")
    }

    @Test func noVoiceForTheLanguage() {
        #expect(PhoneVoice.best(for: "ja-JP", among: voices) == nil)
    }
}

/// The host in a pairing link.
struct PairingHostTests {
    @Test func aBareHostStaysAsItIs() {
        #expect(PairingLink.host("halfwild.example.com") == "halfwild.example.com")
        #expect(PairingLink.host("192.168.1.20:8443") == "192.168.1.20:8443")
    }

    @Test func aTunnelAddressPastedWholeLosesItsSchemeAndSlash() {
        #expect(PairingLink.host("https://name.trycloudflare.com") == "name.trycloudflare.com")
        #expect(PairingLink.host("HTTPS://name.trycloudflare.com/") == "name.trycloudflare.com")
        #expect(PairingLink.host("http://10.0.0.5:8443/") == "10.0.0.5:8443")
    }

    /// What the share sheet is given at each launch is the host as paired, its port too.
    @Test(arguments: ["halfwild.example.com", "192.168.1.20:8443", "localhost:8788"])
    func aServersHostKeepsItsPort(_ host: String) throws {
        let base = try #require(URL(string: "https://\(host)/app/v1/"))
        #expect(LiveBrainClient(base: base, token: "t").host == host)
    }

    @Test func anythingWithAPathOrNothingIsRefused() {
        #expect(PairingLink.host("https://name.example.com/api") == nil)
        #expect(PairingLink.host("") == nil)
        #expect(PairingLink.host("https://") == nil)
    }
}

/// What a 404 means: a wrong or removed token gets one from every route, so the answer alone can't say.
@Suite struct NotFoundTests {
    /// A server without the route asked for, one that let this phone go, and one the way to which drops
    /// right after its 404.
    private final class Answers: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let url = request.url!
            if url.host() == "dropped.test", url.path() == "/app/v1/threads" {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            }
            let has = url.host() == "older.test" && url.path() == "/app/v1/threads"
            let answer = HTTPURLResponse(url: url, statusCode: has ? 200 : 404, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: answer, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data((has ? #"{"threads":[]}"# : #"{"error":"not found"}"#).utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private func client(_ host: String) -> LiveBrainClient {
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [Answers.self]
        return LiveBrainClient(base: URL(string: "https://\(host)/app/v1/")!, token: "t", session: URLSession(configuration: settings))
    }

    /// Every failure in the app says why in the error's own words, so they have to be the true ones:
    /// a phone the Mac let go read "The server didn't find that", on a message and an empty thread alike.
    @Test func aPhoneTheMacLetGoIsToldSo() async {
        let gone = client("gone.test")
        func why(_ call: () async throws -> Void) async -> String? {
            do { try await call(); return nil } catch { return error.localizedDescription }
        }
        let words = "The server doesn't know this phone."
        #expect(await why { _ = try await gone.threads() } == words)
        #expect(await why { _ = try await gone.messages(threadID: "t_1", before: nil, limit: 5) } == words)
        #expect(await why { _ = try await gone.branch(threadID: "t_1", messageID: "m_1") } == words)
        #expect(await why { for try await _ in gone.send(SendRequest(text: "Hi", clientId: "c"), threadID: "t_1") {} } == words)
        #expect(await why { _ = try await gone.moveMessages(threadID: "t_1", messageIDs: ["m_1"], to: "t_2") } == words)
        #expect(await why { _ = try await gone.uploadAudio(clientID: "c", file: URL(filePath: "/dev/null")) } == words)
    }

    /// The server knows the phone and lacks the route: that alone is said, and the feature still goes.
    @Test func aRouteTheServerLacksIsOnlyThat() async {
        let older = client("older.test")
        await #expect(throws: BrainError.notFound) { _ = try await older.branch(threadID: "t_1", messageID: "m_1") }
        await #expect(throws: BrainError.notFound) {
            for try await _ in older.send(SendRequest(text: "Hi", clientId: "c"), threadID: "t_1") {}
        }
        #expect(BrainError.notFound.localizedDescription == "The server didn't find that.")
    }

    /// With no way to ask which it was, it's the way there that failed: taken as a missing route, a
    /// to-do's change was dropped and a feature hidden, on a phone the Mac may have let go.
    @Test func aDropBeforeItKnowsIsOnlyADrop() async {
        let dropped = client("dropped.test")
        let error = await #expect(throws: URLError.self) { _ = try await dropped.reminderDone(id: "r_1") }
        #expect(error?.code == .networkConnectionLost)
        #expect(error.map { Reach.down(for: $0) } == .unreachable)
    }
}
