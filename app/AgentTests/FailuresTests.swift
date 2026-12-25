import Foundation
import OSLog
import Testing
@testable import Agent

/// What the system log keeps of a failure nobody sees on screen.
@MainActor
struct FailuresTests {
    @Test func aFailureIsInTheLogWithItsWordsPrivate() async throws {
        let started = Date.now
        _ = await PushStartedActivities.retrying("the token", tries: 1) { throw BrainError.server(status: 500, message: "couldn't save \"call Sam\"") }

        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let line = try #require(store.getEntries(at: store.position(date: started), matching: NSPredicate(format: "category == 'PushStartedActivities'"))
            .compactMap { $0 as? OSLogEntryLog }.last)
        #expect(line.level == .error)
        #expect(line.composedMessage.hasPrefix("the server didn't take the token (try 1 of 1): status 500, "))
        // The server's own words are the one part marked private, at the end.
        #expect(line.formatString == "%{public}s: %{public}s, %{private}s")
    }
}
