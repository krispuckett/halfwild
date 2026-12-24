import Foundation
import SwiftUI

// The reminders contract on the phone. The server's list is the To-dos page's whole list:
// Done, Later, a catch's Undo and Stop change it alone, through AppModel.changeTodo.

extension AppModel {
    /// GET /reminders, from the server only: assigned with animations off, only when it
    /// changed, with what waits in the outbox made on it, and kept on the phone (todos.json)
    /// so the tab draws offline. A 404 is an older server: nil. Any other failure keeps what
    /// was there. An answer from before another pairing, or older than the list in, is dropped.
    func refreshAgentReminders() async {
        guard has(.todos) else { return }
        let ask = todoLists.ask(), paired = generation
        do {
            let fresh = try await client.reminders()
            guard paired == generation, todoLists.land(ask) else { return }
            offline?.save(todos: fresh)
            let list = ReminderHandover.overlay(fresh)
            var still = Transaction()
            still.disablesAnimations = true
            guard list != agentReminders else { return }
            withTransaction(still) { agentReminders = list }
            todosChanged()
        } catch BrainError.notFound {
            guard paired == generation else { return }
            if agentReminders != nil { agentReminders = nil }
            lacks(.todos)
        } catch {
            print("Reminders: the server's list didn't come: \(error)")
        }
    }

    /// The list changed on the phone. Nothing outside the app shows it, so there's nothing to tell.
    func todosChanged() {}

    /// The phone's copy as last fetched, with what waits made on it: the tab before the server
    /// answers.
    func restoreTodos() {
        guard let kept = offline?.todos() else { return }
        agentReminders = ReminderHandover.overlay(kept)
    }

    /// Done on the server, shown at once. Kept to go when the server can't be reached.
    @discardableResult
    func reminderDone(_ id: String) async -> Bool {
        await changeTodo(id, .done(at: .now)).value
    }

    /// Moved to `moment` on the server.
    @discardableResult
    func reminderLater(_ id: String, to moment: ReminderMoment) async -> Bool {
        await changeTodo(id, .later(moment)).value
    }

    /// A catch taken back: gone from the server.
    @discardableResult
    func removeCaught(_ id: String) async -> Bool {
        await changeTodo(id, .remove).value
    }

    /// The agent stops doing it itself; the to-do stays.
    @discardableResult
    func stopActing(_ id: String) async -> Bool {
        await changeTodo(id, .stop).value
    }
}
