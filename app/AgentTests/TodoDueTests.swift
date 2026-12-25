import Foundation
import Testing
@testable import Agent

/// A to-do's day, "2026-12-24", on a phone that shows dates in another calendar. Its years are read
/// and written as the server's, or the day landed centuries off and never came up.
struct TodoDueTests {
    static let calendars: [Calendar.Identifier] = [.gregorian, .buddhist, .japanese, .persian, .hebrew, .islamicUmmAlQura]

    private func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) throws -> Date {
        try #require(Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: month, day: day, hour: hour)))
    }

    @Test(arguments: calendars)
    func aDayIsThatDayInAnyCalendar(_ id: Calendar.Identifier) throws {
        let calendar = Calendar(identifier: id)
        let row = AgentReminder(id: "r", title: "Pay the rent", due: "2026-12-24")
        let item = TodoItem(id: "agent:r", title: row.title, due: TodoDue.parts("2026-12-24", calendar: calendar), agent: row)
        #expect(item.dueDate(calendar) == (try at(2026, 12, 24)))
        #expect(TodoGroup.of(item, now: try at(2026, 12, 24, 15), calendar: calendar) == .today)
        #expect(TodoGroup.of(item, now: try at(2026, 12, 23, 15), calendar: calendar) == .later)
        let card = CardRun.Item(index: 0, card: .reminder(.init(id: "r", title: "Pay the rent", due: "2026-12-24", notes: nil)))
        #expect(card.when(calendar: calendar)?.date == (try at(2026, 12, 24)))
    }

    /// "Add a time" on a to-do due Friday keeps Friday. It jumped to tomorrow at 9.
    @Test(arguments: calendars)
    func addingATimeKeepsTheDay(_ id: Calendar.Identifier) throws {
        let calendar = Calendar(identifier: id), tuesday = try at(2026, 12, 22, 15)
        func first(_ due: String?, now: Date? = nil) -> Date { TodoDetail.firstTime(on: due, now: now ?? tuesday, calendar: calendar) }
        #expect(first("2026-12-25") == (try at(2026, 12, 25, 9)))
        // Today, before 9 and after.
        #expect(first("2026-12-22", now: try at(2026, 12, 22, 7)) == (try at(2026, 12, 22, 9)))
        #expect(first("2026-12-22") == (try at(2026, 12, 22, 16)))
        // No day, one that's over, and today with no hour left in it.
        for due in [nil, "2026-12-20"] { #expect(first(due) == (try at(2026, 12, 23, 9))) }
        #expect(first("2026-12-22", now: try at(2026, 12, 22, 23).addingTimeInterval(1800)) == (try at(2026, 12, 23, 9)))
    }

    /// The picker on a to-do with no date opens on today. Put down there, that's what it saves: it looked
    /// set and saved nothing.
    @Test func aPickerPutDownOnTodaySavesToday() {
        let today = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: .now)
        let none = TodoItem(id: "t", title: "Call the vet", due: nil), set = TodoItem(id: "t", title: "Call the vet", due: today)
        var pick = DatePick(opening: none)
        #expect(pick.save(on: none) == today)
        #expect(pick.save(on: none) == nil)
        // One that has its date already: opening it and leaving changes nothing.
        pick = DatePick(opening: set)
        #expect(pick.save(on: set) == nil)
        // Ticked, let go or put in Select with it open: today goes nowhere, and a day you chose still saves.
        pick = DatePick(opening: none)
        #expect(pick.save(on: none, stays: false) == nil)
        pick.unsaved = true
        #expect(pick.save(on: none, stays: false) == today)
    }

    /// Selecting counts and finishes what's on the page. A row held outside Select, then done from its
    /// own page, was still counted: "1 selected" with nothing ticked.
    @Test func onlyWhatsOnThePageIsSelected() {
        let items = ["a", "b"].map { TodoItem(id: "agent:\($0)", title: $0, due: nil, agentID: $0) }
        #expect(TodosPage.chosen(["b", "gone"], of: items).map(\.id) == ["agent:b"])
        #expect(TodosPage.chosen(["gone"], of: items).isEmpty)
    }

    /// A ping's choices are worked out as it goes. Later pressed hours after moved the to-do to an hour
    /// after the ping, already gone by, and it never came back.
    @Test func laterOnAnOldPingIsStillAhead() throws {
        let pinged = try at(2026, 12, 22, 9)
        func push(_ hours: [(String, Double)]) -> [String: Any] {
            ["reminderId": "r", "later": hours.map { label, hours in
                ["label": label, "moment": ["kind": "time", "at": pinged.addingTimeInterval(hours * 3600).formatted(.iso8601)]]
            }]
        }
        let choices = ReminderLater.list(push([("In an hour", 1), ("This evening", 9), ("Tomorrow morning", 24)])["later"])
        #expect(choices.count == 3)
        func next(_ hours: Double) -> Date? { ReminderLater.next(in: choices, now: pinged.addingTimeInterval(hours * 3600)).date }
        #expect(next(0.5) == pinged.addingTimeInterval(3600))
        #expect(next(1) == pinged.addingTimeInterval(9 * 3600))
        #expect(next(30) == pinged.addingTimeInterval(31 * 3600))
        // The long press: an hour counts from now, and what has passed isn't offered.
        func shown(_ hours: Double) -> [ReminderLater] { ReminderLater.ahead(choices, now: pinged.addingTimeInterval(hours * 3600)) }
        #expect(shown(0) == choices)
        #expect(shown(10).map(\.label) == ["In an hour", "Tomorrow morning"])
        #expect(shown(10).first?.moment.date == pinged.addingTimeInterval(11 * 3600))
        #expect(shown(30).map(\.label) == ["In an hour"])
        #expect(ReminderLater.ahead(Array(choices.dropFirst()), now: pinged.addingTimeInterval(30 * 3600)).map(\.label) == ["In an hour"])
        #expect(ReminderLater.ahead([], now: pinged).isEmpty)
        // And the button itself, on a push whose every choice has gone by.
        for userInfo in [push([("In an hour", 1)]), ["reminderId": "r"]] {
            guard case .reminderLater("r", let moment)? = NotificationActions.request(action: NotificationActions.reminderLaterAction, userInfo: userInfo, text: nil)
            else { Issue.record("Later did nothing"); continue }
            if pinged.addingTimeInterval(3600) < .now { #expect(try #require(moment.date) > .now) }
        }
    }

    /// A ping from a Mac in Denver, as its server writes it, on a phone somewhere else: its evening, morning
    /// and weekend are the phone's. The label alone shows, and "This evening" could be 2 in the morning.
    @Test func laterIsOnThisPhonesClockAwayFromTheMac() throws {
        // Noon on Tuesday, January 5 in Denver.
        let pinged = try Date("2027-01-05T12:00:00-07:00", strategy: .iso8601)
        let sent = [("In an hour", "2027-01-05T13:00:00-07:00"), ("This evening", "2027-01-05T18:00:00-07:00"),
                    ("Tomorrow morning", "2027-01-06T09:00:00-07:00"), ("This weekend", "2027-01-09T10:00:00-07:00")]
        func payload(_ choices: [(String, String)]) -> [[String: Any]] {
            choices.map { ["label": $0.0, "moment": ["kind": "time", "at": $0.1]] }
        }
        func read(_ choices: [(String, String)], in zone: String, pinged: Date) throws -> [String] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try #require(TimeZone(identifier: zone))
            let style = Date.ISO8601FormatStyle(timeZone: calendar.timeZone)
            return ReminderLater.list(payload(choices), pinged: pinged, calendar: calendar).map { "\($0.label) \(($0.moment.date ?? .distantPast).formatted(style))" }
        }
        #expect(try read(sent, in: "America/Denver", pinged: pinged) == sent.map { "\($0) \($1.replacing("-07:00", with: "-0700"))" })
        // 7 PM there, so this evening has gone by.
        #expect(try read(sent, in: "Europe/London", pinged: pinged) == [
            "In an hour 2027-01-05T20:00:00Z", "Tomorrow morning 2027-01-06T09:00:00Z", "This weekend 2027-01-09T10:00:00Z"])
        // 4 AM on Wednesday already.
        #expect(try read(sent, in: "Asia/Tokyo", pinged: pinged) == [
            "In an hour 2027-01-06T05:00:00+0900", "This evening 2027-01-06T18:00:00+0900",
            "Tomorrow morning 2027-01-07T09:00:00+0900", "This weekend 2027-01-09T10:00:00+0900"])
        // Midnight exactly on Saturday the 9th in Kolkata, and two minutes before it: each on its own day.
        for (minute, morning) in [("2027-01-08T11:30:00-07:00", "2027-01-10"), ("2027-01-08T11:28:00-07:00", "2027-01-09")] {
            let late = [("In an hour", "2027-01-08T12:30:00-07:00"), ("This evening", "2027-01-08T18:00:00-07:00"),
                        ("Tomorrow morning", "2027-01-09T09:00:00-07:00"), ("Next week", "2027-01-11T09:00:00-07:00")]
            let shown = try read(late, in: "Asia/Kolkata", pinged: Date(minute, strategy: .iso8601))
            #expect(shown.contains("Tomorrow morning \(morning)T09:00:00+0530") && shown.last == "Next week 2027-01-11T09:00:00+0530")
        }
        // Another server's own words, and times in UTC, are left as they came.
        let own = [("In an hour", "2027-01-05T13:00:00-07:00"), ("After lunch", "2027-01-05T14:00:00-07:00")]
        #expect(ReminderLater.list(payload(own)).map(\.moment) == own.compactMap { ReminderMoment.date($0.1).map(ReminderMoment.time) })
        let inUTC = [("In an hour", "2027-01-05T20:00:00Z"), ("This evening", "2027-01-06T01:00:00Z")]
        #expect(ReminderLater.list(payload(inUTC)).map(\.moment) == inUTC.compactMap { ReminderMoment.date($0.1).map(ReminderMoment.time) })
    }

    /// Later on the notification itself, two hours after a ping from a Mac on another clock: its hour has
    /// passed, so it's this phone's evening or morning, and the long press offers the same.
    @Test func laterFromAMacElsewhereIsOurEvening() throws {
        let pinged = Date.now.addingTimeInterval(-7200)
        // Three and a half hours from here, whichever zone this runs in.
        let there = try #require(TimeZone(secondsFromGMT: TimeZone.current.secondsFromGMT() + 12_600))
        let write = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: there)
        func choice(_ label: String, _ hours: Double) -> [String: Any] {
            ["label": label, "moment": ["kind": "time", "at": pinged.addingTimeInterval(hours * 3600).formatted(write)]]
        }
        let userInfo: [String: Any] = ["reminderId": "r", "title": "Water the beans", "moment": ["kind": "time", "at": pinged.formatted(write)],
                                       "later": [choice("In an hour", 1), choice("This evening", 5.25), choice("Tomorrow morning", 20.25)]]
        guard case .reminderLater("r", .time(let next))? = NotificationActions.request(action: NotificationActions.reminderLaterAction, userInfo: userInfo, text: nil)
        else { Issue.record("Later did nothing"); return }
        #expect(next > .now)
        #expect([9, 18].contains(Calendar.current.component(.hour, from: next)) && Calendar.current.component(.minute, from: next) == 0)
        #expect(ReminderLater.ahead(ReminderLater.list(userInfo["later"], pinged: pinged), pinged: pinged).contains { $0.moment == .time(next) })
    }

    /// Long-pressed the morning after: "Tomorrow morning" was this morning, and said so only once it pinged
    /// again two hours later. Each says its own day by then, also from a server that has no "In an hour".
    @Test func laterFromLastNightSaysItsOwnDay() throws {
        func choice(_ label: String, _ day: Int, _ hour: Int) throws -> ReminderLater {
            ReminderLater(label: label, moment: .time(try at(2026, 12, day, hour)))
        }
        let night = try at(2026, 12, 22, 20), morning = try at(2026, 12, 23, 7)
        let pushed = [try choice("In an hour", 22, 21), try choice("Tomorrow morning", 23, 9), try choice("This weekend", 26, 10)]
        let shown = ReminderLater.ahead(pushed, now: morning)
        #expect(shown.map(\.label) == ["In an hour"] + pushed.dropFirst().map { $0.moment.words(now: morning) })
        #expect(shown[1].label.hasPrefix("Today 9") && !shown[2].label.contains("weekend"))
        #expect(shown.dropFirst().map(\.moment) == pushed.dropFirst().map(\.moment))
        // Through the evening it went, the words still hold.
        #expect(ReminderLater.ahead(pushed, now: night.addingTimeInterval(2 * 3600)).map(\.label) == pushed.map(\.label))
        let own = Array(pushed.dropFirst())
        #expect(ReminderLater.ahead(own, pinged: night, now: morning).first?.label.hasPrefix("Today 9") == true)
        #expect(ReminderLater.ahead(own, pinged: night, now: night) == own)
        // Sent just before midnight, its hour rounded into the next day.
        let late = [ReminderLater(label: "In an hour", moment: .time(try at(2026, 12, 23, 1))), try choice("Tomorrow morning", 23, 9)]
        #expect(ReminderLater.ahead(late, now: morning).last?.label.hasPrefix("Today 9") == true)
    }

    /// One picked, or read out of your words, goes to the server in its calendar.
    @Test(arguments: calendars)
    func aDayGoesToTheServerInItsCalendar(_ id: Calendar.Identifier) throws {
        let calendar = Calendar(identifier: id)
        for due in ["2026-12-24", "2026-12-24T09:30"] {
            let parts = try #require(TodoDue.parts(due, calendar: calendar))
            #expect(TodoDue.string(parts, calendar: calendar)?.hasPrefix(due) == true)
        }
        // Read from days before it: a day that has gone isn't taken.
        let typed = try #require(TodoWords.parse("Pay the rent on December 24, 2026", now: try at(2026, 12, 20), calendar: calendar).due)
        #expect(TodoDue.string(typed, calendar: calendar) == "2026-12-24")
    }

    /// The words' day and time, counted from today.
    private func read(_ words: String, now: Date = .now) throws -> (title: String, days: Int?, hour: Int?) {
        let parsed = TodoWords.parse(words, now: now), calendar = TodoDue.calendar()
        guard let due = parsed.due else { return (parsed.title, nil, nil) }
        let day = try #require(calendar.date(from: DateComponents(year: due.year, month: due.month, day: due.day)))
        return (parsed.title, calendar.dateComponents([.day], from: calendar.startOfDay(for: .now), to: day).day, due.hour)
    }

    /// A time of day already gone by means tomorrow's. It was dated this morning, sat under Now and never pinged.
    @Test func aTimeAlreadyPastIsTomorrows() throws {
        let night = Calendar.current.startOfDay(for: .now).addingTimeInterval(23.9 * 3600), dawn = Calendar.current.startOfDay(for: .now)
        for words in ["Take pills 7am", "Take pills at 7:00 AM", "Take pills by 7 a.m.", "7am take pills"] {
            #expect(try read(words, now: night) == ("Take pills", 1, 7) || read(words, now: night) == ("take pills", 1, 7), "\(words)")
            #expect(try read(words, now: dawn).days == 0, "\(words)")
        }
        #expect(try read("Eat at noon", now: night) == ("Eat", 1, 12))
        // A day you named is the day you meant.
        #expect(try read("Take pills today at 7am", now: night) == ("Take pills", 0, 7))
        #expect(try read("Take pills this morning", now: night).days == 0)
        #expect(try read("Take pills tomorrow at 7am", now: night) == ("Take pills", 1, 7))
    }

    /// A time said without a number, or in another language, is kept. It became the whole day, which pings
    /// at 9 in the morning.
    @Test func aTimeInWordsIsKept() throws {
        #expect(try read("Call dad tomorrow night") == ("Call dad", 1, 19))
        #expect(try read("Call dad friday night").hour == 19)
        #expect(try read("Llamar al dentista mañana a las 9") == ("Llamar al dentista", 1, 9))
        #expect(try read("Appeler Paul demain à 14h") == ("Appeler Paul", 1, 14))
        #expect(try read("Eat tomorrow at noon") == ("Eat", 1, 12))
        // A day alone stays the whole day.
        for words in ["Call dad tomorrow", "Llamar mañana", "Appeler demain", "Anrufen morgen"] {
            let read = try read(words)
            #expect(read.days == 1 && read.hour == nil, "\(words)")
        }
        #expect(try read("Call dad in 3 days").hour == nil)
    }

    /// A weekday and a bare number is a time that day, as "Tuesday at 3" is. It was read as a day of the
    /// month: "Meeting Tuesday 3" was dated weeks ago. A number that is that weekday's own date is the date,
    /// and one that can be neither leaves your words alone.
    @Test func aNumberAfterAWeekdayIsATime() throws {
        let calendar = TodoDue.calendar(), today = calendar.startOfDay(for: .now)
        var english = calendar
        english.locale = Locale(identifier: "en_US")
        let names = english.weekdaySymbols
        for (number, hour) in [(3, 15), (6, 18), (10, 10), (12, 12)] {
            // A weekday of the coming week whose date isn't that number.
            let ahead = try #require((1...6).first { calendar.component(.day, from: today.addingTimeInterval(Double($0) * 86400 + 43200)) != number })
            let name = names[calendar.component(.weekday, from: today.addingTimeInterval(Double(ahead) * 86400 + 43200)) - 1]
            #expect(try read("Meeting \(name) \(number)") == ("Meeting", ahead, hour), "\(name) \(number)")
        }
        let soon = today.addingTimeInterval(3 * 86400 + 43200)
        let name = names[calendar.component(.weekday, from: soon) - 1], day = calendar.component(.day, from: soon)
        #expect(try read("Dentist \(name) \(day)") == ("Dentist", 3, nil))
        // Its own date, already gone.
        let gone = try #require((7...20).first { calendar.component(.day, from: today.addingTimeInterval(43200 - Double($0) * 86400)) > 12 })
        let past = today.addingTimeInterval(43200 - Double(gone) * 86400)
        let words = "Dentist \(names[calendar.component(.weekday, from: past) - 1]) \(calendar.component(.day, from: past))"
        #expect(try read(words) == (words, nil, nil))
    }

    /// A day already gone never pings, so the words stay as you typed them.
    @Test func aDayAlreadyGoneIsLeftInTheWords() throws {
        let past = Date.now.addingTimeInterval(-3 * 86400).formatted(.dateTime.locale(Locale(identifier: "en_US")).month(.wide).day().year())
        for words in ["Dentist \(past)", "Call yesterday"] { #expect(try read(words) == (words, nil, nil)) }
    }

    /// "at 9" is the next 9 on the clock, from 7 in the morning on: nobody means 3 at night.
    @Test func atANumberIsTheNextTimeTheClockSaysIt() throws {
        let today = Calendar.current.startOfDay(for: .now)
        func at(_ hour: Double) -> Date { today.addingTimeInterval(hour * 3600) }
        #expect(try read("Call mom at 9", now: at(8)) == ("Call mom", 0, 9))
        #expect(try read("Call mom at 9", now: at(14.6)) == ("Call mom", 0, 21))
        #expect(try read("Call mom at 9", now: at(21.5)) == ("Call mom", 1, 9))
        #expect(try read("Gym at 6", now: at(8)) == ("Gym", 0, 18))
        #expect(try read("Call the vet at 3", now: at(20)) == ("Call the vet", 1, 15))
        #expect(try read("Lunch @ 12", now: at(14)) == ("Lunch", 1, 12))
        #expect(try read("Movie at 19", now: at(14)) == ("Movie", 0, 19))
        #expect(try read("at 9 call mom", now: at(8)) == ("call mom", 0, 9))
        for words in ["Bus at 45", "Meet Sam at 5 Guys", "Look at 9 flats"] { #expect(try read(words, now: at(8)) == (words, nil, nil)) }
    }

    /// Minutes and hours from now.
    @Test func aWhileFromNowIsRead() throws {
        let calendar = Calendar.current, now = Date.now
        for (words, minutes) in [("Stretch in 20 minutes", 20), ("Stretch in 1 min", 1), ("Stretch in an hour", 60), ("in 2 hours stretch", 120)] {
            let parsed = TodoWords.parse(words, now: now), then = calendar.dateComponents([.day, .hour, .minute], from: now.addingTimeInterval(Double(minutes) * 60))
            #expect(parsed.title.lowercased() == "stretch", "\(words)")
            #expect([parsed.due?.day, parsed.due?.hour, parsed.due?.minute] == [then.day, then.hour, then.minute], "\(words)")
        }
        #expect(try read("Learn Swift in 0 minutes").days == nil)
    }

    /// To-dos don't repeat, so "every Monday" isn't one Monday, and the words stay whole.
    @Test func everyDayIsLeftInTheWords() throws {
        for words in ["Water plants every Monday", "Every Monday water plants", "Standup every day at 9", "Call dad each Friday at 6pm", "Water plants every 2 weeks on Friday",
                      "Trash Mondays at 8", "Trash Mondays 8pm", "Take pills daily at 9", "Yoga Tuesdays at 6", "Practice weekdays at 4", "Rent monthly at 9"] {
            #expect(try read(words) == (words, nil, nil))
        }
        #expect(try read("Pack every shirt tomorrow") == ("Pack every shirt", 1, nil))
        #expect(try read("Read the daily news tomorrow") == ("Read the daily news", 1, nil))
    }
}
