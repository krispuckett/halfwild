import Foundation
import Testing
@testable import Agent

/// What a reminder card's footer says while the server is out of reach.
@MainActor
@Suite(.serialized)
struct ReminderCardTests {
    /// Undo, then Add, with no server: while the Add waits the card reads In To-dos. Its whole footer
    /// went away.
    @Test func addAfterUndoReadsInTodosWhileItWaits() async throws {
        let suite = "reminder-card-tests-" + UUID().uuidString
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        ReminderHandover.$suite.withValue(suite) {
            @MainActor func footer() -> ReminderCard.Footer {
                ReminderCard.Footer.of("r_bins", list: [], outcome: ReminderHandover.outcome("r_bins"),
                                       putBack: ReminderHandover.putsBack("r_bins"))
            }
            #expect(footer() == .none)
            ReminderHandover.hold(.init(id: "r_bins", change: .remove))
            #expect(footer() == .removed)
            ReminderHandover.hold(.init(id: "r_bins", change: .reopen(nil)))
            #expect(footer() == .inTodos)
        }
    }

    /// Undo on the card: it says Removed the moment the to-do leaves the list. The list went first, the card
    /// drew again knowing nothing of the Undo, and lost its foot.
    @Test func undoSaysRemovedAtOnce() async throws {
        let suite = "reminder-card-tests-" + UUID().uuidString
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        await ReminderHandover.$suite.withValue(suite) {
            let model = AppModel(client: FixtureBrainClient())
            await model.refreshTodos()
            guard let todo = model.agentReminders?.first(where: \.isOpen) else { Issue.record("no to-dos"); return }
            let sent = model.changeTodo(todo.id, .remove)
            #expect(ReminderCard.Footer.of(todo.id, list: model.agentReminders, outcome: ReminderHandover.outcome(todo.id),
                                           putBack: ReminderHandover.putsBack(todo.id)) == .removed)
            #expect(await sent.value)
            #expect(ReminderHandover.pending.isEmpty)
        }
    }

    /// A to-do the agent let go or did isn't in To-dos, so its card doesn't say it is; a new name or time
    /// still does.
    @Test func aToDoFinishedDoesntSayItsInTodos() throws {
        let applied = TodoUpdateAnswer(state: .applied, reminder: nil), undone = TodoUpdateAnswer(state: .undone, reminder: nil)
        let letGo = try #require(ReminderUpdateCard.footer(.letgo, applied))
        #expect(letGo.words == "Let go" && letGo.button == "Undo" && letGo.op == .undo)
        let back = try #require(ReminderUpdateCard.footer(.letgo, undone))
        #expect(back.words == "Undone" && back.button == "Redo" && back.op == .redo)
        let done = try #require(ReminderUpdateCard.footer(.complete, applied))
        #expect(done.words == "Done" && done.button == "Undo" && done.op == .undo)
        for action in [Card.ReminderUpdate.Action.move, .rename] {
            #expect(ReminderUpdateCard.footer(action, applied)?.words == "In To-dos")
        }
        #expect(ReminderUpdateCard.footer(.letgo, nil)?.words == nil)
    }

    /// Let go by hand, a to-do has an Undo that puts it back, as one ticked Done has.
    @Test func aToDoLetGoByHandComesBack() async throws {
        let suite = "reminder-card-tests-" + UUID().uuidString
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        await ReminderHandover.$suite.withValue(suite) {
            let model = AppModel(client: FixtureBrainClient())
            await model.refreshTodos()
            for (change, words) in [(TodoChange.letgo, "Let go: "), (.done(at: .now), "Done: ")] {
                guard let todo = model.agentReminders?.first(where: \.isOpen) else { Issue.record("no to-dos"); return }
                model.changeTodo(todo.id, change)
                model.offerUndo(change == .letgo ? .letGo(todo.title, id: todo.id) : .done([todo.title], ids: [todo.id]))
                #expect(model.agentReminders?.first { $0.id == todo.id }?.isOpen != true)
                #expect(model.todoUndo?.words == words + todo.title)
                if let undo = model.todoUndo { model.takeBack(undo) }
                #expect(model.agentReminders?.first { $0.id == todo.id }?.isOpen == true)
                #expect(model.todoUndo == nil)
                // And as the server has it, once the change and its Undo have both gone, each in its own task.
                try? await Task.sleep(for: .milliseconds(50))
                for _ in 0..<100 where !ReminderHandover.pending.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
                #expect(ReminderHandover.pending.isEmpty)
                await model.refreshTodos()
                #expect(model.agentReminders?.first { $0.id == todo.id }?.isOpen == true)
            }
        }
    }

    /// A renamed or moved to-do since let go, done or taken back isn't "In To-dos", and its card says
    /// so. No button beside those words: Undo there takes back only the name or the time, and read as
    /// bringing the to-do back.
    @Test(arguments: [Card.ReminderUpdate.Action.rename, .move])
    func aChangedToDoSinceFinishedSaysSo(_ action: Card.ReminderUpdate.Action) throws {
        func footer(_ now: ReminderCard.Footer, unreached: Bool = false) -> [String?] {
            let footer = ReminderUpdateCard.footer(action, TodoUpdateAnswer(state: .applied), now: now, unreached: unreached)
            return [footer?.words, footer?.button]
        }
        for (now, words) in [(ReminderCard.Footer.letGo, "Let go"), (.done, "Done"), (.removed, "Removed")] {
            #expect(footer(now) == [words, nil])
            #expect(footer(now, unreached: true) == [words, nil])
        }
        #expect(footer(.inTodos) == ["In To-dos", "Undo"] && footer(.none) == ["In To-dos", "Undo"])
        #expect(ReminderUpdateCard.footer(action, TodoUpdateAnswer(state: .undone), now: .letGo)?.words == "Undone")
    }

    /// An Undo or Redo that didn't reach the server says so, and can be tapped again.
    @Test(arguments: [TodoUpdateAnswer.State.applied, .undone])
    func anUndoThatDidntGetThereSaysSo(_ state: TodoUpdateAnswer.State) throws {
        let answer = TodoUpdateAnswer(state: state, reminder: nil)
        let missed = try #require(ReminderUpdateCard.footer(.letgo, answer, unreached: true))
        let plain = try #require(ReminderUpdateCard.footer(.letgo, answer))
        #expect(missed.words == "Couldn't reach \(Brand.name).")
        #expect(missed.button == plain.button && missed.op == plain.op && plain.words != missed.words)
    }

    /// Each choice in a to-do's notification wears its moment's symbol.
    @Test func aMomentHasItsSymbol() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Denver"))
        func at(_ day: Int, _ hour: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour)))
        }
        let now = try at(19, 11)
        func symbol(_ date: Date) -> String { ReminderMoment.time(date).symbol(now: now, calendar: calendar) }
        #expect(symbol(try at(19, 14)) == "clock")
        #expect(symbol(try at(19, 20)) == "moon")
        #expect(symbol(try at(20, 9)) == "sunrise")
        #expect(symbol(try at(20, 15)) == "clock")
        #expect(symbol(try at(21, 9)) == "calendar")
    }

    /// The page's row is called From, and the server's label starts with it too: "From, From your chat".
    @Test func whereAToDoCameFromSaysFromOnce() {
        func from(_ label: String) -> String { TodoDetail.from(TodoOrigin(kind: "thread", label: label)) }
        #expect(from("From your chat") == "Your chat")
        #expect(from("From Garden plans") == "Garden plans")
        #expect(from("Tuesday's memo") == "Tuesday's memo")
        #expect(from("You added it") == "You added it")
        #expect(from("From") == "From")
    }
}
