import SwiftUI
import UserNotifications

/// Pinned threads and Recent scroll above a foot within thumb reach: the main thread as a glass
/// card over Pages and Search (Threads and To-dos are in Pages). Slides in from the left (menu button
/// or edge swipe); choosing a thread returns to the chat.
struct ThreadsPanel: View {
    /// The system toolbar's own margin, so cards, rows, and separators line up with its buttons.
    private static let inset: CGFloat = 16
    /// The pushed pages' margin, which the Threads page shares.
    private static let pageInset: CGFloat = 24
    /// How far in the bottom bar's glass sits on every iPhone (18 Pro, 18 Pro Max, 17e): the main
    /// thread's glass card above it takes the same width.
    private static let barInset: CGFloat = 28
    /// The foot's top margin, over which Recent fades out as it goes under the main thread.
    private static let footTop: CGFloat = 20

    /// What the panel keeps between showings: it's mounted only while it shows, so
    /// the search, the archive toggle and the server's settings wait here while it's closed.
    private struct Kept {
        var generation = 0
        var query = ""
        var showsArchived = false
        var messageHits: [MessageHit] = []
    }
    private static var kept = Kept()

    @Environment(AppModel.self) private var model
    @AppStorage("appearance") private var appearance = Appearance.system
    @AppStorage(IslandAnimal.key) private var animal = IslandAnimal.own.id
    let close: () -> Void
    /// Whether the panel shows its own first screen, for the swipe that closes it.
    var atRoot: (Bool) -> Void = { _ in }
    @State private var query = ThreadsPanel.kept.query
    @State private var showsArchived = ThreadsPanel.kept.showsArchived
    @State private var renaming: ThreadSummary?
    /// The Threads page's heading has scrolled up under the bar, so the bar shows the title.
    @State private var threadsHeadingAway = false
    /// What Unpair asks while you decide: what it would take with it unsent, when there's anything.
    @State private var unpairing: String?
    @State private var messageHits = ThreadsPanel.kept.messageHits
    /// The search never reached the agent: its empty line says so, not "Nothing matches."
    @State private var searchShut = false
    /// The words the search last answered for: its empty line waits for these ones.
    @State private var searchedFor: String?
    @AppStorage("handsFreeTalk") private var handsFreeTalk = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The pages pushed over the panel's first screen.
    @State private var route: [PanelRoute] = []
    @AppStorage(LocationReporter.key) private var location = false
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Settings' icon column, growing with the icons.
    @ScaledMetric(relativeTo: .body) private var settingsIconColumn: CGFloat = 24
    /// The foot's height, so Undo rises over it rather than sit glass on the main thread's glass.
    @State private var footHeight: CGFloat = 0
    /// The search field is up: the foot fades under the keyboard, and nothing else moves.
    @State private var searching = false
    /// Where the list's room ends above the foot while it rests as it opened, so a row the foot
    /// would cut in half waits unseen until you scroll; nil once you
    /// have scrolled, and at the accessibility sizes, where the foot ends the list.
    @State private var restBottom: CGFloat?
    /// Where the bar ends over the list, for the paper behind it at the accessibility sizes.
    @State private var barBottom: CGFloat = 0

    /// The foot stays put below the list, except at the accessibility sizes, where it would
    /// leave the list no room: there it ends the list instead, which opens scrolled to it.
    private var footFixed: Bool { !typeSize.isAccessibilitySize }

    var body: some View {
        NavigationStack(path: $route) {
            List {
                if query.isEmpty {
                    recent
                } else {
                    results
                }
            }
            // Results start at their top, and the list comes back on the foot.
            .id(query.isEmpty)
            .listStyle(.plain)
            .listSectionSpacing(0)
            .scrollContentBackground(.hidden)
            // On the foot, as the chat sits on its composer; a long list opens at its top.
            .modifier(OnTheFoot(active: query.isEmpty, end: footFixed ? nil : "foot", rest: $restBottom))
            // At the accessibility sizes the list opens on its foot, and the top row ran under the
            // status bar and beside the close arrow: paper behind the bar, and the
            // foot's fade over its last points, so rows going up fade out under it as they go under
            // the main thread at the foot.
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentInsets.top } action: { _, top in barBottom = top }
            .overlay(alignment: .top) {
                if !footFixed, barBottom > Self.footTop {
                    VStack(spacing: 0) {
                        Theme.paper.frame(height: barBottom - Self.footTop)
                        PaperFade(height: Self.footTop).scaleEffect(y: -1)
                    }
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            // On paper to the screen's foot: rows scrolled under it go behind it, not blurred
            // through the main thread's words. Over the foot's top margin they fade out softly, the
            // house's fade, instead of cutting off flat.
            .safeAreaInset(edge: .bottom, spacing: 0) {
              VStack(spacing: 0) {
                if query.isEmpty, footFixed {
                    foot
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footHeight = $0 }
                        .background(alignment: .top) {
                            VStack(spacing: 0) {
                                PaperFade(height: Self.footTop)
                                Theme.paper
                            }
                            .ignoresSafeArea(edges: .bottom)
                        }
                        .opacity(searching ? 0 : 1)
                        .allowsHitTesting(!searching)
                        .animation(.easeOut(duration: 0.2), value: searching)
                } else if !query.isEmpty {
                    // Results fade out over the search bar's top as Recent does over the foot, the
                    // panel's own PaperFade, and go behind paper under the bar.
                    Color.clear
                        .frame(height: Self.footTop)
                        .background(alignment: .top) {
                            VStack(spacing: 0) {
                                PaperFade(height: Self.footTop)
                                Theme.paper
                            }
                            .ignoresSafeArea(edges: .bottom)
                        }
                        .allowsHitTesting(false)
                }
                // The glass bar's room, open or closed alike, on the paper the foot stands on: its own
                // height, right under the foot, its paper running on to the screen's edge.
                Color.clear
                    .frame(height: Self.barRoom)
                    .background { Theme.paper.ignoresSafeArea(edges: .bottom) }
              }
            }
            // Unsearched, the keyboard rises over the list and its foot rather than lift them;
            // results keep clear of it.
            .ignoresSafeArea(.keyboard, edges: query.isEmpty ? .bottom : [])
            .background(Theme.paper)
            .containerBackground(Theme.paper, for: .navigation)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Settings up here, as a page in the panel's own stack, beside the way back.
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { route.append(.settings) }
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Back to chat", systemImage: "arrow.right", action: close)
                }
            }
            .navigationDestination(for: PanelRoute.self) { next in
                switch next {
                case .threads:
                    threadList
                case .settings:
                    settingsPage
                case .animal:
                    AnimalPage()
                case .todos:
                    TodosPage(open: { route.append(.todo($0)) })
                case .todo(let id):
                    TodoDetail(id: id)
                }
            }
        }
        // The glass bar, over the panel's first screen and above the keyboard.
        .overlay(alignment: .bottom) {
            if route.isEmpty, renaming == nil {
                glassBar.transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : Theme.content, value: route.isEmpty)
        .onChange(of: searchFocused) { _, focused in
            // The keyboard put away with nothing typed: the field goes back into its circle.
            if !focused, query.isEmpty { closeSearch() }
        }
        .overlay {
            if let thread = renaming {
                RenameCard(thread: thread, save: { title in
                    withAnimation(reduceMotion ? nil : Theme.panelExpand) { renaming = nil }
                    Task { await model.rename(thread, to: title) }
                }, close: { withAnimation(reduceMotion ? nil : Theme.panelExpand) { renaming = nil } })
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // At its first screen, a swipe right to left closes the panel; pushed, the back swipe is the system's.
        .onChange(of: route.isEmpty, initial: true) { _, root in atRoot(root) }
        .foregroundStyle(Theme.ink)
        .tint(Theme.ink)
        #if DEBUG
        // -demoRename: the rename card on the first work thread, for screenshots.
        .task {
            guard UserDefaults.standard.bool(forKey: "demoRename") else { return }
            try? await Task.sleep(for: .seconds(1))
            renaming = model.workThreads.first
        }
        #endif
        // The count beside To-dos in Pages, when nothing has fetched the list yet.
        .task { if model.agentReminders == nil { await model.refreshTodos() } }
        #if DEBUG
        .task {
            // -demoTodosPage page | select | <a to-do's id>: the page pushed, for the screenshots.
            guard let demo = UserDefaults.standard.string(forKey: "demoTodosPage") else { return }
            try? await Task.sleep(for: .milliseconds(900))
            route = ["page", "select"].contains(demo) ? [.todos] : [.todos, .todo(demo)]
        }
        .task {
            // -demoSettings YES: Settings pushed, for the renders. -demoAnimal YES: its Animal page.
            let animals = UserDefaults.standard.bool(forKey: "demoAnimal")
            guard animals || UserDefaults.standard.bool(forKey: "demoSettings") else { return }
            try? await Task.sleep(for: .milliseconds(900))
            route = animals ? [.settings, .animal] : [.settings]
        }
        #endif
        // Another server (re-paired, or practice data) starts the panel over.
        .onAppear {
            guard Self.kept.generation != model.generation else {
                // Kept words come back in their field, with the way to clear them.
                if !query.isEmpty { searching = true }
                return
            }
            Self.kept = Kept(generation: model.generation)
            query = ""
            showsArchived = false
            messageHits = []
        }
        .onDisappear {
            Self.kept = Kept(generation: model.generation, query: query, showsArchived: showsArchived,
                             messageHits: messageHits)
        }
        // The rename card went over what was opened.
        .putAwayFromOutside { renaming = nil }
        // A to-do's notification: To-dos, and the to-do's own page over it.
        .onChange(of: model.todoRequest, initial: true) { _, id in
            guard let id else { return }
            // The field closes with its words, so the foot is there on the way back.
            query = ""
            searching = false
            route = [.todos, .todo(id)]
            model.todoRequest = nil
        }
        .task(id: query) {
            // Every conversation, the home thread too.
            let trimmed = query.trimmingCharacters(in: .whitespaces)
            // Too short to ask: no hits, and no word of there being none.
            guard Self.asksServer(trimmed) else { messageHits = []; searchShut = false; searchedFor = nil; return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let client = model.client
            let m = await Self.reach { try await client.searchMessages(trimmed, limit: 12) }
            guard !Task.isCancelled else { return }
            messageHits = m.hits
            searchShut = m.shut
            searchedFor = trimmed
            // A server without search: the search goes, threads still match by name below.
            if m.missing { model.lacks(.search) }
        }
    }

    // MARK: Pins and Recent, over the foot

    /// What the panel scrolls unsearched: your pinned threads, then your others, newest first. The main
    /// thread sits in the foot below.
    @ViewBuilder
    private var recent: some View {
        let pins = model.workThreads.filter { $0.isPinned && !$0.isArchived }
        if !pins.isEmpty {
            Section {
                sectionLabel("Pinned")
                // A swipe right to left here closes the panel, so Archive is in the long press.
                ForEach(pins) { thread in pinRow(thread, last: thread.id == pins.last?.id) }
            }
        }
        // What you're in the middle of: your work threads, newest first. A pinned thread shows
        // under Pinned above instead.
        let entries = Array(model.workThreads.filter { !$0.isArchived && !$0.isPinned }
            .sorted { $0.updatedAt > $1.updatedAt }.prefix(Self.recentLimit))
        if !entries.isEmpty {
            Section {
                sectionLabel("Recent")
                ForEach(entries) { thread in
                    Button { model.open(threadID: thread.id) } label: {
                        PanelRecentRow(systemImage: "text.bubble", title: thread.title,
                                       line: thread.preview.isEmpty ? "No messages yet" : PreviewText.clean(thread.preview),
                                       at: thread.updatedAt, unread: model.unread(thread), working: model.liveTurn(in: thread.id))
                    }
                    // Pinned's long press here too, so threads can still be archived: a swipe
                    // right to left closes the panel, so Archive is in the long press.
                    .modifier(threadActions(thread, archiveSwipe: false))
                    .buttonStyle(PressStyle())
                    // Inside the row's list settings, which a wrapper outside them loses.
                    .modifier(WholeAtRest(bottom: restBottom))
                    .panelHairline(last: thread.id == entries.last?.id)
                }
            }
        }
        // A new thread that failed says so here too; the composer is behind the panel.
        noticeRow()
        if model.threads.isEmpty, model.threadsFailed {
            FailureRow(message: "Couldn't load threads.", retryable: true) {
                Task { await model.loadThreads() }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
        if !footFixed {
            foot
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .id("foot")
        }
    }

    /// What the composer would say, for a page of the panel that covers it: an archive, a pin or a rename
    /// that failed changed nothing there, without a word.
    @ViewBuilder
    private func noticeRow(inset: CGFloat = Self.inset) -> some View {
        if let notice = model.notice {
            Text(notice)
                .font(.subheadline)
                .foregroundStyle(Theme.quiet)
                .listRowInsets(EdgeInsets(top: 4, leading: inset, bottom: 4, trailing: inset))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
    }

    /// Pinned's and Recent's names, each its section's first row: a List's header
    /// pins under the close arrow, over a hard-edged band with the rows above blurred behind it,
    /// so the name scrolls away with its rows instead. It sits at its foot, with its rows,
    /// where the header sat.
    /// `foot`: on the panel's first screen, whose foot can cut a row in half.
    private func sectionLabel(_ title: String, foot: Bool = true) -> some View {
        Text(title)
            .font(Theme.Label.sectionFont)
            .foregroundStyle(Theme.quiet)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .bottomLeading)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .modifier(WholeAtRest(bottom: foot ? restBottom : nil))
            .listRowInsets(EdgeInsets(top: 0, leading: Self.inset, bottom: 0, trailing: Self.inset))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .accessibilityAddTraits(.isHeader)
    }

    /// Within thumb reach: the main thread, just above Pages and Search, and nothing else, so Pinned and
    /// Recent have the room.
    private var foot: some View {
        VStack(spacing: 0) {
            if let messages = model.messagesThread {
                MessagesRow(thread: messages, isCurrent: model.currentThreadID == messages.id,
                            unread: model.unread(messages), working: model.liveTurn(in: messages.id)) {
                    model.open(threadID: messages.id)
                }
                // Edge on edge with the bar's circles below it, as the system's glass above a tab bar.
                .padding(.horizontal, Self.barInset - 8 - Self.inset)
            }
        }
        .padding(.horizontal, Self.inset)
        .padding(.top, Self.footTop)
        .padding(.bottom, 4)
    }

    /// The most rows in Recent. Threads, in Pages, has them all.
    private static let recentLimit = 8

    /// The bar is the panel's own: glass circles over the list, and Search grows into the field the
    /// way the message field pours into the card. It takes no room from the list, so nothing under
    /// it moves.
    @FocusState private var searchFocused: Bool
    @Namespace private var barGlass
    /// The room the glass bar keeps under the foot, so the list lays out the same with it open or closed.
    private static let barRoom: CGFloat = 60

    /// Pages and Search as glass circles; open, Search's glass is the field across the bar,
    /// with its close beside it. One container, so the compositor pours the circle into the field and
    /// back, as the message field pours into the card.
    private var glassBar: some View {
        GlassEffectContainer(spacing: 10) {
          VStack(spacing: 10) {
            HStack(spacing: 10) {
                if searching {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(Theme.quiet)
                            .accessibilityHidden(true)
                        TextField("Search", text: $query, prompt: Text("Search").foregroundStyle(Theme.quiet))
                            .focused($searchFocused)
                            .submitLabel(.search)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.body)
                    }
                    .padding(.horizontal, 18)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .glassEffect(.regular.tint(Theme.Composer.fieldTint).interactive(), in: .capsule)
                    .glassEffectID("search", in: barGlass)
                    Button(action: closeSearch) { circle("xmark") }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .glassEffectID("close", in: barGlass)
                        .accessibilityLabel("Close search")
                } else {
                    pagesMenuCircle
                        .glassEffect(.regular.interactive(), in: .circle)
                        .glassEffectID("pages", in: barGlass)
                    Spacer(minLength: 0)
                    if model.has(.search) {
                        Button(action: openSearch) { circle("magnifyingglass") }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.interactive(), in: .circle)
                            .glassEffectID("search", in: barGlass)
                            .accessibilityLabel("Search")
                    }
                }
            }
          }
        }
        .padding(.horizontal, Self.barInset - 8)
        .padding(.bottom, 4)
    }

    private func circle(_ systemImage: String) -> some View {
        Image(systemName: systemImage)
            .font(.body)
            // Held to a size that stays inside its 48-point circle at the largest text.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(Theme.ink)
            .frame(width: 48, height: 48)
            .contentShape(Circle())
    }

    /// Pages as one of the bar's circles.
    private var pagesMenuCircle: some View {
        Menu { pagesMenuItems } label: { circle("list.bullet") }
            .accessibilityLabel("Pages")
    }

    private func openSearch() {
        withAnimation(reduceMotion ? nil : Theme.panelExpand) { searching = true }
        searchFocused = true
    }

    private func closeSearch() {
        searchFocused = false
        withAnimation(reduceMotion ? nil : Theme.panelExpand) {
            searching = false
            query = ""
        }
    }

    @ViewBuilder
    private var pagesMenuItems: some View {
        // A menu row's second Text is its quieter line: how many each holds.
        Button { route.append(.threads) } label: {
            Label("Threads", systemImage: "text.bubble")
            Text(Self.count(model.workThreads.filter { !$0.isArchived }.count, "thread"))
        }
        if model.showsTodos {
            Button { route.append(.todos) } label: {
                Label("To-dos", systemImage: "checklist")
                if let todoCount { Text(Self.count(todoCount, "open", plural: "open")) }
            }
        }
    }

    private static func count(_ n: Int, _ one: String, plural: String? = nil) -> String {
        "\(n.formatted()) \(n == 1 ? one : plural ?? one + "s")"
    }

    /// Open to-dos, as the page lists them (a shopping list never); nil until the server's list comes.
    private var todoCount: Int? {
        model.agentReminders.map { _ in TodoMerge.merge(nil, model.agentReminders).count }
    }

    /// The panel searched: threads and conversations.
    @ViewBuilder
    private var results: some View {
        noticeRow()
        if !visibleThreads.isEmpty {
            Section {
                // At the panel's root a swipe right to left closes it, so Archive is in the long press
                // here too, as in Pinned.
                ForEach(visibleThreads) { thread in
                    threadRow(thread, last: thread.id == visibleThreads.last?.id, archiveSwipe: false)
                }
            } header: {
                sectionHeader("Threads")
            }
        } else if messageHits.isEmpty,
                  let nothing = Self.emptySearch(query, searchedFor: searchedFor, shut: searchShut) {
            // Nothing anywhere: one quiet line with no section's name over it. With no thread but
            // other hits, Threads leaves.
            Text(nothing)
                .font(.subheadline)
                .foregroundStyle(Theme.quiet)
                .padding(.top, 20)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }

        if !messageHits.isEmpty {
            Section {
                ForEach(messageHits) { hit in
                    Button {
                        model.showsThreads = false
                        model.open(threadID: hit.threadId, at: hit.messageId)
                    } label: {
                        // Your words first, the thread and its day in quiet under them, as a memory
                        // reads over its source.
                        VStack(alignment: .leading, spacing: 4) {
                            Text((hit.role == .person ? "You: " : "") + PreviewText.clean(hit.snippet, numbersMidLine: false))
                                .font(.body)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text("\(MoveTargets.name(hit.threadId, title: hit.threadTitle))   \(RelativeTime.short(hit.at))")
                                .font(.subheadline)
                                .foregroundStyle(Theme.quiet)
                                .lineLimit(1)
                        }
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .panelHairline(last: hit.id == messageHits.last?.id)
                }
            } header: {
                sectionHeader("Messages")
            }
        }

    }

    /// Two characters are enough to search every message with, and one is where one can be a whole
    /// word: Chinese, Japanese and Thai.
    static func asksServer(_ query: String) -> Bool {
        query.count >= 2 || query.unicodeScalars.contains {
            switch $0.value {
            // Thai, kana, and Han with its extensions.
            case 0x0E00...0x0E7F, 0x3040...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
                 0xFF66...0xFF9D, 0x20000...0x3FFFF: true
            default: false
            }
        }
    }

    /// A search's empty line: with the agent out of reach, a line of its own, never "Nothing
    /// matches." over a search that never ran. Too short to ask, what it takes. Nil until it has
    /// answered for these words.
    static func emptySearch(_ query: String, searchedFor: String?, shut: Bool) -> String? {
        let words = query.trimmingCharacters(in: .whitespaces)
        guard words.isEmpty || asksServer(words) else { return "Type one more letter to search messages." }
        guard searchedFor == words else { return nil }
        return shut ? "Can't search right now." : "Nothing matches."
    }

    /// A search call's hits, and whether it never reached the agent, or the server let this phone go.
    /// `missing`: the server answered 404, so it has no search.
    nonisolated static func reach<Hit: Sendable>(_ call: @Sendable () async throws -> [Hit]) async
        -> (hits: [Hit], shut: Bool, missing: Bool) {
        do { return (try await call(), false, false) } catch {
            return ([], Reach.down(for: error) != nil || Reach.refusal(for: error) == .unpaired, error as? BrainError == .notFound)
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(Theme.Label.sectionFont)
            .foregroundStyle(Theme.quiet)
            .frame(minHeight: 44, alignment: .leading)
            .textCase(nil)
    }

    /// Threads, from Pages: your work threads with archive, rename and pin. The page
    /// title in the list's first row, the rows at 24 points.
    private var threadList: some View {
        List {
            Text("Threads")
                .font(Theme.Header.page)
                .tracking(Theme.Header.pageTracking)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowInsets(EdgeInsets(top: 0, leading: Self.pageInset, bottom: 0, trailing: Self.pageInset))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            noticeRow(inset: Self.pageInset)
            Section {
                ForEach(visibleThreads) { thread in
                    threadRow(thread, last: thread.id == visibleThreads.last?.id, inset: Self.pageInset)
                }
                if visibleThreads.isEmpty, model.threadsFailed {
                    FailureRow(message: "Couldn't load threads.", retryable: true) {
                        Task { await model.loadThreads() }
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: Self.pageInset, bottom: 0, trailing: Self.pageInset))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else if visibleThreads.isEmpty {
                    Text(emptyText)
                        .font(.subheadline)
                        .foregroundStyle(Theme.quiet)
                        .listRowInsets(EdgeInsets(top: 0, leading: Self.pageInset, bottom: 0, trailing: Self.pageInset))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } header: {
                HStack {
                    Text(showsArchived ? "Archived" : "Active")
                        .font(Theme.Label.sectionFont)
                        .foregroundStyle(Theme.quiet)
                    Spacer()
                    if model.has(.threadsManage) || showsArchived {
                        Button {
                            withAnimation(reduceMotion ? nil : Theme.spring) { showsArchived.toggle() }
                        } label: {
                            Image(systemName: showsArchived ? "archivebox.fill" : "archivebox")
                                .font(.system(size: 17))
                                .foregroundStyle(Theme.quiet)
                                // The icon's edge on the rows' edge (times, badges), not floating inside its tap area.
                                .frame(width: 44, height: 44, alignment: .trailing)
                        }
                        .accessibilityLabel(showsArchived ? "Show active threads" : "Show archived threads")
                    }
                }
                .textCase(nil)
                .listRowInsets(EdgeInsets(top: 0, leading: Self.pageInset, bottom: 0, trailing: Self.pageInset))
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(0)
        .scrollContentBackground(.hidden)
        .background(Theme.paper)
        .navigationBarTitleDisplayMode(.inline)
        .headingScrolledAway($threadsHeadingAway)
        // In the palette's ink: the system's inline title draws in plain black or white. Shown
        // once the page's own heading has scrolled away.
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("Threads")
                    .font(.system(.headline, weight: .semibold))
                    .tracking(-0.5)
                    .opacity(threadsHeadingAway ? 1 : 0)
                    .accessibilityHidden(!threadsHeadingAway)
                    .animation(.easeOut(duration: 0.15), value: threadsHeadingAway)
            }
        }
        .refreshable { await model.loadThreads() }
    }

    /// A pinned thread in Recent's row: the pin in the icon column, then
    /// its name, time and last line, so Pinned and Recent share one left edge and one column.
    private func pinRow(_ thread: ThreadSummary, last: Bool) -> some View {
        Button {
            model.open(threadID: thread.id)
        } label: {
            PanelRecentRow(systemImage: "pin", title: thread.title,
                           line: thread.preview.isEmpty ? "No messages yet" : PreviewText.clean(thread.preview),
                           at: thread.updatedAt, unread: model.unread(thread), working: model.liveTurn(in: thread.id))
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(model.currentThreadID == thread.id ? .isSelected : [])
        .modifier(WholeAtRest(bottom: restBottom))
        .panelHairline(last: last)
        // A swipe right to left here closes the panel, so Archive is in the long press.
        .modifier(threadActions(thread, archiveSwipe: false))
    }

    /// A work thread with everything it had in the panel: open, archive and pin by swipe, and
    /// rename, link a page, pin and archive by long press.
    private func threadRow(_ thread: ThreadSummary, last: Bool, archiveSwipe: Bool = true, inset: CGFloat = Self.inset) -> some View {
        Button {
            model.open(threadID: thread.id)
        } label: {
            ThreadRow(thread: thread, isCurrent: model.currentThreadID == thread.id,
                      unread: model.unread(thread), working: model.liveTurn(in: thread.id))
        }
        // The hairline the row's full width, under its icon too, as the panel's rows are.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .buttonStyle(PressStyle())
        .listRowInsets(EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: inset))
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(panelLine)
        // Hairlines between threads, none under the last.
        .listRowSeparator(last ? .hidden : .automatic, edges: .bottom)
        .modifier(threadActions(thread, archiveSwipe: archiveSwipe))
    }

    /// A thread row's swipes and long press: archive and pin by swipe; rename, pin and archive by
    /// long press.
    private func threadActions(_ thread: ThreadSummary, archiveSwipe: Bool) -> ThreadActions {
        ThreadActions(thread: thread, archiveSwipe: archiveSwipe,
                      rename: { withAnimation(reduceMotion ? nil : Theme.panelExpand) { renaming = thread } })
    }

    private var visibleThreads: [ThreadSummary] {
        let pool = model.workThreads.filter { $0.isArchived == showsArchived }
        guard !query.isEmpty else { return pool }
        return model.threads.filter {
            $0.title.localizedStandardContains(query) || $0.preview.localizedStandardContains(query)
        }
    }

    private var emptyText: String {
        if !query.isEmpty { return "No threads match." }
        return showsArchived ? "Nothing archived." : "No threads yet."
    }

    /// "Build 1a2b3c4   notes" over its time, a line each, so the menu never wraps the
    /// line in the middle of its time.
    static func buildWords(_ stamp: BuildStamp) -> String {
        var parts = stamp.line().components(separatedBy: "   ")
        guard stamp.builtDate != nil, parts.count > 1 else { return stamp.line() }
        let built = parts.removeLast()
        return parts.joined(separator: "   ") + "\n" + built
    }
}

/// A thread row's swipes and long press, for Pinned and the Threads list alike.
private struct ThreadActions: ViewModifier {
    @Environment(AppModel.self) private var model
    let thread: ThreadSummary
    let archiveSwipe: Bool
    let rename: () -> Void

    func body(content: Content) -> some View {
        // The main thread, found by search, is never pinned, renamed or archived.
        if model.has(.threadsManage), !thread.isMessages { managed(content) } else { content }
    }

    /// Rename, pin and archive: only on a server that answers them.
    private func managed(_ content: Content) -> some View {
        content
        .swipeActions(edge: .trailing) {
            if archiveSwipe {
                Button(thread.isArchived ? "Unarchive" : "Archive",
                       systemImage: thread.isArchived ? "tray.and.arrow.up" : "archivebox") {
                    Task { await model.setArchived(thread, !thread.isArchived) }
                }
                .tint(Theme.quiet)
            }
        }
        .swipeActions(edge: .leading) {
            Button(thread.isPinned ? "Unpin" : "Pin", systemImage: thread.isPinned ? "pin.slash" : "pin") {
                Task { await model.setPinned(thread, !thread.isPinned) }
            }
            .tint(Theme.accent)
        }
        .contextMenu {
            Button("Rename", systemImage: "pencil", action: rename)
            Button(thread.isPinned ? "Unpin" : "Pin", systemImage: thread.isPinned ? "pin.slash" : "pin") {
                Task { await model.setPinned(thread, !thread.isPinned) }
            }
            Button(thread.isArchived ? "Unarchive" : "Archive",
                   systemImage: thread.isArchived ? "tray.and.arrow.up" : "archivebox") {
                Task { await model.setArchived(thread, !thread.isArchived) }
            }
        }
    }
}

/// The panel's switches that act on the phone, heard all the time: the panel is
/// mounted only while it shows, and iOS Settings can turn Location off while it's closed.
struct PanelSwitchWatch: ViewModifier {
    @AppStorage(LocationReporter.key) private var location = false

    func body(content: Content) -> some View {
        content
            .onChange(of: location) { _, on in
                if on { LocationReporter.shared.start() } else { LocationReporter.shared.stop() }
            }
    }
}

/// The panel's list on its foot, as the chat sits on its composer: a short list sits
/// down on the foot rather than leave a gap mid-screen. A long one opens at its top, Pinned whole
/// below the close arrow and nothing resting under it, and Recent runs on under the foot.
/// At the accessibility sizes, where the foot ends the list, it opens on the foot. A List
/// keeps no default scroll anchor, so the room above it and its scroll come from its geometry.
private struct OnTheFoot: ViewModifier {
    let active: Bool
    /// The row to open scrolled down to, if any: the foot, when it ends the list.
    let end: String?
    /// Where the list's room ends, in its own scroll view, while it rests as it opened (and only
    /// with the foot below it); nil once you have scrolled.
    @Binding var rest: CGFloat?
    @State private var room: CGFloat = 0
    @State private var moved = false

    /// The list's height between its bars, and its rows'; where its room ends.
    private struct Fit: Equatable {
        var height: CGFloat
        var content: CGFloat
        var bottom: CGFloat
    }

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .contentMargins(.top, active ? room : 0, for: .scrollContent)
                .onScrollGeometryChange(for: Fit.self) { geometry in
                    Fit(height: geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom,
                        content: geometry.contentSize.height,
                        bottom: geometry.containerSize.height - geometry.contentInsets.bottom)
                } action: { _, fit in
                    let resting: CGFloat? = active && end == nil && !moved ? fit.bottom : nil
                    if rest != resting { rest = resting }
                    guard active, fit.content > 0 else { return }
                    // The room counts in the insets or the rows, wherever the List puts it.
                    let next = max(0, (fit.height + room - fit.content).rounded())
                    if abs(next - room) >= 1 { room = next }
                    if !moved, let end { proxy.scrollTo(end, anchor: .bottom) }
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting {
                        moved = true
                        rest = nil
                    }
                }
                .onChange(of: active) { moved = false }
        }
    }
}

/// A panel row the foot would cut in half where the list rests as it opened: unseen, so the last
/// row above it is whole and the foot keeps its margin, until you scroll.
struct WholeAtRest: ViewModifier {
    let bottom: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @State private var frame: CGRect = .zero

    func body(content: Content) -> some View {
        let cut = Self.cuts(frame, at: bottom, readOut: voiceOver || switchControl)
        content
            .opacity(cut ? 0 : 1)
            .allowsHitTesting(!cut)
            .accessibilityHidden(cut)
            .animation(reduceMotion ? nil : Theme.content, value: cut)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { frame = $0 }
    }

    /// `readOut`: VoiceOver or Switch Control goes from row to row. An unseen row isn't there for it, and
    /// only a finger's scroll brings it back, so it passed over the thread without a word: none is cut.
    nonisolated static func cuts(_ frame: CGRect, at bottom: CGFloat?, readOut: Bool) -> Bool {
        guard let bottom, !readOut else { return false }
        return frame.minY < bottom - 0.5 && frame.maxY > bottom + 0.5
    }
}

/// The pages pushed over the panel's first screen.
enum PanelRoute: Hashable {
    case threads
    /// Settings as a page of panel rows.
    case settings
    /// The animal the thinking island opens onto, from Settings.
    case animal
    /// To-dos, from Pages.
    case todos
    /// One to-do's own page, by the server's id.
    case todo(String)
}

/// A thread in Recent, with a quiet icon.
private struct PanelRecentRow: View {
    let systemImage: String
    let title: String
    let line: String
    let at: Date
    let unread: Int
    let working: Turn?

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // The pages' text column: a 24-point icon column and 14 points to the words, the icon
        // on the title's baseline.
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: systemImage)
                .foregroundStyle(Theme.quiet)
                .panelIcon()
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                // At the accessibility sizes the time goes under the title, which keeps its row.
                if typeSize.isAccessibilitySize {
                    Text(title).font(.system(.body, weight: unread > 0 ? .semibold : .medium)).lineLimit(2)
                    if unread > 0 {
                        UnreadBadge(count: unread)
                    } else {
                        Text(RelativeTime.short(at)).font(.caption).foregroundStyle(Theme.quiet)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Text(title).font(.system(.body, weight: unread > 0 ? .semibold : .medium)).lineLimit(1)
                        Spacer(minLength: 8)
                        if unread > 0 {
                            UnreadBadge(count: unread)
                        } else {
                            Text(RelativeTime.short(at)).font(.caption).foregroundStyle(Theme.quiet)
                        }
                    }
                }
                if let working {
                    StatusLine(turn: working, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
                } else if !line.isEmpty {
                    Text(line)
                        .font(.subheadline)
                        .foregroundStyle(Theme.quiet)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The panel's hairlines, a little lighter than the house line.
private var panelLine: Color { Theme.quiet.opacity(0.1) }

private extension View {
    /// A panel row on the toolbar's margin, its hairline the row's full width, none under the last.
    func panelHairline(last: Bool) -> some View {
        alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparatorTint(panelLine)
            .listRowSeparator(last ? .hidden : .automatic, edges: .bottom)
    }
}

/// The home thread, as a glass row.
private struct MessagesRow: View {
    let thread: ThreadSummary
    let isCurrent: Bool
    let unread: Int
    /// The agent at work here: the row says what it's doing instead of the last line.
    let working: Turn?
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: open) {
            // The bubble on the name's baseline.
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Image(systemName: "message")
                    .foregroundStyle(Theme.quiet)
                    .panelIcon()
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    // At the accessibility sizes the time goes under the name.
                    if typeSize.isAccessibilitySize {
                        Text(Brand.name).font(.system(.body, weight: .semibold))
                        Text(RelativeTime.short(thread.updatedAt)).font(.caption).foregroundStyle(Theme.quiet)
                    } else {
                        HStack(alignment: .firstTextBaseline) {
                            Text(Brand.name).font(.system(.body, weight: .semibold))
                            Spacer(minLength: 8)
                            Text(RelativeTime.short(thread.updatedAt)).font(.caption).foregroundStyle(Theme.quiet)
                        }
                    }
                    if let working {
                        StatusLine(turn: working, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(PreviewText.clean(thread.preview))
                            .font(.subheadline)
                            .foregroundStyle(Theme.quiet)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                if unread > 0 {
                    UnreadBadge(count: unread).padding(.top, 2)
                }
            }
            // On the bar's own columns: the icon's center over Settings', 24 points
            // in, and the time's end over New note's, 15 points in.
            .padding(.leading, 12)
            .padding(.trailing, 15)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: Theme.Radius.row))
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}


private struct ThreadRow: View {
    let thread: ThreadSummary
    let isCurrent: Bool
    let unread: Int
    /// The agent at work here: the row says what it's doing instead of the last line.
    let working: Turn?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var name: String { thread.isMessages ? Brand.name : thread.title }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            // Recent's icon column: 24 points and 14 to the words, the pin there for a pinned
            // thread, so every title starts on one edge. The icon sits on the title's baseline.
            // The main thread, found by search, has the foot's name and icon.
            Image(systemName: thread.isMessages ? "message" : thread.isPinned ? "pin" : "text.bubble")
                .foregroundStyle(Theme.quiet)
                .panelIcon()
                .frame(width: 24)
                .padding(.trailing, 2)
                .accessibilityLabel(thread.isPinned ? "Pinned" : "")
                .accessibilityHidden(!thread.isPinned)
            VStack(alignment: .leading, spacing: 5) {
                // At the accessibility sizes the time goes under the title, as in the panel.
                if typeSize.isAccessibilitySize {
                    Text(name)
                        .font(.system(.body, weight: unread > 0 ? .semibold : .medium))
                        .lineLimit(2)
                    Text(RelativeTime.short(thread.updatedAt)).font(.caption).foregroundStyle(Theme.quiet)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(name)
                            .font(.system(.body, weight: unread > 0 ? .semibold : .medium))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(RelativeTime.short(thread.updatedAt)).font(.caption).foregroundStyle(Theme.quiet)
                    }
                }
                if let working {
                    StatusLine(turn: working, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(thread.preview.isEmpty ? "No messages yet" : PreviewText.clean(thread.preview))
                        .font(.subheadline)
                        .foregroundStyle(Theme.quiet)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            if unread > 0 {
                UnreadBadge(count: unread).padding(.top, 3)
            }
        }
        .padding(.vertical, 14)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// A row's icon at the body size, held to 24 points at the accessibility sizes so it keeps to
/// its 24-point column instead of running into the title.
private struct PanelIcon: ViewModifier {
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 17

    func body(content: Content) -> some View {
        content.font(.system(size: min(size, 24)))
    }
}

private extension View {
    func panelIcon() -> some View { modifier(PanelIcon()) }
}

/// An unread count on tinted glass, in place of the solid accent capsule.
private struct UnreadBadge: View {
    let count: Int

    var body: some View {
        // The glass badge hides itself from VoiceOver; the count reads here.
        GlassBadge(count: count)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(count) unread")
    }
}

enum RelativeTime {
    /// Days counted on the calendar, midnight to midnight: counted in 24-hour
    /// spans, a Saturday at 11 PM read the next Saturday at 10 PM was six days ago, "Sat".
    static func short(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 0 { return date.formatted(date: .omitted, time: .shortened) }
        if days == 1 { return "Yesterday" }
        if days > 1, days < 7 { return date.formatted(.dateTime.weekday(.abbreviated)) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

enum PreviewText {
    /// A reply's opening as plain text: links keep their words, list markers and
    /// markdown punctuation go (the server's preview is the raw first 140 characters).
    /// `numbersMidLine`: a number and a period after a space start a list's item, as a page's
    /// snippet flattens its breaks. A message's words keep their own lines, so there only a line's
    /// start does: "the call at 4. Nothing else" read "the call at · Nothing else".
    /// Cleaned once for the same words: each row ran every replacement again on every redraw.
    @MainActor
    static func clean(_ raw: String, numbersMidLine: Bool = true) -> String {
        if let done = kept[numbersMidLine]?[raw] { return done }
        if kept[numbersMidLine, default: [:]].count >= 1000 { kept[numbersMidLine] = nil }
        let made = cleaned(raw, numbersMidLine: numbersMidLine)
        kept[numbersMidLine, default: [:]][raw] = made
        return made
    }

    @MainActor private static var kept: [Bool: [String: String]] = [:]

    private static func cleaned(_ raw: String, numbersMidLine: Bool) -> String {
        var t = raw
        t = t.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)?"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\[([^\]]*)$"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"^\s*[-*•]\s+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+[-*•]\s+"#, with: ", ", options: .regularExpression)
        t = t.replacingOccurrences(of: numbersMidLine ? #"\s+\d+\.\s+"# : #"\n\s*\d+\.\s+"#, with: ", ", options: .regularExpression)
        // A photo note's label lines keep their words, not their tags.
        t = t.replacingOccurrences(of: #"</?small>"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[*_`#>|]"#, with: "", options: .regularExpression)
        return t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}

/// Notifications in Settings: on, or off with the way to turn them on. iOS asks only once, so
/// after a no it opens the app's own page in the Settings app.
private struct NotificationsRow<Row: View>: View {
    let row: (String) -> Row
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var status = UNAuthorizationStatus.notDetermined

    var body: some View {
        Button {
            Task {
                if status == .notDetermined {
                    await Push.enable()
                    status = await Push.status()
                } else if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                    openURL(url)
                }
            }
        } label: { row(status == .authorized ? "On" : "Off") }
            .buttonStyle(PressStyle())
            .task(id: scenePhase) { status = await Push.status() }
    }
}

// MARK: Settings as a page

/// Today's Settings menu as a page pushed in the panel's own stack, in the panel's rows:
/// a 24 point icon column, 14 points to the name, the current choice quiet
/// at the right as a row's count, the List's own hairlines, quiet section names that scroll
/// with their rows. A choice opens its menu from the row; a switch flips on a tap.
extension ThreadsPanel {
    var settingsPage: some View {
        List {
            Section {
                sectionLabel("Look", foot: false)
                settingsMenu("Appearance", systemImage: "circle.lefthalf.filled", value: appearanceName) {
                    Picker(selection: $appearance) {
                        Label("Light", systemImage: "sun.max").tag(Appearance.light)
                        Label("Dark", systemImage: "moon").tag(Appearance.dark)
                        Label("Match the system", systemImage: "circle.lefthalf.filled").tag(Appearance.system)
                    } label: { Text("Appearance") }
                    .pickerStyle(.inline)
                }
                settingsButton("Animal", systemImage: "pawprint", value: IslandAnimal.named(animal).name, last: true) {
                    route.append(.animal)
                }
            }
            Section {
                sectionLabel("Talk", foot: false)
                settingsSwitch("Hands-free talk", systemImage: "waveform", isOn: $handsFreeTalk, last: true)
            }
            Section {
                sectionLabel("Sky", foot: false)
                // Where you are, so the sky's sun and moon are yours; it stays on the phone.
                settingsSwitch("Location", systemImage: "location", isOn: $location, last: true)
            }
            if model.isLive, let runs = model.agent?.label ?? model.modelName {
                Section {
                    sectionLabel(Brand.name, foot: false)
                    // Which agent answers, chosen on the Mac.
                    settingsFact("Runs on", systemImage: Theme.agentSymbol, value: runs, note: model.agent?.problem?.message,
                                 last: model.agent?.folder == nil && model.mac == nil)
                    if let folder = model.agent?.folder {
                        settingsFact("Folder", systemImage: "folder", value: folder,
                                     note: model.agent?.access == "full" ? "Can change files and run commands there" : "Can only read it",
                                     last: model.mac == nil)
                    }
                    if let mac = model.mac {
                        settingsFact("Mac", systemImage: "laptopcomputer", value: mac.name, last: true)
                    }
                }
            }
            if model.sendsNotifications {
                Section {
                    sectionLabel("Notifications", foot: false)
                    NotificationsRow(row: { settingsRow("Notifications", systemImage: "bell", value: $0) })
                        .panelHairline(last: true)
                }
            }
            Section {
                sectionLabel("Pairing", foot: false)
                if model.isLive {
                    settingsButton("Unpair this phone", systemImage: "xmark", value: "Connected", last: true) {
                        unpairing = model.unsentBeforeUnpair ?? "Unpair this phone?"
                    }
                    // On its row, so what asks points at what was tapped.
                    .confirmationDialog(Text(unpairing ?? ""), item: $unpairing, titleVisibility: .visible) { _ in
                        Button("Unpair", role: .destructive) { model.unpair() }
                    }
                } else {
                    settingsButton("Pair this phone", systemImage: "link", value: "Practice data", last: true) {
                        model.usePracticeData(false)
                    }
                }
            }
            if let stamp = BuildStamp.current {
                Section {
                    sectionLabel("Build", foot: false)
                    let words = Self.buildWords(stamp).components(separatedBy: "\n")
                    // Recent's row: the name, and its line in quiet under it.
                    HStack(alignment: .top, spacing: 14) {
                        Color.clear.frame(width: 24, height: 1)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(words[0]).font(.system(.body, weight: .medium)).lineLimit(1)
                            if words.count > 1 {
                                Text(words[1]).font(.subheadline).foregroundStyle(Theme.quiet).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 12)
                    .accessibilityElement(children: .combine)
                    .panelHairline(last: true)
                }
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(0)
        .scrollContentBackground(.hidden)
        .background(Theme.paper)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        // From here and not from the Animal page, which draws the first five as it opens: asked for there,
        // they came too late to help.
        .task { await AnimalShaders.prepare(IslandAnimal.all) }
        // In the palette's ink, as Threads sets its own.
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("Settings")
                    .font(.system(.headline, weight: .semibold))
                    .tracking(-0.5)
                    .accessibilityAddTraits(.isHeader)
            }
        }
    }

    /// A panel row: icon column, name, and the current choice where a count sits.
    private func settingsRow(_ title: String, systemImage: String?, value: String?) -> some View {
        // At the largest text sizes the choice goes under the name: beside it, both broke
        // mid-word.
        let stacked = typeSize.isAccessibilitySize
        return HStack(alignment: stacked ? .firstTextBaseline : .center, spacing: 14) {
            if let systemImage {
                Image(systemName: systemImage)
                    .foregroundStyle(Theme.quiet)
                    .frame(width: settingsIconColumn)
                    .accessibilityHidden(true)
            } else {
                Color.clear.frame(width: settingsIconColumn, height: 1)
            }
            if stacked {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body).foregroundStyle(Theme.ink)
                    if let value {
                        Text(value).font(.subheadline).foregroundStyle(Theme.quiet)
                    }
                }
                .multilineTextAlignment(.leading)
                .padding(.vertical, 8)
                Spacer(minLength: 0)
            } else {
                Text(title).font(.body).foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                if let value {
                    Text(value).font(.subheadline).foregroundStyle(Theme.quiet)
                }
            }
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    /// A row that only tells: a name, its value, and a line under it when there's more to say.
    private func settingsFact(_ title: String, systemImage: String, value: String, note: String? = nil,
                              last: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            settingsRow(title, systemImage: systemImage, value: value)
            if let note {
                Text(note)
                    .font(.subheadline)
                    .foregroundStyle(Theme.quiet)
                    .padding(.leading, settingsIconColumn + 14)
                    .padding(.top, -8)
                    .padding(.bottom, 14)
            }
        }
        .accessibilityElement(children: .combine)
        .panelHairline(last: last)
    }

    private func settingsMenu<Choices: View>(_ title: String, systemImage: String?, value: String?, last: Bool = false,
                                             @ViewBuilder choices: () -> Choices) -> some View {
        Menu {
            choices()
        } label: {
            settingsRow(title, systemImage: systemImage, value: value)
        }
        .buttonStyle(PressStyle())
        .panelHairline(last: last)
    }

    private func settingsSwitch(_ title: String, systemImage: String?, isOn: Binding<Bool>, last: Bool = false) -> some View {
        Button { isOn.wrappedValue.toggle() } label: {
            settingsRow(title, systemImage: systemImage, value: isOn.wrappedValue ? "On" : "Off")
        }
        .buttonStyle(PressStyle())
        // VoiceOver hears a switch, on or off.
        .accessibilityRepresentation { Toggle(title, isOn: isOn) }
        .panelHairline(last: last)
    }

    private func settingsButton(_ title: String, systemImage: String?, value: String? = nil, last: Bool = false,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) { settingsRow(title, systemImage: systemImage, value: value) }
            .buttonStyle(PressStyle())
            .panelHairline(last: last)
    }

    private var appearanceName: String {
        switch appearance {
        case .light: "Light"
        case .dark: "Dark"
        case .system: "Match the system"
        }
    }
}
