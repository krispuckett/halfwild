import SwiftUI
#if os(iOS)
import UIKit
#endif

/// The to-do list, in the Upcoming rows' own grammar (a tap on the words changes them
/// in place, a tap on the time brings the same compact picker, a tap on the rest opens the row,
/// the slot under a row says what went wrong). The server's list is the one list: every change
/// goes to the server (AppModel.changeTodo), shown at once. This is
/// only the list: the scroll, the measuring and the glass belong to UpcomingCardContent.
struct TodoList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The card's one field being changed, by row key.
    var editing: FocusState<String?>.Binding
    /// The row whose date picker is showing.
    @Binding var picking: String?
    /// A row's own page in the To-dos page, by the server's id: on the phone's card, a tap on the
    /// rest of a row opens it there, and Let go moves to a long press.
    var open: ((String) -> Void)? = nil

    /// Ticked or let go here and still on screen: the row, struck, then its Undo. Held here because
    /// the list drops one at once.
    @State private var checked: [String: TodoItem] = [:]
    /// Of those, the ones whose row has given way to its Undo.
    @State private var undoable = CardUndos()
    /// And the ones that were let go, for the words beside that Undo.
    @State private var lettingGo: Set<String> = []
    /// Ticked or let go here and gone from the screen, kept out until the server's next list agrees.
    @State private var gone: Set<String> = []
    /// Where a row stays while its date is being picked: a new date would otherwise move
    /// it to another group under your finger. It moves when the picker is put down.
    @State private var pinned: [String: TodoItem] = [:]
    /// The row the server refused, which says so until the next try.
    @State private var problem: (id: String, words: String)?
    @State private var addProblem: String?
    /// A catch whose Undo is on its way to the server.
    @State private var removing: String?
    @State private var ticks = 0
    /// Each row's latest tick, so an earlier tick's clock or answer never acts on a later one.
    @State private var taps = TapTokens<String>()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The server's list alone: a spinner until it comes.
            #if os(iOS)
            NewTodoRow(editing: editing, problem: addProblem, add: add)
            #endif
            if model.agentReminders == nil {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .accessibilityLabel("Loading")
            }
            if model.agentReminders?.isEmpty == false || !checked.isEmpty {
                // Each row's own copy by id, made once for the list, for speed: looked up row by
                // row, the merged list was made again for every row it held.
                let listed = Dictionary(merged.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                ForEach(sections) { section in
                    Text(section.group.title)
                        .font(Theme.Label.sectionFont)
                        .foregroundStyle(Theme.quiet)
                        .padding(.top, 14)
                        .padding(.bottom, 2)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(Array(section.items.enumerated()), id: \.element.id) { index, placed in
                        VStack(spacing: 0) {
                            if index > 0 { hairline }
                            row(placed, in: section.group, listed: listed)
                        }
                        // A row leaving fades; nothing slides in (as in Upcoming).
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    }
                }
            }
        }
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.7), trigger: ticks)
        .onChange(of: picking) { old, new in
            // Put down: the row goes to the group its new date belongs in.
            if let old, old.hasPrefix(Self.prefix), new != old {
                moving { pinned[String(old.dropFirst(Self.prefix.count))] = nil }
            }
            if let new, new.hasPrefix(Self.prefix) {
                let id = String(new.dropFirst(Self.prefix.count))
                pinned[id] = current(id)
            }
        }
        .onChange(of: listedIDs) {
            // Once the server's list leaves out what was ticked here, it needn't be held out.
            gone.formIntersection(listedIDs)
        }
    }

    static let prefix = "todo:"

    // MARK: What shows

    /// The list as it reads now: the server's list, less what was ticked here, plus the ticked rows
    /// still settling where they were.
    private var shown: [TodoItem] {
        let listed = merged.filter { !gone.contains($0.id) && checked[$0.id] == nil }
        return listed + checked.values
    }

    /// The server's open ones.
    private var merged: [TodoItem] {
        TodoMerge.merge(nil, model.agentReminders)
    }

    private var listedIDs: Set<String> { Set(merged.map(\.id)) }

    /// Grouped where each row sits, which for a row being picked is where it was.
    private var sections: [TodoSection] {
        TodoSection.sections(shown.map { item in
            guard let before = pinned[item.id] else { return item }
            var placed = item
            placed.due = before.due
            return placed
        })
    }

    private func current(_ id: String) -> TodoItem? {
        checked[id] ?? merged.first { $0.id == id }
    }

    @ViewBuilder
    private func row(_ placed: TodoItem, in group: TodoGroup, listed: [String: TodoItem]) -> some View {
        let item = checked[placed.id] ?? listed[placed.id] ?? placed
        if undoable.contains(item.id) {
            UndoLine(words: undoWords(item),
                     symbol: lettingGo.contains(item.id) ? "xmark" : "checkmark") { undo(item) }
                .transition(.opacity)
        } else {
            TodoRow(item: item, group: group, checked: checked[item.id] != nil,
                    problem: problem?.id == item.id ? problem?.words : nil,
                    editing: editing, picking: $picking,
                    check: { check(item) }, rename: { rename(item, to: $0) }, move: { move(item, to: $0) },
                    stays: { checked[item.id] == nil && !gone.contains(item.id) && listedIDs.contains(item.id) },
                    letGo: { letGo(item) },
                    undoCatch: offersUndo(item) ? { undoCatch(item) } : nil, undoing: removing == item.id,
                    openActing: item.agent?.acting == true ? { openActing(item) } : nil,
                    open: open.flatMap { open in item.agentID.map { id in { open(id) } } })
                .transition(.opacity)
        }
    }

    private var hairline: some View {
        Rectangle().fill(Theme.line).frame(height: 0.5).padding(.trailing, 8)
    }

    // MARK: Changing them (on the server alone)

    /// Done on the server, shown at once, so closing the card can't lose it; the row stays struck
    /// for a second, then gives way to an Undo for a few more. A second tap
    /// while it's struck puts it back.
    private func check(_ item: TodoItem) {
        if checked[item.id] != nil { return undo(item) }
        problem = nil
        guard let id = item.agentID else { return }
        finishUndos()
        // Held here before the list drops it: after, the row was gone for a moment, the next one slid up
        // into its place, and it came back.
        withAnimation(reduceMotion ? nil : DoneMark.animation) { checked[item.id] = item }
        let sent = model.changeTodo(id, .done(at: .now))
        let token = taps.tap(item.id)
        Task {
            guard !(await sent.value), taps.isLatest(token, for: item.id) else { return }
            // The server didn't take it: back, saying so.
            moving { putBack(item) }
            problem = (item.id, "Couldn't reach \(Brand.name).")
        }
        ticks += 1
        Task {
            try? await Task.sleep(for: .seconds(1))
            guard taps.isLatest(token, for: item.id), checked[item.id] != nil, !undoable.contains(item.id) else { return }
            moving { undoable.offer(item.id) }
            await waitForUndo(item, token: token)
        }
    }

    private func undoWords(_ item: TodoItem) -> String {
        lettingGo.contains(item.id) ? "Let go: \(item.title)" : "Done: \(item.title)"
    }

    /// Four seconds with its Undo showing, then the row is gone. With VoiceOver or Switch Control it
    /// waits for the next one, or for the card to close: nobody got to it in four seconds.
    private func waitForUndo(_ item: TodoItem, token: UUID) async {
        VoiceOver.say("\(undoWords(item)). Undo is available.")
        guard !undoable.waiting.contains(item.id) else { return }
        try? await Task.sleep(for: .seconds(4))
        guard taps.isLatest(token, for: item.id), undoable.contains(item.id) else { return }
        taps.finish(token, for: item.id)
        moving { leave(item.id) }
    }

    /// The Undos that waited for VoiceOver or Switch Control go as another to-do is done or let go.
    private func finishUndos() {
        let waiting = undoable.waiting
        guard !waiting.isEmpty else { return }
        moving {
            for id in waiting {
                taps.clear(id)
                leave(id)
            }
        }
    }

    private func leave(_ id: String) {
        checked[id] = nil
        undoable.remove(id)
        lettingGo.remove(id)
        gone.insert(id)
    }

    /// Open again on the server (POST reminders/:id/reopen), at its own moment: one with no
    /// moment comes back too, where Later to its own moment left it done.
    private func undo(_ item: TodoItem) {
        guard let id = item.agentID else { return }
        taps.clear(item.id)
        model.changeTodo(id, .reopen(nil))
        moving { putBack(item) }
    }

    private func putBack(_ item: TodoItem) {
        checked[item.id] = nil
        undoable.remove(item.id)
        lettingGo.remove(item.id)
        gone.remove(item.id)
    }

    /// Let go: the row gives way at once to the Undo a Done has.
    private func letGo(_ item: TodoItem) {
        guard let id = item.agentID else { return }
        problem = nil
        finishUndos()
        // Held first, as in check.
        moving {
            checked[item.id] = item
            lettingGo.insert(item.id)
            undoable.offer(item.id)
        }
        let sent = model.changeTodo(id, .letgo)
        let token = taps.tap(item.id)
        Task {
            guard !(await sent.value), taps.isLatest(token, for: item.id) else { return }
            moving { putBack(item) }
            problem = (item.id, "Couldn't reach \(Brand.name).")
        }
        Task { await waitForUndo(item, token: token) }
    }

    // MARK: The server's catches

    /// A catch can be taken back for a day after it was caught.
    private func offersUndo(_ item: TodoItem) -> Bool {
        guard let reminder = item.agent, reminder.caught else { return false }
        return (reminder.at ?? .now) > .now.addingTimeInterval(-24 * 3600)
    }

    /// Gone from the server; the row fades.
    private func undoCatch(_ item: TodoItem) {
        guard let id = item.agentID, removing == nil else { return }
        removing = item.id
        moving { _ = gone.insert(item.id) }
        let sent = model.changeTodo(id, .remove)
        Task {
            let ok = await sent.value
            removing = nil
            if !ok {
                moving { _ = gone.remove(item.id) }
                problem = (item.id, "Couldn't reach \(Brand.name).")
            }
        }
    }

    /// The thread the agent is doing it in.
    private func openActing(_ item: TodoItem) {
        guard let thread = item.agent?.actingThreadId ?? item.agent?.threadId else { return }
        model.openThread(ofTodo: thread)
    }

    /// New words, on the server (PATCH reminders/:id).
    private func rename(_ item: TodoItem, to title: String) {
        problem = nil
        guard let id = item.agentID else { return }
        refusedIfNot(item, model.changeTodo(id, .patch(title: title, due: nil)))
    }

    /// A new day or time, on the server; it moves to its group when the picker is put down.
    private func move(_ item: TodoItem, to due: DateComponents?) {
        problem = nil
        guard let id = item.agentID, let due, let words = TodoDue.string(due) else { return }
        moving { _ = model.changeTodo(id, .patch(title: nil, due: words)) }
    }

    /// The field's words, a time read out of them, onto the server's list (POST reminders),
    /// on the list at once.
    private func add(_ words: String) -> Bool {
        addProblem = nil
        let parsed = TodoWords.parse(words)
        guard !parsed.title.isEmpty else { return true }
        moving { _ = model.createTodo(parsed.title, due: parsed.due) }
        return true
    }

    /// A change the server didn't take says so in its row.
    private func refusedIfNot(_ item: TodoItem, _ sent: Task<Bool, Never>) {
        Task {
            guard !(await sent.value) else { return }
            withAnimation(reduceMotion ? nil : Theme.spring) { problem = (item.id, "Couldn't save it.") }
        }
    }

    /// A change that moves rows, in the card's spring, with the card's height following it.
    private func moving(_ change: () -> Void) {
        model.todosMoveUntil = .now.addingTimeInterval(0.6)
        withAnimation(reduceMotion ? nil : Theme.spring, change)
    }
}

/// The card's rows that have given way to their Undo. Whether one waits for VoiceOver or Switch Control is
/// settled as it's offered: asked again later, one offered with VoiceOver on and left with it off stayed until
/// the card closed.
@MainActor
struct CardUndos {
    private var offered: Set<String> = []
    /// The ones with no clock.
    private(set) var waiting: Set<String> = []

    func contains(_ id: String) -> Bool { offered.contains(id) }

    mutating func offer(_ id: String) {
        offered.insert(id)
        if VoiceOver.needsTime() { waiting.insert(id) }
    }

    mutating func remove(_ id: String) {
        offered.remove(id)
        waiting.remove(id)
    }
}

// MARK: Rows

/// How long one has waited: "Since" and its date, for a to-do with no time on it, first seen
/// a week or more ago, in its row's time slot.
enum TodoAge {
    static func words(_ reminder: AgentReminder?, now: Date, calendar: Calendar = .current) -> String? {
        guard let reminder, reminder.moment?.date == nil, reminder.due == nil, let since = reminder.since,
              since <= now.addingTimeInterval(-7 * 86400) else { return nil }
        let sameYear = calendar.component(.year, from: since) == calendar.component(.year, from: now)
        return "Since " + since.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
    }

    /// The age and origin lines on; -todosAgeLine NO draws the rows as before, for a before and
    /// after pair.
    static var shows: Bool {
        #if DEBUG
        UserDefaults.standard.string(forKey: "todosAgeLine") != "NO"
        #else
        true
        #endif
    }
}

/// One to-do's row, in the swipe-up card and on the To-dos page alike: the ring, the words
/// (a tap changes them in place), the time (a tap brings the picker), where it came from, and on the
/// card an opened row's Let go.
struct TodoRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The ring's column, growing with the ring.
    @ScaledMetric(relativeTo: .title3) private var markColumn: CGFloat = 31
    /// The row as it reads now.
    let item: TodoItem
    /// The group it sits in, which says the day so the row needn't.
    let group: TodoGroup
    let checked: Bool
    /// What the server refused about it, in the slot kept for problems.
    let problem: String?
    var editing: FocusState<String?>.Binding
    @Binding var picking: String?
    let check: () -> Void
    let rename: (String) -> Void
    let move: (DateComponents?) -> Void
    /// Still open and on the list: one ticked, let go or put in Select isn't given today by its picker.
    var stays: () -> Bool = { true }
    /// Let go, on the opened row, the word the Waiting rows use.
    var letGo: (() -> Void)? = nil
    /// A catch's way back, for a day.
    var undoCatch: (() -> Void)? = nil
    var undoing = false
    /// The agent is doing it: a tap on that line opens where.
    var openActing: (() -> Void)? = nil
    /// On the page: a tap on the row opens the to-do's own page instead of opening it in place.
    var open: (() -> Void)? = nil

    /// The words in the field, while they're being changed.
    @State private var words: String?
    @State private var pick = DatePick()
    /// Open in place, all its words showing, and which of them run past their lines.
    @State private var opened = false
    @State private var cutParts: Set<String> = []
    private var cut: Bool { !cutParts.isEmpty && !checked }

    private var key: String { TodoList.prefix + item.id }

    private func marksCut(_ part: String) -> (Bool) -> Void {
        { isCut in if isCut { cutParts.insert(part) } else { cutParts.remove(part) } }
    }

    /// Opened in place or folded, the card's height following in the same spring.
    private func toggle() {
        if let open { return open() }
        model.todosMoveUntil = .now.addingTimeInterval(0.6)
        withAnimation(reduceMotion ? nil : Theme.spring) { opened.toggle() }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Button(action: check) {
                DoneMark(done: checked)
                    .frame(width: markColumn, height: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // The square's middle on the words' middle, as the checklist sets it.
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            .accessibilityLabel(checked ? "Completed \(item.title)" : "Complete \(item.title)")
            .accessibilityAddTraits(checked ? .isSelected : [])
            VStack(alignment: .leading, spacing: 3) {
                if item.agent != nil {
                    // The agent's own: its words with the time beside them, as an
                    // Activity row sets them (under them at the largest text sizes, where
                    // beside them the words had no room), then where it came from.
                    let layout = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
                    layout {
                        title
                        if picking != key, words == nil, group != .later, let moment = slotWords {
                            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 8) }
                            // A tap on the time brings the picker, as a dated row's line does.
                            Text(moment)
                                .font(.caption)
                                .foregroundStyle(Theme.quiet)
                                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
                                .contentShape(Rectangle())
                                .gesture(TapGesture().onEnded(startPicking), isEnabled: !checked && words == nil)
                        }
                    }
                    // While the words change the date shows too, "No date" with it, so there's one to tap.
                    if picking == key || words != nil { when }
                    why
                    // At the largest sizes a catch's Undo takes its own line: over the why it
                    // covered the words.
                    if dynamicTypeSize.isAccessibilitySize, undoCatch != nil, !checked, !opened { actions }
                    if let openActing { acting(openActing) }
                    if opened, !checked, words == nil, picking != key, letGo != nil || undoCatch != nil { actions }
                } else {
                    title
                    when
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.circle")
                        .font(.subheadline)
                        .foregroundStyle(Theme.failure)
                        .padding(.top, 2)
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            // A row opens on a tap anywhere but its words and its time, its Let go there; open, a tap
            // there folds it. To the row's edge, or the room past a short to-do's words did nothing.
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(TapGesture().onEnded(toggle), isEnabled: (cut || opened || opens || open != nil) && words == nil && picking != key)
            .accessibilityElement(children: words == nil && picking != key ? .combine : .contain)
            .accessibilityActions {
                if let open { Button("Open", action: open) }
                if open == nil, cut || opened, words == nil { Button(opened ? "Collapse" : "Expand", action: toggle) }
                if words == nil { Button("Change the words", action: startEditing) }
                if picking != key { Button("Change the date", action: startPicking) }
                if let undoCatch { Button("Undo", action: undoCatch) }
                if let letGo, !checked { Button("Let go", action: letGo) }
            }
        }
        .padding(.vertical, item.agent != nil ? 6 : 2)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A catch's Undo, over the row beside its why, as Activity sets its Undo; open, it sits with
        // Let go on the row's own line.
        .overlay(alignment: .bottomTrailing) {
            if let undoCatch, !checked, !opened, !dynamicTypeSize.isAccessibilitySize {
                Button(action: undoCatch) {
                    Text("Undo")
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .padding(.trailing, 8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .disabled(undoing)
                .transition(.opacity)
                .accessibilityLabel("Undo")
            }
        }
        .animation(reduceMotion ? nil : DoneMark.animation, value: checked)
        // Focus moving anywhere else (Return, a tap elsewhere, a scroll) keeps the words.
        .onChange(of: editing.wrappedValue) { old, new in
            if old == key, new != key { finishEditing() }
        }
        // On the card, where a tap opens its page, Let go is on a long press, under a peek at
        // the page.
        .peek(key, open != nil && words == nil ? item.agentID.map(PeekPreview.todo) : nil,
              items: open != nil && !checked && words == nil ? letGo.map { [PeekItem(title: "Let go", systemImage: "xmark", action: $0)] } ?? [] : [],
              open: words == nil ? open : nil)
    }

    // MARK: The agent's own

    /// Beside the words: the time under Now and Today, the day and time under Later.
    private var momentWords: String? {
        guard let date = item.moment?.date ?? item.dueDate() else { return nil }
        let timed = item.moment?.date != nil || item.hasTime
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return timed ? date.formatted(date: .omitted, time: .shortened) : nil }
        let text = PlainWhen.text(date)
        guard timed else { return PlainWhen.day(date) }
        return text == PlainWhen.day(date) ? text + " " + date.formatted(date: .omitted, time: .shortened) : text
    }

    /// The time slot: its time, else for one with no date that first came up over a week ago,
    /// how long it's been on your list ("Since" and its date).
    private var slotWords: String? {
        momentWords ?? (TodoAge.shows ? TodoAge.words(item.agent, now: .now) : nil)
    }

    /// Every one of the server's opens in place now, so its Let go is a tap away.
    private var opens: Bool { item.agent != nil && !checked && letGo != nil }

    /// The opened row's own line: a catch's Undo, then Let go, at its end as a Waiting
    /// row's word sits.
    private var actions: some View {
        HStack(spacing: 18) {
            Spacer(minLength: 8)
            if let undoCatch {
                Button(action: undoCatch) { actionWord("Undo") }
                    .buttonStyle(PressStyle())
                    .disabled(undoing)
                    .accessibilityLabel("Undo")
            }
            if let letGo {
                Button(action: letGo) { actionWord("Let go") }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("Let go: \(item.title)")
            }
        }
        .transition(.opacity)
    }

    private func actionWord(_ word: String) -> some View {
        Text(word)
            .font(.system(.subheadline, weight: .semibold))
            .foregroundStyle(Theme.ink)
            .fixedSize()
            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
            .contentShape(Rectangle())
    }

    /// Where it came from, quietly; one the agent picked up from something said leads with
    /// "Heard you". With no why, the origin's words take its place.
    @ViewBuilder private var why: some View {
        let caught = item.agent?.caught == true
        let reason = item.agent?.why ?? (TodoAge.shows ? item.agent?.origin?.label : nil)
        // Under Later the day goes first on this line: beside the words it crowds them.
        let line = [group == .later ? slotWords : nil, reason].compactMap { $0 }.joined(separator: ", ")
        if !line.isEmpty {
            OpeningText(lines: 2, open: opened, cut: marksCut("why")) {
                Group {
                    if caught {
                        Text("\(Text("Heard you").fontWeight(.medium).foregroundStyle(Theme.ink.opacity(0.62))), \(line)")
                    } else {
                        Text(line)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(Theme.quiet)
            }
            // Room for the Undo on its line.
            .padding(.trailing, undoCatch != nil && !dynamicTypeSize.isAccessibilitySize ? 52 : 0)
        } else if caught {
            Text("Heard you")
                .font(.system(.subheadline, weight: .medium))
                .foregroundStyle(Theme.ink.opacity(0.62))
        } else if undoCatch != nil, !dynamicTypeSize.isAccessibilitySize {
            Color.clear.frame(height: 20)
        }
    }

    /// The agent's "is on it" line, with its mark; a tap opens the thread it's doing it in.
    private func acting(_ open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: Theme.agentSymbol)
                    .accessibilityHidden(true)
                Text("\(Brand.name) is on it")
            }
            .font(.system(.subheadline, weight: .medium))
            .foregroundStyle(Theme.ink)
            .frame(minHeight: 30, alignment: .leading)
            .fingerTap(height: 30)
        }
        .buttonStyle(PressStyle())
        .disabled(checked)
        .padding(.top, 1)
        .accessibilityHint("Opens its thread")
    }

    // MARK: Changing it

    /// The words: a tap turns them into a field in the same place, in the same type.
    @ViewBuilder private var title: some View {
        if words != nil {
            TextField("", text: Binding { words ?? "" } set: { words = $0 }, axis: .vertical)
                .font(.system(.body, weight: .medium))
                .lineLimit(1...3)
                .modifier(FieldFirstBaseline())
                .focused(editing, equals: key)
                .modifier(ReturnIsDone(words: Binding { words ?? "" } set: { words = $0 }, editing: editing.wrappedValue == key) {
                    editing.wrappedValue = nil
                })
                .onKeyPress(.escape) {
                    words = item.title
                    editing.wrappedValue = nil
                    return .handled
                }
                .onAppear { editing.wrappedValue = key }
                // The card going away mid-change keeps the change too.
                .onDisappear(perform: finishEditing)
                .accessibilityLabel(item.title)
        } else {
            OpeningText(lines: dynamicTypeSize.isAccessibilitySize ? 5 : 3, open: opened, cut: marksCut("title")) {
                StruckText(text: item.title, progress: checked ? 1 : 0, font: .system(.body, weight: .medium))
            }
            // A cut row opens first; open, the words change as a whole row's do. The server's own change
            // here too (PATCH reminders/:id).
            .gesture(TapGesture().onEnded { cut && !opened ? toggle() : startEditing() }, isEnabled: !checked)
        }
    }

    /// The date, and the list when there's more than one. A tap puts the system's compact
    /// picker in the line's place: the day, and the time when it has one.
    @ViewBuilder private var when: some View {
        if picking == key {
            HStack(spacing: 14) {
                DatePicker("Date", selection: Binding { pick.day } set: { pick.day = $0; pick.unsaved = true },
                           displayedComponents: item.hasTime ? [.date, .hourAndMinute] : [.date])
                    .datePickerStyle(.compact)
                    .labelsHidden()
                    // Once it settles: the time wheels report every stop on the way to your choice.
                    .task(id: pick.day) {
                        guard pick.unsaved else { return }
                        try? await Task.sleep(for: .seconds(0.8))
                        guard !Task.isCancelled else { return }
                        commitPick()
                    }
                    .onDisappear(perform: commitPick)
                // The server's own keep a time once they have one: no clearing it from here.
                if item.due == nil || item.agent == nil {
                    Button {
                        pick = DatePick()
                        picking = nil
                        if item.due != nil { move(nil) }
                    } label: {
                        Text("No date")
                            .font(.system(.subheadline, weight: .medium))
                            .foregroundStyle(Theme.ink)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .transition(.opacity)
        } else if let line {
            OpeningText(lines: 2, open: opened, cut: marksCut("when")) {
                Text(line)
                    .font(.subheadline)
                    .foregroundStyle(Theme.quiet)
            }
            .gesture(TapGesture().onEnded { cut && !opened ? toggle() : startPicking() }, isEnabled: !checked)
        }
    }

    /// Under Now and Today, today's only the time (the header says the day); elsewhere the day
    /// and time in Upcoming's words. While the words are being changed the date always
    /// shows, "No date" too, so there's a date to tap.
    private var line: String? {
        var parts: [String] = []
        if let date = item.dueDate() {
            if words == nil, group == .today || group == .now, Calendar.current.isDateInToday(date) {
                if item.hasTime { parts.append(date.formatted(date: .omitted, time: .shortened)) }
            } else if item.hasTime {
                // Past the week Upcoming's words drop the time; a to-do keeps it.
                let text = PlainWhen.text(date)
                parts.append(text == PlainWhen.day(date) ? text + " " + date.formatted(date: .omitted, time: .shortened) : text)
            } else {
                parts.append(PlainWhen.day(date))
            }
        } else if words != nil {
            parts.append("No date")
        }
        // One list now: no list's name, and no agent's name for the ones it put in.
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func startEditing() {
        guard !checked else { return }
        if picking != nil { picking = nil }
        words = item.title
    }

    /// Return, a tap elsewhere, a scroll or the card closing: new words save. Emptied or
    /// untouched, the old words stay.
    private func finishEditing() {
        guard let typed = words else { return }
        words = nil
        let next = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !next.isEmpty, next != item.title else { return }
        rename(next)
    }

    private func startPicking() {
        // The server's own take a new time from here too (PATCH reminders/:id).
        guard !checked else { return }
        pick = DatePick(opening: item)
        editing.wrappedValue = nil
        withAnimation(reduceMotion ? nil : Theme.content) { picking = key }
    }

    private func commitPick() {
        if let due = pick.save(on: item, stays: stays()) { move(due) }
    }
}

/// The day a row's picker shows, until it's saved.
struct DatePick {
    var day = Date.now
    /// Chosen, and not saved yet.
    var unsaved = false
    /// It opened on today for a to-do with no date: put down there, today is what the to-do gets.
    private var offered = false

    init() {}

    init(opening item: TodoItem) {
        day = item.dueDate() ?? Calendar.current.startOfDay(for: .now)
        offered = item.due == nil
    }

    /// What to save now, or nil when the to-do has it already. One that doesn't stay gets only a day you chose.
    mutating func save(on item: TodoItem, stays: Bool = true) -> DateComponents? {
        guard unsaved || (offered && stays) else { return nil }
        unsaved = false
        offered = false
        let timed = item.hasTime
        if let was = item.dueDate(),
           Calendar.current.isDate(day, equalTo: was, toGranularity: timed ? .minute : .day) { return nil }
        let parts: Set<Calendar.Component> = timed ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day]
        return TodoDue.calendar().dateComponents(parts, from: day)
    }
}

/// The top row: "New to-do", which a tap turns into a field. Return adds it to your
/// default list, with any time your words give it (TodoWords).
/// The row that takes a new to-do, in the card and on the page: "New to-do" until it's
/// tapped, then a field in the same place, its words read for a day or a time.
struct NewTodoRow: View {
    var editing: FocusState<String?>.Binding
    let problem: String?
    /// False keeps the words in the field.
    let add: (String) -> Bool
    /// Its words, and its field's key.
    var label = "New to-do"
    var key = TodoList.prefix + "new"

    @State private var words: String?
    /// The ring's column, growing with the rows' rings.
    @ScaledMetric(relativeTo: .title3) private var markColumn: CGFloat = 31

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Image(systemName: "plus")
                .foregroundStyle(Theme.quiet)
                .frame(width: markColumn, height: 44, alignment: .leading)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if words != nil {
                    TextField(label, text: Binding { words ?? "" } set: { words = $0 }, prompt: Text(label).foregroundStyle(Theme.quiet),
                              axis: .vertical)
                        .font(.system(.body, weight: .medium))
                        .lineLimit(1...3)
                        .modifier(FieldFirstBaseline())
                        .focused(editing, equals: key)
                        .modifier(ReturnIsDone(words: Binding { words ?? "" } set: { words = $0 }, editing: editing.wrappedValue == key) {
                            editing.wrappedValue = nil
                        })
                        .onKeyPress(.escape) {
                            words = ""
                            editing.wrappedValue = nil
                            return .handled
                        }
                        .onAppear { editing.wrappedValue = key }
                        .onDisappear(perform: finish)
                } else {
                    Text(label)
                        .font(.system(.body, weight: .medium))
                        .foregroundStyle(Theme.quiet)
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.circle")
                        .font(.subheadline)
                        .foregroundStyle(Theme.failure)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 8)
        }
        .padding(.vertical, 2)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { if words == nil { words = "" } }
        .accessibilityElement(children: words == nil ? .ignore : .contain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(words == nil ? .isButton : [])
        .accessibilityAction { if words == nil { words = "" } }
        .onChange(of: editing.wrappedValue) { old, new in
            if old == key, new != key { finish() }
        }
    }

    /// Return, a tap elsewhere or the card closing: what you typed goes in; nothing typed,
    /// the row goes back to "New to-do".
    private func finish() {
        guard let typed = words else { return }
        let next = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if next.isEmpty || add(next) { words = nil }
    }
}

/// A field that wraps reports its first baseline at its foot, so the ring's or the plus's line drew
/// above the caret (the caret sat lower than the plus icon): its first line's
/// baseline as a Text's, its ascent below its top.
struct FieldFirstBaseline: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        #if os(iOS)
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        let ascent = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).ascender
        content.alignmentGuide(.firstTextBaseline) { $0[.top] + ascent }
        #else
        content
        #endif
    }
}

/// A to-do's field that wraps: it can take Return as a new line, and here Return means done.
struct ReturnIsDone: ViewModifier {
    @Binding var words: String
    /// Being typed in: words put in it by the app are left as they are.
    let editing: Bool
    let done: () -> Void

    func body(content: Content) -> some View {
        content
            .submitLabel(.done)
            .onSubmit(done)
            .onChange(of: words) { old, now in
                guard editing, let line = Self.line(now, was: old) else { return }
                words = line
                done()
            }
    }

    /// The words on one line when a break came into them, else nil. Return alone changes nothing, wherever
    /// the cursor was. A break in words pasted in becomes a space, so two of them don't run together.
    nonisolated static func line(_ now: String, was old: String) -> String? {
        guard now.count(where: \.isNewline) > old.count(where: \.isNewline) else { return nil }
        if now.filter({ !$0.isNewline }) == old.filter({ !$0.isNewline }) { return old }
        return now.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// Where a row ticked or let go was, for a few seconds: what was done, and the way back.
private struct UndoLine: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let words: String
    let symbol: String
    let undo: () -> Void

    var body: some View {
        // At the largest text one line left only "Let go:...", under a mark wider than its column.
        let large = dynamicTypeSize.isAccessibilitySize
        HStack(spacing: 0) {
            // The mark in the ring's column and the words on the titles' edge.
            if !large {
                Image(systemName: symbol)
                    .frame(width: 31, alignment: .leading)
                    .accessibilityHidden(true)
            }
            Text(words)
                .lineLimit(large ? 3 : 1)
            Spacer(minLength: 8)
            Button(action: undo) {
                Text("Undo")
                    .font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
        }
        .font(.subheadline)
        .foregroundStyle(Theme.quiet)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
