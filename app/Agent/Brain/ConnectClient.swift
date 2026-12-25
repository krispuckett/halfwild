import Foundation

/// A pairing link, read (CONTRACT.md, Pairing): the Mac's address, and what proves the phone was
/// asked in.
struct PairingLink: Equatable, Sendable {
    enum Proof: Equatable, Sendable {
        /// The one time code from the link, with the retry key made once for the link: the same pair
        /// asked again gets this phone back in after a lost connection.
        case code(String, clientId: String)
        /// The phone's own token, or the shared one an older link carries.
        case token(String)
    }

    let host: String
    var proof: Proof

    /// `\(Brand.scheme)://pair?host=example.com&code=<code>`, or the older `&token=<token>`. With
    /// both, the code wins. Nil for anything else.
    init?(_ raw: String) {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == Brand.scheme, url.host() == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let host = items.first(where: { $0.name == "host" })?.value.flatMap(Self.host)
        else { return nil }
        if let code = items.first(where: { $0.name == "code" })?.value, Self.isCode(code) {
            proof = .code(code, clientId: UUID().uuidString)
        } else if let token = items.first(where: { $0.name == "token" })?.value, token.count >= 32 {
            proof = .token(token)
        } else {
            return nil
        }
        self.host = host
    }

    init(host: String, proof: Proof) {
        self.host = host
        self.proof = proof
    }

    /// The same link opened again: a second read of a code makes another retry key, which the server
    /// would take for another phone.
    func isSame(as other: PairingLink) -> Bool {
        guard host == other.host else { return false }
        switch (proof, other.proof) {
        case (.code(let a, _), .code(let b, _)): return a == b
        case (.token(let a), .token(let b)): return a == b
        default: return false
        }
    }

    /// A link's host as the app keeps it: a tunnel address pasted whole
    /// (`https://name.example.com/`) loses its scheme and trailing slash. Nil for anything that
    /// still isn't a bare host, such as one with a path.
    static func host(_ raw: String) -> String? {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for scheme in ["https://", "http://"] where host.lowercased().hasPrefix(scheme) {
            host.removeFirst(scheme.count)
        }
        while host.hasSuffix("/") { host.removeLast() }
        guard !host.isEmpty, !host.contains("/"), !host.contains(" ") else { return nil }
        return host
    }

    private static func isCode(_ code: String) -> Bool {
        code.count >= 16 && code.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// The server's routes.
    var base: URL? { URL(string: "https://\(host)/app/v1/") }
}

/// What the server says while a phone connects (CONTRACT.md, Connect).
enum ConnectEvent: Equatable, Sendable {
    /// The answer's 200: a server is there and knows the link.
    case answered
    /// The phone is paired. `token` only when a code was traded for it.
    case hello(name: String, mac: MacInfo?, phone: String?, token: String?)
    /// The free check: `checking`, then `ready`.
    case agent(AgentInfo)
    case status(String)
    case delta(markdown: String, replace: Bool)
    /// `first`: the hello is stored in the home thread. False when it already holds a conversation.
    case done(id: String?, first: Bool)
    /// The agent can't answer, in the server's own words. The phone stays paired.
    case error(code: String?, message: String)

    /// One of the stream's events; nil for one the app doesn't know.
    static func decode(event: String, data: Data) throws -> ConnectEvent? {
        struct Hello: Decodable { let name: String?; let mac: MacInfo?; let phone: String?; let token: String? }
        struct Status: Decodable { let text: String }
        struct Delta: Decodable { let markdown: String; let replace: Bool? }
        struct Done: Decodable { let id: String?; let first: Bool? }
        struct Failure: Decodable { let code: String?; let message: String }
        let decoder = JSONDecoder()
        switch event {
        case "hello":
            let hello = try decoder.decode(Hello.self, from: data)
            return .hello(name: hello.name ?? Brand.name, mac: hello.mac, phone: hello.phone, token: hello.token)
        case "agent": return .agent(try decoder.decode(AgentInfo.self, from: data))
        case "status": return .status(try decoder.decode(Status.self, from: data).text)
        case "delta":
            let delta = try decoder.decode(Delta.self, from: data)
            return .delta(markdown: delta.markdown, replace: delta.replace ?? false)
        case "done":
            let done = try decoder.decode(Done.self, from: data)
            return .done(id: done.id, first: done.first ?? false)
        case "error":
            let failure = try decoder.decode(Failure.self, from: data)
            return .error(code: failure.code, message: failure.message)
        default: return nil
        }
    }
}

/// Why a connection didn't open, or stopped.
enum ConnectFailure: Error, Equatable, Sendable {
    /// Not a pairing link at all.
    case badLink
    /// No network on the phone.
    case offline
    /// Nothing answered.
    case unreachable
    /// The tunnel answered for a server that isn't running.
    case notRunning
    /// 404: a server is there, and it doesn't know the code or the token.
    case unknownCode
    /// The server's own words. `newCode`: the code ran out or was used, so only a new one helps.
    case refused(String, newCode: Bool)
    /// The stream ended before it was done.
    case dropped
    /// The answer opened, and no hello came through it.
    case quiet
    /// The token wouldn't go into the Keychain.
    case notSaved
}

protocol ConnectClient: Sendable {
    /// `POST connect`: the first event is `answered`, then the server's own.
    func connect(_ link: PairingLink) -> AsyncThrowingStream<ConnectEvent, Error>
    /// Whether a server that has no `connect` answers to this token (an older server); throws when
    /// it doesn't.
    func health(_ link: PairingLink) async throws -> Health
}

struct LiveConnectClient: ConnectClient {
    var session: URLSession = .shared
    /// How long the first answer may take: it's sent at once, so a Mac that is there answers well
    /// inside this.
    var patience: Duration = .seconds(15)

    /// What `./halfwild phones` calls this phone.
    struct Phone: Encodable, Sendable {
        let name: String, model: String, system: String
    }
    var phone: Phone?

    func connect(_ link: PairingLink) -> AsyncThrowingStream<ConnectEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var answered = false
                do {
                    let (bytes, response) = try await opened(try request(link))
                    guard let http = response as? HTTPURLResponse else { throw ConnectFailure.unreachable }
                    guard http.statusCode == 200 else {
                        var body = Data()
                        for try await byte in bytes {
                            body.append(byte)
                            if body.count >= 4096 { break }
                        }
                        throw Self.refusal(status: http.statusCode, body: body)
                    }
                    // A page from something else on the way (a hotel's sign in) isn't the server.
                    guard http.mimeType == "text/event-stream" else { throw ConnectFailure.unreachable }
                    answered = true
                    continuation.yield(.answered)
                    var splitter = SSELineSplitter()
                    var parser = SSEParser()
                    func take(_ raw: SSEParser.RawEvent?) throws {
                        guard let raw else { return }
                        do {
                            guard let event = try ConnectEvent.decode(event: raw.event, data: Data(raw.data.utf8)) else { return }
                            continuation.yield(event)
                        } catch where ["agent", "status", "delta"].contains(raw.event) {
                            // One of these it can't read is left out. The rest it can't do without.
                            LiveBrainClient.skipped(raw.event, error)
                        }
                    }
                    for try await byte in bytes {
                        guard let line = splitter.push(byte) else { continue }
                        try take(parser.feed(line))
                    }
                    if let line = splitter.finish() { try take(parser.feed(line)) }
                    try take(parser.flush())
                    continuation.finish()
                } catch {
                    // Lost after the answer came, the line dropped: worth asking again.
                    let failure = Self.failure(for: error)
                    continuation.finish(throwing: answered && failure is ConnectFailure ? ConnectFailure.dropped : failure)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func health(_ link: PairingLink) async throws -> Health {
        guard let base = link.base, case .token(let token) = link.proof else { throw ConnectFailure.unknownCode }
        var client = LiveBrainClient(base: base, token: token)
        client.session = session
        do {
            return try await client.health()
        } catch BrainError.notFound, BrainError.unauthorized {
            throw ConnectFailure.unknownCode
        } catch {
            throw Self.failure(for: error)
        }
    }

    /// The request, answered within `patience` or given up on.
    private func opened(_ request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        let session = session, patience = patience
        return try await withThrowingTaskGroup(of: (URLSession.AsyncBytes, URLResponse).self) { group in
            group.addTask { try await session.bytes(for: request) }
            group.addTask {
                try await Task.sleep(for: patience)
                throw ConnectFailure.unreachable
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw ConnectFailure.unreachable }
            return first
        }
    }

    func request(_ link: PairingLink) throws -> URLRequest {
        // The zone's name, so the hello knows whether it's morning here.
        struct Body: Encodable { var code: String?, clientId: String?, phone: Phone?, timeZone = TimeZone.current.identifier }
        guard let base = link.base else { throw ConnectFailure.badLink }
        var request = URLRequest(url: base.appending(path: "connect"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        // The server sends a keep-alive long before this.
        request.timeoutInterval = 90
        var body = Body(phone: phone)
        switch link.proof {
        case .code(let code, let clientId):
            body.code = code
            body.clientId = clientId
        case .token(let token):
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    static func refusal(status: Int, body: Data) -> ConnectFailure {
        struct Reason: Decodable { let error: String }
        if status == 404 { return .unknownCode }
        if let words = try? JSONDecoder().decode(Reason.self, from: body).error { return .refused(words, newCode: status == 410) }
        if [502, 503, 504].contains(status) || (520...530).contains(status) { return .notRunning }
        return .refused("Your Mac answered with an error (\(status)).", newCode: false)
    }

    static func failure(for error: Error) -> Error {
        if error is ConnectFailure || error is CancellationError { return error }
        switch Reach.down(for: error) {
        case .offline: return ConnectFailure.offline
        case .unreachable where error is URLError: return ConnectFailure.unreachable
        case .unreachable: return ConnectFailure.notRunning
        default: break
        }
        if (error as? URLError)?.code == .cancelled { return CancellationError() }
        if error is URLError { return ConnectFailure.unreachable }
        return ConnectFailure.dropped
    }
}
