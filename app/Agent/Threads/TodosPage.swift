import SwiftUI

/// To-dos, from Pages in the panel, to see everything and make bulk edits: the swipe-up's own groups;
/// Select ticks off several at once; a row opens its own page for the words, the when, the next step
/// and the history. The swipe-up stays the quick way to add one. A stock List,
/// so selection, the two-finger drag and the back swipe are the system's.
struct TodosPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    /// Pushes a to-do's own page in the panel.
    let open: (String) -> Void
    /// As the page the swipe-up card turns into: a pull down past its top takes it away,
    /// in place of pull to refresh.
    var pullDownToClose: (() -> Void)? = nil
    /// On the swipe-up card's own glass: no paper of its own, so the glass shows.
    var onGlass = false

    @State private var editMode: EditMode = .inactive
    /// The server's ids, while selecting.
    @State private var selection: Set<String> = []
    /// Ticked here, kept out until the server's next list agrees (as the sheet keeps them).
    @State private var gone: Set<String> = []
    /// The row whose words are being changed, and the one whose date picker is open: the
    /// card's own grammar, so a to-do is renamed and re-timed here as it is there.
    @FocusState private var editing: String?
    @State private var picking: String?
    /// What the server refused about a row, and about a new one.
    @State private var problem: (id: String, words: String)?
    @State private var addProblem: String?
    /// A to-do the agent picked up, whose Undo is on its way to the server.
    @State private var removing: String?
    /// The page's heading has scrolled up under the bar, so the bar shows the title.
    @State private var headingAway = false

    private static let inset: CGFloat = 24

    private var selecting: Bool { editMode.isEditing }

    private var items: [TodoItem] {
        TodoMerge.merge(nil, model.agentReminders)
            .filter { !gone.contains($0.agentID ?? $0.id) }
    }

    var body: some View {
        List(selection: $selection) {
            Text("To-dos")
                .font(Theme.Header.page)
                .tracking(Theme.Header.pageTracking)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                .pageRow()
            // Adding one, at the page's top, as the card keeps it over the groups.
            if !selecting, model.agentReminders != nil {
                NewTodoRow(editing: $editing, problem: addProblem, add: add)
                    .pageRow()
            }
            if !model.has(.todos) {
                // Opened from a notification on a server that has since answered 404.
                Text("This server keeps no to-dos.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.quiet)
                    .pageRow()
            } else if model.agentReminders == nil {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .accessibilityLabel("Loading")
                    .pageRow()
            } else if items.isEmpty {
                Text("No to-dos.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.quiet)
                    .pageRow()
            }
            ForEach(TodoSection.sections(items)) { section in
                // A row, and no Section's header: that one stays under the bar, where the to-dos going by
                // showed through it.
                TodoHeading(title: section.group.title, above: 8)
                    .pageRow(height: 0)
                ForEach(section.items) { item in
                    if let id = item.agentID {
                        Group {
                            if selecting {
                                // Choosing several: a still row, so a tap lands on the List's own circle.
                                TodosPageRow(item: item, group: section.group, selecting: true) {}
                            } else {
                                // The card's row, so a to-do can be added, changed and removed on the full-screen page
                                // too: tap the words to change them, the time for the picker, the
                                // rest to open its page; swipe for Let go.
                                TodoRow(item: item, group: section.group, checked: false,
                                        problem: problem?.id == item.id ? problem?.words : nil,
                                        editing: $editing, picking: $picking,
                                        check: { done([item]) }, rename: { rename(item, to: $0) },
                                        move: { move(item, to: $0) },
                                        stays: { !selecting && items.contains { $0.id == item.id } },
                                        undoCatch: offersUndo(item) ? { undoCatch(item) } : nil,
                                        undoing: removing == item.id,
                                        openActing: item.agent?.acting == true ? { openActing(item) } : nil,
                                        open: { open(id) })
                            }
                        }
                        .frame(minHeight: TodoHeading.rowHeight)
                        .tag(id)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Let go") { letGo(item) }
                        }
                        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                        // The hairline stops short of the edge.
                        .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] - 8 }
                        .listRowInsets(EdgeInsets(top: 0, leading: Self.inset, bottom: 0, trailing: Self.inset))
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(Theme.quiet.opacity(0.1))
                        .listRowSeparator(item.id == section.items.last?.id ? .hidden : .automatic, edges: .bottom)
                    }
                }
            }
        }
        .listStyle(.plain)
        .headingsAsRows()
        .scrollContentBackground(.hidden)
        .headingScrolledAway($headingAway)
        .softUnderBars()
        .modifier(FadeUnderBars(on: onGlass))
        .tint(Theme.ticked)
        .background(onGlass ? Color.clear : Theme.paper)
        .containerBackground(onGlass ? Color.clear : Theme.paper, for: .navigation)
        .environment(\.editMode, $editMode)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                let count = Self.chosen(selection, of: items).count
                let counting = selecting && count > 0
                Text(counting ? "\(count) selected" : "To-dos")
                    .font(.system(.headline, weight: .semibold))
                    .tracking(-0.5)
                    .contentTransition(.numericText())
                    // The heading says To-dos while it's on screen.
                    .opacity(counting || headingAway ? 1 : 0)
                    .accessibilityHidden(!(counting || headingAway))
                    .animation(.easeOut(duration: 0.15), value: headingAway)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(selecting ? "Cancel" : "Select") { setSelecting(!selecting) }
                    .disabled(!selecting && items.isEmpty)
            }
            if selecting {
                ToolbarItem(placement: .bottomBar) {
                    let none = Self.chosen(selection, of: items).isEmpty
                    Button { doneSelected() } label: {
                        Text("Done").foregroundStyle(none ? Theme.quiet : Theme.ink)
                    }
                    .font(.body.weight(.semibold))
                    .disabled(none)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let undo = model.todoUndo {
                UndoBar(words: undo.words) { takeBack(undo) }
                    .padding(.bottom, 12)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 16)))
            }
        }
        .animation(reduceMotion ? nil : Theme.spring, value: model.todoUndo)
        .animation(reduceMotion ? nil : Theme.spring, value: selecting)
        .modifier(RefreshOrClose(close: pullDownToClose) { await model.refreshTodos() })
        .task {
            if model.agentReminders == nil { await model.refreshTodos() }
        }
        .onDisappear {
            // One that waits for VoiceOver or Switch Control has no clock of its own (offerUndo).
            if model.todoUndo?.waits == true { model.todoUndo = nil }
        }
        .onChange(of: model.agentReminders) {
            // Once the server's list leaves out what was ticked here, it needn't be held out.
            let listed = Set((model.agentReminders ?? []).filter(\.isOpen).map(\.id))
            gone.formIntersection(listed)
        }
        #if DEBUG
        .task {
            // -demoTodosPage select: two rows chosen, for the screenshots.
            guard UserDefaults.standard.string(forKey: "demoTodosPage") == "select" else { return }
            try? await Task.sleep(for: .seconds(1.2))
            setSelecting(true)
            selection = Set(items.compactMap(\.agentID).prefix(2))
        }
        #endif
    }

    private func setSelecting(_ on: Bool) {
        withAnimation(reduceMotion ? nil : Theme.spring) {
            editMode = on ? .active : .inactive
            picking = nil
            // Both ways: the List also picks a row held or tapped outside Select.
            selection = []
        }
    }

    /// The picked to-dos still on the page.
    nonisolated static func chosen(_ ids: Set<String>, of items: [TodoItem]) -> [TodoItem] {
        items.filter { $0.agentID.map(ids.contains) == true }
    }

    // MARK: Done

    private func doneSelected() {
        let chosen = Self.chosen(selection, of: items)
        setSelecting(false)
        done(chosen)
    }

    /// Done on the server for each, through the outbox; out of the list at once, with one Undo for all.
    private func done(_ chosen: [TodoItem]) {
        let ids = chosen.compactMap(\.agentID)
        guard !ids.isEmpty else { return }
        // Before the list drops them: after, they were gone at once with nothing left to fade.
        withAnimation(reduceMotion ? nil : Theme.spring) {
            gone.formUnion(ids)
            model.offerUndo(.done(chosen.map(\.title), ids: ids))
        }
        for item in chosen {
            guard let id = item.agentID else { continue }
            let sent = model.changeTodo(id, .done(at: .now))
            Task {
                guard !(await sent.value) else { return }
                // The server didn't take it: back on the page, saying so, as the card does.
                moving { _ = gone.remove(id) }
                problem = (item.id, "Couldn't reach \(Brand.name).")
            }
        }
    }

    private func takeBack(_ undo: TodoUndo) {
        withAnimation(reduceMotion ? nil : Theme.spring) {
            model.takeBack(undo)
            gone.subtract(undo.ids)
        }
    }

    // MARK: Changing one, as the card does

    /// The field's words onto the server's list, a time read out of them.
    private func add(_ words: String) -> Bool {
        addProblem = nil
        let parsed = TodoWords.parse(words)
        guard !parsed.title.isEmpty else { return true }
        moving { _ = model.createTodo(parsed.title, due: parsed.due) }
        return true
    }

    private func rename(_ item: TodoItem, to title: String) {
        problem = nil
        guard let id = item.agentID else { return }
        refusedIfNot(item, model.changeTodo(id, .patch(title: title, due: nil)))
    }

    private func move(_ item: TodoItem, to due: DateComponents?) {
        problem = nil
        guard let id = item.agentID, let due, let words = TodoDue.string(due) else { return }
        moving { _ = model.changeTodo(id, .patch(title: nil, due: words)) }
    }

    /// Let go: off the list at once, with the Undo a Done has.
    private func letGo(_ item: TodoItem) {
        problem = nil
        guard let id = item.agentID else { return }
        moving {
            gone.insert(id)
            model.offerUndo(.letGo(item.title, id: id))
        }
        let sent = model.changeTodo(id, .letgo)
        Task {
            guard !(await sent.value) else { return }
            moving { _ = gone.remove(id) }
            problem = (item.id, "Couldn't reach \(Brand.name).")
        }
    }

    /// A catch can be taken back for a day after it was caught.
    private func offersUndo(_ item: TodoItem) -> Bool {
        guard let reminder = item.agent, reminder.caught else { return false }
        return (reminder.at ?? .now) > .now.addingTimeInterval(-24 * 3600)
    }

    private func undoCatch(_ item: TodoItem) {
        guard let id = item.agentID, removing == nil else { return }
        removing = item.id
        moving { _ = gone.insert(id) }
        let sent = model.changeTodo(id, .remove)
        Task {
            let ok = await sent.value
            removing = nil
            if !ok {
                moving { _ = gone.remove(id) }
                problem = (item.id, "Couldn't reach \(Brand.name).")
            }
        }
    }

    /// The thread the agent is doing it in.
    private func openActing(_ item: TodoItem) {
        guard let thread = item.agent?.actingThreadId ?? item.agent?.threadId else { return }
        pullDownToClose?()
        model.openThread(ofTodo: thread)
    }

    private func refusedIfNot(_ item: TodoItem, _ sent: Task<Bool, Never>) {
        Task {
            guard !(await sent.value) else { return }
            withAnimation(reduceMotion ? nil : Theme.spring) { problem = (item.id, "Couldn't save it.") }
        }
    }

    /// A change that moves rows, in the card's spring.
    private func moving(_ change: () -> Void) {
        model.todosMoveUntil = .now.addingTimeInterval(0.6)
        withAnimation(reduceMotion ? nil : Theme.spring, change)
    }
}

/// One to-do on the page: the ring, the words with their time, and where it came from, as the
/// swipe-up's row reads at rest. Selecting, the List's own circle takes the ring's place.
private struct TodosPageRow: View {
    let item: TodoItem
    let group: TodoGroup
    let selecting: Bool
    let check: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The ring's column, growing with the ring.
    @ScaledMetric(relativeTo: .title3) private var markColumn: CGFloat = 31

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if !selecting {
                Button(action: check) {
                    DoneMark(done: false)
                        .frame(width: markColumn, height: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                // Its own tap inside the row's link.
                .buttonStyle(.borderless)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                .accessibilityLabel("Complete \(item.title)")
            }
            VStack(alignment: .leading, spacing: 3) {
                // The time beside the words, under them at the largest text sizes.
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
                layout {
                    Text(item.title)
                        .font(.system(.body, weight: .medium))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                    if group != .later, let slot {
                        if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 8) }
                        Text(slot)
                            .font(.caption)
                            .foregroundStyle(Theme.quiet)
                            .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
                    }
                }
                if !line.isEmpty {
                    Text(line)
                        .font(.subheadline)
                        .foregroundStyle(Theme.quiet)
                        .lineLimit(2)
                }
                if item.agent?.acting == true {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: Theme.agentSymbol)
                            .accessibilityHidden(true)
                        Text("\(Brand.name) is on it")
                    }
                    .font(.system(.subheadline, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .padding(.top, 1)
                }
            }
            // The row's whole width, so the lines under short and long ones end together.
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
        }
        .foregroundStyle(Theme.ink)
        .accessibilityElement(children: .combine)
    }

    /// Beside the words, as the swipe-up sets them: the time, Leaving, or how long it has sat.
    private var slot: String? { TodoWhen.words(item) ?? TodoAge.words(item.agent, now: .now) }

    /// Where it came from; under Later the day leads it.
    private var line: String {
        let reason = item.agent?.why ?? item.agent?.origin?.label
        let caught = item.agent?.caught == true ? "Heard you" : nil
        return [group == .later ? slot : nil, caught, reason].compactMap { $0 }.joined(separator: ", ")
    }
}

/// When a to-do comes up, in a row's few words: the time under Now and Today, the day and time
/// further out.
enum TodoWhen {
    static func words(_ item: TodoItem, now: Date = .now, calendar: Calendar = .current) -> String? {
        guard let date = item.moment?.date ?? item.dueDate(calendar) else { return nil }
        let timed = item.moment?.date != nil || item.hasTime
        if calendar.isDate(date, inSameDayAs: now) { return timed ? date.formatted(date: .omitted, time: .shortened) : nil }
        let text = PlainWhen.text(date)
        guard timed else { return PlainWhen.day(date) }
        return text == PlainWhen.day(date) ? text + " " + date.formatted(date: .omitted, time: .shortened) : text
    }
}

/// Pull to refresh in the panel; over the chat, a pull past the top closes the page, read
/// off the list's own bounce so the scroll keeps every touch.
/// Pull to refresh in the panel; over the chat, a swipe down folds the page back into the
/// card. The list's own bounce alone asked for too deep a pull, so a downward drag that begins
/// with the list at its top closes it, the way the pull up opened it: a trigger, mid-gesture.
private struct RefreshOrClose: ViewModifier {
    let close: (() -> Void)?
    let refresh: () async -> Void
    @State private var closing = false
    @State private var atTop = true
    /// A drag is running, and whether the list was at its top when it began: only then does it fold.
    @State private var dragging = false
    @State private var fromTop = false

    /// How far down a drag folds it, and how deep a pull on the list alone does.
    private static let drag: CGFloat = 52
    private static let bounce: CGFloat = 48

    func body(content: Content) -> some View {
        if close != nil {
            content
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in
                    atTop = y <= 1
                    guard y < -Self.bounce else { return }
                    fold()
                }
                // Opened again after a fold: the page keeps its view, so the flags start over here, or
                // the second swipe down finds a page that thinks it is already folding.
                .onAppear {
                    closing = false
                    dragging = false
                    fromTop = false
                    atTop = true
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12, coordinateSpace: .global)
                        .onChanged { value in
                            // The first move decides: a drag that starts mid-list is the list's own.
                            if !dragging {
                                dragging = true
                                fromTop = atTop
                            }
                            guard fromTop, !closing else { return }
                            let down = value.translation.height
                            guard down > Self.drag, down > abs(value.translation.width) else { return }
                            fold()
                        }
                        .onEnded { _ in
                            dragging = false
                            fromTop = false
                        }
                )
        } else {
            content.refreshable { await refresh() }
        }
    }

    private func fold() {
        guard let close, !closing else { return }
        closing = true
        close()
    }
}

/// The way back from the last Done or Let go, over the page's foot, as Notes' Moved to Trash sits.
private struct UndoBar: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let words: String
    let undo: () -> Void

    var body: some View {
        // One line cut "Let go: Call the dentist" to "Let go:..." at the largest text.
        let large = dynamicTypeSize.isAccessibilitySize
        HStack(spacing: 14) {
            Text(words)
                .font(.subheadline)
                .lineLimit(large ? 3 : 1)
                .padding(.vertical, large ? 12 : 0)
            Button("Undo", action: undo)
                .buttonStyle(.plain)
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 20)
        .glassEffect(.regular.tint(Theme.paper.opacity(0.9)),
                     in: large ? AnyShape(.rect(cornerRadius: Theme.Radius.field)) : AnyShape(.capsule))
        .padding(.horizontal, 24)
    }
}

/// A group's name on the To-dos page and a to-do's own, which scrolls away with what's under it.
struct TodoHeading: View {
    let title: String
    /// The space over it.
    let above: CGFloat

    /// The least a List makes a row, which `headingsAsRows` turns off: a heading is shorter.
    static let rowHeight: CGFloat = 52

    var body: some View {
        Text(title)
            .font(Theme.Label.sectionFont)
            .foregroundStyle(Theme.quiet)
            .padding(.top, above)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// On the card's glass there's no page behind the rows for the system's softening to draw on, so they fade
/// out themselves, gone by the title's foot.
private struct FadeUnderBars: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        if on {
            content.mask {
                GeometryReader { page in
                    VStack(spacing: 0) {
                        LinearGradient(stops: [.init(color: .clear, location: 0.6), .init(color: .black, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: page.safeAreaInsets.top)
                        Color.black
                        LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .clear, location: 0.6)],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: page.safeAreaInsets.bottom)
                    }
                    .ignoresSafeArea()
                }
            }
        } else {
            content
        }
    }
}

private extension View {
    /// A row of the page that isn't a to-do: on the page's margin, no hairline, no fill.
    func pageRow(height: CGFloat = TodoHeading.rowHeight) -> some View {
        frame(minHeight: height)
            .listRowInsets(EdgeInsets(top: 0, leading: 24, bottom: 0, trailing: 24))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .selectionDisabled()
    }
}

extension View {
    /// For a List whose headings are rows: each row is as tall as it asks to be.
    func headingsAsRows() -> some View {
        listSectionSpacing(0).environment(\.defaultMinListRowHeight, 1)
    }

    /// What scrolls under the bar at the top, and the buttons at the foot, softens on its way.
    func softUnderBars() -> some View {
        scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
    }

    /// For a page whose large heading is its first row: `away` turns true once the heading has
    /// scrolled up under the bar, so the bar's own title can show then and not twice before.
    func headingScrolledAway(_ away: Binding<Bool>) -> some View {
        onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 36 } action: { _, now in
            away.wrappedValue = now
        }
    }
}
