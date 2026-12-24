import Foundation

// Split out of ReminderStack.swift: how a reply's reminder cards are grouped and ordered.
// The deck and its gestures stay there.

/// A reply's cards in runs: reminder and reminder-update cards next to each other in the column
/// together, every other card on its own. Each keeps its index in the reply, which its state is
/// keyed by.
enum CardRun {
    struct Item: Identifiable {
        let index: Int
        let card: Card
        var id: Int { index }

        var isReminder: Bool {
            switch card {
            case .reminder, .reminderUpdate: true
            default: false
            }
        }

        /// When it comes up: a reminder's time, a move's new time. A bare date is that day, and
        /// counts as still ahead until the day is over. Nil for a reminder marked done or renamed:
        /// nothing to order by.
        func when(calendar: Calendar = .current) -> (date: Date, ends: Date)? {
            let due: String?
            switch card {
            case .reminder(let reminder):
                if reminder.due == nil, let at = reminder.moment?.date { return (at, at) }
                due = reminder.due
            case .reminderUpdate(let update):
                due = update.action == .move ? update.due : nil
            default:
                return nil
            }
            guard let parts = due.flatMap(TodoDue.parts), let date = TodoDue.calendar(calendar).date(from: parts) else { return nil }
            guard parts.hour == nil else { return (date, date) }
            return (date, calendar.date(byAdding: .day, value: 1, to: date) ?? date)
        }
    }

    struct Run: Identifiable {
        var items: [Item]
        var id: Int { items.first?.index ?? 0 }
        var isReminders: Bool { items.first?.isReminder ?? false }
    }

    static func runs(_ cards: [Card]) -> [Run] {
        var runs: [Run] = []
        for (index, card) in cards.enumerated() {
            if case .link = card { continue }
            let item = Item(index: index, card: card)
            if item.isReminder, let last = runs.last, last.isReminders {
                runs[runs.count - 1].items.append(item)
            } else {
                runs.append(Run(items: [item]))
            }
        }
        return runs
    }

    /// The deck's order (the soonest on top): those still ahead, soonest first; then
    /// those whose time has passed, in time order; then those with no time, as the reply has
    /// them. Places in `items`.
    static func timeOrder(_ items: [Item], now: Date = .now, calendar: Calendar = .current) -> [Int] {
        let times = items.map { $0.when(calendar: calendar) }
        func rank(_ position: Int) -> (Int, Date, Int) {
            guard let time = times[position] else { return (2, .distantFuture, position) }
            return (time.ends > now ? 0 : 1, time.date, position)
        }
        return items.indices.sorted { rank($0) < rank($1) }
    }
}
