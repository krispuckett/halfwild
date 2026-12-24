import Foundation
import UIKit
@testable import Agent

/// A server that does what a test says, one step at a time.
actor StandInClient: BrainClient {
    enum Send {
        /// Accepted, then these events.
        case answers([StreamEvent])
        /// Over at once with nothing in it, as a server that can't read the message closes it.
        case closes
        /// Never answers: the stream stays open until the app closes it.
        case hangs
        /// Accepted, and then the same.
        case accepts
        /// Accepted, then these events, and no end to it.
        case begins([StreamEvent])
        case fails(any Error & Sendable)
        /// Accepted, then these events, and the connection goes.
        case drops([StreamEvent])
    }

    private(set) var sent: [SendRequest] = []
    /// What it was asked, in order: "page <thread>", "read <thread>", "list", "health", "photo <path>".
    private(set) var log: [String] = []
    private var send = Send.answers([.done(id: "m_reply", durationMs: 10)])
    private var pages: [String: [Message]] = [:]
    /// The page before the newest, for a thread that has one.
    private var older: [String: [Message]] = [:]
    private var list: [ThreadSummary] = []
    private var pageFailure: (any Error & Sendable)?
    /// The next list or page takes this long, then answers with what was set when it was asked.
    private var listTakes: [Duration] = []
    private var pageTakes: [Duration] = []
    private var listFailures: [(any Error & Sendable)?] = []
    private var todos: [AgentReminder] = []
    /// Out of reach for everything asked of it but a send, which `send` answers.
    private var away = false
    private var awayAs = URLError.Code.cannotConnectToHost
    /// What it answers for any photo; nil, it can't be reached for one.
    private var photo: Data?
    /// Asked how it is, it says nothing at all, as a Mac asleep behind its tunnel does.
    private var silent = false
    private var features = ["todos", "threads.manage"]
    private var mac: MacInfo?
    func set(mac: MacInfo) { self.mac = mac }

    func set(send: Send) { self.send = send }
    func set(page messages: [Message], in thread: String) { pages[thread] = messages }
    func set(older messages: [Message], in thread: String) { older[thread] = messages }
    func set(pageFailure: (any Error & Sendable)?) { self.pageFailure = pageFailure }
    func set(list: [ThreadSummary]) { self.list = list }
    func set(todos: [AgentReminder]) { self.todos = todos }
    func nextList(takes: Duration, failure: (any Error & Sendable)? = nil) {
        listTakes.append(takes)
        listFailures.append(failure)
    }
    func nextPage(takes: Duration) { pageTakes.append(takes) }
    func set(away: Bool, as code: URLError.Code = .cannotConnectToHost) { self.away = away; awayAs = code }
    func set(silent: Bool) { self.silent = silent }
    func set(photo: Data?) { self.photo = photo }
    func set(features: [String]) { self.features = features }
    func forgetLog() { log = [] }

    func health() async throws -> Health {
        log.append("health")
        if silent { try await Task.sleep(for: .seconds(600)) }
        if away { throw URLError(awayAs) }
        var health = Health(ok: true, name: "Halfwild", model: "fake", now: .now, features: features)
        health.mac = mac
        return health
    }

    func threads() async throws -> [ThreadSummary] {
        log.append("list")
        if away { throw URLError(awayAs) }
        let now = list
        if !listTakes.isEmpty {
            let failure = listFailures.removeFirst()
            try await Task.sleep(for: listTakes.removeFirst())
            if let failure { throw failure }
        }
        return now
    }

    func messages(threadID: String, before: String?, limit: Int) async throws -> MessagePage {
        log.append("page \(threadID)")
        if let pageFailure { throw pageFailure }
        if away { throw URLError(awayAs) }
        let now = pages[threadID] ?? []
        if !pageTakes.isEmpty { try await Task.sleep(for: pageTakes.removeFirst()) }
        if before != nil { return MessagePage(messages: older[threadID] ?? [], before: nil) }
        return MessagePage(messages: now, before: older[threadID] == nil ? nil : now.first?.id)
    }

    func markRead(threadID: String) async throws { log.append("read \(threadID)") }
    func markUnseen(threadID: String, message: String?) async throws -> Int { 1 }

    private func arrived(_ request: SendRequest) -> Send {
        sent.append(request)
        return send
    }

    nonisolated func send(_ request: SendRequest, threadID: String) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                switch await self.arrived(request) {
                case .answers(let events):
                    continuation.yield(.accepted(id: "m_\(request.clientId)"))
                    for event in events { continuation.yield(event) }
                    continuation.finish()
                case .accepts:
                    continuation.yield(.accepted(id: "m_\(request.clientId)"))
                    try? await Task.sleep(for: .seconds(600))
                case .begins(let events):
                    continuation.yield(.accepted(id: "m_\(request.clientId)"))
                    for event in events { continuation.yield(event) }
                    try? await Task.sleep(for: .seconds(600))
                case .closes:
                    continuation.finish()
                case .hangs:
                    try? await Task.sleep(for: .seconds(600))
                case .drops(let events):
                    continuation.yield(.accepted(id: "m_\(request.clientId)"))
                    for event in events { continuation.yield(event) }
                    continuation.finish(throwing: URLError(.networkConnectionLost))
                case .fails(let error):
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func reminders() async throws -> [AgentReminder] {
        log.append("todos")
        let now = todos
        if !listTakes.isEmpty {
            _ = listFailures.removeFirst()
            try await Task.sleep(for: listTakes.removeFirst())
        }
        return now
    }

    func createThread(title: String?) async throws -> ThreadSummary { throw away ? URLError(awayAs) : BrainError.notFound }
    func updateThread(id: String, patch: ThreadPatch) async throws -> ThreadSummary { throw BrainError.notFound }
    func react(threadID: String, messageID: String, reaction: String?) async throws { throw BrainError.notFound }
    func branch(threadID: String, messageID: String) async throws -> ThreadSummary { throw BrainError.notFound }
    func stop(threadID: String, clientId: String) async throws -> Bool { true }
    func searchMessages(_ query: String, limit: Int) async throws -> [MessageHit] { [] }
    func attachment(path: String) async throws -> Data {
        log.append("photo \(path)")
        guard let photo else { throw URLError(.cannotConnectToHost) }
        return photo
    }
    func uploadAudio(clientID: String, file: URL) async throws -> String { "ref" }
    func speak(text: String) async throws -> Data { throw BrainError.notFound }
    func registerActivity(token: String, clientId: String) async throws {}
    func registerStartToken(_ token: String) async throws {}
}

/// Waits for `ready`, a hundredth of a second at a time and three seconds at most.
@MainActor
func until(_ ready: () async -> Bool) async {
    for _ in 0..<300 {
        if await ready() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

/// A folder of its own for what a test keeps on the phone.
func scratchFolder() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "tests-\(UUID().uuidString)", directoryHint: .isDirectory)
}
