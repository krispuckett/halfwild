import Foundation
import Testing
@testable import Agent

/// What VoiceOver reads for a reply.
struct SpokenTests {
    private func spoken(_ markdown: String) -> String {
        MessageQuote.spoken(Message(id: "m1", role: .agent, via: .app, at: .now, markdown: markdown))
    }

    /// Its words, with no asterisks, link addresses or table bars, and its code still said.
    @Test func aReplyIsReadAsWords() {
        #expect(spoken("**Buy two.** The [guide](https://example.com/rain-barrels) has both sizes.")
                == "Buy two. The guide has both sizes.")
        let table = spoken("| Size | Price |\n|---|:---:|\n| Small | $90 |")
        #expect(!table.contains("|") && !table.contains("-"))
        #expect(table.contains("Small $90"))
        #expect(spoken("Run this:\n\n```sh\n./halfwild doctor\n```") == "Run this:\n./halfwild doctor")
    }

    /// Where a message was branched or moved from is said, as it shows: yours in its own words, and the
    /// agent's with how long it took.
    @MainActor @Test func whereAMessageCameFromIsSaid() {
        var message = Message(id: "m3", role: .person, via: .app, at: .now, text: "Which one?")
        message.branchedFrom = .init(threadId: AppModel.messagesThreadID, title: "Messages")
        #expect(PersonBubble(message: message, rowID: "m3", via: nil).spoken == "You, branched from \(Brand.name): Which one?")
        message.branchedFrom = nil
        message.movedFrom = .init(threadId: "t_1", title: "Garden")
        #expect(PersonBubble(message: message, rowID: "m3", via: nil).spoken == "You, moved from Garden: Which one?")
        #expect(PersonBubble(message: message, rowID: "m3", via: nil, showsMovedFrom: false).spoken == "You: Which one?")

        var turn = Turn()
        turn.steps = [.init(text: "Reading", tool: nil, at: .now)]
        turn.phase = .done(durationMs: 3000)
        #expect(StatusTrail(turn: turn, hasText: true, lead: "\(Brand.name), branched from Garden").spoken
                == "\(Brand.name), branched from Garden, 3 seconds, 1 step")
        #expect(StatusTrail(turn: turn, hasText: true, lead: Brand.name).spoken == "Worked for 3 seconds, 1 step")
    }

    @MainActor private func yours(_ text: String, photos: Int) -> PersonBubble {
        PersonBubble(message: Message(id: "m2", role: .person, via: .app, at: .now, text: text,
                                      images: (0..<photos).map { "/app/v1/uploads/\($0).jpg" }), rowID: "m2", via: nil)
    }

    /// A message of only photos says how many, and one with words says both. It was read as "You:" and
    /// nothing, and so was one still waiting to go.
    @MainActor @Test func yourPhotosAreSaid() {
        #expect(yours("", photos: 1).spoken == "You: 1 photo")
        #expect(yours("Which one?", photos: 3).spoken == "You: 3 photos, Which one?")
        #expect(yours("Which one?", photos: 0).spoken == "You: Which one?")
        let photo = PendingAttachment(kind: .photo(jpeg: Data()), preview: nil)
        let file = PendingAttachment(kind: .file(name: "plan.pdf", data: Data()), preview: nil)
        #expect(QueuedBubble(item: QueuedMessage(text: "", attachments: [photo]), cancel: {}).spoken == "Queued: 1 photo")
        #expect(QueuedBubble(item: QueuedMessage(text: "Look", attachments: [photo, photo, file]), cancel: {}).spoken
                == "Queued: 2 photos, 1 file, Look")
    }
}
