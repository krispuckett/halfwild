import Foundation

// To-dos: the server's list is the one list. The To-dos page reads it and changes it, and
// nothing here touches Apple Reminders.

/// One open to-do, as the To-dos page shows it. A plain value.
struct TodoItem: Identifiable, Hashable, Sendable {
    /// "agent:" and the server's id.
    let id: String
    var title: String
    /// A day, or a day and a time; nil for no date.
    var due: DateComponents?
    var created: Date?
    /// The card id when the agent added it (its \(Brand.scheme)://reminder/<id> link).
    var agentID: String?
    /// The server's side of it: its why, its moment, caught or being done by the agent.
    var agent: AgentReminder? = nil

    static let brainPrefix = "agent:"
    var hasTime: Bool { due?.hour != nil }

    func dueDate(_ calendar: Calendar = .current) -> Date? {
        due.flatMap { TodoDue.calendar(calendar).date(from: Self.plain($0)) }
    }

    /// Just the day and the time: components can carry a calendar or a zone that
    /// Calendar.date(from:) then reads differently from the day you set.
    static func plain(_ due: DateComponents) -> DateComponents {
        DateComponents(timeZone: due.timeZone, year: due.year, month: due.month, day: due.day,
                       hour: due.hour, minute: due.hour == nil ? nil : due.minute ?? 0)
    }

    /// The agent's card id in a reminder's link, or nil when the link isn't ours.
    static func agentID(_ url: URL?) -> String? {
        guard let url, url.scheme == Brand.scheme, url.host() == "reminder" else { return nil }
        let id = url.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return id.isEmpty ? nil : id
    }
}

// MARK: Grouping (by moment)

extension TodoItem {
    /// One on the server's list, as a row: made when it first came up, its new fields on
    /// `agent`.
    init(brain reminder: AgentReminder) {
        let due = reminder.moment?.date.map { TodoDue.calendar().dateComponents([.year, .month, .day, .hour, .minute], from: $0) }
            ?? reminder.due.flatMap(TodoDue.parts)
        self.init(id: Self.brainPrefix + reminder.id, title: reminder.title, due: due, created: reminder.since,
                  agentID: reminder.id, agent: reminder)
    }

    /// When it comes up: the server's moment.
    var moment: ReminderMoment? {
        agent?.moment
    }
}

/// The rows the page shows: the server's open to-dos, each as a row, laid over any rows
/// passed in (`items`; the page passes none). Without the server's list, `items` alone.
enum TodoMerge {
    static func merge(_ items: [TodoItem]?, _ reminders: [AgentReminder]?) -> [TodoItem] {
        guard let reminders else { return items ?? [] }
        let byID = Dictionary(reminders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var matched: Set<String> = []
        var merged: [TodoItem] = []
        for var item in items ?? [] {
            if let id = item.agentID, let reminder = byID[id] {
                matched.insert(id)
                if !reminder.isOpen { continue }
                item.agent = reminder
            }
            merged.append(item)
        }
        for reminder in reminders where reminder.isOpen && !matched.contains(reminder.id) {
            merged.append(TodoItem(brain: reminder))
        }
        return merged
    }
}

/// The quiet headers the page groups by: what's due now, the rest of today, and later.
enum TodoGroup: Hashable, Sendable {
    case now, today, later

    var title: String {
        switch self {
        case .now: "Now"
        case .today: "Today"
        case .later: "Later"
        }
    }

    /// Within this much of now, a time is Now.
    static let soon: TimeInterval = 60 * 60

    static func of(_ item: TodoItem, now: Date = .now, calendar: Calendar = .current) -> TodoGroup {
        // The server's own say, when it gives one and it fits.
        switch item.agent?.group {
        case .now: return .now
        case .today: return .today
        case .later: return .later
        default: break
        }
        let timed = item.moment?.date != nil || item.hasTime
        guard let date = item.moment?.date ?? item.dueDate(calendar) else { return .later }
        if timed {
            if date <= now.addingTimeInterval(soon) { return .now }
            return calendar.isDate(date, inSameDayAs: now) ? .today : .later
        }
        // A day: overdue once it's over.
        if date < calendar.startOfDay(for: now) { return .now }
        return calendar.isDate(date, inSameDayAs: now) ? .today : .later
    }

    /// Now, Today, Later.
    fileprivate var rank: Int {
        switch self {
        case .now: 0
        case .today: 1
        case .later: 2
        }
    }
}

struct TodoSection: Identifiable, Hashable {
    let group: TodoGroup
    let items: [TodoItem]
    var id: String { group.title }

    /// Only the groups with something in them, in TodoGroup's order. Dated ones run by when
    /// they're due; then no date, newest first, so one just added lands at the top of them.
    static func sections(_ items: [TodoItem], now: Date = .now, calendar: Calendar = .current) -> [TodoSection] {
        let grouped = Dictionary(grouping: items) { TodoGroup.of($0, now: now, calendar: calendar) }
        func when(_ item: TodoItem) -> Date? { item.moment?.date ?? item.dueDate(calendar) }
        return grouped.keys.sorted { $0.rank < $1.rank }.compactMap { group in
            guard let members = grouped[group], !members.isEmpty else { return nil }
            let sorted = members.sorted { a, b in
                let first = when(a), second = when(b)
                if let first, let second, first != second { return first < second }
                if first != nil, second == nil { return true }
                if first == nil, second != nil { return false }
                let made = (a.created ?? .distantPast, b.created ?? .distantPast)
                if first == nil, made.0 != made.1 { return made.0 > made.1 }
                return (made.0, a.title) < (made.1, b.title)
            }
            return TodoSection(group: group, items: sorted)
        }
    }
}

// MARK: Changing one (the server's list is the one list)

/// A to-do's day or time as the server's routes take one: a day, "2026-10-23", or your time
/// on this phone's clock with its offset, "2026-10-23T09:00-06:00", so it means one moment
/// anywhere.
enum TodoDue {
    /// The calendar a to-do's day is written in, on the clock of the one the phone shows. Another one
    /// counts its years its own way: 2026 is 2569 in the Buddhist calendar.
    static func calendar(_ shown: Calendar = .current) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = shown.timeZone
        return calendar
    }

    static func string(_ due: DateComponents, calendar: Calendar = .current) -> String? {
        let calendar = Self.calendar(calendar)
        let plain = TodoItem.plain(due)
        guard let date = calendar.date(from: DateComponents(year: plain.year, month: plain.month, day: plain.day,
                                                            hour: plain.hour ?? 12, minute: plain.minute ?? 0)) else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.dateFormat = plain.hour == nil ? "yyyy-MM-dd" : "yyyy-MM-dd'T'HH:mmxxx"
        return format.string(from: date)
    }

    /// "2026-09-26" is the day; "2026-09-26T09:00" your local time; an offset is honored.
    /// The server writes a time with your zone's offset ("2026-09-30T09:00-06:00"), so the
    /// phone and the server mean one moment wherever you are; it lands on this phone's clock.
    static func parts(_ due: String) -> DateComponents? {
        parts(due, calendar: .current)
    }

    /// The same on a given calendar and its zone (at home, and traveling in another zone).
    static func parts(_ due: String, calendar: Calendar) -> DateComponents? {
        let calendar = Self.calendar(calendar)
        if due.count == 10 {
            let bits = due.split(separator: "-").compactMap { Int($0) }
            guard bits.count == 3 else { return nil }
            return DateComponents(year: bits[0], month: bits[1], day: bits[2])
        }
        let hasOffset = due.hasSuffix("Z") || due.dropFirst(16).contains(where: { $0 == "+" || $0 == "-" })
        if hasOffset {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            guard let date = formatter.date(from: due) ?? formatter.date(from: addSeconds(due)) else { return nil }
            return calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        }
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.timeZone = calendar.timeZone
        local.dateFormat = due.count > 16 ? "yyyy-MM-dd'T'HH:mm:ss" : "yyyy-MM-dd'T'HH:mm"
        guard let date = local.date(from: due) else { return nil }
        return calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    }

    /// "2026-09-26T09:00-06:00" to "2026-09-26T09:00:00-06:00", which ISO8601DateFormatter wants.
    private static func addSeconds(_ due: String) -> String {
        guard due.count > 16 else { return due }
        let index = due.index(due.startIndex, offsetBy: 16)
        return due[index] == ":" ? due : String(due[..<index]) + ":00" + String(due[index...])
    }

    /// The moment a due makes on the phone's copy until the server says: a time, or none for a day
    /// (the row keeps the day as its `due`).
    static func moment(_ due: String?) -> ReminderMoment? {
        guard let due, let parts = parts(due), parts.hour != nil,
              let date = calendar().date(from: parts) else { return nil }
        return .time(date)
    }
}

/// A change to a to-do from the page, a notification or a card: made on the phone's
/// copy at once (`apply`), then sent to the server (`send`), which answers with the row as it
/// kept it.
enum TodoChange: Hashable, Sendable {
    /// One you typed: its id comes from `clientId`, so sending it again makes no second row.
    case create(clientId: String, title: String, due: String?, at: Date)
    case done(at: Date)
    case later(ReminderMoment)
    /// Undo of Done or of Let go: open again, at its moment or this one.
    case reopen(ReminderMoment?)
    case letgo
    /// New words, a new day or time, or a new next step (empty clears it); only what's set changes.
    case patch(title: String?, due: String?, nextStep: String? = nil)
    /// A catch or a card taken back.
    case remove
    /// The agent stops doing it itself; the to-do stays.
    case stop

    /// The row this change is about: a created one's id is worked out as the server works it out.
    func id(for given: String) -> String {
        if case .create(let clientId, _, _, _) = self { return TodoID.typed(clientId: clientId) }
        return given
    }

    /// The list with the change made, as the server will keep it.
    func apply(_ id: String, to list: [AgentReminder]) -> [AgentReminder] {
        var list = list
        if case .create(let clientId, let title, let due, let at) = self {
            let id = TodoID.typed(clientId: clientId)
            guard !list.contains(where: { $0.id == id }) else { return list }
            list.append(AgentReminder(id: id, title: title, due: due, moment: TodoDue.moment(due), at: at,
                                          origin: TodoOrigin(kind: "typed", label: "You added it"), firstSeen: at))
            return list
        }
        if case .remove = self {
            list.removeAll { $0.id == id }
            return list
        }
        guard let index = list.firstIndex(where: { $0.id == id }) else { return list }
        var row = list[index]
        switch self {
        case .create, .remove: break
        case .done(let at):
            row.state = .done
            row.doneAt = at
        case .later(let moment):
            row.moment = moment
            row.state = .open
            row.group = nil
        case .reopen(let moment):
            row.state = .open
            row.doneAt = nil
            if let moment { row.moment = moment }
            row.group = nil
        case .letgo:
            row.state = .letgo
            row.acting = false
        case .patch(let title, let due, let nextStep):
            if let title { row.title = title }
            if let nextStep { row.nextStep = nextStep.isEmpty ? nil : nextStep }
            if let due {
                row.due = due
                row.moment = TodoDue.moment(due)
                row.dueLabel = nil
                row.group = nil
            }
        case .stop:
            row.acting = false
        }
        list[index] = row
        return list
    }

    /// Once, to the server; the row as the server kept it when it says.
    func send(_ id: String, client: any BrainClient) async throws -> AgentReminder? {
        switch self {
        case .create(let clientId, let title, let due, _):
            return try await client.createReminder(clientId: clientId, title: title, due: due, notes: nil)
        case .done: return try await client.reminderDone(id: id)
        case .later(let moment): return try await client.reminderLater(id: id, moment: moment)
        case .reopen(let moment): return try await client.reopenReminder(id: id, moment: moment)
        case .letgo: return try await client.letGoReminder(id: id)
        case .patch(let title, let due, let nextStep):
            return try await client.patchReminder(id: id, title: title, notes: nil, nextStep: nextStep, due: due)
        case .remove:
            try await client.removeReminder(id: id)
            return nil
        case .stop:
            try await client.stopReminder(id: id)
            return nil
        }
    }
}

/// To-dos done or let go together, and what their Undo says.
struct TodoUndo: Equatable {
    let ids: [String]
    let words: String
    let at = Date()
    /// VoiceOver or Switch Control was on as it was offered: it has no clock, and goes as the page is left. Settled
    /// then: with VoiceOver turned off before the page was left, the Undo stayed for good.
    var waits = false

    static func done(_ titles: [String], ids: [String]) -> TodoUndo {
        TodoUndo(ids: ids, words: titles.count == 1 ? "Done: \(titles[0])" : "Done: \(titles.count) to-dos")
    }

    static func letGo(_ title: String, id: String) -> TodoUndo { TodoUndo(ids: [id], words: "Let go: \(title)") }
}

extension AppModel {
    /// A change to a to-do: on the list at once, then into the outbox (ReminderHandover),
    /// which sends it to the server in the order you made them for each to-do, now or once the
    /// server can be reached. The task's answer is whether it was kept to go: false only when the
    /// server turned it down (it always said kept, so a refusal never showed).
    @discardableResult
    func changeTodo(_ id: String, _ change: TodoChange) -> Task<Bool, Never> {
        let item = ReminderHandover.Pending(id: id, change: change)
        // Written down first: the list is what redraws the cards, and with it changed before this, Undo on a
        // card took its foot away, where it says Removed and has an Add.
        ReminderHandover.hold(item)
        if let list = agentReminders { agentReminders = change.apply(item.id, to: list) }
        let client = client
        return Task { [weak self] in
            let flushed = await ReminderHandover.flush(client: client)
            await self?.took(flushed)
            return !flushed.refused.contains(item)
        }
    }

    /// One you typed, its time read out of your words: on the list at once, under the id the
    /// server will give it.
    @discardableResult
    func createTodo(_ title: String, due: DateComponents?) -> String {
        let change = TodoChange.create(clientId: UUID().uuidString, title: title, due: due.flatMap { TodoDue.string($0) }, at: .now)
        changeTodo("", change)
        return change.id(for: "")
    }

    /// Done or Let go by hand, on the page or a to-do's own: its Undo waits on the To-dos page for
    /// six seconds. With VoiceOver or Switch Control that was over before you got to it, so there it
    /// stays until the next Done or until you leave the page (TodosPage).
    func offerUndo(_ offered: TodoUndo) {
        var undo = offered
        undo.waits = VoiceOver.needsTime()
        todoUndo = undo
        VoiceOver.say("\(undo.words). Undo is available.")
        guard !undo.waits else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if self?.todoUndo == undo { self?.todoUndo = nil }
        }
    }

    /// The Undo tapped: open again, each at its own moment.
    func takeBack(_ undo: TodoUndo) {
        for id in undo.ids { changeTodo(id, .reopen(nil)) }
        if todoUndo == undo { todoUndo = nil }
    }

    /// What's waiting goes now: on coming back, when the network does, after the server's wake.
    func flushTodos() async {
        await took(await ReminderHandover.flush(client: client))
    }

    /// The rows the server kept, on the list as it kept them; one the server didn't know, the list
    /// fetched again. A let-go row stays as the phone has it: the server never lists it.
    func took(_ flushed: ReminderHandover.Flushed) async {
        for kept in flushed.kept where kept.state != .letgo {
            if let index = agentReminders?.firstIndex(where: { $0.id == kept.id }) {
                agentReminders?[index] = kept
            } else if kept.isOpen {
                // Back on the list (a card's Add after its Undo).
                agentReminders?.append(kept)
            }
        }
        // What still waits stays made on top of what the server answered.
        if let list = agentReminders { agentReminders = ReminderHandover.overlay(list) }
        if flushed.dropped { await refreshTodos() }
    }
}

// MARK: The words you type

/// A new to-do's words, with a time read out of them: "call the dentist tomorrow
/// at 9" is "call the dentist", tomorrow at 9. The phrase comes out of the title only when
/// it sits cleanly at the start or the end; anywhere else it stays, and there's no date.
enum TodoWords {
    struct Parsed: Equatable {
        let title: String
        let due: DateComponents?
    }

    /// Small words a date phrase leaves behind it: "pay rent on" Friday.
    private static let dangling: Set<String> = ["on", "at", "by", "due", "before", "until"]

    static func parse(_ text: String, now: Date = .now, calendar: Calendar = .current) -> Parsed {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let plain = Parsed(title: words, due: nil)
        guard !words.isEmpty,
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
        else { return plain }
        let days = TodoDue.calendar(calendar)
        let whole = NSRange(words.startIndex..., in: words)
        let found = detector.matches(in: words, range: whole).filter { $0.date != nil }
        let edge = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        func trailing(_ r: NSRange) -> Bool {
            guard let range = Range(r, in: words) else { return false }
            return words[range.upperBound...].trimmingCharacters(in: edge).isEmpty
        }
        func leading(_ r: NSRange) -> Bool {
            guard let range = Range(r, in: words) else { return false }
            return words[..<range.lowerBound].trimmingCharacters(in: edge).isEmpty
        }
        let range: Range<String.Index>, due: DateComponents
        // At the end reads most naturally ("... tomorrow at 9"); then at the start.
        if let match = found.last(where: { trailing($0.range) }) ?? found.first(where: { leading($0.range) }) {
            guard let date = match.date, let at = Range(match.range, in: words),
                  let read = when(date, said: String(words[at]), now: now, days: days, detector: detector) else { return plain }
            (range, due) = (at, read)
        } else if let read = fromNow(words, now: now, days: days) {
            (range, due) = read
        } else {
            return plain
        }
        // To-dos don't repeat: "every Monday" isn't one Monday.
        guard words[..<range.lowerBound].firstMatch(of: every) == nil else { return plain }
        var rest = words
        rest.removeSubrange(range)
        var left = rest.split(whereSeparator: \.isWhitespace).map(String.init)
        while let last = left.last, dangling.contains(last.lowercased().trimmingCharacters(in: .punctuationCharacters)) {
            left.removeLast()
        }
        while let first = left.first, dangling.contains(first.lowercased().trimmingCharacters(in: .punctuationCharacters)) {
            left.removeFirst()
        }
        let title = left.joined(separator: " ").trimmingCharacters(in: edge.subtracting(CharacterSet(charactersIn: ".!?)")))
        // Nothing left but the date: not clean, so the words stay and there's no date.
        return title.isEmpty ? plain : Parsed(title: title, due: due)
    }

    private static let clock: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute]

    /// The day or time NSDataDetector found, as it was meant. Nil when it can't be: a day already gone never pings.
    private static func when(_ found: Date, said phrase: String, now: Date, days: Calendar, detector: NSDataDetector) -> DateComponents? {
        var date = found
        // It takes the number in "Tuesday 3" for a day of the month, last month's if need be.
        if let match = phrase.wholeMatch(of: /(\p{L}+)\.?,?\s+(?:the\s+)?(\d{1,2})(st|nd|rd|th)?/.ignoresCase()),
           let number = Int(match.2), let weekday = weekday(String(match.1), days: days, detector: detector),
           let ahead = days.nextDate(after: now, matching: DateComponents(weekday: weekday), matchingPolicy: .nextTime) {
            let isTheDate = days.component(.weekday, from: date) == weekday && date >= days.startOfDay(for: now)
            let isThisWeeks = isTheDate && (date < ahead || days.isDate(date, inSameDayAs: ahead))
            if !isThisWeeks, match.3 == nil, number <= 12, let time = next(number, after: days.startOfDay(for: ahead), days: days) {
                return days.dateComponents(clock, from: time)
            }
            guard isTheDate else { return nil }
        }
        guard date >= days.startOfDay(for: now) else { return nil }
        // "7am" typed in the evening is tomorrow's: NSDataDetector says today's, which never pings.
        if date <= now, isOnlyAClock(phrase) { date = days.date(byAdding: .day, value: 1, to: date) ?? date }
        let time = days.dateComponents([.hour, .minute], from: date)
        let timed = hasTime(phrase) || time.hour != 12 || time.minute != 0
        return days.dateComponents(timed ? clock : [.year, .month, .day], from: date)
    }

    /// The weekday a word names, 1 for Sunday: "Fri", or whole in any language NSDataDetector reads.
    private static func weekday(_ name: String, days: Calendar, detector: NSDataDetector) -> Int? {
        if let at = Calendar(identifier: .gregorian).shortWeekdaySymbols.firstIndex(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { return at + 1 }
        return detector.firstMatch(in: name, range: NSRange(name.startIndex..., in: name))?.date.map { days.component(.weekday, from: $0) }
    }

    /// The next time after `start` the clock says `hour`, from 7 in the morning on: "at 3" is never at night.
    private static func next(_ hour: Int, after start: Date, days: Calendar) -> Date? {
        guard (1...23).contains(hour) else { return nil }
        let hours = (hour > 12 ? [hour] : [hour, hour % 12 + 12]).filter { (7...23).contains($0) }
        return hours.compactMap { days.nextDate(after: start, matching: DateComponents(hour: $0, minute: 0), matchingPolicy: .nextTime) }.min()
    }

    /// The times NSDataDetector doesn't read: "at 9", and "in 20 minutes" or "in an hour", at the end or the start.
    private static func fromNow(_ words: String, now: Date, days: Calendar) -> (Range<String.Index>, DateComponents)? {
        let wait = /\bin\s+(an?|\d{1,3})\s+(minutes?|mins?|hours?|hrs?)\b[.!?]*/.ignoresCase()
        if let match = words.firstMatch(of: wait), isAtAnEnd(match.range, of: words) {
            let count = Int(match.1) ?? 1, unit = match.2.lowercased().hasPrefix("h") ? 3600.0 : 60
            return count == 0 ? nil : (match.range, days.dateComponents(clock, from: now.addingTimeInterval(Double(count) * unit)))
        }
        // At the start only before a small letter: "at 9 call mom", and never "At 5 Guys".
        guard let match = words.firstMatch(of: /(?:^|\s)(?:at|@)\s*(\d{1,2})[\s.!?]*$/.ignoresCase()) ?? words.firstMatch(of: /^(?:at|At|@)\s*(\d{1,2})(?=\s+\p{Ll})/),
              let hour = Int(match.1), let date = next(hour, after: now, days: days) else { return nil }
        return (match.range, days.dateComponents(clock, from: date))
    }

    private static func isAtAnEnd(_ range: Range<String.Index>, of words: String) -> Bool {
        let edge = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        return [words[..<range.lowerBound], words[range.upperBound...]].contains { $0.trimmingCharacters(in: edge).isEmpty }
    }

    /// "every" before a day or a time, with how often at most between: "every Monday", "every day at 9". Or
    /// one word for it: "Mondays at 8", "daily at 9".
    private static var every: Regex<Substring> {
        /\b(?:(?:daily|nightly|weekly|monthly|yearly|weekdays|weekends|(?:sun|mon|tues|wednes|thurs|fri|satur)days)|(?:every|each)(?:\s+(?:(?:other|\d+)\s+)?(?:other|days?|nights?|mornings?|afternoons?|evenings?|weeks?|weekdays?|weekends?|months?|years?|\p{L}+day))?)(?:\s+(?:at|on))?\s*$/.ignoresCase()
    }

    /// A time of day and nothing else, so no day was named: "7am", "at 19:30", "noon".
    private static func isOnlyAClock(_ phrase: String) -> Bool {
        phrase.lowercased().wholeMatch(of: /\s*(?:at|by|@)?\s*(?:\d{1,2}(?::\d{2})?\s*(?:am|pm|a\.m\.?|p\.m\.?|o'clock|h|uhr)?|noon)\s*/) != nil
    }

    /// NSDataDetector gives "tomorrow" a noon it wasn't told, and any other hour only when the words say
    /// one ("tomorrow night", "demain à 14h"): so only noon itself has to be read out of the phrase.
    static func hasTime(_ phrase: String) -> Bool {
        let lower = phrase.lowercased()
        if ["noon", "midnight", "morning", "afternoon", "evening", "tonight", "o'clock"].contains(where: lower.contains) {
            return true
        }
        return lower.contains(/\d{1,2}:\d{2}/) || lower.contains(/\d\s*(am|pm|a\.m\.|p\.m\.)/)
            || lower.contains(/\b(at|@)\s*\d{1,2}\b/)
    }
}

// MARK: Finding the one the agent means

/// Which reminder a reminder-update card is about: the agent's own id when it
/// made the reminder, else the title that holds the card's words, else the closest by
/// shared words. Close enough means at least half the card's words, so a vague card
/// finds nothing rather than the wrong one.
enum TodoMatch {
    private static let small: Set<String> = ["the", "a", "an", "to", "of", "for", "and", "my", "on", "in", "at",
                                             "with", "about", "up", "me", "i"]

    static func find(_ update: Card.ReminderUpdate, in items: [TodoItem]) -> TodoItem? {
        if let id = update.id, let mine = items.first(where: { $0.agentID == id }) { return mine }
        let match = fold(update.match)
        guard !match.isEmpty else { return nil }
        // Holds the words whole: the shortest such title is the most specific.
        let holding = items.filter { fold($0.title).contains(match) }
        if let best = holding.min(by: { ($0.title.count, $0.dueDate() ?? .distantFuture) < ($1.title.count, $1.dueDate() ?? .distantFuture) }) {
            return best
        }
        let wanted = words(update.match)
        guard !wanted.isEmpty else { return nil }
        let scored = items.compactMap { item -> (item: TodoItem, shared: Int, overlap: Double)? in
            let have = words(item.title)
            let shared = wanted.intersection(have).count
            guard shared > 0, Double(shared) >= Double(wanted.count) / 2 else { return nil }
            return (item, shared, Double(shared) / Double(wanted.union(have).count))
        }
        return scored.max { ($0.shared, $0.overlap) < ($1.shared, $1.overlap) }?.item
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func words(_ text: String) -> Set<String> {
        Set(fold(text).split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !small.contains($0) })
    }
}

/// Each row's latest tap, by a token the tap gets: an older tap's
/// timer or late answer acts only while it's still the latest of its row. Without it, tick,
/// untick and tick inside a second ran on the first tick's clock, and a first tapback's failure
/// put the row back over a second one.
struct TapTokens<Key: Hashable> {
    private var latest: [Key: UUID] = [:]

    /// A new tap on the row: any earlier tap's timer or answer stops counting.
    mutating func tap(_ key: Key) -> UUID {
        let token = UUID()
        latest[key] = token
        return token
    }

    func isLatest(_ token: UUID, for key: Key) -> Bool { latest[key] == token }

    /// The row let go (Undo, gone): nothing earlier counts.
    mutating func clear(_ key: Key) { latest[key] = nil }

    /// The tap's own end: cleared only if no newer tap came.
    mutating func finish(_ token: UUID, for key: Key) {
        if latest[key] == token { latest[key] = nil }
    }
}
