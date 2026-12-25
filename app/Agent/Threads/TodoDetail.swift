import SwiftUI

/// One to-do's own page, pushed from To-dos in the panel: its words
/// and when, its next step, and its history (where it came from, how long it has sat, what
/// the agent tried, how often it raised it). Every change goes to the server through the
/// outbox, on the page at once. Done and Let go sit in the bar and bring you back to the list, and its Undo.
struct TodoDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dismiss) private var dismiss
    /// The server's id.
    let id: String

    @State private var title = ""
    @State private var step = ""
    /// The words the fields were filled with: only what you changed from them is written back,
    /// so a title or step changed elsewhere or by the agent while the page was open isn't
    /// overwritten by the page's older copy.
    @State private var filledTitle: String?
    @State private var filledStep: String?
    @FocusState private var focus: Field?
    @State private var pickedTime = Date.now

    private enum Field { case title, step }
    private static let inset: CGFloat = 24

    private var reminder: AgentReminder? { model.agentReminders?.first { $0.id == id } }

    var body: some View {
        List {
            if let reminder {
                TextField("Title", text: $title, prompt: Text("Title").foregroundStyle(Theme.quiet), axis: .vertical)
                    .accessibilityLabel("Title")
                    .font(Theme.Header.title)
                    .tracking(Theme.Header.titleTracking)
                    .lineLimit(1...4)
                    .focused($focus, equals: .title)
                    .modifier(ReturnIsDone(words: $title, editing: focus == .title) { focus = nil })
                    .padding(.vertical, 8)
                    .pageRow()
                Section { whenRows(reminder) } header: { header("When") }
                Section {
                    TextField("Add a next step", text: $step, prompt: Text("Add a next step").foregroundStyle(Theme.quiet),
                              axis: .vertical)
                        .accessibilityLabel("Next step")
                        .font(.body)
                        .lineLimit(1...3)
                        .focused($focus, equals: .step)
                        .modifier(ReturnIsDone(words: $step, editing: focus == .step) { focus = nil })
                        .padding(.vertical, 10)
                        .pageRow()
                } header: { header("Next step") }
                Section { history(reminder) } header: { header("History") }
            } else {
                Text("This to-do is off the list.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.quiet)
                    .pageRow()
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(0)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.paper)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if reminder != nil {
                ToolbarItem(placement: .bottomBar) {
                    Button("Let go") { finish(.letgo) { .letGo($0, id: id) } }
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    Button("Done") { finish(.done(at: .now)) { .done([$0], ids: [id]) } }
                        .font(.body.weight(.semibold))
                }
            }
        }
        .onAppear(perform: fill)
        // The list came in after the page, or the to-do changed elsewhere: a field you haven't
        // touched shows it.
        .onChange(of: reminder == nil) { _, gone in if !gone, filledTitle == nil { fill() } }
        .onChange(of: reminder?.title) { _, new in
            guard let new, focus != .title, title == filledTitle else { return }
            title = new
            filledTitle = new
        }
        .onChange(of: reminder?.nextStep) { _, new in
            guard filledStep != nil, focus != .step, step == filledStep else { return }
            step = new ?? ""
            filledStep = step
        }
        // Moved from its notification or by the agent: the picker shows the new time. It kept the old one, and
        // a new date alone put the old time back.
        .onChange(of: reminder?.moment?.date) { _, new in if let new { pickedTime = new } }
        // Focus leaving a field keeps what's in it, as the sheet's rows do.
        .onChange(of: focus) { old, _ in
            if old == .title { saveTitle() }
            if old == .step { saveStep() }
        }
        .onDisappear {
            saveTitle()
            saveStep()
        }
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(Theme.Label.sectionFont)
            .foregroundStyle(Theme.quiet)
            .textCase(nil)
            .padding(.top, 14)
            .listRowInsets(EdgeInsets(top: 0, leading: Self.inset, bottom: 0, trailing: Self.inset))
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: When

    /// Its time beside its picker, or a way to give it one.
    @ViewBuilder
    private func whenRows(_ reminder: AgentReminder) -> some View {
        if reminder.moment?.date != nil {
            // Under the word at the largest text sizes, and on a narrow iPhone before that: beside it, the
            // picker left it no room, and "Time" broke in two.
            let under = VStack(alignment: .leading, spacing: 8) {
                Text("Time").font(.body)
                timePicker
            }
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    under
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Text("Time").font(.body).fixedSize()
                            Spacer(minLength: 8)
                            timePicker
                        }
                        under
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .pageRow(line: true)
        } else {
            // A time only once you pick it, on its own day to start, its picker then beside it.
            Button { setTime(Self.firstTime(on: reminder.due)) } label: {
                Text("Add a time")
                    .font(.body)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pageRow(line: true)
        }
    }

    private var timePicker: some View {
        DatePicker("Time", selection: $pickedTime, displayedComponents: [.date, .hourAndMinute])
            .labelsHidden()
            .onChange(of: pickedTime) { _, date in setTime(date) }
    }

    private func setTime(_ date: Date) {
        guard reminder?.moment?.date != date else { return }
        let parts = TodoDue.calendar().dateComponents([.year, .month, .day, .hour, .minute], from: date)
        guard let words = TodoDue.string(parts) else { return }
        model.changeTodo(id, .patch(title: nil, due: words))
    }

    // MARK: History

    @ViewBuilder
    private func history(_ reminder: AgentReminder) -> some View {
        if reminder.acting, let thread = reminder.actingThreadId ?? reminder.threadId {
            Button { model.openThread(ofTodo: thread) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: Theme.agentSymbol)
                        .accessibilityHidden(true)
                    Text("\(Brand.name) is on it")
                }
                .font(.system(.body, weight: .medium))
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pageRow(line: true)
        }
        if let why = reminder.why {
            fact("Why", why)
        }
        if let origin = reminder.origin {
            if let thread = origin.threadId {
                Button { model.openThread(ofTodo: thread) } label: { factRow("From", Self.from(origin), opens: true) }
                    .buttonStyle(.plain)
                    .pageRow(line: true)
            } else {
                fact("From", Self.from(origin))
            }
        }
        if let since = reminder.since {
            fact("Since", Self.since(since))
        }
        ForEach(Array(reminder.tried.enumerated()), id: \.offset) { _, tried in
            if let thread = tried.threadId {
                Button { model.openThread(ofTodo: thread) } label: { factRow("Tried", Self.tried(tried), opens: true) }
                    .buttonStyle(.plain)
                    .pageRow(line: true)
            } else {
                fact("Tried", Self.tried(tried))
            }
        }
        if let raised = reminder.raised, raised.count > 0 {
            fact("Raised", Self.raised(raised))
        }
    }

    private func fact(_ name: String, _ value: String) -> some View {
        factRow(name, value, opens: false).pageRow(line: true)
    }

    private func factRow(_ name: String, _ value: String, opens: Bool) -> some View {
        // Over its value at the largest text sizes, as Time is over its picker: beside it, the name's
        // column broke it by the letter.
        let large = dynamicTypeSize.isAccessibilitySize
        let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return layout {
            Text(name)
                .font(.subheadline)
                .foregroundStyle(Theme.quiet)
                .frame(width: large ? nil : 64, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(value)
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if opens {
                    Image(systemName: "chevron.right")
                        .font(.footnote)
                        .foregroundStyle(Theme.quiet)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// "May 4, 19 days" (the year when it isn't this one); a recent one by its day.
    static func since(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let day = date.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<1: return "Today"
        case 1: return "Yesterday"
        default: return "\(day), \(days) days"
        }
    }

    /// Where it came from, after the row's own "From": the label alone reads "From your chat" in a list.
    static func from(_ origin: TodoOrigin) -> String {
        guard origin.label.hasPrefix("From ") else { return origin.label }
        let source = origin.label.dropFirst("From ".count)
        return source.prefix(1).uppercased() + source.dropFirst()
    }

    static func tried(_ tried: TodoTried) -> String {
        guard let at = tried.at else { return tried.label }
        return "\(tried.label), \(at.formatted(.dateTime.month(.abbreviated).day()))"
    }

    static func raised(_ raised: TodoRaised) -> String {
        let times = raised.count == 1 ? "Once" : "\(raised.count) times"
        guard let last = raised.last else { return times }
        return "\(times), last \(last.formatted(.dateTime.month(.abbreviated).day()))"
    }

    // MARK: Saving

    private func fill() {
        guard let reminder else { return }
        title = reminder.title
        step = reminder.nextStep ?? ""
        filledTitle = title
        filledStep = step
        if let time = reminder.moment?.date { pickedTime = time }
    }

    /// Whether a field's words are your change: different from what it was filled with and from
    /// the to-do as it stands. Never filled, nothing is yours.
    static func edited(_ words: String, filled: String?, now current: String) -> Bool {
        guard let filled else { return false }
        return words != filled.trimmingCharacters(in: .whitespacesAndNewlines) && words != current
    }

    /// What "Add a time" starts from: the to-do's own day at 9, or an hour from now when that has gone by
    /// today, so it still pings. Tomorrow at 9 with no day, or one that's over.
    nonisolated static func firstTime(on due: String?, now: Date = .now, calendar: Calendar = .current) -> Date {
        func morning(_ day: Date) -> Date { calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day }
        if let parts = due.flatMap({ TodoDue.parts($0, calendar: calendar) }), let day = TodoDue.calendar(calendar).date(from: parts) {
            if morning(day) > now { return morning(day) }
            let soon = ReminderLater.hour(from: now)
            if calendar.isDate(soon, inSameDayAs: day) { return soon }
        }
        return morning(calendar.date(byAdding: .day, value: 1, to: now) ?? now)
    }

    private func saveTitle() {
        let words = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let reminder, !words.isEmpty, Self.edited(words, filled: filledTitle, now: reminder.title) else {
            if words.isEmpty, let reminder { title = reminder.title }
            return
        }
        model.changeTodo(id, .patch(title: words, due: nil))
        filledTitle = words
    }

    private func saveStep() {
        let words = step.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let reminder, Self.edited(words, filled: filledStep, now: reminder.nextStep ?? "") else { return }
        model.changeTodo(id, .patch(title: nil, due: nil, nextStep: words))
        filledStep = words
    }

    /// Done or Let go, then back to the list, where its Undo waits.
    private func finish(_ change: TodoChange, undo: (String) -> TodoUndo) {
        saveTitle()
        saveStep()
        let title = reminder?.title ?? title
        model.changeTodo(id, change)
        model.offerUndo(undo(title))
        dismiss()
    }
}

private extension View {
    /// On the page's margin, no fill; a hairline under it when `line`.
    func pageRow(line: Bool = false) -> some View {
        alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            .listRowInsets(EdgeInsets(top: 0, leading: 24, bottom: 0, trailing: 24))
            .listRowBackground(Color.clear)
            .listRowSeparatorTint(Theme.quiet.opacity(0.1))
            .listRowSeparator(line ? .automatic : .hidden, edges: line ? .bottom : .all)
    }
}

// MARK: Peeks

/// The top of a to-do's page: its title, when, and its next step.
struct TodoPeek: View {
    @Environment(AppModel.self) private var model
    let id: String

    var body: some View {
        let reminder = model.agentReminders?.first { $0.id == id }
        VStack(alignment: .leading, spacing: 12) {
            if let reminder {
                Text(reminder.title)
                    .font(Theme.Header.title)
                    .tracking(Theme.Header.titleTracking)
                    .fixedSize(horizontal: false, vertical: true)
                if let moment = reminder.moment {
                    Text(moment.words())
                        .font(.subheadline)
                        .foregroundStyle(Theme.quiet)
                }
                if let next = reminder.nextStep, !next.isEmpty {
                    PeekLine(systemImage: "arrow.right", words: next)
                }
                if let why = reminder.why, !why.isEmpty {
                    Text(why)
                        .font(.subheadline)
                        .foregroundStyle(Theme.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(24)
    }
}

/// A message a row lands on, its words and its cards as the thread shows them.
struct MessagePeek: View {
    let message: Message

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let words = message.markdown ?? message.text, !words.isEmpty {
                MarkdownView(words)
            }
            ForEach(Array((message.cards ?? []).enumerated()), id: \.offset) { index, card in
                CardView(card: card, context: CardContext(key: "\(message.id)-\(index)"))
            }
        }
        .padding(24)
    }
}

private struct PeekLine: View {
    let systemImage: String
    let words: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(Theme.quiet)
                .accessibilityHidden(true)
            Text(words)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
    }
}
