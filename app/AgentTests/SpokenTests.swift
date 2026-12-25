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

    /// Every sign in code is said: its bars, arrows, underscores and dashes were taken for marks.
    @Test func codeKeepsItsSigns() {
        #expect(spoken("Try `git log --oneline | head -3 > my_log` first.") == "Try git log --oneline | head -3 > my_log first.")
        #expect(spoken("```sh\n# the *big* ones\nls ~/a_b | grep '^- [x](y)' > out\n```") == "# the *big* ones\nls ~/a_b | grep '^- [x](y)' > out")
        #expect(spoken("~~~yaml\n---\n- one\n1. two\n~~~\n**Done.**") == "---\n- one\n1. two\nDone.")
        #expect(spoken("Set max_retries, _then_ `**run**` it.") == "Set max_retries, then **run** it.")
        // Still coming in, with its end not here yet.
        #expect(spoken("Run:\n```sh\nnpm test | tail") == "Run:\nnpm test | tail")
    }

    /// A command fenced on one line shows as words, so it's read and quoted too, and what's around it stays.
    @Test func aCommandOnOneLineIsRead() {
        #expect(spoken("Run this:\n```npm install```\nThen open it.") == "Run this:\nnpm install\nThen open it.")
        #expect(spoken("```npm install``` first, then:\n```sh\nnpm test\n```\nDone.") == "npm install first, then:\nnpm test\nDone.")
        #expect(PlainReply.from("```npm install```") == "npm install")
        #expect(PlainReply.from("Use ```npm install``` then\n```npm test``` here") == "Use npm install then\nnpm test here")
        // A block of code is still left out of a quote.
        #expect(PlainReply.from("Run this:\n```sh\nnpm install\n```\nDone.") == "Run this:\n\nDone.")
    }

    /// Double brackets are read as they show: a link's own words, and a shell's test left alone in code.
    @Test func doubleBracketsAreReadAsTheyShow() {
        #expect(PlainReply.from("See [[Garden plan|the plan]] and [[Beans]].") == "See the plan and Beans.")
        #expect(PlainReply.from("Try `[[ -f a || -f b ]]` first.") == "Try [[ -f a || -f b ]] first.")
    }

    /// Points three levels in, and numbers with a bracket, lose their marks like the rest.
    @Test func deepPointsAreReadWithoutTheirMarks() {
        #expect(spoken("1. Soil\n    - Sieve it\n    - Water it\n2. Seeds") == "Soil\nSieve it\nWater it\nSeeds")
        #expect(spoken("- a\n   - b\n     - c") == "a\nb\nc")
        #expect(spoken("1) a\n2) b") == "a\nb")
        // A year isn't a number in a list.
        #expect(spoken("It was in\n2026. Then it rained.") == "It was in\n2026. Then it rained.")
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
