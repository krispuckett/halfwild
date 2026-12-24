import Foundation
import Testing
@testable import Agent

/// What waits unsent in each thread's field.
@MainActor
struct DraftsTests {
    private func alone(_ body: @MainActor (UserDefaults) throws -> Void) throws {
        let name = "drafts-tests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    /// Words typed in one thread stay in it, and are there at the next launch.
    @Test func eachThreadKeepsItsOwn() throws {
        try alone { defaults in
            let drafts = Drafts(host: "mac.local", defaults: defaults)
            drafts.write("Rain barrels, the big", in: "messages")
            drafts.write("Pack for", in: "t1")
            #expect(drafts.words["t2"] == nil)

            let next = Drafts(host: "mac.local", defaults: defaults)
            #expect(next.words == ["messages": "Rain barrels, the big", "t1": "Pack for"])
            // Sent: nothing waits there any more.
            next.write("", in: "messages")
            #expect(Drafts(host: "mac.local", defaults: defaults).words == ["t1": "Pack for"])
        }
    }

    /// Another Mac's threads start empty, unpairing forgets them, and practice data keeps nothing.
    @Test func theyBelongToTheirServer() throws {
        try alone { defaults in
            let drafts = Drafts(host: "mac.local", defaults: defaults)
            drafts.write("Rain barrels", in: "messages")
            #expect(Drafts(host: "studio.local", defaults: defaults).words.isEmpty)
            let practice = Drafts(host: nil, defaults: defaults)
            #expect(practice.words.isEmpty)
            practice.write("Hello", in: "messages")
            #expect(practice.words == ["messages": "Hello"])
            #expect(Drafts(host: nil, defaults: defaults).words.isEmpty)
            drafts.forget()
            #expect(Drafts(host: "mac.local", defaults: defaults).words.isEmpty)
        }
    }
}
