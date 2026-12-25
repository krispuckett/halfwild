import Foundation
import os

/// URLSession against the server's `/app/v1/` routes with a Keychain bearer token.
/// Written to the contract (CONTRACT.md).
struct LiveBrainClient: BrainClient {
    static let tokenAccount = "brain.token"
    static let hostKey = "brain.host"

    let base: URL
    let token: String
    var session: URLSession = .shared
    /// Told as a send's body goes.
    var upload: UploadWatch?

    /// The server as its pairing link names it, with the port when it has one. The share sheet got the
    /// name alone from each launch, and every share to a server on a port of its own failed.
    var host: String? { base.host().map { name in base.port.map { "\(name):\($0)" } ?? name } }

    /// The paired client, or nil before pairing.
    static func paired() -> LiveBrainClient? {
        guard let token = Keychain.load(account: tokenAccount),
              let host = UserDefaults.standard.string(forKey: hostKey),
              let base = URL(string: "https://\(host)/app/v1/") else { return nil }
        return LiveBrainClient(base: base, token: token)
    }

    /// The pairing as the Share extension sees it: only what the app shared.
    static func sharedPairing() -> LiveBrainClient? {
        guard let token = Keychain.load(account: tokenAccount, group: Keychain.sharedGroup),
              let host = Keychain.load(account: Keychain.hostAccount, group: Keychain.sharedGroup),
              let base = URL(string: "https://\(host)/app/v1/") else { return nil }
        return LiveBrainClient(base: base, token: token)
    }

    // MARK: Routes

    func health() async throws -> Health {
        try await get("health")
    }

    /// The phone is unpairing: the server forgets its token and its pushes.
    func disconnect() async throws {
        var request = try makeRequest("connect", method: "DELETE")
        request.timeoutInterval = 20
        _ = try await data(for: request)
    }

    func threads() async throws -> [ThreadSummary] {
        let list: ThreadList = try await get("threads")
        return list.threads
    }

    func createThread(title: String?) async throws -> ThreadSummary {
        try await send("threads", method: "POST", body: NewThreadRequest(title: title))
    }

    func updateThread(id: String, patch: ThreadPatch) async throws -> ThreadSummary {
        try await send("threads/\(id)", method: "PATCH", body: patch)
    }

    func markRead(threadID: String) async throws {
        let request = try makeRequest("threads/\(threadID)/read", method: "POST")
        _ = try await data(for: request)
    }

    func markUnseen(threadID: String, message: String?) async throws -> Int {
        struct Reply: Decodable { let badge: Int? }
        var request = try makeRequest("threads/\(threadID)/unseen", method: "POST")
        if let message {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["message": message])
        }
        let body = try await data(for: request)
        return (try? JSONDecoder().decode(Reply.self, from: body))?.badge ?? 1
    }

    // MARK: Watching the agent work

    func react(threadID: String, messageID: String, reaction: String?) async throws {
        let _: Message = try await send("threads/\(threadID)/messages/\(messageID)/reaction", method: "PUT",
                                        body: ReactionRequest(reaction: reaction))
    }

    func branch(threadID: String, messageID: String) async throws -> ThreadSummary {
        try await send("threads/\(threadID)/messages/\(messageID)/branch", method: "POST", body: [String: String]())
    }

    // MARK: Message actions

    func move(threadID: String, messageID: String, to: String) async throws -> MoveResult {
        try await send("threads/\(threadID)/messages/\(messageID)/move", method: "POST", body: ["to": to])
    }

    func moveMessages(threadID: String, messageIDs: [String], to: String) async throws -> MoveResult {
        struct Body: Encodable { let ids: [String]; let to: String }
        var request = try makeRequest("threads/\(threadID)/messages/move", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder.brain.encode(Body(ids: messageIDs, to: to))
        let (data, response) = try await session.data(for: request)
        // Refused for one message (its answer still coming, or gone): which one, and why.
        if (response as? HTTPURLResponse)?.statusCode == 409, let blocked = try? JSONDecoder().decode(MoveBlocked.self, from: data) {
            throw blocked
        }
        try await check(response, body: data)
        return try JSONDecoder.brain.decode(MoveResult.self, from: data)
    }

    func undoMove(threadID: String, markerID: String) async throws -> [Message] {
        struct Back: Decodable { let messages: [Message] }
        let back: Back = try await send("threads/\(threadID)/messages/\(markerID)/unmove", method: "POST", body: [String: String]())
        return back.messages
    }

    func followUp(threadID: String, messageID: String, moment: FollowUpMoment) async throws -> Message.FollowUp {
        struct Booked: Decodable { let followUp: Message.FollowUp }
        let booked: Booked = try await send("threads/\(threadID)/messages/\(messageID)/follow-up", method: "POST",
                                            body: ["moment": moment.rawValue, "timeZone": TimeZone.current.identifier])
        return booked.followUp
    }

    func cancelFollowUp(threadID: String, messageID: String) async throws {
        let request = try makeRequest("threads/\(threadID)/messages/\(messageID)/follow-up", method: "DELETE")
        _ = try await data(for: request)
    }

    func messages(threadID: String, before: String?, limit: Int) async throws -> MessagePage {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let before { query.append(URLQueryItem(name: "before", value: before)) }
        return try await get("threads/\(threadID)/messages", query: query)
    }

    func send(_ body: SendRequest, threadID: String) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = try makeRequest("threads/\(threadID)/messages", method: "POST")
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    request.httpBody = try JSONEncoder.brain.encode(body.sent())
                    request.timeoutInterval = 600
                    let (bytes, response) = try await session.bytes(for: request, delegate: upload)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        // A refusal (a 413) says why in its short body; read it before throwing.
                        var body = Data()
                        for try await byte in bytes {
                            body.append(byte)
                            if body.count >= 4096 { break }
                        }
                        try await check(response, body: body)
                    }
                    try await check(response)
                    var splitter = SSELineSplitter()
                    var parser = SSEParser()
                    // One SSE event can hold more than one.
                    for try await byte in bytes {
                        guard let line = splitter.push(byte) else { continue }
                        if let raw = parser.feed(line) {
                            for event in Self.events(in: raw) { continuation.yield(event) }
                        }
                    }
                    if let line = splitter.finish(), let raw = parser.feed(line) {
                        for event in Self.events(in: raw) { continuation.yield(event) }
                    }
                    if let raw = parser.flush() {
                        for event in Self.events(in: raw) { continuation.yield(event) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func stop(threadID: String, clientId: String) async throws -> Bool {
        struct Body: Encodable { let clientId: String }
        struct Stopped: Decodable { let stopped: Bool }
        let result: Stopped = try await send("threads/\(threadID)/stop", method: "POST", body: Body(clientId: clientId))
        return result.stopped
    }

    func searchMessages(_ query: String, limit: Int) async throws -> [MessageHit] {
        let response: MessageSearchResponse = try await get("search/messages", query: [
            URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: String(limit)),
        ])
        return response.hits
    }

    /// The phone's APNs token, for replies that land after the app went away, and the zone it's in, for
    /// the to-dos that ping in the morning.
    func registerDevice(apnsToken: String, timeZone: String?) async throws {
        struct Done: Decodable { let ok: Bool }
        let _: Done = try await send("devices", method: "POST", body: ["apnsToken": apnsToken, "timeZone": timeZone].compactMapValues { $0 })
    }

    func attachment(path: String) async throws -> Data {
        // Paths are absolute ("/app/v1/attachments/…"), so they resolve against the host.
        guard path.hasPrefix("/app/v1/attachments/") || path.hasPrefix("/app/v1/uploads/"),
              let url = URL(string: path, relativeTo: base)?.absoluteURL
        else { throw BrainError.badResponse }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        // A long voice memo is several megabytes (30 seconds cut them off).
        request.timeoutInterval = 120
        return try await data(for: request)
    }

    func uploadAudio(clientID: String, file: URL) async throws -> String {
        var request = try makeRequest("uploads/audio", method: "POST", query: [
            URLQueryItem(name: "clientId", value: clientID),
            URLQueryItem(name: "ext", value: file.pathExtension.lowercased()),
        ])
        request.setValue(file.pathExtension.lowercased() == "caf" ? "audio/x-caf" : "audio/mp4", forHTTPHeaderField: "Content-Type")
        // A half hour over a slow connection takes a while; the file, not JSON, so no base64.
        request.timeoutInterval = 300
        let (data, response) = try await session.upload(for: request, fromFile: file)
        try await check(response, body: data)
        struct Uploaded: Decodable { let ref: String }
        return try JSONDecoder().decode(Uploaded.self, from: data).ref
    }

    func registerActivity(token: String, clientId: String) async throws {
        struct Body: Encodable { let token: String; let clientId: String }
        struct Ok: Decodable { let ok: Bool }
        _ = try await send("activities", method: "POST", body: Body(token: token, clientId: clientId)) as Ok
    }

    func endActivity(clientId: String) async throws {
        struct Ok: Decodable { let ok: Bool }
        let request = try makeRequest("activities/\(clientId)/end", method: "POST")
        _ = try JSONDecoder.brain.decode(Ok.self, from: try await data(for: request))
    }

    func registerStartToken(_ token: String) async throws {
        var request = try makeRequest("activities/start-token", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder.brain.encode(["token": token])
        // Only the status matters; nothing in the answer is needed.
        _ = try await data(for: request)
    }

    private func post<B: Encodable>(_ path: String, body: B, timeout: TimeInterval? = nil) async throws -> Data {
        var request = try makeRequest(path, method: "POST")
        if let timeout { request.timeoutInterval = timeout }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder.brain.encode(body)
        return try await data(for: request)
    }

    // MARK: Reminders

    func reminders() async throws -> [AgentReminder] {
        let response: RemindersResponse = try await get("reminders")
        return response.reminders
    }

    func reminderDone(id: String) async throws -> AgentReminder? {
        try await postReminder(id, "done", body: [String: String]())
    }

    func reminderLater(id: String, moment: ReminderMoment) async throws -> AgentReminder? {
        struct Body: Encodable { let moment: ReminderMoment; let timeZone = TimeZone.current.identifier }
        return try await postReminder(id, "later", body: Body(moment: moment))
    }

    func removeReminder(id: String) async throws {
        _ = try await postReminder(id, "remove", body: [String: String]())
    }

    func stopReminder(id: String) async throws {
        _ = try await postReminder(id, "stop", body: [String: String]())
    }

    // To-dos on the agent's own list. The phone's zone goes with each time, so a day with none pings at
    // 9 in the morning here, with the Mac somewhere else.

    func createReminder(clientId: String, title: String, due: String?, notes: String?) async throws -> AgentReminder? {
        struct Body: Encodable {
            let clientId: String, title: String
            let due: String?, notes: String?
            let timeZone = TimeZone.current.identifier
        }
        let body = Body(clientId: clientId, title: title, due: due, notes: notes)
        return try await postReminder(path: "reminders", method: "POST", body: body)
    }

    func reopenReminder(id: String, moment: ReminderMoment?) async throws -> AgentReminder? {
        struct Body: Encodable { let moment: ReminderMoment?; let timeZone = TimeZone.current.identifier }
        return try await postReminder(id, "reopen", body: Body(moment: moment))
    }

    func letGoReminder(id: String) async throws -> AgentReminder? {
        try await postReminder(id, "letgo", body: [String: String]())
    }

    func patchReminder(id: String, title: String?, notes: String?, nextStep: String?, due: String?) async throws
        -> AgentReminder? {
        struct Body: Encodable {
            let title: String?, notes: String?, nextStep: String?, due: String?
            let timeZone = TimeZone.current.identifier
        }
        return try await postReminder(path: Self.reminderPath(id, nil), method: "PATCH",
                                      body: Body(title: title, notes: notes, nextStep: nextStep, due: due))
    }

    func reminderUpdate(card: Card.ReminderUpdate, op: TodoUpdateOp) async throws -> TodoUpdateAnswer {
        struct Body: Encodable { let card: Card; let op: TodoUpdateOp; let timeZone = TimeZone.current.identifier }
        return try await send("reminders/update", method: "POST", body: Body(card: .reminderUpdate(card), op: op), timeout: 20)
    }

    /// From a notification's buttons too, inside the background time an action gets: the id
    /// encoded whole (appending(path:) would encode it twice).
    private func postReminder<B: Encodable>(_ id: String, _ verb: String, body: B) async throws -> AgentReminder? {
        try await postReminder(path: Self.reminderPath(id, verb), method: "POST", body: body)
    }

    private func postReminder<B: Encodable>(path: String, method: String, body: B) async throws -> AgentReminder? {
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL else { throw BrainError.badResponse }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder.brain.encode(body)
        let data = try await data(for: request)
        return (try? JSONDecoder.brain.decode(ReminderAnswer.self, from: data))?.reminder
    }

    /// "reminders/<id>/<verb>", the id encoded whole; "reminders/<id>" without a verb (PATCH).
    static func reminderPath(_ id: String, _ verb: String?) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return "reminders/" + (id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id) + (verb.map { "/" + $0 } ?? "")
    }

    func speak(text: String) async throws -> Data {
        var request = try makeRequest("speak", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder.brain.encode(["text": text])
        // The server's speech takes a few seconds for a long reply.
        request.timeoutInterval = 60
        return try await data(for: request)
    }

    // MARK: Plumbing

    /// What one SSE event holds. One the app can't read (a field missing, a body of another shape) is
    /// left out with a line in the log, and the reply goes on: thrown, it ended the whole reply as a
    /// dropped connection.
    static func events(in raw: SSEParser.RawEvent) -> [StreamEvent] {
        do {
            return try StreamEvent.decodeAll(event: raw.event, data: Data(raw.data.utf8))
        } catch {
            skipped(raw.event, error)
            return []
        }
    }

    /// The event's name for anyone to read; the error stays private, since it can quote the reply.
    static func skipped(_ event: String, _ error: Error) {
        Logger(subsystem: Brand.appID, category: "stream")
            .error("Skipped a \(event, privacy: .public) event the app couldn't read: \(String(describing: error), privacy: .private)")
    }

    private func makeRequest(_ path: String, method: String = "GET", query: [URLQueryItem] = []) throws -> URLRequest {
        guard var components = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false)
        else { throw BrainError.badResponse }
        if !query.isEmpty {
            components.queryItems = query
            // URLComponents leaves "+" alone, and Express reads it as a space.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw BrainError.badResponse }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        let request = try makeRequest(path, query: query)
        return try JSONDecoder.brain.decode(T.self, from: try await data(for: request))
    }

    private func send<T: Decodable, B: Encodable>(_ path: String, method: String, body: B,
                                                  timeout: TimeInterval? = nil) async throws -> T {
        var request = try makeRequest(path, method: method)
        if let timeout { request.timeoutInterval = timeout }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder.brain.encode(body)
        return try JSONDecoder.brain.decode(T.self, from: try await data(for: request))
    }

    private func data(for request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        try await check(response, body: data)
        return data
    }

    private func check(_ response: URLResponse, body: Data? = nil) async throws {
        guard let http = response as? HTTPURLResponse else { throw BrainError.badResponse }
        switch http.statusCode {
        case 200..<300: return
        case 401: throw BrainError.unauthorized
        // A bad token also returns 404 by design, so the routes stay invisible. A 403 is never
        // the token: it's the server refusing a page or a name (its write guard), with its reason,
        // and falls through to `.server(403, reason)`.
        case 404: throw try await knowsPhone(asked: http.url) ? BrainError.notFound : BrainError.unauthorized
        default:
            // The server's `{error}` says what was wrong better than the bare status.
            struct Reason: Decodable { let error: String }
            let reason = body.flatMap { try? JSONDecoder().decode(Reason.self, from: $0) }?.error
            throw BrainError.server(status: http.statusCode, message: reason)
        }
    }

    /// Whether a 404 was only about what was asked. Every server has the thread list, so a 404 for
    /// that too is the token: the Mac let this phone go (CONTRACT.md, the 404 rule). With no way to ask,
    /// it throws that instead, so what was asked waits.
    private func knowsPhone(asked: URL?) async throws -> Bool {
        let list = try makeRequest("threads")
        guard asked?.path() != list.url?.path() else { return false }
        let (_, response) = try await session.data(for: list)
        return ![401, 404].contains((response as? HTTPURLResponse)?.statusCode)
    }
}
