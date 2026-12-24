import Foundation

/// Scripted turns for the fixture client. Each step is one SSE event as the server
/// would send it. Delays are seconds after the previous step.
enum FixtureScripts {
    struct Step: @unchecked Sendable {
        let after: Double
        let event: String
        let data: [String: Any]
    }

    struct Script: @unchecked Sendable {
        let steps: [Step]
        /// Messages the server posts into other threads with the reply (post cards), by thread id.
        var posts: [String: String] = [:]
    }

    static func script(for request: SendRequest, isMessages: Bool, sendIndex: Int) -> Script {
        let text = request.text.lowercased()
        if let answer = choiceAnswers.first(where: { text == $0.key.lowercased() }) { return short(answer.value) }
        // Six reminder cards in one reply, for the reminder deck.
        if text.contains("plan my day") { return FixtureDay.script(now: .now) }
        if text.contains("fail") || text.contains("error") { return failure }
        // Before the broad words below: "chart my week", "remind me to get coffee".
        if text.contains("chart") { return chart }
        // "I finished the rain barrel guide": the reply checks it off.
        if text.contains("finished") || text.contains("done with") { return reminderDone }
        if text.contains("remind") { return newReminder }
        if text.contains("this week") { return thisWeek }
        if text.contains("saturday") || text.contains("coffee") { return saturday }
        // A card taller than the screen, for where a long reply lands. Before "find me", below.
        if text.contains("recipe") { return recipe }
        if text.contains("link") || text.contains("find me") { return shopping }
        if text.contains("pack") || text.contains("checklist") { return packing }
        // The agent keeping the person's threads: "tidy up my threads", "post the decision to the rain garden thread".
        if text.contains("tidy") { return tidyThreads }
        if text.hasPrefix("post ") { return postToThread }
        // A long reply, for its long-press lift.
        if text.contains("reflect") { return longReflection }
        if isMessages { return messagesReply() }
        return [specFollowUp, planningChoice][sendIndex % 2]
    }

    // MARK: Builders

    private static func step(_ after: Double, _ event: String, _ data: [String: Any] = [:]) -> Step {
        Step(after: after, event: event, data: data)
    }

    private static func status(_ after: Double, _ text: String, tool: String? = nil) -> Step {
        var data: [String: Any] = ["text": text]
        if let tool { data["tool"] = tool }
        return step(after, "status", data)
    }

    /// Streams markdown a few words at a time, the way a token stream would arrive.
    private static func stream(_ markdown: String, pace: Double = 0.045) -> [Step] {
        var steps: [Step] = []
        var chunk = ""
        var words = 0
        for character in markdown {
            chunk.append(character)
            if character == " " || character == "\n" {
                words += 1
                if words >= 3 {
                    steps.append(step(pace, "delta", ["markdown": chunk]))
                    chunk = ""; words = 0
                }
            }
        }
        if !chunk.isEmpty { steps.append(step(pace, "delta", ["markdown": chunk])) }
        return steps
    }

    /// A reply that arrives whole at the end of a turn, as some servers send it.
    private static func all(_ markdown: String, after: Double) -> [Step] {
        [step(after, "delta", ["markdown": markdown])]
    }

    private static func card(_ after: Double, _ data: [String: Any]) -> Step {
        step(after, "card", data)
    }

    private static func short(_ markdown: String) -> Script {
        Script(steps: [step(0.3, "accepted"), status(0.6, "Writing it down.", tool: "Write")]
            + stream(markdown) + [step(0.2, "done")])
    }

    // MARK: Scripts

    /// The 40-second turn: status every few seconds, then one large delta.
    static let thisWeek = Script(steps: [
        step(0.4, "accepted"),
        status(1.2, "Reading this week's threads.", tool: "Read"),
        status(6.0, "Opening Rain garden, from Tuesday.", tool: "Read"),
        status(6.5, "Checking the weekend's messages.", tool: "Read"),
        status(7.0, "Looking at your to-dos.", tool: "reminders"),
        status(7.0, "Checking what's due.", tool: "reminders"),
        status(6.0, "Writing it up."),
    ] + all("""
    Six threads moved this week. Four are worth your time; two just need a glance.

    ## Worth a look

    | Thread | Day | Why it matters |
    |---|---|---|
    | Rain garden | Tue | The barrels and the low bed are decided |
    | River trip | Mon | Permission slips go home Monday |
    | Autumn reading | Wed | You started The Moonstone |
    | Day plan | Sat | The laundry goes first, then the rest |

    ## Just a glance

    - Two quick questions in Messages, both answered
    - The soup recipes you asked for on Thursday

    **One to-do is past due:** buying the rain barrels, from Monday. Want me to move it to Saturday?
    """, after: 5.5) + [
        step(0.2, "done"),
    ])

    static func messagesReply() -> Script {
        var steps = [step(0.3, "accepted"), status(0.8, "Reading the thread.", tool: "Read")]
        steps += stream("""
        Got it. I moved the haircut reminder to Thursday at 9 and kept your note about the new place in it.
        """)
        // Replies they might send next.
        steps.append(step(0.2, "done", ["suggestions": ["Perfect, thanks", "Make it 10 instead", "What's the address?"]]))
        return Script(steps: steps)
    }

    static let specFollowUp = Script(steps: [
        step(0.3, "accepted"),
        status(0.9, "Reading the thread.", tool: "Read"),
        status(1.6, "Reading the rain garden thread.", tool: "Read"),
    ] + stream("""
    Two questions are still open, in your words:

    1. Do the barrels need a first-flush diverter, or is a screen enough?
    2. Should the low bed get edging where it meets the portable?

    I'll bring them up again when the barrels come.
    """) + [
        step(0.2, "done"),
    ])

    static let planningChoice = Script(steps: [
        step(0.3, "accepted"),
        status(1.0, "Reading the rain garden thread.", tool: "Read"),
    ] + stream("""
    Two ways to take this, and they pull in different directions. The barrels are what the class will see \
    working first; the sign-up sheet is simpler to make but nobody will notice it.
    """) + [
        card(0.3, ["type": "choice", "question": "Which should I draft first?",
                   "options": ["The barrel list", "The sign-up sheet", "Both, barrels first"]]),
        step(0.2, "done"),
    ])

    static let choiceAnswers: [String: String] = [
        "The barrel list": "Barrels first. I'll write up what to buy tonight and put it in the rain garden thread by morning.",
        "The sign-up sheet": "The sign-up sheet first. It's small; I'll have a draft in the thread within the hour.",
        "Both, barrels first": "Both, barrels first. The barrel list lands tonight, the sign-up sheet tomorrow.",
        "Friday night": "Friday at 9pm: \"early walk tomorrow, shoes by the door.\"",
        "Saturday 6:30am": "Saturday at 6:30am: \"coffee walk, out the door by 7.\"",
        "No reminder": "No reminder, then.",
    ]

    /// Things to buy, as a gallery of link cards with prices: rain barrels for the school's
    /// rain garden, from two made-up stores.
    static let shopping = Script(steps: [
        step(0.3, "accepted"),
        status(0.8, "Searching Corner Hardware for barrels.", tool: "web_search"),
        status(1.2, "Checking Garden Supply Co.", tool: "web_search"),
    ] + stream("""
    Here are the closest. The [50 gallon barrel with a lid](https://example.com/corner-hardware/rain-barrel-50) \
    at Corner Hardware is the size you wanted, and the [slimline barrel](https://example.com/garden-supply/slimline-40) \
    at Garden Supply Co fits flat against a wall.
    """) + [
        card(0.3, ["type": "link", "url": "https://example.com/corner-hardware/rain-barrel-50",
                   "title": "50 Gallon Rain Barrel with Lid", "price": "$89.00", "site": "Corner Hardware"]),
        card(0.2, ["type": "link", "url": "https://example.com/corner-hardware/downspout-diverter",
                   "title": "Downspout Diverter Kit", "price": "$24.99", "site": "Corner Hardware"]),
        card(0.2, ["type": "link", "url": "https://example.com/garden-supply/slimline-40",
                   "title": "Slimline 40 Gallon Rain Barrel", "price": "$74.50", "site": "Garden Supply Co"]),
        step(0.2, "done", ["suggestions": ["The 50 gallon", "Both Corner Hardware ones", "Anything used?"]]),
    ])

    static let saturday = Script(steps: [
        step(0.3, "accepted"),
        status(1.0, "Checking Saturday's forecast.", tool: "web_search"),
        status(2.4, "Looking for coffee near the trail.", tool: "web_search"),
    ] + stream("""
    Saturday looks dry until about 2, then wind picks up. If you walk, go out early and make coffee the turnaround.

    Riverside Coffee opens at 7 and has benches out front.
    """) + [
        card(0.3, ["type": "place", "name": "Riverside Coffee", "address": "418 Main St, Springfield, OR",
                   "note": "Opens 7am. Benches out front.", "url": "https://example.com/riverside-coffee"]),
        card(0.2, ["type": "choice", "question": "Want a reminder?",
                   "options": ["Friday night", "Saturday 6:30am", "No reminder"]]),
        step(0.2, "done"),
    ])

    static let packing = Script(steps: [
        step(0.3, "accepted"),
        status(1.0, "Reading last trip's list.", tool: "Read"),
    ] + stream("Here's the list from last time, trimmed to what you actually used.\n") + [
        card(0.3, ["type": "checklist", "title": "Weekend bag",
                   "items": ["Charger and the short cable", "E-reader", "Running shoes", "Reading glasses", "The good notebook"]]),
        step(0.2, "done"),
    ])

    /// A card taller than any phone: a recipe, its steps to tick off.
    static let recipe = Script(steps: [
        step(0.3, "accepted"),
        status(1.0, "Finding the soup from Thursday.", tool: "Read"),
    ] + stream("Here's Thursday's soup, in the order you'd cook it.\n") + [
        card(0.3, ["type": "checklist", "title": "Tomato and white bean soup",
                   "items": ["Two cans of whole tomatoes", "One can of white beans, drained", "One onion and four cloves of garlic",
                             "A sprig of rosemary", "Three cups of stock", "Bread for the table",
                             "Chop the onion and slice the garlic", "Warm the oil in the big pot over medium",
                             "Cook the onion until it's soft, about 8 minutes", "Add the garlic and rosemary for a minute",
                             "Crush the tomatoes in by hand", "Pour in the stock and bring it to a simmer",
                             "Let it go 20 minutes with the lid off", "Stir in the beans for the last 5",
                             "Take the rosemary out", "Salt, pepper and a little more oil on top"]]),
        step(0.2, "done"),
    ])

    /// A reply with a picture: the server hands its images over with done.
    static let chart = Script(steps: [
        step(0.3, "accepted"),
        status(1.0, "Reading the week's to-dos.", tool: "reminders"),
        status(1.4, "Drawing the chart.", tool: "Bash"),
    ] + stream("""
    Eleven to-dos done this week, most of them on the weekend. Thursday was your busiest school day for them.
    """) + [
        step(0.2, "done", ["images": ["/app/v1/uploads/reply-fixture-runs.png"]]),
    ])

    /// A reminder you asked for: the server keeps it on your to-dos, and the card shows its row.
    static var newReminder: Script {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now
        let day = TodoDue.calendar().dateComponents([.year, .month, .day], from: tomorrow)
        let due = String(format: "%04d-%02d-%02dT09:00", day.year ?? 2026, day.month ?? 1, day.day ?? 1)
        return Script(steps: [
            step(0.3, "accepted"),
            status(0.9, "Adding it to your to-dos.", tool: "reminders"),
        ] + stream("I'll remind you tomorrow at 9.") + [
            card(0.3, ["type": "reminder", "id": "coffee-beans-tomorrow", "title": "Get coffee beans", "due": due,
                       "notes": "The dark roast from Riverside, if they have it"]),
            step(0.2, "done"),
        ])
    }

    /// The agent checking one off for the person.
    static let reminderDone = Script(steps: [
        step(0.3, "accepted"),
        status(0.8, "Looking at your to-dos.", tool: "reminders"),
    ] + stream("Nice. I checked it off.") + [
        card(0.3, ["type": "reminder-update", "match": "rain barrel guide", "id": "read-the-rain-barrel-guide",
                   "action": "complete", "why": "You said you finished reading it."]),
        step(0.2, "done"),
    ])

    /// Thread upkeep: the server renamed and pinned one and archived another before the cards
    /// came, and the reply links the renamed one.
    static let tidyThreads = Script(steps: [
        step(0.3, "accepted"),
        status(0.8, "Looking over your threads.", tool: "Read"),
    ] + stream("""
    Autumn reading is [Book club](\(Brand.scheme)://thread/t_reading) now and pinned, so it stays up top. \
    Slow Saturday is archived, since the walk's done.
    """) + [
        card(0.3, ["type": "thread-update", "id": "t_reading", "thread": "Book club", "title": "Book club",
                   "from": "Autumn reading", "pinned": true]),
        card(0.2, ["type": "thread-update", "id": "t_saturday", "thread": "Slow Saturday", "archived": true]),
        step(0.2, "done"),
    ])

    /// A post into another thread: the decision goes to the thread it belongs to, and the reply
    /// keeps the card that opens it.
    static let postToThread = Script(steps: [
        step(0.3, "accepted"),
        status(0.8, "Posting in Rain garden.", tool: "Write"),
    ] + stream("Posted it in the rain garden thread, so the decision sits with the rest of it.") + [
        card(0.3, ["type": "thread", "id": "t_capture", "title": "Rain garden"]),
        step(0.2, "done"),
    ], posts: ["t_capture": "Decided in the main thread: the barrels go in first, the plants after."])

    /// A reply many screens of the phone tall: the long-press lift shows its opening only.
    static let longReflection = Script(steps: [step(0.3, "accepted"), status(0.8, "Reading the week.", tool: "Read")]
        + all("""
        The run on Tuesday was the strongest of the month, and you almost skipped it. That is worth noticing before anything else.

        Look at the shape of this week. Monday you slept seven hours and felt flat. Tuesday you slept six and ran well. Wednesday you wrote for an hour before school and called it the best part of the day. What changed the day was whether the morning started with something you chose.

        Thursday evening went long at book club, and you said afterward that it was the first real conversation in weeks. Friday you were tired and kind about it. You moved the long run to Sunday instead of forcing it, and Sunday it went fine.

        Two things are still open. The rain barrel guide has waited nine days, and the reading list for Priya is promised but not sent. Neither is urgent. Both are small enough to finish in one sitting.

        If you want one thing for next week, keep the chosen morning. Writing, running, or reading, it does not matter which. The weeks it happens are the weeks you like.

        Want a reminder on Tuesday and Thursday mornings to keep them?
        """, after: 1.2) + [step(0.2, "done")])

    static let failure = Script(steps: [
        step(0.3, "accepted"),
        status(1.0, "Reading the thread.", tool: "Read"),
        step(2.5, "error", ["message": "The server lost the model connection before the reply finished.", "retryable": true]),
    ])
}
