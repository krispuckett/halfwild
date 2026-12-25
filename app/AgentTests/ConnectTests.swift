import Foundation
import Testing
@testable import Agent

/// A pairing link, the code's and the older token's.
struct PairingLinkTests {
    private let code = "9f2c4be17a0d4c6e8b35d1f07a62c9e4"
    private var token: String { String(repeating: "t", count: 32) }

    @Test func aCodeAndItsRetryKey() throws {
        let link = try #require(PairingLink(" \(Brand.scheme)://pair?host=sams-mac.tail1.ts.net&code=\(code)\n"))
        #expect(link.host == "sams-mac.tail1.ts.net")
        guard case .code(let read, let clientId) = link.proof else { Issue.record("expected a code"); return }
        #expect(read == code && !clientId.isEmpty)
        // Each link read makes its own key, and is still the same link.
        #expect(PairingLink("\(Brand.scheme)://pair?host=a.b&code=\(code)")!.isSame(as: PairingLink("\(Brand.scheme)://pair?host=a.b&code=\(code)")!))
        #expect(!PairingLink("\(Brand.scheme)://pair?host=a.b&code=\(code)")!.isSame(as: PairingLink("\(Brand.scheme)://pair?host=a.c&code=\(code)")!))
        #expect(PairingLink("\(Brand.scheme)://pair?host=a.b&code=\(code)")?.proof != PairingLink("\(Brand.scheme)://pair?host=a.b&code=\(code)")?.proof)
    }

    @Test func theOlderLinkStillWorksAndTheCodeWins() {
        #expect(PairingLink("\(Brand.scheme)://pair?host=a.b&token=\(token)")?.proof == .token(token))
        guard case .code = PairingLink("\(Brand.scheme)://pair?host=a.b&token=\(token)&code=\(code)")?.proof else {
            Issue.record("the code should win"); return
        }
    }

    @Test func anythingElseIsRefused() {
        for raw in ["", "hello", "https://example.com", "\(Brand.scheme)://thread/t1", "\(Brand.scheme)://pair?host=a.b",
                    "\(Brand.scheme)://pair?host=a.b&code=short", "\(Brand.scheme)://pair?code=\(code)",
                    "\(Brand.scheme)://pair?host=a.b/path&code=\(code)", "\(Brand.scheme)://pair?host=a.b&code=nineteen+letters+x"] {
            #expect(PairingLink(raw) == nil, "\(raw)")
        }
    }
}

/// The state machine, driven by the contract's own events.
struct ConnectingTests {
    private let mac = MacInfo(name: "Sam's MacBook Air", command: "~/halfwild/halfwild")
    private let codex = AgentInfo(id: "codex", label: "Codex", state: .checking)

    private func after(_ events: [ConnectEvent]) -> Connecting {
        var c = Connecting()
        events.forEach { c.take($0) }
        return c
    }

    private var hello: ConnectEvent { .hello(name: "Halfwild", mac: mac, phone: "p_1", token: "t") }

    @Test func theWholeWay() {
        var c = Connecting()
        #expect(c.stage == .looking && c.line(at: .looking) == "Looking for your Mac")
        c.take(.answered)
        #expect(c.stage == .found && !c.paired)
        c.take(hello)
        #expect(c.stage == .trusted && c.paired && c.line(at: .trusted) == "Connected to Sam's MacBook Air")
        c.take(.agent(codex))
        #expect(c.stage == .waking && c.line(at: .waking) == "Waking Codex")
        var ready = codex
        ready.state = .ready
        c.take(.agent(ready))
        #expect(c.stage == .waking && c.agent?.state == .ready)
        c.take(.status("Thinking"))
        #expect(c.line(at: .waking) == "Thinking" && c.line(at: .waking, fresh: true) == "Waking Codex")
        c.take(.delta(markdown: "Hi", replace: true))
        c.take(.delta(markdown: " Sam.", replace: false))
        #expect(c.stage == .answering && c.reply == "Hi Sam." && c.line(at: .answering) == nil)
        c.take(.done(id: "m_1", first: true))
        #expect(c.stage == .ready && c.replyID == "m_1" && c.isOver)
        #expect(c.passed == Connecting.Stage.allCases)
    }

    /// Practice replies have nobody behind them to wake.
    @Test func practiceWakesUnderTheAgentsOwnName() {
        let c = after([.answered, hello, .agent(AgentInfo(id: "fake", label: "Practice replies", state: .checking))])
        #expect(c.line(at: .waking) == "Waking \(Brand.name)")
    }

    @Test func noHelloWhenThereIsAConversation() {
        let c = after([.answered, hello, .agent(codex), .done(id: nil, first: false)])
        #expect(c.stage == .ready && c.replyID == nil && c.reply.isEmpty)
        #expect(!c.passed.contains(.answering))
        #expect(c.line(at: .ready) == "Connected")
    }

    @Test func anAgentsTroubleKeepsThePairing() {
        var c = after([.answered, hello, .agent(codex), .error(code: "auth", message: "OpenAI didn't accept the key.")])
        #expect(c.trouble == .init(words: "OpenAI didn't accept the key.") && c.paired && c.isOver)
        // Nothing after it counts.
        c.take(.delta(markdown: "late", replace: true))
        #expect(c.reply.isEmpty)
        c.tryAgain()
        #expect(c.stage == .looking && c.trouble == nil && c.paired)
    }

    @Test func aReconnectNeverGoesBack() {
        let c = after([.answered, hello, .agent(codex), .answered, .hello(name: "Halfwild", mac: nil, phone: nil, token: nil)])
        #expect(c.stage == .waking && c.mac == mac)
    }

    @Test func anOlderServerGoesStraightToReady() {
        var c = Connecting()
        c.takeOlderServer(Health(ok: true, name: "Halfwild", model: "fake", now: .now))
        #expect(c.passed == [.looking, .ready] && c.paired)
    }

    @Test func slowOnlyAfterHello() {
        var c = Connecting()
        c.grewSlow()
        #expect(!c.slow)
        c.take(.answered)
        c.take(hello)
        c.grewSlow()
        #expect(c.slow)
        c.take(.status("Thinking"))
        #expect(!c.slow)
    }

    /// The contract's words, exactly.
    @Test func theWordsForEachFailure() {
        func words(_ failure: ConnectFailure, _ host: String = "a.b") -> String { Connecting.trouble(failure, host: host).words }
        #expect(words(.badLink) == "That isn't a \(Brand.name) link. On your Mac, run ./halfwild pair.")
        #expect(words(.offline) == "This iPhone is offline.")
        #expect(words(.unreachable, "sams-mac.tail1.ts.net") == "Can't reach your Mac. Open Tailscale on this iPhone and check it's connected.")
        #expect(words(.unreachable) == "Can't reach your Mac. Check it's awake, then run ./halfwild there.")
        #expect(words(.notRunning) == "Your Mac is there, and \(Brand.name) isn't running. On your Mac, run ./halfwild.")
        #expect(words(.quiet) == "Your Mac answered, then went quiet. On your Mac, run ./halfwild.")
        #expect(words(.unknownCode) == "Your Mac answered, and it doesn't know this code. On your Mac, run ./halfwild pair.")
        #expect(words(.refused("As the server says.", newCode: true)) == "As the server says.")
        #expect(Connecting.slowWords == "\(Brand.name) is taking a while. It may still answer.")
        // Once the phone knows where halfwild is, the words do too.
        var c = after([.answered, hello])
        c.fail(.unreachable, host: "a.b")
        #expect(c.trouble?.words == "Can't reach your Mac. Check it's awake, then run ~/halfwild/halfwild there.")
        // Only a new code helps with a spent one.
        #expect(Connecting.trouble(.unknownCode, host: "a.b").fix == .newCode)
        #expect(Connecting.trouble(.refused("x", newCode: true), host: "a.b").fix == .newCode)
        #expect(Connecting.trouble(.unreachable, host: "a.b").fix == .tryAgain)
    }

    /// Stages shown in order, each held, none before it's true.
    @Test func thePaceHoldsEachStage() {
        var c = Connecting()
        var pace = StagePace(at: 0)
        let moved = pace.advance(c, at: 100)
        #expect(!moved)
        #expect(pace.shown == .looking)
        // Everything arrives at once, as it does on the same desk.
        for event in [.answered, hello, .agent(codex), .delta(markdown: "Hi", replace: true)] as [ConnectEvent] { c.take(event) }
        var t = 100.0, seen: [Connecting.Stage] = [], at: [Double] = []
        while pace.shown < .answering, t < 200 {
            if pace.advance(c, at: t) { seen.append(pace.shown); at.append(t) }
            t += 0.05
        }
        #expect(seen == [.found, .trusted, .waking, .answering])
        for (a, b) in zip(at, at.dropFirst()) { #expect(b - a >= 0.85 && b - a < 1) }
    }

    @Test func troubleWaitsItsTurnAndASecondTryIsQuick() {
        var c = after([.answered, hello, .agent(codex), .error(code: nil, message: "No.")])
        var pace = StagePace(at: 0)
        var t = 0.0
        while !pace.troubled, t < 20 { _ = pace.advance(c, at: t); t += 0.05 }
        #expect(pace.shown == .waking && t > 3)
        c.tryAgain()
        pace.tryAgain(at: t)
        #expect(pace.shown == .looking && !pace.troubled)
        for event in [.answered, hello, .agent(codex)] as [ConnectEvent] { c.take(event) }
        let from = t
        while pace.shown < .waking, t < 40 { _ = pace.advance(c, at: t); t += 0.05 }
        // The takeoff, then what was already seen goes by at once.
        #expect(t - from < 1.6)
    }
}

/// The live client, against recorded lines.
@Suite(.serialized)
struct ConnectClientTests {
    /// Answers every request with what the test sets.
    private final class Stub: URLProtocol {
        struct Answer { var status = 200, type = "text/event-stream", body = "", error: URLError.Code? }
        nonisolated(unsafe) static var answer = Answer()
        nonisolated(unsafe) static var asked: [(method: String, path: String, auth: String?, body: [String: Any])] = []

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            var data = Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while case let n = stream.read(&buffer, maxLength: 4096), n > 0 { data.append(buffer, count: n) }
            }
            Self.asked.append((request.httpMethod ?? "", request.url?.path() ?? "", request.value(forHTTPHeaderField: "Authorization"),
                               (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]))
            let answer = Self.answer
            if let error = answer.error {
                client?.urlProtocol(self, didFailWithError: URLError(error))
                return
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: ["Content-Type": answer.type])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private var client: LiveConnectClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        return LiveConnectClient(session: URLSession(configuration: configuration),
                                 phone: .init(name: "iPhone", model: "iPhone18,2", system: "iOS 27.2"))
    }

    private func events(_ proof: PairingLink.Proof, _ answer: Stub.Answer) async -> ([ConnectEvent], ConnectFailure?) {
        Stub.answer = answer
        Stub.asked = []
        var seen: [ConnectEvent] = []
        do {
            for try await event in client.connect(PairingLink(host: "a.b", proof: proof)) { seen.append(event) }
            return (seen, nil)
        } catch {
            return (seen, error as? ConnectFailure)
        }
    }

    /// CONTRACT.md, Connect: a whole first connection.
    private let recorded = """
    event: hello
    data: {"name":"Halfwild","mac":{"name":"Sam's MacBook Air","command":"~/halfwild/halfwild"},"phone":"p_3f9a21c0","token":"<token>"}

    : keep-alive

    event: agent
    data: {"id":"codex","label":"Codex","state":"checking","access":"look","folder":"garden"}

    event: agent
    data: {"id":"codex","label":"Codex","state":"ready","access":"look","folder":"garden"}

    event: weather
    data: {"later":"apps ignore it"}

    event: status
    data: {"text":"Thinking"}

    event: delta
    data: {"markdown":"Hi Sam. The tomato bed","replace":true}

    event: delta
    data: {"markdown":"Hi Sam. The tomato bed is due for water today. Want the week's list?","replace":true}

    event: done
    data: {"id":"m_1a04","first":true,"durationMs":2100}


    """

    @Test func aWholeFirstConnection() async {
        let (events, failure) = await events(.code("9f2c4be17a0d4c6e", clientId: "key"), .init(body: recorded))
        #expect(failure == nil)
        #expect(events.count == 8)
        #expect(events.first == .answered)
        #expect(events[1] == .hello(name: "Halfwild", mac: MacInfo(name: "Sam's MacBook Air", command: "~/halfwild/halfwild"), phone: "p_3f9a21c0", token: "<token>"))
        #expect(events.last == .done(id: "m_1a04", first: true))
        var c = Connecting()
        events.forEach { c.take($0) }
        #expect(c.stage == .ready && c.reply.hasSuffix("week's list?") && c.agent?.folder == "garden" && c.agent?.access == "look")
        let asked = Stub.asked.first
        #expect(asked?.method == "POST" && asked?.path == "/app/v1/connect" && asked?.auth == nil)
        #expect(asked?.body["code"] as? String == "9f2c4be17a0d4c6e" && asked?.body["clientId"] as? String == "key")
        #expect((asked?.body["phone"] as? [String: String])?["model"] == "iPhone18,2")
        #expect(asked?.body["timeZone"] as? String == TimeZone.current.identifier)
    }

    /// A status or a piece of the hello it can't read is skipped; a hello it can't read stops it.
    @Test func anEventItCantReadIsSkipped() async {
        let odd = recorded.replacingOccurrences(of: "event: status\ndata: {\"text\":\"Thinking\"}",
                                                with: "event: status\ndata: {}\n\nevent: delta\ndata: [1]\n\nevent: agent\ndata: {}")
        let (events, failure) = await events(.token("t"), .init(body: odd))
        #expect(failure == nil && events.last == .done(id: "m_1a04", first: true))
        #expect(events.count == 7)
        #expect(await self.events(.token("t"), .init(body: "event: hello\ndata: [1]\n\n")).1 == .dropped)
    }

    @Test func aTokenGoesInTheHeaderOnly() async {
        _ = await events(.token("secret-token"), .init(body: "event: done\ndata: {\"first\":false}\n\n"))
        #expect(Stub.asked.first?.auth == "Bearer secret-token")
        #expect(Stub.asked.first?.body["code"] == nil && Stub.asked.first?.body["clientId"] == nil)
    }

    /// Every to-do call that carries a time says the phone's zone, so a day pings at 9 in the morning here. A
    /// follow-up does too: "tomorrow" is this phone's.
    @Test func aToDosTimeSaysTheZone() async throws {
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [Stub.self]
        let brain = LiveBrainClient(base: try #require(URL(string: "https://a.b/app/v1/")), token: "t", session: URLSession(configuration: settings))
        Stub.answer = .init(type: "application/json", body: "{}")
        Stub.asked = []
        let moment = ReminderMoment.time(.now)
        _ = try? await brain.createReminder(clientId: "c", title: "Water the beans", due: "2030-05-04", notes: nil)
        _ = try? await brain.patchReminder(id: "t-1", title: nil, notes: nil, nextStep: nil, due: "2030-05-04")
        _ = try? await brain.reminderLater(id: "t-1", moment: moment)
        _ = try? await brain.reopenReminder(id: "t-1", moment: nil)
        _ = try? await brain.followUp(threadID: "t_1", messageID: "m_1", moment: .tomorrow)
        #expect(Stub.asked.map(\.path) == ["", "/t-1", "/t-1/later", "/t-1/reopen"].map { "/app/v1/reminders" + $0 }
            + ["/app/v1/threads/t_1/messages/m_1/follow-up"])
        #expect(Stub.asked.allSatisfy { $0.body["timeZone"] as? String == TimeZone.current.identifier })
    }

    @Test func refusals() async {
        let code = PairingLink.Proof.code("9f2c4be17a0d4c6e", clientId: "key")
        func refused(_ status: Int, _ body: String = "") async -> ConnectFailure? {
            await events(code, .init(status: status, type: "application/json", body: body)).1
        }
        #expect(await refused(404, #"{"error":"not found"}"#) == .unknownCode)
        #expect(await refused(410, #"{"error":"This code has run out.","reason":"expired"}"#) == .refused("This code has run out.", newCode: true))
        #expect(await refused(400, #"{"error":"Connecting with a code needs a clientId."}"#) == .refused("Connecting with a code needs a clientId.", newCode: false))
        for status in [502, 503, 504, 520, 530] { #expect(await refused(status, "<html>") == .notRunning) }
        // A sign in page from the hotel isn't the Mac.
        #expect(await events(code, .init(type: "text/html", body: "<html>")).1 == .unreachable)
    }

    @Test func noWayThere() async {
        let token = PairingLink.Proof.token("t")
        #expect(await events(token, .init(error: .notConnectedToInternet)).1 == .offline)
        #expect(await events(token, .init(error: .cannotFindHost)).1 == .unreachable)
        #expect(await events(token, .init(error: .timedOut)).1 == .unreachable)
    }

    @Test func aStreamThatStopsHalfwayJustEnds() async {
        let half = recorded.components(separatedBy: "event: status")[0]
        let (events, failure) = await events(.token("t"), .init(body: half))
        #expect(failure == nil && events.count == 4)
        // The welcome asks again for one that ends before it's over.
        var c = Connecting()
        events.forEach { c.take($0) }
        #expect(!c.isOver)
    }

    @Test func healthReadsTheAgentOnItsOwn() throws {
        func health(_ extra: String) throws -> Health {
            try JSONDecoder.brain.decode(Health.self, from: Data(#"{"ok":true,"name":"Halfwild","model":"gpt-6.2-sol","now":"2026-11-10T15:30:00Z"\#(extra)}"#.utf8))
        }
        let whole = try health(#","agent":{"id":"codex","label":"Codex","state":"problem","problem":{"code":"auth","message":"No key."},"access":"look","folder":"garden"},"reads":["images"],"mac":{"name":"Sam's Mac","command":"~/halfwild/halfwild"}"#)
        #expect(whole.agent?.label == "Codex" && whole.agent?.problem?.message == "No key." && whole.mac?.name == "Sam's Mac")
        // A state from later reads as ready; an agent or a Mac it can't read is left out.
        #expect(try health(#","agent":{"id":"x","label":"X","state":"resting","problem":null}"#).agent?.state == .ready)
        let odd = try health(#","agent":"codex","mac":7"#)
        #expect(odd.ok && odd.agent == nil && odd.mac == nil)
        #expect(try health("").agent == nil)
    }
}

/// The scene going up into the island, and the words it carries.
struct HandoffTests {
    private let screen = CGSize(width: 402, height: 874)
    private let open = CGRect(x: 99, y: 14, width: 204, height: 92)
    private var handoff: Handoff {
        let origin = WelcomeStage.origin(columns: 153, screen: screen, perch: 384)
        return Handoff(screen: screen, open: open, from: origin, to: open.origin, body: CGPoint(x: 69, y: 52))
    }

    @Test func itBeginsAsTheWelcomeAndEndsAsTheIsland() {
        let first = handoff.frame(at: 0)
        #expect(first.shape == CGRect(origin: .zero, size: screen))
        #expect(abs(first.art - 8.0 / 3) < 0.0001)
        let last = handoff.frame(at: Handoff.duration)
        #expect(last == .init(shape: open, corner: 30, origin: open.origin, art: IslandAnimal.art))
        #expect(abs(IslandAnimal.art * 3 - 4) < 0.0001)
    }

    /// It only ever draws in, the wren stays inside, and the last stretch is whole pixels.
    @Test func itDrawsInWithTheWrenInside() {
        var before = handoff.frame(at: 0)
        for i in 1...120 {
            let t = Handoff.duration * Double(i) / 120
            let f = handoff.frame(at: t)
            #expect(f.shape.height <= before.shape.height + 0.001 && f.shape.width <= before.shape.width + 0.001 && f.art <= before.art + 0.0001)
            let bird = CGRect(x: f.origin.x + 55 * f.art, y: f.origin.y + 42 * f.art, width: 28 * f.art, height: 18 * f.art)
            #expect(f.shape.contains(bird))
            if t > Handoff.duration * 0.87 { #expect(abs(f.art - IslandAnimal.art) < 0.0001) }
            before = f
        }
    }

    @Test func wideAndNarrowScreensKeepTheTwigInTheSamePlace() {
        #expect(WelcomeStage.frame(for: CGSize(width: 375, height: 812)).x == 153 * WelcomeSim.art)
        let wide = WelcomeSim.cells(for: WelcomeStage.frame(for: CGSize(width: 440, height: 956)))
        #expect(CGFloat(wide.columns) * WelcomeStage.art >= 440 && wide.rows == 69)
    }

    @Test func wordsComeAFewAtATime() {
        let text = "Hi Sam.  The **tomato bed**\nis dry."
        #expect(Welcome.opening(of: text, words: 0) == "")
        #expect(Welcome.opening(of: text, words: 2) == "Hi Sam.")
        #expect(Welcome.opening(of: text, words: 5) == "Hi Sam.  The **tomato bed**")
        #expect(Welcome.opening(of: text, words: 99) == text)
        #expect(Welcome.wordEnds(in: "").isEmpty)
    }

    /// Words still to come hold their room unseen; the newest is part way in.
    @MainActor @Test func wordsToComeHoldTheirRoom() {
        let whole = InlineMarkdown.attributed("Hi **Sam**. It is dry.")
        let half = MarkdownView.fading(whole, after: 2.5)
        #expect(String(half.characters) == String(whole.characters))
        let unseen = half.runs.filter { $0.foregroundColor == .clear }.map { String(half[$0.range].characters) }.joined()
        #expect(unseen == " is dry.")
        #expect(half.runs.first?.foregroundColor == nil)
        #expect(MarkdownView.fading(whole, after: 5) == whole)
    }

    @Test func commandsAreSetApart() {
        func commands(_ words: String) -> [String] {
            let styled = CommandWords.styled(words)
            return styled.runs.filter { $0.font != nil }.map {
                String(styled[$0.range].characters).replacingOccurrences(of: "\u{2060}", with: "").replacingOccurrences(of: "\u{A0}", with: " ")
            }
        }
        // Whole on one line.
        #expect(String(CommandWords.styled("Run ./halfwild pair.").characters) == "Run ./\u{2060}halfwild\u{A0}pair.")
        #expect(String(CommandWords.styled("Run ~/halfwild/halfwild pair.").characters) == "Run ~/\u{2060}halfwild/\u{2060}halfwild\u{A0}pair.")
        // Where a line can't hold it, it wraps before its last word, and a path too long for a line anywhere.
        #expect(String(CommandWords.styled("Run ~/halfwild/halfwild agent.").characters) == "Run ~/\u{2060}halfwild/\u{2060}halfwild agent.")
        #expect(String(CommandWords.styled("Run ~/halfwild/halfwild pair.", longest: 18).characters) == "Run ~/halfwild/halfwild pair.")
        // And in words that keep one type and color.
        #expect(CommandWords.unbroken("On your Mac, run ./halfwild pair.") == "On your Mac, run ./\u{2060}halfwild\u{A0}pair.")
        #expect(CommandWords.unbroken("Nothing to run.") == "Nothing to run.")
        #expect(commands("On your Mac, run ./halfwild pair.") == ["./halfwild pair"])
        #expect(commands("Check it's awake, then run ./halfwild there.") == ["./halfwild"])
        #expect(commands("OpenAI didn't accept the key. On your Mac, run ~/halfwild/halfwild key.") == ["~/halfwild/halfwild key"])
        #expect(commands("Antigravity is signed out on your Mac. Run agy login there.").isEmpty)
    }
}
