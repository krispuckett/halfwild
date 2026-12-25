import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Home: the current thread, Messages by default. Header, list and composer.
struct ChatScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var attachMode = AttachMode.closed
    /// The composer's resting height (field row only), reserved at the bottom of the thread.
    @State private var composerHeight: CGFloat = 80
    /// Where the header's title sits, for the island that grows over it while the agent thinks.
    @State private var titleCenterY: CGFloat = 88
    /// The island is open over the title.
    @State private var titleCovered = false
    /// The To-dos card's open gate. There is no button for it: a swipe up on the composer
    /// flips this inside withAnimation and the system morphs the composer's glass into the card
    /// (glassEffectID + matchedGeometry, per Apple's "Applying Liquid Glass to custom views").
    /// No driver, no scrubbed progress: the compositor owns the morph, this bool owns the state.
    @State private var upcomingOpen = false
    /// The full To-dos page, the card's glass grown into it by a pull up on its names.
    @State private var todosFull = false
    /// The card's list rests at its top, so a swipe down may run the card back.
    @State private var upcomingAtTop = true
    /// The thread's room, the keyboard taken out, so the card's list stops short of the header.
    @State private var roomHeight: CGFloat = 700
    @FocusState private var composerFocused: Bool
    /// A reply's quote on its way from the field into the bubble it becomes part of.
    @State private var flight = QuoteFlight()

    var body: some View {
        let conversation = model.currentConversation
        // In a stack, or the thread's id is the whole screen's: opening another thread made the island again,
        // and it snapped shut and grew back.
        ZStack { chat }
            // While the agent thinks, the island grows down over its name and opens onto the person's animal.
            // It stays open while the agent works in any thread, not only the one on screen.
            .overlay {
                ThinkingIsland(thinking: conversation.isResponding || model.workingElsewhere != nil, titleCenterY: titleCenterY,
                               status: conversation.activeTurn?.currentStatus, arrival: model.arrival, welcoming: model.welcome != nil,
                               onCover: { covers in withAnimation(reduceMotion ? nil : Theme.content) { titleCovered = covers } })
            }
    }

    private var chat: some View {
        let conversation = model.currentConversation
        return Group {
            // Only once the first page is in: before it, the first frame flashed the empty screen.
            // isEmpty, not entries.isEmpty: reading entries here redrew the screen for each streamed word.
            // Empty, the home thread too (the first screen after pairing): the world and a few
            // starters over the composer.
            if model.showsEmptyThread {
                EmptyThreadView(compact: composerFocused, asksTodos: model.has(.todos),
                                onSelect: { sendOnly($0) })
                    .transition(.opacity)
            } else {
                MessageList(conversation: conversation, isMessages: model.isOnMessages,
                            focused: composerFocused, send: { sendOnly($0, card: $1) })
                    // Compared on its data: its closure is new on every redraw of this screen, and
                    // the whole thread drew again with it.
                    .equatable()
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The thread scrolls under the floating composer and rests just above it.
        .safeAreaPadding(.bottom, composerHeight)
        // Outside the composer's reserve, so the card's tallest doesn't hang on the bar's shape.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { new in
            // In the keyboard's own time: at once, the card sprang to its full height with the keyboard still
            // up, over the status bar, then came down with it.
            withAnimation(Theme.keyboard) { roomHeight = new }
        }
        .id(model.currentThreadID)
        .foregroundStyle(Theme.ink)
        .background(Theme.paper)
        // Reply on a message (its menu, a swipe): the field is yours to type in.
        .onChange(of: conversation.replyingTo?.id) { _, id in if id != nil { composerFocused = true } }
        // Native bars: the thread scrolls under both and the system fades it softly,
        // instead of a hard cut under the header and text ghosting through the composer.
        .safeAreaBar(edge: .top, spacing: 0) {
            // Working here, or in another thread: the status names that one.
            let elsewhere = conversation.isResponding ? nil : model.workingElsewhere
            VStack(spacing: 0) {
                ChatHeader(title: title, turn: conversation.isResponding ? conversation.activeTurn : elsewhere?.turn,
                           elsewhere: elsewhere?.title,
                           unread: model.threads.filter { $0.id != model.currentThreadID }.map(model.unread).reduce(0, +),
                           showThreads: {
                               // First, or the panel's slide took the message bar down with it in one frame,
                               // out of sight under the keyboard.
                               RootView.dropKeyboard()
                               model.showsThreads = true
                           },
                           newThread: {
                               // Or it went in one frame with the thread it was up in.
                               RootView.dropKeyboard()
                               Task { await model.newThread() }
                           },
                           titleCovered: titleCovered, onTitleCenter: { titleCenterY = $0 })
            }
            // On paper to the screen's top, as the panel's foot is: the words scrolled up fade out over
            // the header's last points, the app's PaperFade, and go behind the paper. A hard edge left a
            // band of blurred words behind the title with a line across its foot. The fade reaches into
            // the list's top margin and no further, so at the thread's top nothing rests under it.
            .background(alignment: .bottom) {
                VStack(spacing: 0) {
                    Theme.paper
                    PaperFade(height: Self.headerFade).scaleEffect(y: -1)
                }
                .padding(.bottom, -MessageList.topMargin)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            // An overlay, not a bar: the attach surface grows up out of the composer,
            // and every part of it has to be inside the composer's bounds to take taps.
            // The To-dos card overflows upward from here the same way, over the thread:
            // the thread never moves a pixel when it opens.
            ZStack(alignment: .bottom) {
                if attachMode != .closed {
                    Color.clear
                        .contentShape(Rectangle())
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(reduceMotion ? nil : Theme.panelCollapse) { attachMode = .closed }
                        }
                }
                // The scrim that dims the thread as the card rises. Fades with the same
                // withAnimation that runs the glass morph, and only takes a tap while
                // open, so a closed scrim never eats a touch meant for the chat. Tap to
                // run the morph back. Under the island, which rides on above it.
                UpcomingScrim(open: upcomingOpen) {
                    closeUpcoming()
                }
                DraftReader {
                    // No swipe-up line above the field: it drew over whatever scrolled under it. The swipe itself
                    // is unchanged.
                    Composer(text: draft, focused: $composerFocused, attachments: attachments, attachMode: $attachMode,
                             restingHeight: roomForTheBar(conversation), room: roomHeight, isResponding: conversation.isResponding,
                             placeholder: model.isOnMessages ? "Message \(Brand.name)" : "Message this thread",
                             quote: conversation.replyingTo,
                             quoteWords: conversation.replyingTo.map(conversation.quotedWords),
                             cancelQuote: {
                                 withAnimation(reduceMotion ? nil : Theme.spring) { conversation.cancelReply() }
                             },
                             onSend: { send(draft.wrappedValue) }, onSpokenSend: { send(draft.wrappedValue, spoken: true) },
                             onStop: conversation.stop,
                             // The thread on screen when it's sent: the card outlives a thread switch and kept the
                             // closure of the thread the memo began in.
                             onMemo: { memo in fadingHome { model.currentConversation.sendMemo(memo) } },
                             // No to-dos on this server, or no list yet: the bar is a plain bar.
                             upcoming: model.showsTodos ? UpcomingCardContent(maxListHeight: roomHeight * 0.62,
                                                                              onTopChange: { upcomingAtTop = $0 },
                                                                              close: closeUpcoming,
                                                                              openFull: openTodosPage) : nil,
                             upcomingOpen: upcomingOpen, upcomingAtTop: upcomingAtTop,
                             raiseUpcoming: openUpcoming, lowerUpcoming: closeUpcoming,
                             todosFull: todosFull,
                             closeTodosFull: closeTodosPage,
                             selection: selectionBar(conversation))
                    // Away while a pick's pill has the keyboard, the pill in its place (InlineAsk).
                    .modifier(InlineAskStepsAside())
                    .modifier(DemoDraftTyping(draft: draft, focused: $composerFocused))
                }
            }
            .animation(reduceMotion ? Theme.content : Theme.panelExpand, value: upcomingOpen)
            // The bar loses its row of buttons as a reply ends. From inside the bar the spring never reached its
            // glass or its place: it dropped in one step, and the buttons hung under it.
            .animation(reduceMotion ? nil : Theme.spring, value: conversation.isResponding)
        }
        // The title stays readable on the header's own paper. The composer needs no edge:
        // it's only the glass field and send button, floating.
        .scrollEdgeEffectHidden(true, for: .top)
        .scrollEdgeEffectHidden(true, for: .bottom)
        .task(id: model.currentThreadID) {
            // Loaded by a silent wake, or once they've gone to another thread, it's still theirs to read.
            await conversation.loadIfNeeded(readable: conversation.isOnScreen)
        }
        // The Messages thread follows new messages while you're looking at it (the server pushes only
        // once the app is away), and any other while an answer is on its way. A send restarts it, and
        // the background ends it.
        .task(id: "\(model.currentThreadID) \(scenePhase == .active) \(conversation.sendCount)") {
            guard model.isLive, scenePhase == .active else { return }
            await conversation.follow(always: model.isOnMessages)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                // The thread itself catches up in AppModel.cameBack. To-dos may have changed while you were away: the card is ready.
                Task { await model.refreshTodos() }
            }
        }
        .sensoryFeedback(.impact(weight: .light, intensity: 0.8), trigger: conversation.sendCount)
        // The quote's flight on send, over everything (QuoteFlight).
        .overlay { QuoteFlightLayer(flight: flight) }
        .environment(flight)
        // By the reply's own id: a queued message going next took the turn past done within one
        // update, and the answer went unread. Only a reply finishing in the thread on screen; another
        // thread coming on screen reads nothing out. A reply being voiced is left to its voice:
        // otherwise both read the same words at once.
        .onChange(of: [conversation.threadID, conversation.doneReplyID]) { old, new in
            guard voiceOver, old.first == new.first, let id = new.last ?? nil, !conversation.doneReplyIsVoiced,
                  let reply = conversation.entries.first(where: { $0.id == id }) else { return }
            VoiceOver.say("\(Brand.name): \(MessageQuote.spoken(reply.message))")
        }
        // A reply that failed in the thread on screen, and the Mac going out of reach: said too, or you
        // wait for an answer that isn't coming.
        .onChange(of: Failed(threadID: conversation.threadID, failure: conversation.failure)) { old, new in
            if old.threadID == new.threadID, let failure = new.failure { VoiceOver.say(failure.reason) }
        }
        .onChange(of: model.standing, initial: true) { old, new in
            if let new, old == nil || old == new { VoiceOver.say(new) }
        }
        // So the field's glass leaves a menu's taps alone (MenuWatch).
        .background { MenuWatcher().accessibilityHidden(true) }
        // A word tapped in a reply, and the pill to ask about it (InlineAsk): over the chat.
        .modifier(InlineAskHost(reserve: composerHeight))
        // Another thread puts the card away with the one it rose over.
        .onChange(of: model.currentThreadID) {
            upcomingOpen = false
            // The To-dos page and the attach menu go with it too: left up, the page stood over
            // the next thread and the menu opened on it.
            todosFull = false
            attachMode = .closed
        }
        .putAwayFromOutside {
            upcomingOpen = false
            todosFull = false
            attachMode = .closed
        }
        // The to-dos went (the server answered 404): the card and the page go with them.
        .onChange(of: model.showsTodos) { _, shows in
            if !shows {
                todosFull = false
                upcomingOpen = false
            }
        }
        // Talk (-demoTalk) or a memo (the island's Reply) asked for starts in the bar, so what covers
        // the bar makes way.
        .onChange(of: model.talkRequested || MemoRecorder.shared.requested) { _, wanted in if wanted { makeWayForTheMic() } }
        // Fetched ahead, so the card opens with its words already there. In every
        // build: inside DEBUG, a release build loaded the list in as the card opened.
        .task(id: model.currentThreadID) { await model.refreshTodos() }
        #if DEBUG
        // -demoUpcoming YES: the card open, for screenshots. The same gate the swipe flips.
        .task { if Self.demoUpcoming != nil { upcomingOpen = true } }
        #endif
    }

    /// The room kept over the bar. The first message of a thread, sent from a starter, opens the bar's second
    /// row while the starters fade: they ride up with it, where they had jumped. The thread's own list keeps
    /// to its own way of following the bar.
    private func roomForTheBar(_ conversation: Conversation) -> Binding<CGFloat> {
        Binding { composerHeight } set: { height in
            if conversation.isResponding, conversation.entries.count <= 2, !reduceMotion {
                withAnimation(Theme.spring) { composerHeight = height }
            } else {
                composerHeight = height
            }
        }
    }

    private struct Failed: Equatable {
        let threadID: String
        let failure: Conversation.Failure?
    }

    // MARK: Upcoming

    /// Raise the card: the swipe crossing its threshold, the accessibility action. Flips
    /// the gate inside withAnimation so the system runs the glass morph (Reduce Motion
    /// crossfades, and the glass materializes in place). Resigns the keyboard, and marks
    /// the commit with the soft settle haptic.
    private func openUpcoming() {
        guard !upcomingOpen, model.showsTodos else { return }
        composerFocused = false
        upcomingAtTop = true
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        withAnimation(reduceMotion ? Theme.content : Theme.panelExpand) {
            // The attach menu folds away with the bar it grew out of.
            attachMode = .closed
            upcomingOpen = true
        }
    }

    /// The card back into the bar, and any selecting over with. Under the card a memo asked for
    /// waited, and began by itself whenever the card went down; under the selection bar it recorded
    /// unseen.
    private func makeWayForTheMic() {
        let conversation = model.currentConversation
        if conversation.selecting { withAnimation(reduceMotion ? nil : Theme.spring) { conversation.endSelecting() } }
        closeUpcoming()
    }

    /// Run the morph back into the composer (the swipe down, the scrim tap, the
    /// accessibility action).
    private func closeUpcoming() {
        guard upcomingOpen else { return }
        // First, or it went in one frame with the row that was being written.
        RootView.dropKeyboard()
        todosFull = false
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        withAnimation(reduceMotion ? Theme.content : Theme.panelExpand) { upcomingOpen = false }
    }

    /// The card pulled past its line: the page comes up over the card as it grows, and the
    /// card goes back into the bar under it, so the way back from the page is the chat.
    /// The card pulled past its line: the card's glass pours into the page's (two glass shapes,
    /// one identity, swapped inside the animation), and back.
    /// With a to-do, the page opens on that to-do's own page, its back the whole list.
    private func openTodosPage(_ start: TodosPageStart = .list) {
        guard upcomingOpen, !todosFull else { return }
        model.todosPageStart = start
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        withAnimation(reduceMotion ? Theme.content : Theme.panelExpand) { todosFull = true }
    }

    private func closeTodosPage() {
        guard todosFull else { return }
        RootView.dropKeyboard()
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        withAnimation(reduceMotion ? Theme.content : Theme.panelExpand) { todosFull = false }
    }

    /// While the thread selects messages to move, the bar that takes the composer's place.
    private func selectionBar(_ conversation: Conversation) -> SelectionBar? {
        guard conversation.selecting else { return nil }
        let settle = reduceMotion ? nil : Theme.spring
        return SelectionBar(threadID: conversation.threadID, count: conversation.selected.count,
                            moving: conversation.movingSelected,
                            move: { thread in Task { await model.moveSelected(conversation, to: thread, animation: settle) } },
                            cancel: { withAnimation(settle) { conversation.endSelecting() } })
    }

    /// How far the thread fades out under the header: its bottom margin under the buttons and the
    /// list's top margin below it.
    private static let headerFade: CGFloat = 12 + MessageList.topMargin

    private static var demoUpcoming: String? {
        #if DEBUG
        UserDefaults.standard.string(forKey: "demoUpcoming").flatMap { $0 == "NO" ? nil : $0 }
        #else
        nil
        #endif
    }

    private var title: String {
        guard !model.isOnMessages, let thread = model.currentThread else { return Brand.name }
        return thread.title
    }

    /// The words and the photos waiting in the field: the thread on screen's own (Drafts).
    private var draft: Binding<String> {
        Binding { model.drafts.words[model.currentThreadID, default: ""] } set: { model.drafts.write($0, in: model.currentThreadID) }
    }

    private var attachments: Binding<[PendingAttachment]> {
        Binding { model.drafts.attachments[model.currentThreadID, default: []] } set: { model.drafts.attachments[model.currentThreadID] = $0 }
    }

    /// `spoken`: said with hold-to-talk, so the reply answers out loud.
    private func send(_ text: String, spoken: Bool = false) {
        let outgoing = attachments.wrappedValue
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !outgoing.isEmpty else { return }
        // Past what the server takes in one message: everything stays in the field to trim.
        guard outgoing.reduce(0, { $0 + $1.bytes }) <= PendingAttachment.maxMessageBytes else {
            model.say("Too much to send at once, 18 MB max")
            return
        }
        draft.wrappedValue = ""
        // The photos leave the bar once the message is on its way. Before that the bar had no photo and
        // no reply to wait for, so it began to fold to one line, then hopped back up to two.
        // The keyboard stays up after a send, as in Messages: dropping it
        // while the new message landed pushed the thread up, then back down.
        func clearTray() {
            withAnimation(reduceMotion ? nil : Theme.spring) {
                attachMode = .closed
                attachments.wrappedValue = []
            }
        }
        // Said or typed while the agent is still answering, or while the server can't be reached:
        // it goes when it can, instead of sitting in the field behind a Stop button.
        // Outside the spring: the new rows grew in under it while the list held its bottom,
        // and the thread went up, down, up.
        // The quote over the field goes with these words, and leaves the field.
        let conversation = model.currentConversation
        guard let quote = conversation.replyingTo, !reduceMotion,
              flight.launch(quote, words: conversation.quotedWords(quote)) else {
            fadingHome { model.send(text, attachments: outgoing, spoken: spoken, quote: conversation.takeReply()) }
            clearTray()
            return
        }
        // Its well lifts off first: the copy takes the strip's place in this frame, and the send
        // goes in the next, so the strip leaves unseen and the copy flies to the new bubble.
        let sentAt = Date.now
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            model.send(text, attachments: outgoing, spoken: spoken, quote: conversation.takeReply())
            let bubble = conversation.entries.last {
                $0.id.hasPrefix("local-") && $0.message.quote?.id == quote.id && $0.message.at >= sentAt
            }
            let queued = model.queuedAsks[conversation.threadID]?.last { $0.quote?.id == quote.id }
            flight.aim(at: bubble?.id ?? queued.map { "queued-\($0.id)" })
            // The photos a frame after: with them in the same one, the new message came up from behind the
            // bar for most of a second.
            try? await Task.sleep(for: .milliseconds(30))
            clearTray()
        }
    }

    /// A new thread's first message, typed or said: the animal's window fades, as it does from a starter,
    /// where it went in one frame. Any other message goes with no animation (above).
    private func fadingHome(_ send: () -> Void) {
        withAnimation(model.showsEmptyThread && !reduceMotion ? Theme.spring : nil, send)
    }

    /// A card option or a starter: only its own words go (or wait their turn),
    /// and the draft and the tray stay as they were (a tap once wiped what you were
    /// typing and sent the photos waiting in the tray).
    private func sendOnly(_ text: String, card: String? = nil) {
        // Asked as it runs: the thread keeps this closure while its own data stays the same.
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : Theme.spring) { model.send(text, card: card) }
    }
}

/// Reads the thread's draft for the composer inside it, so a letter typed draws the bar again and
/// not the whole screen around it.
private struct DraftReader<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { VStack(spacing: 0) { content() } }
}

/// -demoDraft "<words>" (-demoDraftAfter 3): the field focused and the words typed into it a
/// letter at a time, for a clip; Send stays a real tap (the simulator's keystrokes never
/// reached the field).
private struct DemoDraftTyping: ViewModifier {
    @Binding var draft: String
    var focused: FocusState<Bool>.Binding
    /// Once a launch: the field's view can appear twice as the thread loads.
    @MainActor static var typed = false

    func body(content: Content) -> some View {
        #if DEBUG
        content.task {
            guard !Self.typed, let words = UserDefaults.standard.string(forKey: "demoDraft"), !words.isEmpty,
                  words != "NO" else { return }
            let after = UserDefaults.standard.double(forKey: "demoDraftAfter")
            // A view that goes away cancels its wait; only the one still here types.
            do { try await Task.sleep(for: .seconds(after > 0 ? after : 3)) } catch { return }
            guard !Self.typed else { return }
            Self.typed = true
            focused.wrappedValue = true
            try? await Task.sleep(for: .milliseconds(450))
            for letter in words {
                draft.append(letter)
                try? await Task.sleep(for: .milliseconds(Int.random(in: 55...95)))
            }
        }
        #else
        content
        #endif
    }
}

// MARK: Header

/// Glass buttons either side, the name, and a live status line beneath it.
struct ChatHeader: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let turn: Turn?
    /// The thread the agent is working in, when it isn't this one.
    var elsewhere: String?
    var unread = 0
    let showThreads: () -> Void
    let newThread: () -> Void
    /// The island is open over the title.
    var titleCovered = false
    var onTitleCenter: (CGFloat) -> Void = { _ in }

    var body: some View {
        // No GlassEffectContainer here: the two buttons never merge, and a container
        // around the title would make the glass sample (and soften) its letters.
        HStack {
                Button(action: showThreads) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                .accessibilityLabel(unread > 0 ? "Threads, \(unread) unread" : "Threads")
                Spacer(minLength: 12)
                VStack(spacing: 4) {
                    HStack(alignment: .center, spacing: 8) {
                        Text(title)
                            .font(Theme.Header.title)
                            .tracking(Theme.Header.titleTracking)
                            .lineLimit(1)
                            // The title whole between the buttons at every text size: at the largest it was cut short
                            // with an ellipsis. On a narrow iPhone it shrinks a little to fit.
                            .dynamicTypeSize(...DynamicTypeSize.accessibility4)
                            .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.6 : 1)
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midY } action: { onTitleCenter($0) }
                            .modifier(UnderIsland(covered: titleCovered))
                    }
                    // Only while the agent works in another thread, so no status text sits below the island:
                    // in this thread its status streams inline where the reply comes in.
                    if !dynamicTypeSize.isAccessibilitySize, turn?.isActive == true, elsewhere != nil {
                        StatusLine(turn: turn, elsewhere: elsewhere)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: turn?.isActive == true)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                Button(action: newThread) {
                    // A plus sits dead-center in the circle.
                    Image(systemName: "plus")
                        .font(.system(size: 19, weight: .medium))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                .accessibilityLabel("New thread")
        }
        .buttonStyle(PressStyle())
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }
}

/// What the agent is doing right now, in plain words.
struct StatusLine: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let turn: Turn?
    /// Another thread's title, when that's where the agent is working.
    var elsewhere: String?
    /// Centered under the chat's title; in a row of the threads it starts where the name does.
    var alignment = Alignment.center

    var body: some View {
        // No dot beside the words, on purpose.
        Text(text)
            .font(Theme.Header.status)
            .foregroundStyle(Theme.quiet)
            .lineLimit(1)
            .contentTransition(.opacity)
            .animation(.easeInOut(duration: 0.25), value: text)
            .frame(maxWidth: 260, alignment: alignment)
    }

    private var text: String {
        guard let turn, turn.isActive else { return "Ready" }
        let status = statusText(turn)
        return elsewhere.map { "\($0): \(status)" } ?? status
    }

    private func statusText(_ turn: Turn) -> String {
        switch turn.phase {
        case .sending: return "Sending"
        case .queued(let behind): return behind == "home" ? "Finishing another reply" : "Waiting"
        case .writing: return "Writing"
        default: return turn.currentStatus ?? ThinkingView.working
        }
    }
}

// MARK: Empty thread

/// A thread with nothing in it, the home thread too: the person's animal at home, and starter rows with
/// practice data.
private struct EmptyThreadView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The keyboard is up: drop the explanation so the starters clear the composer.
    var compact = false
    var showsStarters = true
    /// The server keeps to-dos, so a starter can ask about them.
    var asksTodos = true
    let onSelect: (String) -> Void
    /// A starter on one line, and the window over the keyboard, points.
    @ScaledMetric(relativeTo: .subheadline) private var row = 50.0
    private static let low = 150.0
    private var starters: [String] {
        (asksTodos ? ["What's on my to-dos this week?"] : []) + ["Plan a slow Saturday.", "Pack for the weekend."]
    }

    /// Over the keyboard, only the starters the window leaves room for: with all three, its top went
    /// under the header and took the animal's head with it.
    private func fitting(_ height: CGFloat) -> ArraySlice<String> {
        guard compact, !dynamicTypeSize.isAccessibilitySize else { return starters[...] }
        return starters.prefix(min(room(height), fewest ?? .max))
    }

    private func room(_ height: CGFloat) -> Int { max(Int((height - Self.low - 36) / (max(row, 50) + 10)), 0) }

    /// The window over the keyboard. On a small iPhone it has all the room and that's still less than it wants:
    /// its top went under the header, and most animals lost their heads.
    private func low(_ height: CGFloat) -> CGFloat { min(Self.low, max(height - 12, 96)) }

    /// The fewest there has been room for since the keyboard came up. They come back once it's gone: one by
    /// one as a finger pulled it down, each one threw the window up the screen.
    @State private var fewest: Int?

    var body: some View {
        GeometryReader { geometry in
            let prompts = showsStarters ? fitting(geometry.size.height) : []
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: compact ? (prompts.isEmpty ? 4 : 8) : 16)
                    // The person's animal at home (AnimalHome.swift), with no words on purpose, big and calm.
                    // At the largest text sizes the starters fill the screen and the window sat
                    // scrolled away under the header as a dark strip, so it steps aside for them.
                    if !(showsStarters && dynamicTypeSize.isAccessibilitySize) {
                        HomeWindow(height: compact ? low(geometry.size.height) : max(220, min(geometry.size.height * 0.5, 390)))
                            // The keyboard takes its room a moment after `compact`, and the window goes in the
                            // keyboard's own time, with Reduce Motion too: otherwise it jumped to its new height,
                            // its foot cut off square until the rest caught up.
                            .animation(Theme.keyboard, value: low(geometry.size.height))
                            .padding(.horizontal, -7)
                        Spacer(minLength: compact ? (prompts.isEmpty ? 8 : 16) : 24)
                    }
                    if !prompts.isEmpty {
                        GlassEffectContainer(spacing: 6) {
                            VStack(spacing: 10) {
                                ForEach(prompts, id: \.self) { prompt in
                                    Button { onSelect(prompt) } label: {
                                        HStack(spacing: 12) {
                                            Text(prompt)
                                                .font(.subheadline)
                                                .multilineTextAlignment(.leading)
                                            Spacer(minLength: 0)
                                            Image(systemName: "arrow.up.left")
                                                .font(.system(size: 12))
                                                .foregroundStyle(Theme.quiet)
                                                .accessibilityHidden(true)
                                        }
                                        .padding(.horizontal, 18)
                                        .padding(.vertical, 15)
                                        .frame(maxWidth: .infinity, minHeight: 50)
                                        .contentShape(Rectangle())
                                        .glassEffect(.regular.tint(Theme.Composer.fieldTint).interactive(), in: .rect(cornerRadius: Theme.Radius.row))
                                    }
                                    .buttonStyle(PressStyle())
                                }
                            }
                        }
                        .padding(.bottom, 22)
                    }
                }
                .multilineTextAlignment(.center)
                // The composer's margin and width, so the starter glass stacks flush on it.
                .padding(.horizontal, Theme.glassInset)
                .frame(maxWidth: Theme.Message.maxWidth)
                .frame(minHeight: geometry.size.height)
                .frame(maxWidth: .infinity)
            }
            // Starters sit just above the composer; glass never stacks on glass.
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(compact ? nil : .bottom, for: .sizeChanges)
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .animation(reduceMotion ? nil : Theme.spring, value: compact)
            .onChange(of: room(geometry.size.height)) { _, now in if compact { fewest = min(now, fewest ?? now) } }
            .onChange(of: compact) { _, up in if !up { fewest = nil } }
        }
    }
}

/// The animal's window at each height on its way to a new one. The picture is drawn to fit, and drawn only
/// for the last height, it left the rest of the window black until the window got there.
@Animatable
private struct HomeWindow: View {
    var height: CGFloat

    var body: some View { AnimalHome().frame(height: max(height, 1)) }
}

// MARK: Composer

/// A + that grows into the attach menu, a glass field (which holds any photos
/// waiting to go), and a round send button.
struct Composer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    @Binding var attachments: [PendingAttachment]
    @Binding var attachMode: AttachMode
    @Binding var restingHeight: CGFloat
    /// From the header to the keyboard: the most the bar can be.
    var room: CGFloat = 700
    let isResponding: Bool
    var placeholder = "Message \(Brand.name)"
    /// The message you're replying to, over the field until you send or let it go.
    var quote: MessageQuote?
    /// The quoted message's words, as its inset will show them.
    var quoteWords: String?
    var cancelQuote: () -> Void = {}
    let onSend: () -> Void
    /// A hold-to-talk send, whose reply is spoken back.
    var onSpokenSend: () -> Void = {}
    let onStop: () -> Void
    /// A voice memo finished on its card.
    var onMemo: (MemoRecording) -> Void = { _ in }
    /// Upcoming and Activity: the bar's glass pours into this card on a swipe up and back on a
    /// swipe down. The screen owns the gate; with no card the bar is a plain bar.
    var upcoming: UpcomingCardContent?
    var upcomingOpen = false
    /// The card's list rests at its top: only then does a swipe down run the card back.
    var upcomingAtTop = true
    var raiseUpcoming: () -> Void = {}
    var lowerUpcoming: () -> Void = {}
    /// The card grown into the To-dos page: a third face of the same glass.
    var todosFull = false
    var closeTodosFull: () -> Void = {}
    /// While the thread selects messages to move: this bar in the field's place, in
    /// the field's own glass.
    var selection: SelectionBar?

    @Namespace private var glass
    @State private var photoSelection: [PhotosPickerItem] = []
    /// Photos taken or pasted, and what was chosen in Files, still being read.
    @State private var arriving = 0
    @State private var width: CGFloat = 360
    @State private var showsCamera = false
    @State private var showsFiles = false
    @State private var listener = Listener()
    @State private var cancelArmed = false
    /// A tap-to-dictate take is running; send ends it and sends in one tap.
    @State private var dictating = false
    @State private var finishAndSend = 0
    /// The talk scene, for the words and the buttons that are on it (TalkBar).
    @State private var night = TalkBar.Night()
    @AppStorage(IslandAnimal.key) private var picked = IslandAnimal.own.id
    @Environment(\.colorScheme) private var scheme
    /// The bar's shape when a take started, held until it ends: the mic moves
    /// between rows as the bar grows, and a moving mic would drop the finger.
    @State private var heldExpanded: Bool?
    /// The text field's frame, global: with words in it, a drag that starts on them scrolls
    /// or selects them and never raises the card.
    @State private var fieldFrame: CGRect = .zero
    /// The quote's height over the words, and the photos'.
    @State private var quoteHeight: CGFloat = 0
    @State private var trayHeight: CGFloat = 0

    /// One line of body text at your text size, for the listening window's height. Read
    /// each time: a static read once kept the size the app launched with.
    private var bodyLineHeight: CGFloat { Self.bodyLineHeight(at: dynamicTypeSize) }

    private static func bodyLineHeight(at size: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        return UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).lineHeight
    }

    /// The most lines the field shows before it scrolls: five, or as many as the room over the keyboard
    /// holds with the buttons and what's over the words. On a small iPhone the fifth, with a photo or at
    /// large text, pushed Send down behind the keyboard.
    private var mostLines: Int {
        // The words' padding, the buttons and the space under them, then the composer's own.
        let around: CGFloat = 16 + 16 + 44 + 10 + 12 + 9
        let over = (quote == nil ? 0 : quoteHeight) + (attachments.isEmpty ? 0 : trayHeight)
        return min(5, max(1, Int((room - around - over) / bodyLineHeight)))
    }

    /// What `restingHeight` measures with one empty line in the field and nothing else: the words'
    /// padding, then the composer's own.
    static func restingHeight(at size: DynamicTypeSize) -> CGFloat {
        max(Theme.Composer.height, bodyLineHeight(at: size) + 16 + 16) + 12 + 9
    }

    private var canSend: Bool {
        (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty) && !photosLoading
    }

    /// Photos or files on this server: the + is there only then.
    private var canAttach: Bool { model.has(.images) || model.has(.files) }

    /// A photo checked in the grid that hasn't landed in the tray yet, or one taken, pasted or
    /// chosen in Files on its way there.
    private var photosLoading: Bool {
        arriving > 0 || photoSelection.contains { item in
            guard let id = item.itemIdentifier else { return false }
            return !attachments.contains { $0.pickerID == id }
        }
    }

    /// Stop only with nothing to send and nothing on its way: words or a photo in the field while the agent
    /// answers go to the queue (Return makes a new line, so this button is the only way to queue). A photo
    /// still loading counts, and `submit` says so: a tap to queue it stopped the answer instead.
    static func stops(isResponding: Bool, canSend: Bool, loading: Bool) -> Bool {
        isResponding && !canSend && !loading
    }

    /// Every way of sending comes through here. A photo still loading was left out
    /// of the message and turned up in the next one, so wait for it.
    private func submit() {
        guard !photosLoading else {
            model.say("One moment, a photo is still loading")
            return
        }
        onSend()
    }

    private func spokenSubmit() {
        guard !photosLoading else {
            model.say("One moment, a photo is still loading")
            return
        }
        onSpokenSend()
    }

    /// The field's placeholder, which also says what talking is doing.
    private var prompt: String {
        if cancelArmed { return "Let go to cancel" }
        return listener.status ?? model.notice ?? (Self.fits(placeholder, in: width, at: dynamicTypeSize) ? placeholder : "Message")
    }

    /// Whether the words fit on the resting bar's one line, `bar` wide. At the largest text "Message this
    /// thread" was cut to "Message th...", and so was an agent's long name.
    static func fits(_ words: String, in bar: CGFloat, at size: DynamicTypeSize) -> Bool {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
        // The bar's margins, the mic and the space before it.
        return (words as NSString).size(withAttributes: [.font: font]).width <= bar - 20 - 4 - 44 - 6
    }

    /// Something just said, like a file too big to send, while there are words in the field: its
    /// placeholder doesn't show then, and nothing said why the file wasn't there.
    private var said: String? { text.isEmpty || listener.isActive ? nil : model.passing }

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                if attachMode != .closed {
                    AttachSurface(mode: $attachMode, attachments: $attachments, selection: $photoSelection,
                                  glass: glass, fullWidth: width, room: room - restingHeight - 10,
                                  openCamera: { showsCamera = true }, openFiles: { showsFiles = true },
                                  paste: { arrive($0.map { photo in { await PendingAttachment.photo(from: photo.data, pickerID: nil) } }) },
                                  landed: { [threadID = model.currentThreadID] in readWords(on: $0, in: threadID) })
                }
                // The morph: the system's own Liquid Glass morph, per Apple's "Applying Liquid Glass to
                // custom views". The bar and the Upcoming card are two glass shapes sharing one glassEffectID
                // inside this one container; swapping them inside withAnimation makes the compositor
                // itself pour the bar into the card and back (matchedGeometry, since the
                // shapes sit within the container's spacing; materialize under Reduce
                // Motion). No hand-rolled geometry, no display link. The swipe up commits
                // it; a swipe down on the card or the scrim tap runs it back.
                if upcoming != nil, upcomingOpen, todosFull {
                    todosPage
                } else if let upcoming, upcomingOpen {
                    upcomingCard(upcoming)
                } else if let upcoming {
                    morphRow
                        // The card laid out unseen behind the closed bar, so its lists are
                        // measured before it opens and the glass pours straight to its real
                        // shape. Behind the bar's glass, never over it.
                        .background(alignment: .bottom) {
                            upcoming.measuringOnly()
                        }
                } else {
                    row
                }
            }
        }
        .padding(.horizontal, Theme.glassInset)
        .padding(.top, 12)
        .padding(.bottom, 9)
        .frame(maxWidth: Theme.Message.maxWidth)
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : Theme.spring, value: attachments)
        .task { await Listener.installModel() }
        // A spoken reply holds while you talk, and plays once the take ends.
        .onChange(of: listener.isActive, initial: true) { _, active in AudioPlayback.shared.listening = active }
        // A hold begun on the mic as the swipe raised Upcoming starts after the mic has gone
        // with the bar, and nothing is left to end it, so it ends here.
        .onChange(of: listener.isActive) { _, active in
            // A memo thrown away is over a moment before its mic is: let go of here then, not below.
            if !active, !MemoRecorder.shared.isOn { heldExpanded = nil }
            guard active, upcomingOpen else { return }
            heldExpanded = nil
            Task { await listener.cancel() }
        }
        // A memo locked from the open bar took the row's mic with it, and the end of the take that
        // lets go of the bar's shape with it: the shape is let go when the memo ends.
        .onChange(of: MemoRecorder.shared.isOn) { _, on in
            if !on, !listener.isActive { heldExpanded = nil }
        }
        // The memo lock over the bar, outside its glass.
        .overlay(alignment: .topLeading) { MemoLockOverlay() }
        // Into the field to type: a talk conversation ends, so its next take can't write
        // over what you type.
        .onChange(of: focused.wrappedValue) { _, typing in
            guard typing else { return }
            TalkLoop.shared.stop()
            // The keyboard takes the menu's room and the photos': left open, they went up over the thread's name.
            if attachMode != .closed {
                withAnimation(reduceMotion ? nil : Theme.panelCollapse) { attachMode = .closed }
            }
        }
        // Selecting several: the keyboard goes with the field.
        .onChange(of: selection != nil) { _, on in if on { focused.wrappedValue = false } }
        .onDisappear { AudioPlayback.shared.listening = false }
        // A memo's card keeps saying why it's paused. Read from when the memo ends: one longer than the wait
        // left the words over the field until the next take.
        .task(id: MemoRecorder.shared.isOn ? nil : listener.problem) {
            guard !MemoRecorder.shared.isOn, listener.problem != nil else { return }
            // Long enough to read a whole line.
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            listener.clearProblem()
        }
        .onChange(of: attachments.map(\.pickerID)) { old, new in
            // A photo removed from the tray (or sent) is unchecked in the grid too. Only
            // photos that LEFT are unchecked; one still loading must keep its checkmark.
            let left = Set(old.compactMap { $0 }).subtracting(new.compactMap { $0 })
            guard !left.isEmpty else { return }
            photoSelection.removeAll { item in item.itemIdentifier.map(left.contains) ?? false }
        }
        // The grid's checkmarks are the thread's you left. Its photos wait there, and are only let go
        // of from the tray now.
        .onChange(of: model.currentThreadID) {
            photoSelection = []
            for index in attachments.indices { attachments[index].pickerID = nil }
        }
        .putAwayFromOutside {
            showsCamera = false
            showsFiles = false
        }
        .fullScreenCover(isPresented: $showsCamera) {
            CameraPicker { image in
                arrive([{ await PendingAttachment.photo(taken: image) }])
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showsFiles, allowedContentTypes: [.image, .pdf, .plainText, .commaSeparatedText, .data],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { bring(urls) }
        }
    }

    /// Photos taken or pasted, into the tray of the thread they were meant for, in order, as each is
    /// drawn down. Counted until then, so Send waits: one sent with the photo still on its way went
    /// without it, and the photo turned up alone in the next message. One left out is said, as the
    /// grid says it.
    private func arrive(_ photos: [@Sendable () async -> PendingAttachment?]) {
        let threadID = model.currentThreadID
        arriving += 1
        Task {
            defer { arriving -= 1 }
            var refused: String?
            for photo in photos {
                guard hasRoomForPhoto(in: threadID) else {
                    refused = Self.tooManyPhotos
                    break
                }
                guard let photo = await photo() else {
                    refused = Self.unreadPhoto
                    continue
                }
                if !land(photo, in: threadID) { refused = Self.tooManyPhotos }
            }
            if let refused { model.say(refused) }
        }
    }

    private func hasRoomForPhoto(in threadID: String) -> Bool {
        model.drafts.attachments[threadID, default: []].filter(\.isPhoto).count < PendingAttachment.maxPhotos
    }

    /// Into the tray, unless others filled it meanwhile. False when it's full.
    @discardableResult
    private func land(_ photo: PendingAttachment, in threadID: String) -> Bool {
        guard hasRoomForPhoto(in: threadID) else { return false }
        withAnimation(reduceMotion ? nil : Theme.spring) { model.drafts.attachments[threadID, default: []].append(photo) }
        readWords(on: photo, in: threadID)
        return true
    }

    /// The words printed on a photo (PhotoWords), read once it's in the tray. One sent before they
    /// are goes without them.
    private func readWords(on photo: PendingAttachment, in threadID: String) {
        guard let preview = photo.preview else { return }
        Task {
            guard let words = await PhotoWords.read(preview),
                  let index = model.drafts.attachments[threadID]?.firstIndex(where: { $0.id == photo.id }) else { return }
            model.drafts.attachments[threadID]?[index].readText = words
        }
    }

    /// What was chosen in Files, into the tray. Held to what the server takes (its 413 otherwise),
    /// and said when something is left out instead of dropping it without a word.
    private func bring(_ urls: [URL]) {
        let threadID = model.currentThreadID
        let takesPhotos = model.has(.images)
        arriving += 1
        Task {
            defer { arriving -= 1 }
            var refused: String?
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                // A photo goes down to 1600 px on the way, so only the count matters.
                // On a server without photos, a picture from Files goes as a file.
                let isPhoto = takesPhotos && UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
                guard isPhoto || !PendingAttachment.isTooBig(url) else {
                    refused = Self.tooBig
                    continue
                }
                guard let data = await PendingAttachment.read(url) else {
                    refused = isPhoto ? Self.unreadPhoto : "Couldn't load that file"
                    continue
                }
                if isPhoto, let photo = await PendingAttachment.photo(from: data, pickerID: nil) {
                    if !land(photo, in: threadID) { refused = Self.tooManyPhotos }
                    continue
                }
                let files = model.drafts.attachments[threadID, default: []].filter { !$0.isPhoto }
                if data.count > PendingAttachment.maxFileBytes {
                    refused = Self.tooBig
                } else if files.count >= PendingAttachment.maxFiles {
                    refused = "Only \(PendingAttachment.maxFiles) files at a time"
                } else if files.reduce(0, { $0 + $1.bytes }) + data.count > PendingAttachment.maxTotalFileBytes {
                    refused = "Too much to send at once, 7 MB max"
                } else {
                    model.drafts.attachments[threadID, default: []]
                        .append(PendingAttachment(kind: .file(name: url.lastPathComponent, data: data), preview: nil))
                }
            }
            if let refused { model.say(refused) }
        }
    }

    private static let tooBig = "Too big to send, 6 MB max"
    private static let tooManyPhotos = "Only \(PendingAttachment.maxPhotos) photos at a time"
    private static let unreadPhoto = "Couldn't load that photo"

    /// The composer: one glass bar. At rest it is the field and a small mic;
    /// focused (or holding words, photos, or a reply in flight) it grows a row
    /// with the +, the mic beside it, and the send arrow. While you talk the bar
    /// keeps the shape it had when you started.
    private var expanded: Bool {
        // The selection bar sits in the resting field's shape.
        if selection != nil { return false }
        if let heldExpanded { return heldExpanded }
        return focused.wrappedValue || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !attachments.isEmpty || attachMode != .closed || isResponding
    }

    /// Tap to dictate, hold to talk (TalkButton), in the bar's quiet style.
    private var mic: some View {
        TalkButton(listener: listener, text: $text, threadID: model.currentThreadID, cancelArmed: $cancelArmed,
                   isResponding: false, canSend: false,
                   willTalk: {
                       // The agent's voice stops when you start talking.
                       AudioPlayback.shared.stop()
                       heldExpanded = expanded
                       focused.wrappedValue = false
                       if attachMode != .closed {
                           withAnimation(reduceMotion ? nil : Theme.panelCollapse) { attachMode = .closed }
                       }
                   },
                   onSend: submit, onSpokenSend: spokenSubmit, onStop: onStop, compact: true,
                   onActiveChange: { active in if !active { heldExpanded = nil } },
                   talkRequested: model.talkRequested,
                   consumeTalkRequest: { model.talkRequested = false },
                   finishAndSend: finishAndSend,
                   onDictating: { dictating = $0 },
                   memos: model.has(.memos))
    }

    /// You're talking: a take, or a memo until it's been handed over. A memo's mic stops well before
    /// that, and the bar closed around its card and opened again. One thrown away is over at once.
    private var talking: Bool {
        MemoRecorder.shared.isOn || listener.isActive && !listener.isThrownAway
    }

    /// The bar turns into a scene, with an edge for things to come and go at.
    private var hasEdge: Bool { !reduceMotion && IslandAnimal.named(picked).talks }

    /// How what's on the bar only while you talk leaves, `inset` from the bar's left.
    private func goes(inset: CGFloat = 0, comes: AnyTransition = .opacity) -> AnyTransition {
        talking && hasEdge ? .goesWithNight(bar: width, inset: inset, comes: comes) : comes
    }

    /// How what the bar has after a take arrives. The rest of the time it fades in.
    private func arrives(inset: CGFloat = 0) -> AnyTransition {
        night.up && !talking && hasEdge ? .comesWithDay(bar: width, inset: inset) : .opacity
    }

    /// The colors of what's on the scene, and kept by what leaves with it.
    private var onNight: ColorScheme { night.dark ? .dark : scheme }

    private var row: some View {
            TalkRows(talking: talking) {
                if let quote {
                    QuoteStrip(quote: quote, words: quoteWords, cancel: cancelQuote)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { quoteHeight = $0 }
                        .transition(.opacity)
                }
                if !attachments.isEmpty {
                    AttachmentTray(attachments: $attachments)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { trayHeight = $0 }
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                // Why talking didn't start, whole: in the placeholder it was cut off.
                if let problem = listener.problem, !listener.isActive {
                    Text(problem)
                        .font(.footnote)
                        .foregroundStyle(Theme.failure)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 20)
                        .padding(.top, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.opacity)
                }
                // What the placeholder would say, when words in the field hide it.
                if let said {
                    Text(said)
                        .font(.footnote)
                        .foregroundStyle(Theme.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 20)
                        .padding(.top, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.opacity)
                }
                // The memo card lies over the row rather than replacing it: the mic under it
                // keeps its touch, which the slide up that made the memo is still using.
                ZStack {
                HStack(alignment: .center, spacing: 4) {
                    // Return is a new line, so multi-line notes are possible; the send button sends.
                    Group {
                        if listener.isActive && !text.isEmpty {
                            // While the mic listens the words never truncate: they ride up and the
                            // oldest lines blur away at the top.
                            BlurScroll(lines: 5, lineHeight: bodyLineHeight) {
                                Text(text).font(.body).foregroundStyle(Theme.ink)
                            }
                            .accessibilityLabel(text)
                            .clearOfTheFoot()
                            .environment(\.colorScheme, onNight)
                            .transition(goes(inset: 20))
                        } else {
                            // The prompt carries the notices too, so it's in the quiet ink: the system's
                            // placeholder grey was too pale to read on the glass.
                            TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(Theme.quiet), axis: .vertical)
                                .font(.body)
                                .lineLimit(expanded || listener.isActive ? 1...mostLines : 1...1)
                                .focused(focused)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { fieldFrame = $0 }
                                .accessibilityLabel(placeholder)
                                .environment(\.colorScheme, talking || !hasEdge || text.isEmpty ? onNight : scheme)
                                .transition(arrives(inset: 20))
                        }
                    }
                    // Under a quote, the words sit close to it.
                    .padding(.top, quote == nil ? 16 : 8)
                    .padding(.bottom, 16)
                    if !expanded {
                        // Dictating in the small bar: send sits beside the mic, so one tap
                        // ends the take and sends it.
                        if dictating && canSend {
                            Button { finishAndSend += 1 } label: {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Theme.ink)
                                    .frame(width: 40, height: 40)
                                    .fingerTap(width: 40, height: 40)
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.tint(Theme.accent.opacity(0.6)).interactive(), in: .circle)
                            .accessibilityLabel("Send")
                            .environment(\.colorScheme, onNight)
                            .transition(goes(inset: width - 6 - 44 - 4 - 40, comes: .scale.combined(with: .opacity)))
                        }
                        mic
                            .environment(\.colorScheme, onNight)
                            .animation(reduceMotion ? nil : Theme.content.speed(2).delay(TalkBar.toTheRight), value: night.dark)
                            .transition(goes(inset: width - 6 - 44))
                    }
                }
                .padding(.leading, 20)
                // The mic's own frame is the margin while it sits here; once it moves to
                // the row below, the words keep the same 20 as the left (the top right
                // corner ran tight).
                .padding(.trailing, expanded ? 20 : 6)
                .frame(minHeight: Theme.Composer.height)
                .modifier(UnderTheMemo(isOn: MemoRecorder.shared.isOn, bar: width, hasEdge: hasEdge))
                .accessibilityHidden(MemoRecorder.shared.isOn)
                if MemoRecorder.shared.isOn {
                    // The recorder's own listener: a memo from the Action Button has none of the composer's.
                    MemoCard(listener: MemoRecorder.shared.listener ?? listener, onSend: onMemo)
                        // It's only ever on the scene.
                        .environment(\.colorScheme, hasEdge ? .dark : onNight)
                        .transition(goes(comes: hasEdge ? .comesWithNight(bar: width) : .opacity))
                }
                }
                // While you talk, the bar grows room under the words and turns into the animal's scene.
                // A memo from the Action Button has a listener of its own.
                TalkBar(talking: talking, bands: (MemoRecorder.shared.listener ?? listener).bands, night: $night)
                    // Behind the words and the buttons.
                    .zIndex(-1)
                if expanded && !MemoRecorder.shared.isOn {
                    HStack(spacing: 12) {
                        if canAttach {
                            Button {
                                focused.wrappedValue = false
                                withAnimation(reduceMotion ? nil : attachMode == .closed ? Theme.panelExpand : Theme.panelCollapse) {
                                    attachMode = attachMode == .closed ? .menu : .closed
                                }
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 20, weight: .regular))
                                    .foregroundStyle(attachments.isEmpty ? Theme.quiet : Theme.accent)
                                    .rotationEffect(.degrees(attachMode == .closed ? 0 : 45))
                                    .frame(width: 44, height: 44)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(attachMode == .closed ? "Attach" : "Close")
                        }
                        mic
                            // It animates its own symbol. Its place is the row's.
                            .geometryGroup()
                        Spacer(minLength: 0)
                        let stops = Self.stops(isResponding: isResponding, canSend: canSend, loading: photosLoading)
                        Button(action: dictating ? { finishAndSend += 1 } : stops ? onStop : submit) {
                            Image(systemName: stops ? "stop.fill" : "arrow.up")
                                .font(.system(size: stops ? 14 : 18, weight: .semibold))
                                .contentTransition(.symbolEffect(.replace))
                                .foregroundStyle(Theme.ink.opacity(isResponding || canSend ? 1 : 0.35))
                                // On only to say a photo is loading, it looks as it does off: the system
                                // draws that at half.
                                .opacity(photosLoading && !isResponding ? 0.5 : 1)
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.tint(Theme.accent.opacity(isResponding || canSend ? 0.6 : 0.18)).answering, in: .circle)
                        // Mid-dictation send ends the take first (never leaves the mic
                        // running); a held take sends on release instead.
                        .disabled((!isResponding && !canSend && !photosLoading) || (listener.isActive && !dictating))
                        .accessibilityLabel(stops ? "Stop" : "Send")
                        .environment(\.colorScheme, onNight)
                        .animation(reduceMotion ? nil : Theme.content.speed(2).delay(TalkBar.toTheRight), value: night.dark)
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                    // The rows put these on the bar's foot on every frame as a take starts and ends.
                    // Moving there by themselves as well, they hung under the bar.
                    .transaction(value: talking) { $0.animation = nil }
                    .transition(arrives())
                }
            }
            // The scene is a dark wood day and night, so what's on it is in the night's colors.
            .environment(\.colorScheme, onNight)
            .animation(reduceMotion ? nil : Theme.content.speed(2), value: night.dark)
            .animation(reduceMotion ? nil : Theme.spring, value: talking)
            .animation(reduceMotion ? nil : Theme.spring, value: listener.isActive)
            .animation(reduceMotion ? nil : Theme.spring, value: listener.problem)
            .animation(reduceMotion ? nil : Theme.spring, value: said)
            .animation(reduceMotion ? nil : Theme.spring, value: MemoRecorder.shared.isOn)
            .animation(reduceMotion ? nil : Theme.spring, value: dictating && canSend)
            .animation(reduceMotion ? nil : Theme.spring, value: expanded)
            // Under Reduce Motion the quote's coming and going is a plain crossfade.
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : Theme.spring, value: quote)
            // While the thread selects: the selection bar in the field's own glass, the field's words
            // and the bar's crossfading in the app's content fade, the glass still.
            .opacity(selection == nil ? 1 : 0)
            .allowsHitTesting(selection == nil)
            .accessibilityHidden(selection != nil)
            .overlay {
                if let selection {
                    selection.transition(.opacity)
                }
            }
            .animation(Theme.content, value: selection != nil)
            // Measured where the glass is, which takes its new size at once while what's in it moves.
            .coordinateSpace(TalkBar.bar)
            .glassEffect(.regular.tint(Theme.Composer.fieldTint).answering(typing: focused.wrappedValue), in: .rect(cornerRadius: Theme.Radius.field))
            .glassEffectID("field", in: glass)
            // The bar always wears the morph's identity, so the system pours it into the
            // Upcoming card when that swaps in. Inert until it does.
            .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                width = size.width
                // Resting height: the row plus the composer's own padding.
                restingHeight = size.height + 12 + 9
            }
    }

    // MARK: Upcoming

    /// Talk and dictation keep the bar: while a conversation or a take runs, the swipe
    /// does nothing.
    private var canRaise: Bool {
        selection == nil && !upcomingOpen && !listener.isActive && !TalkLoop.shared.isOn
            && !MemoRecorder.shared.micTouched && !MemoRecorder.shared.isOn
    }

    /// The swipe up from the bar, the card's only door. Crossing a clear upward threshold
    /// commits the morph mid-gesture, the way system surfaces answer a swipe: the card is
    /// already pouring out of the bar while the finger is still moving. Vertical dominance
    /// keeps a sloppy horizontal drag from firing; raiseUpcoming's guard makes the repeat
    /// calls from onChanged free.
    private var openSwipe: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { value in
                // A drag that starts on the mic is a hold or a memo, never the card.
                guard canRaise, !MemoRecorder.shared.micFrame.insetBy(dx: -10, dy: -10).contains(value.startLocation) else { return }
                // With words in the field, a drag on them is yours: long text scrolls.
                // The bar's margins still raise the card.
                guard text.isEmpty || !fieldFrame.contains(value.startLocation) else { return }
                let up = -value.translation.height
                guard up > 24, up > abs(value.translation.width) else { return }
                raiseUpcoming()
            }
    }

    /// The mirror on the risen card: a clear downward drag runs the morph back.
    /// Simultaneous, so the rows' taps still land; only from the list's top, so a long
    /// list still scrolls back up.
    private var closeSwipe: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard upcomingOpen, upcomingAtTop else { return }
                let down = value.translation.height
                // Sooner than the swipe up's 24: going back should answer the thumb at once.
                guard down > 14, down > abs(value.translation.width) else { return }
                lowerUpcoming()
            }
    }

    /// The bar as the card's closed face: the same glass, carrying the swipe up that
    /// commits the morph. Simultaneous, so the field, the mic, and the buttons all still
    /// take their touches. The whole bar takes the swipe, its margins too: a thumb lands
    /// anywhere on it, so a swipe up anywhere from the input works.
    private var morphRow: some View {
        row
            .contentShape(.rect(cornerRadius: Theme.Radius.field))
            .simultaneousGesture(openSwipe)
            .accessibilityAction(named: "Show To-dos") { if canRaise { raiseUpcoming() } }
    }

    /// The card, the morph's open face: the same shared ID on its own glass, so the bar
    /// and the card are one shape to the compositor. The hairline border rides an overlay
    /// after the glass (nothing before a glassEffect), and the swipe down runs the morph
    /// back.
    private func upcomingCard(_ content: UpcomingCardContent) -> some View {
        content
            // Clear glass with a light paper tint: full Liquid Glass, tinted, not a deep color;
            // a near-opaque tint suits only a dark app.
            // The glass is a background in its own container, sized to the card, so the card's
            // words are never inside what the glass samples.
            .background {
                GlassEffectContainer(spacing: 0) {
                    Color.clear
                        .glassEffect(
                            .regular.tint(Theme.paper.opacity(0.35)).interactive(),
                            in: .rect(cornerRadius: Theme.Radius.panel, style: .continuous)
                        )
                        .glassEffectID("field", in: glass)
                        .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                    .strokeBorder(Theme.panelLine, lineWidth: 1)
            )
            .simultaneousGesture(closeSwipe)
            .accessibilityLabel("To-dos")
            .accessibilityAction(named: "Back to the message field", lowerUpcoming)
            .accessibilityAction(.escape, lowerUpcoming)
    }

    /// The page, the morph's third face: the card's glass, the same identity in the same
    /// container, grown to just under the status bar, so the compositor pours the card into it
    /// and back. Its words come in and go in the app's content fade.
    private var todosPage: some View {
        TodosFullPage(close: closeTodosFull)
            // All the room there is, laid out and not measured: a measured height came late to the keyboard,
            // and the page dropped down the screen in one frame before it rose.
            .frame(minHeight: 320, maxHeight: .infinity)
            .clipShape(.rect(cornerRadius: Theme.Radius.panel, style: .continuous))
            .background {
                GlassEffectContainer(spacing: 0) {
                    Color.clear
                        .glassEffect(
                            .regular.tint(Theme.paper.opacity(0.35)).interactive(),
                            in: .rect(cornerRadius: Theme.Radius.panel, style: .continuous)
                        )
                        .glassEffectID("field", in: glass)
                        .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                    .strokeBorder(Theme.panelLine, lineWidth: 1)
            )
            // Just under the status bar.
            .padding(.top, 8)
            .accessibilityAction(named: "Back to the card", closeTodosFull)
            .accessibilityAction(.escape, closeTodosFull)
    }
}

/// The field under a memo's card: wiped away as the night comes over it, and there again as it goes.
/// A memo that ends while the night is still coming has both edges on the bar at once.
private struct UnderTheMemo: ViewModifier {
    let isOn: Bool
    let bar: CGFloat
    /// The card is on a scene with an edge.
    let hasEdge: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .mask {
                // Each edge moves by itself: ahead of the one that comes, and behind the one that goes.
                Color.clear
                    .animation(isOn ? TalkCrossing.comes : .linear(duration: 0.01).delay(TalkCrossing.gone)) {
                        $0.overlay { NightEdge(side: .night, bar: bar, gone: isOn && hasEdge ? 1 : 0) }
                    }
                    .animation(isOn ? nil : TalkCrossing.leaves) {
                        $0.overlay { NightEdge(side: .day, bar: bar, gone: isOn && hasEdge ? 0 : 1) }
                    }
            }
            .animation(reduceMotion ? nil : Theme.spring) { $0.opacity(isOn && !hasEdge ? 0 : 1) }
    }
}

/// The composer while a voice memo records: the time, the last line heard (only the last
/// line: the whole transcript would be far too long), and what you can do with it. The voice
/// bands run in the strip under it, and it keeps going with the screen off.
struct MemoCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let listener: Listener
    let onSend: (MemoRecording) -> Void
    /// The trash's first tap arms Discard in its place for a few seconds; a second throws the
    /// memo away (the system's popover asked instead, and didn't belong here).
    @State private var discardArmed = false
    @State private var disarm: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    private var memo: MemoRecorder { .shared }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: tapTrash) {
                if discardArmed {
                    Text("Discard")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.paper)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background(Capsule().fill(Theme.ink))
                        .fingerTap(height: 34)
                        .transition(.scale(scale: 0.6, anchor: .leading).combined(with: .opacity))
                } else {
                    Image(systemName: "trash")
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.quiet)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .transition(.opacity)
                }
            }
            .buttonStyle(.plain)
            .disabled(memo.sending)
            .animation(reduceMotion ? nil : Theme.spring, value: discardArmed)
            .sensoryFeedback(.warning, trigger: discardArmed) { _, armed in armed }
            .accessibilityLabel(discardArmed ? "Discard memo, tap again to confirm" : "Discard memo")

            VStack(alignment: .leading, spacing: 2) {
                // Once a second, a quarter second into each of the recording's own seconds, and
                // not at all while paused or away from the app: four a second redrew the card
                // for a clock of whole seconds, in the background too.
                if memo.face.paused || memo.sending || scenePhase != .active {
                    clockRow
                } else {
                    TimelineView(.periodic(from: .now.addingTimeInterval(0.25 - memo.seconds.truncatingRemainder(dividingBy: 1)),
                                           by: 1)) { _ in
                        clockRow
                    }
                }
                if let problem = listener.problem {
                    // Why it's paused, whole.
                    Text(problem)
                        .font(.footnote)
                        .foregroundStyle(Theme.failure)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(memo.face.words.isEmpty ? listener.wordless ? "Recording audio only" : " " : memo.face.words)
                        .font(.footnote)
                        .foregroundStyle(Theme.quiet)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .clearOfTheFoot()
                }
            }
            .accessibilityElement(children: .combine)

            Spacer(minLength: 4)

            Button {
                if memo.isPaused { memo.resume() } else { Task { await memo.pause() } }
            } label: {
                Image(systemName: memo.face.paused ? "play.fill" : "pause.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(memo.sending)
            .accessibilityLabel(memo.isPaused ? "Resume" : "Pause")

            Button {
                Task { await memo.send() }
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.tint(Theme.accent.opacity(0.6)).interactive(), in: .circle)
            .disabled(memo.sending)
            .accessibilityLabel("Send memo")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(minHeight: Theme.Composer.height)
        // The island's Send lands in this thread too.
        .onAppear { memo.onSend = onSend }
    }

    private var clockRow: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(Theme.accent)
                .frame(width: 7, height: 7)
                .opacity(memo.face.paused ? 0.3 : 1)
            Text(Self.clock(memo.face.seconds))
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(Theme.ink)
            if memo.face.paused {
                Text("Paused").font(.subheadline).foregroundStyle(Theme.quiet)
            }
        }
    }

    private func tapTrash() {
        disarm?.cancel()
        guard discardArmed else {
            discardArmed = true
            // Hearing what the button says now, or stepping back to it, takes longer than this: the
            // second tap only armed it again, and the memo couldn't be thrown away.
            guard !voiceOver, !switchControl else { return }
            disarm = Task {
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { discardArmed = false }
            }
            return
        }
        discardArmed = false
        Task { await memo.discard() }
    }

    static func clock(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// The memo lock above the mic while a hold is on: it grows out of the mic's own symbol and
/// rises to wait above it, then rises further to meet the finger sliding up, filling as it
/// nears the lock. Drawn over the composer, outside the bar's glass: inside it, the glass
/// clipped it to the bar, so it never showed.
private struct MemoLockOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// From the mic's center up to where the lock waits (its top 50 above the mic's).
    private static let emergeDistance: CGFloat = 50

    var body: some View {
        let recorder = MemoRecorder.shared
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            let mic = recorder.lockAnchor
            let lift = recorder.lockLift ?? recorder.lockLastLift
            let rise = min(lift, TalkButton.lockDistance)
            // A box the lock's own size, placed over the mic: the lock comes and goes inside
            // it, so it grows out of its own middle (placed by .position itself, it filled the
            // whole bar and grew out of the bar's middle, in from the left).
            ZStack {
                if recorder.lockLift != nil {
                    MemoLockHint(progress: min(1, lift / TalkButton.lockDistance))
                        .transition(reduceMotion ? .opacity : Self.emerge)
                }
            }
            .frame(width: 30, height: 44)
            .position(x: mic.midX - origin.x, y: mic.minY - origin.y - 28 - rise * 0.35)
            // Never slides between places: it follows the mic and the finger as they are.
            .animation(nil, value: mic)
        }
        .allowsHitTesting(false)
    }

    /// Out of the mic's symbol: small and clear at its center, up into place on the
    /// app's spring, a beat after the hold starts so the bar has grown; gone quickly on lock.
    private static let emerge: AnyTransition = .asymmetric(
        insertion: .modifier(active: Emerge(progress: 0), identity: Emerge(progress: 1))
            .animation(Theme.spring.delay(0.12)),
        removal: .opacity.combined(with: .scale(scale: 0.8)).animation(.easeOut(duration: 0.15))
    )

    private struct Emerge: ViewModifier {
        let progress: CGFloat
        func body(content: Content) -> some View {
            content
                .scaleEffect(0.35 + 0.65 * progress)
                .offset(y: (1 - progress) * emergeDistance)
                .opacity(Double(progress))
        }
    }
}
