import Foundation

/// Practice to-dos, one or more in every group the To-dos list shows: one now, one the agent is
/// doing today and more besides, and later. Written relative to `now`, as the server would send
/// them.
enum FixtureReminders {
    static func seed(now: Date, calendar: Calendar = .current) -> [AgentReminder] {
        func today(_ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) ?? now
        }
        func day(_ offset: Int, _ hour: Int) -> Date {
            let start = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) ?? now
            return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: start) ?? start
        }
        func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86400) }
        // Later today, and never before now: an evening slot, or an hour on from a late now.
        let evening = max(today(19, 30), now.addingTimeInterval(2 * 3600))
        let later = Self.later(now: now, calendar: calendar)
        let messages = TodoOrigin(kind: "thread", label: Brand.name, threadId: "messages")
        return [
            AgentReminder(id: "r_dentist", title: "Call the dentist about Thursday", moment: .time(now.addingTimeInterval(-8 * 60)),
                              why: "You said on your run you'd call before they close",
                              threadId: "messages", at: now.addingTimeInterval(-50 * 60), origin: messages,
                              firstSeen: now.addingTimeInterval(-50 * 60), nextStep: "Find the office's number", later: later),
            AgentReminder(id: "r_reading_list", title: "Send Priya the reading list", moment: .time(evening),
                              why: "You told Priya Thursday you'd send it this weekend",
                              threadId: "messages", at: now.addingTimeInterval(-3 * 3600), origin: messages,
                              firstSeen: now.addingTimeInterval(-3 * 3600), later: later),
            AgentReminder(id: "r_gift", title: "Find a birthday gift for Maya", moment: .time(today(21)),
                              why: "Her birthday is the 14th", acting: true, threadId: "messages",
                              actingThreadId: "messages", at: ago(1.1), origin: messages, firstSeen: ago(1.1),
                              tried: [TodoTried(at: ago(1), kind: "research", label: "Looked at gift ideas", threadId: "messages")],
                              later: later),
            AgentReminder(id: "r_bins", title: "Bring the bins in", moment: .time(max(today(18), now.addingTimeInterval(3600))),
                              why: "Pickup was this morning", at: now.addingTimeInterval(-5 * 3600),
                              origin: messages, firstSeen: now.addingTimeInterval(-5 * 3600),
                              later: later),
            AgentReminder(id: "r_soil", title: "Pick up two bags of potting soil",
                              moment: .time(day(1, 16)),
                              why: "The fall bulbs arrive Thursday",
                              at: now.addingTimeInterval(-20 * 3600), origin: messages, firstSeen: now.addingTimeInterval(-20 * 3600),
                              later: later),
            AgentReminder(id: "r_porch", title: "Fix the porch light", moment: .time(day(2, 10)),
                              at: ago(18), origin: TodoOrigin(kind: "memo", label: "Tuesday's memo"),
                              firstSeen: ago(18), nextStep: "Buy a 60 W bulb", later: later),
            AgentReminder(id: "r_bill", title: "Pay the water bill online", moment: .time(day(3, 20)),
                              why: "The bill came Tuesday; it's due on the 12th",
                              at: now.addingTimeInterval(-30 * 3600), origin: TodoOrigin(kind: "typed", label: "You added it"),
                              firstSeen: now.addingTimeInterval(-30 * 3600), later: later),
            AgentReminder(id: "r_campsite", title: "Book the Pine Point campsite", moment: .time(day(4, 9)),
                              why: "Reservations open Wednesday at 9", at: ago(2),
                              origin: TodoOrigin(kind: "thread", label: Brand.name, threadId: "messages"), firstSeen: ago(2), later: later),
            // Old ones: no date, first seen weeks ago, one with no why at all.
            AgentReminder(id: "r_book", title: "Return Priya's book", at: ago(59),
                              origin: TodoOrigin(kind: "typed", label: "You added it"), firstSeen: ago(59),
                              raised: TodoRaised(count: 1, last: ago(3)), later: later),
            AgentReminder(id: "r_frame", title: "Hang the harbor print", why: "You said you'd hang it once the frame came",
                              at: ago(24), origin: TodoOrigin(kind: "thread", label: Brand.name, threadId: "messages"),
                              firstSeen: ago(24), later: later),
            AgentReminder(id: "r_done", title: "Ask the office for more lab goggles", moment: .time(today(9)),
                              state: .done, doneAt: now.addingTimeInterval(-2 * 3600)),
        ]
    }

    /// The next natural moments, for a practice push.
    static func later(now: Date, calendar: Calendar = .current) -> [ReminderLater] {
        let tonight = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: now) ?? now
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.date(bySettingHour: 9, minute: 0, second: 0, of: now) ?? now) ?? now
        return [
            ReminderLater(label: "In an hour", moment: .time(now.addingTimeInterval(3600))),
            ReminderLater(label: "Tomorrow morning", moment: .time(tomorrow)),
            ReminderLater(label: "Tonight", moment: .time(max(tonight, now.addingTimeInterval(2 * 3600)))),
        ]
    }
}

extension FixtureBrainClient {
    func reminders() async throws -> [AgentReminder] {
        try await pause(0.2)
        if remindersMissing { throw BrainError.notFound }
        // A let-go row is never listed.
        return practiceReminders().filter { $0.state != .letgo }
    }

    func reminderDone(id: String) async throws -> AgentReminder? {
        try await pause(0.2)
        return try changeReminder(id) { $0.state = .done; $0.doneAt = .now }
    }

    func reminderLater(id: String, moment: ReminderMoment) async throws -> AgentReminder? {
        try await pause(0.2)
        return try changeReminder(id) { $0.moment = moment; $0.group = nil }
    }

    func stopReminder(id: String) async throws {
        try await pause(0.2)
        _ = try changeReminder(id) { $0.acting = false }
    }

    func removeReminder(id: String) async throws {
        try await pause(0.2)
        if remindersMissing { throw BrainError.notFound }
        var list = practiceReminders()
        guard let row = list.first(where: { $0.id == id }) else { throw BrainError.notFound }
        // Kept aside, as the server marks it removed: reopen brings it back.
        removedReminders[id] = row
        list.removeAll { $0.id == id }
        reminderList = list
    }

    // To-dos on the agent's own list: as the server does each, in memory.

    /// The same clientId twice is one row: its id comes from the clientId, as the server's does.
    func createReminder(clientId: String, title: String, due: String?, notes: String?) async throws -> AgentReminder? {
        try await pause(0.2)
        if remindersMissing { throw BrainError.notFound }
        let id = TodoID.typed(clientId: clientId)
        var list = practiceReminders()
        if let kept = list.first(where: { $0.id == id }) { return kept }
        let row = AgentReminder(id: id, title: title, due: due, notes: notes, moment: Self.moment(due: due),
                                    at: .now, origin: TodoOrigin(kind: "typed", label: "You added it"), firstSeen: .now,
                                    later: FixtureReminders.later(now: .now))
        list.append(row)
        reminderList = list
        createdReminders.append(clientId)
        return row
    }

    func reopenReminder(id: String, moment: ReminderMoment?) async throws -> AgentReminder? {
        try await pause(0.2)
        if let removed = removedReminders.removeValue(forKey: id), !practiceReminders().contains(where: { $0.id == id }) {
            reminderList = practiceReminders() + [removed]
        }
        return try changeReminder(id) {
            $0.state = .open
            $0.doneAt = nil
            if let moment { $0.moment = moment }
            $0.group = nil
        }
    }

    func letGoReminder(id: String) async throws -> AgentReminder? {
        try await pause(0.2)
        return try changeReminder(id) { $0.state = .letgo; $0.acting = false }
    }

    func patchReminder(id: String, title: String?, notes: String?, nextStep: String?, due: String?) async throws
        -> AgentReminder? {
        try await pause(0.2)
        return try changeReminder(id) { row in
            if let title { row.title = title }
            if let notes { row.notes = notes }
            if let nextStep { row.nextStep = nextStep.isEmpty ? nil : nextStep }
            if let due, let moment = Self.moment(due: due) {
                row.due = due
                row.moment = moment
                row.group = nil
            }
        }
    }

    /// Applied once by its words or id; Undo puts back only what it changed, Redo does it again.
    func reminderUpdate(card: Card.ReminderUpdate, op: TodoUpdateOp) async throws -> TodoUpdateAnswer {
        try await pause(0.2)
        if remindersMissing { throw BrainError.notFound }
        let key = "\(card.action.rawValue)|\(card.id ?? "")|\(card.match)|\(card.due ?? "")|\(card.title ?? "")"
        var list = practiceReminders()
        let open = list.filter { $0.state == .open }
        let found = updatesApplied[key].map(\.id) ?? card.id.flatMap { id in list.first { $0.id == id }?.id }
            ?? open.first { TodoMatch.fold($0.title).contains(TodoMatch.fold(card.match)) && !card.match.isEmpty }?.id
        guard let id = found, let index = list.firstIndex(where: { $0.id == id }) else { return TodoUpdateAnswer(state: .notFound) }
        func apply() {
            switch card.action {
            case .complete: list[index].state = .done; list[index].doneAt = .now
            case .letgo: list[index].state = .letgo
            case .rename: if let title = card.title { list[index].title = title }
            case .move:
                if let due = card.due, let moment = Self.moment(due: due) { list[index].moment = moment; list[index].group = nil }
            }
        }
        switch op {
        case .state:
            if updatesApplied[key] == nil {
                updatesApplied[key] = (id, list[index], false)
                apply()
            }
        case .undo:
            guard let applied = updatesApplied[key], !applied.undone else { break }
            switch card.action {
            case .complete, .letgo:
                list[index].state = applied.before.state
                list[index].doneAt = applied.before.doneAt
            case .rename: list[index].title = applied.before.title
            case .move:
                list[index].moment = applied.before.moment
                list[index].group = applied.before.group
            }
            updatesApplied[key] = (id, applied.before, true)
        case .redo:
            guard let applied = updatesApplied[key], applied.undone else { break }
            updatesApplied[key] = (id, list[index], false)
            apply()
        }
        reminderList = list
        let undone = updatesApplied[key]?.undone == true
        return TodoUpdateAnswer(state: undone ? .undone : .applied, reminder: list[index])
    }

    /// A due as the server reads one: the person's local time, an offset honored, a bare date at nine.
    static func moment(due: String?) -> ReminderMoment? {
        guard let due, var parts = TodoDue.parts(due) else { return nil }
        if parts.hour == nil { parts.hour = 9; parts.minute = 0 }
        return TodoDue.calendar().date(from: parts).map(ReminderMoment.time)
    }
}
