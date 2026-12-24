import Foundation
@testable import Agent

/// A server that takes a memo's audio, never answers a send, and stops what it's asked to.
struct QuietServer: BrainClient {
    /// The upload never lands either.
    var uploads = true

    func health() async throws -> Health { throw BrainError.badResponse }
    func threads() async throws -> [ThreadSummary] { [] }
    func createThread(title: String?) async throws -> ThreadSummary { throw BrainError.badResponse }
    func updateThread(id: String, patch: ThreadPatch) async throws -> ThreadSummary { throw BrainError.badResponse }
    func markRead(threadID: String) async throws {}
    func markUnseen(threadID: String, message: String?) async throws -> Int { 0 }
    func messages(threadID: String, before: String?, limit: Int) async throws -> MessagePage { MessagePage(messages: [], before: nil) }
    func send(_ request: SendRequest, threadID: String) -> AsyncThrowingStream<StreamEvent, Error> { AsyncThrowingStream { _ in } }
    func react(threadID: String, messageID: String, reaction: String?) async throws {}
    func branch(threadID: String, messageID: String) async throws -> ThreadSummary { throw BrainError.badResponse }
    func stop(threadID: String, clientId: String) async throws -> Bool { true }
    func searchMessages(_ query: String, limit: Int) async throws -> [MessageHit] { [] }
    func attachment(path: String) async throws -> Data { throw BrainError.notFound }
    func uploadAudio(clientID: String, file: URL) async throws -> String {
        if !uploads { try await Task.sleep(for: .seconds(60)) }
        return "/app/v1/uploads/\(clientID)-memo.m4a"
    }
    func speak(text: String) async throws -> Data { throw BrainError.notFound }
    func registerActivity(token: String, clientId: String) async throws {}
    func registerStartToken(_ token: String) async throws {}
}
