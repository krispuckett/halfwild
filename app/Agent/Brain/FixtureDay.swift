import Foundation

/// A day planned in one reply: five reminders and one moved, for the reminder deck. The thread
/// opens on it (-demoThread t_day), and "plan my day" in any thread plays it again with the cards
/// coming in one by one. Written relative to now, so every time reads as today.
enum FixtureDay {
    static let threadID = "t_day"
    static let ask = "Plan my day"
    static let reply = """
    Here's the day. Laundry goes in first, then the walk at 11:30 and CVS after. The FedEx store \
    is next door to CVS, so I moved the drop to right after it. Grading gets 4 to 5:30, and \
    packing waits for tonight.
    """

    /// The reply's cards, in the order they came: as the server sends them on the wire.
    static func cards(now: Date, calendar: Calendar = .current) -> [[String: Any]] {
        func at(_ hour: Int, _ minute: Int = 0) -> String {
            let day = calendar.dateComponents([.year, .month, .day], from: now)
            return String(format: "%04d-%02d-%02dT%02d:%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0, hour, minute)
        }
        return [
            ["type": "reminder", "id": "day-laundry", "title": "Start the laundry", "due": at(9)],
            ["type": "reminder", "id": "day-walk", "title": "Take a 30-minute walk", "due": at(11, 30)],
            ["type": "reminder", "id": "day-cvs", "title": "Pick up the prescription at CVS", "due": at(12, 30)],
            ["type": "reminder-update", "match": "FedEx return", "id": "day-fedex", "action": "move", "due": at(13),
             "why": "Right after CVS. The FedEx store is next door."],
            ["type": "reminder", "id": "day-grading", "title": "Grade the essays", "due": at(16), "notes": "Until 5:30"],
            ["type": "reminder", "id": "day-pack", "title": "Pack for the trip", "due": at(19)],
        ]
    }

    /// The FedEx drop asked for last night, which the plan moves.
    static func fedex(now: Date, calendar: Calendar = .current) -> Card {
        let day = calendar.dateComponents([.year, .month, .day], from: now)
        let due = String(format: "%04d-%02d-%02dT10:00", day.year ?? 0, day.month ?? 0, day.day ?? 0)
        return .reminder(Card.Reminder(id: "day-fedex", title: "Drop off the FedEx return", due: due, notes: nil))
    }

    struct Seed {
        let thread: ThreadSummary
        let messages: [Message]
    }

    static func seed(now: Date, calendar: Calendar = .current) -> Seed {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        let start = calendar.startOfDay(for: now)
        let lastNight = calendar.date(byAdding: .minute, value: -(3 * 60 + 20), to: start) ?? ago(12 * 60)
        let cards = Self.cards(now: now, calendar: calendar).compactMap { wire -> Card? in
            guard let data = try? JSONSerialization.data(withJSONObject: wire) else { return nil }
            return try? JSONDecoder().decode(Card.self, from: data)
        }
        let messages = [
            Message(id: "m_day_fedex_ask", role: .person, via: .app, at: lastNight,
                    text: "Remind me to drop off the FedEx return tomorrow morning."),
            Message(id: "m_day_fedex", role: .agent, via: .app, at: lastNight.addingTimeInterval(20),
                    markdown: "Tomorrow at 10.", cards: [fedex(now: now, calendar: calendar)]),
            Message(id: "m_day_ask", role: .person, via: .app, at: ago(22), text: ask),
            Message(id: "m_day_plan", role: .agent, via: .app, at: ago(21), markdown: reply, cards: cards),
        ]
        let thread = ThreadSummary(id: threadID, kind: .work, title: "Day plan", updatedAt: ago(21),
                                   preview: String(reply.prefix(140)), unread: 0, pinned: false, archived: false)
        return Seed(thread: thread, messages: messages)
    }

    /// "Plan my day": the same reply, its cards coming in a beat apart.
    static func script(now: Date) -> FixtureScripts.Script {
        typealias Step = FixtureScripts.Step
        var steps = [
            Step(after: 0.3, event: "accepted", data: [:]),
            Step(after: 0.8, event: "status", data: ["text": "Reading the thread.", "tool": "Read"]),
            Step(after: 1.2, event: "status", data: ["text": "Looking at your to-dos.", "tool": "reminders"]),
            Step(after: 1.0, event: "delta", data: ["markdown": reply]),
        ]
        steps += cards(now: now).map { Step(after: 0.35, event: "card", data: $0) }
        steps.append(Step(after: 0.2, event: "done", data: [:]))
        return FixtureScripts.Script(steps: steps)
    }
}
