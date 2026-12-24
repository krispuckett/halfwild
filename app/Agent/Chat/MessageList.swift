import SwiftUI
import UIKit

struct MessageList: View {
    /// The thread's room under the header, which the header's fade reaches into.
    nonisolated static let topMargin: CGFloat = 8
    /// The room under the thread's last words when it rests at its end.
    private static let bottomMargin: CGFloat = 16
    private static let endHeight: CGFloat = 4
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let conversation: Conversation
    let isMessages: Bool
    let focused: Bool
    /// Words to send, and the card that sends them, if one does.
    let send: (String, String?) -> Void
    @State private var followsLatest = true
    /// The start of a reply the thread came to rest on, since its card is too tall to be seen whole.
    @State private var restsOn: String?
    @State private var userIsScrolling = false
    /// A message found by search, briefly marked after the jump.
    @State private var highlighted: String?
    /// Only for a reminder deck folding back: the thread moved by an exact distance.
    @State private var scroll = ScrollPosition(idType: String.self)
    /// Where the thread is scrolled, kept outside observation so scrolling never redraws the list.
    @State private var scrolled = Scrolled()

    private final class Scrolled {
        var y: CGFloat = 0
        var nearBottom = true
        /// Whether the thread rests at its very end, and whether the end of the list is drawn there.
        var atEnd = false
        var endDrawn = false
        var drawingEnd: Task<Void, Never>?
        /// The pinch the thread is following, and where it was when that began.
        var pinch: Int?
        var pinchStart: CGFloat = 0
        /// For the question about notifications: where the header ends and the latest message
        /// begins on screen, and how tall the thread was as the question came up.
        var top: CGFloat = 0
        var latest: CGFloat = 0
        var heightBeforeAsk: CGFloat?
        /// The room between the header and the composer, the keyboard away and the bar at its lowest.
        var room: CGFloat = 0
        var barHeight = CGFloat.infinity
        /// The latest reply's cards, and the last reply the thread came to rest on the start of.
        var cards: (reply: String, spots: [CardSpots.Spot])?
        var started: (row: String, message: String)?
        /// Where that start is in the thread.
        var startY = CGFloat.infinity
    }

    private struct ScrollSpot: Equatable {
        let y: CGFloat
        let nearBottom: Bool
        let atEnd: Bool
    }

    private struct ScrollMetrics: Equatable {
        let contentHeight: CGFloat
        let nearBottom: Bool
        /// The composer's height; it grows when photos land in it.
        let bottomInset: CGFloat
        /// The screen under the header, the composer's part of it too.
        let underHeader: CGFloat
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Message.spacing) {
                    if conversation.hasOlder, conversation.olderFailed {
                        // Retried only on a tap: the spinner below reloaded the moment a load failed, forever.
                        FailureRow(message: "Couldn't load earlier messages.", retryable: true) { loadOlder(proxy) }
                            .padding(.top, 8)
                    } else if conversation.hasOlder {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.top, 8)
                            // Re-runs when the first row or loading state changes, so a
                            // spinner still on screen after a load keeps paging.
                            .task(id: "\(conversation.entries.first?.id ?? "")-\(conversation.isLoading)") { loadOlder(proxy) }
                    }
                    if let error = conversation.loadError {
                        LoadErrorRow(message: error) { Task { await conversation.reload() } }
                    }
                    let entries = conversation.entries
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        let previous = index > 0 ? entries[index - 1] : nil
                        VStack(alignment: .leading, spacing: 18) {
                            if let separator = TimeSeparator.label(for: entry.message, after: previous?.message) {
                                Text(separator)
                                    .font(.caption)
                                    .foregroundStyle(Theme.quiet)
                                    .frame(maxWidth: .infinity)
                            }
                            row(entry, index: index, previous: previous, entries: entries)
                                // Selecting several to move at once: a mark on each, a tap picks it.
                                .modifier(SelectableRow(selecting: conversation.selecting,
                                                        selectable: conversation.selecting && conversation.isSelectable(entry),
                                                        selected: conversation.selected.contains(entry.message.id),
                                                        side: entry.message.role == .person ? .person : .agent,
                                                        toggle: { toggleSelected(entry.message.id) }))
                        }
                        // A batch fading before the thread closes over it, or after it makes room.
                        .opacity(conversation.faded.contains(entry.message.id) ? 0 : 1)
                        .padding(highlighted == entry.message.id ? 10 : 0)
                        .background {
                            if highlighted == entry.message.id {
                                RoundedRectangle(cornerRadius: Theme.Radius.card)
                                    .fill(Theme.accent.opacity(0.14))
                                    .transition(.opacity)
                            }
                        }
                        .padding(highlighted == entry.message.id ? -10 : 0)
                        .onGeometryChange(for: CGFloat?.self) { [asking = asksSoon && index == entries.count - 1] in
                            asking ? $0.frame(in: .global).minY : nil
                        } action: { if let y = $0 { scrolled.latest = y } }
                        .modifier(StartMark(id: ReplyStart.words(entry.id)))
                        .onPreferenceChange(CardSpots.self) { [last = index == entries.count - 1, id = entry.id] spots in
                            MainActor.assumeIsolated {
                                guard last, !spots.isEmpty else { return }
                                scrolled.cards = (id, spots)
                                restOnStart(proxy)
                            }
                        }
                        .id(entry.id)
                    }
                    // After the agent's first words, once.
                    if asksNow {
                        NotifyCard().transition(UnfoldingRow(gap: Theme.Message.spacing))
                    }
                    // Sent while the agent was still answering, or while the server was out of reach:
                    // each goes, in order, when it can.
                    ForEach(model.queuedAsks[conversation.threadID] ?? []) { item in
                        QueuedBubble(item: item) {
                            withAnimation(reduceMotion ? nil : Theme.spring) { model.cancelQueued(item.id, in: conversation.threadID) }
                        }
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                    // Why they wait, when it's the Mac.
                    if model.reach == .unreachable || model.reach == .elsewhere, let why = model.reach.reason(command: model.macCommand), model.queuedAsks[conversation.threadID]?.isEmpty == false {
                        Text("\(why) Your message will send when it's back.")
                            .quietLabel()
                            .multilineTextAlignment(.trailing)
                            .padding(.leading, 38)
                            .padding(.trailing, 6)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    Color.clear.frame(height: Self.endHeight).id("bottom")
                        .onAppear { scrolled.endDrawn = true }
                        .onDisappear { scrolled.endDrawn = false }
                }
                .padding(.horizontal, Theme.Message.horizontalPadding)
                .padding(.top, Self.topMargin)
                .padding(.bottom, Self.bottomMargin)
                .frame(maxWidth: Theme.Message.maxWidth)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .scrollPosition($scroll)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { scrolled.top = $0 }
            // Each pick while selecting, felt as the system's selection tick; not the
            // selection clearing as a move lands or you cancel.
            .sensoryFeedback(.selection, trigger: conversation.selected.count) { _, count in count > 0 }
            // When the keyboard rises the thread rises with it, so nothing rests under the composer.
            // While a quote unfolds or folds, what's above it holds still and its bubble's top
            // stays put on screen.
            // Away from the latest, too: a reminder deck fanned open past the bottom left
            // the thread held, and the bottom anchor coming back pulled it down to the end.
            .defaultScrollAnchor(conversation.folding || !followsLatest ? .top : .bottom, for: .sizeChanges)
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await conversation.reload() }
            .onScrollPhaseChange { _, phase in
                userIsScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
                // Yours to scroll from here, or the next thing to change the thread's height brought you
                // back to the reply's start from part way down its card.
                if phase == .interacting { restsOn = nil }
            }
            .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
                ScrollMetrics(contentHeight: geometry.contentSize.height,
                              nearBottom: geometry.visibleRect.maxY >= geometry.contentSize.height - 80,
                              bottomInset: geometry.contentInsets.bottom,
                              underHeader: geometry.containerSize.height + geometry.contentInsets.bottom)
            } action: { old, new in
                // Zero is the screen still being laid out.
                if new.bottomInset > 0 {
                    // The first reply in a new thread lands with the keyboard up since before this list was here.
                    scrolled.barHeight = min(scrolled.barHeight, new.bottomInset, restingBar ?? .infinity)
                }
                scrolled.room = new.underHeader - scrolled.barHeight
                restOnStart(proxy)
                if userIsScrolling || conversation.folding { restsOn = nil }
                // A message that waited for the reply goes by itself: the thread follows it, as it does any send.
                if restsOn != nil, conversation.isResponding, conversation.entries.last?.id != scrolled.started?.row {
                    restsOn = nil
                    followsLatest = true
                }
                if let restsOn, old.contentHeight != new.contentHeight { proxy.scrollTo(restsOn, anchor: .top) }
                // A reply growing is not you choosing to read earlier messages.
                // Or something held still and grew past the bottom.
                if userIsScrolling || conversation.folding { followsLatest = new.nearBottom }
                // A quote unfolding or folding moves its bubble in its own spring; snapping to
                // the bottom under it jolted the thread.
                // The question about notifications coming up stops at the header, so the words it
                // follows stay on screen when there isn't room for both.
                if asksNow, followsLatest, new.contentHeight > old.contentHeight {
                    let before = scrolled.heightBeforeAsk ?? old.contentHeight
                    scrolled.heightBeforeAsk = before
                    // A step early, since the next one is already on its way.
                    let next = new.contentHeight + min(new.contentHeight - old.contentHeight, 20)
                    if next - before > scrolled.latest - scrolled.top { followsLatest = false }
                }
                if followsLatest, !userIsScrolling, !conversation.folding, old.contentHeight != new.contentHeight {
                    proxy.scrollTo("bottom", anchor: .bottom)
                } else if followsLatest, !userIsScrolling, old.bottomInset != new.bottomInset {
                    withAnimation(reduceMotion ? nil : Theme.spring) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            // A thread shorter than the screen rests at its foot. When the screen lays out again (the
            // welcome leaving, the island folding) iOS can count the room above it twice and leave
            // the words below the screen, so anything past the thread's top is put back at once.
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top < -1
            } action: { _, adrift in
                guard adrift, !userIsScrolling else { return }
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onScrollGeometryChange(for: ScrollSpot.self) { geometry in
                // As ScrollPosition counts it: from the content's top, not from under the header.
                ScrollSpot(y: geometry.contentOffset.y + geometry.contentInsets.top,
                           nearBottom: geometry.visibleRect.maxY >= geometry.contentSize.height - 80,
                           atEnd: geometry.visibleRect.maxY >= geometry.contentSize.height - 1)
            } action: { _, spot in
                scrolled.y = spot.y
                if restsOn != nil { scrolled.startY = spot.y }
                scrolled.nearBottom = spot.nearBottom
                scrolled.atEnd = spot.atEnd
                if spot.atEnd, !scrolled.endDrawn { drawEnd(proxy) }
            }
            // A reminder deck folding back mid-thread: the thread goes up by what the deck
            // gives back, on the deck's spring, so what's below it holds still and the deck forms
            // under your finger. At the thread's end, the end coming up already does it.
            .onChange(of: conversation.foldShift) { _, shift in
                guard let shift else { return }
                let target: CGFloat
                if let pinch = shift.pinch {
                    // A pinch folding the deck: each step from where the pinch began, so the
                    // deck gathers under the fingers.
                    if scrolled.pinch != pinch {
                        scrolled.pinch = pinch
                        scrolled.pinchStart = scrolled.y
                    }
                    target = scrolled.pinchStart - shift.by
                } else {
                    guard !scrolled.nearBottom else { return }
                    target = scrolled.y - shift.by
                }
                if shift.animated {
                    withAnimation(reduceMotion ? nil : Theme.panelCollapse) { scroll.scrollTo(y: max(0, target)) }
                } else {
                    var still = Transaction()
                    still.disablesAnimations = true
                    withTransaction(still) { scroll.scrollTo(y: max(0, target)) }
                }
            }
            .task(id: model.messageTarget(in: conversation.threadID)) {
                // Jump to a search result: load back to it, center it, mark it for a moment.
                guard let target = model.messageTarget(in: conversation.threadID) else { return }
                await conversation.loadUntil(messageID: target)
                guard let entry = conversation.entries.first(where: { $0.message.id == target }) else {
                    model.messageTarget = nil
                    return
                }
                followsLatest = false
                restsOn = nil
                try? await Task.sleep(for: .milliseconds(250))
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
                    proxy.scrollTo(entry.id, anchor: .center)
                }
                withAnimation(.easeOut(duration: 0.25)) { highlighted = target }
                try? await Task.sleep(for: .seconds(1.8))
                withAnimation(.easeOut(duration: 0.6)) { highlighted = nil }
                // Cleared last: clearing it earlier restarted this task, and the mark
                // was gone before it showed. A newer jump keeps its target.
                if model.messageTarget == target { model.messageTarget = nil }
            }
            .onChange(of: conversation.sendCount) { _, _ in
                // At once, not animated: an animated scroll aimed at the bottom before the new
                // message and the reply's row landed, and fought the bottom anchor on the way
                // (the thread went up, down, up after a send).
                followsLatest = true
                restsOn = nil
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) {
                    model.setNotifyAskAside()
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            // The question about notifications comes up while nobody types and nothing is on its
            // way: after the agent's first words, or once a reply has landed and the island folded.
            .task(id: canAsk) {
                guard canAsk else { return }
                try? await Task.sleep(for: .seconds(conversation.sendCount == 0 ? 0.3 : ThinkingIsland.hold + 1))
                guard !Task.isCancelled else { return }
                scrolled.heightBeforeAsk = nil
                withAnimation(reduceMotion ? nil : Theme.spring) { model.showNotifyAsk() }
            }
            .onChange(of: focused) { _, value in
                // On a tall card, at its start or part way down, the thread stays: its end isn't what you
                // were reading.
                guard value, restsOn == nil, !readsTallCard else { return }
                followsLatest = true
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    /// A reply whose card can't be seen whole (a recipe) comes to rest on its start, where the thread's
    /// end showed only the card's last lines. Once for each reply, as it lands or as the thread opens
    /// on it, and only while the thread follows the latest; every other reply rests at the end.
    private func restOnStart(_ proxy: ScrollViewProxy) {
        guard let last = conversation.entries.last, last.message.role == .agent else { return }
        // Looked at already. Its row and its message each take the server's id, at different times.
        if let started = scrolled.started, started.row == last.id || started.message == last.message.id {
            scrolled.started = (last.id, last.message.id)
            if started.row != last.id { restsOn = restsOn?.replacingOccurrences(of: started.row, with: last.id) }
            return
        }
        guard let cards = scrolled.cards, cards.reply == last.id, scrolled.room > 0, scrolled.barHeight < .infinity,
              // What's left of the room over the thread's end, where the card would rest.
              let start = ReplyStart.start(of: last.id, cards: cards.spots, room: scrolled.room - Theme.Message.spacing
                                           - Self.endHeight - Self.bottomMargin) else { return }
        scrolled.started = (last.id, last.message.id)
        scrolled.startY = .infinity
        guard followsLatest, !userIsScrolling, !conversation.folding,
              model.messageTarget(in: conversation.threadID) == nil else { return }
        followsLatest = false
        restsOn = start
        proxy.scrollTo(start, anchor: .top)
    }

    /// What the composer takes of the screen at rest, over the home indicator: the keyboard away, and
    /// nothing in the field.
    private var restingBar: CGFloat? {
        let window = UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        return window.map { Composer.restingHeight(at: dynamicTypeSize) + $0.safeAreaInsets.bottom }
    }

    /// Scrolled from the start of the latest reply and still in it: not on to the thread's end, nor back
    /// to what was said before it.
    private var readsTallCard: Bool {
        !followsLatest && scrolled.started?.row == conversation.entries.last?.id && scrolled.y > scrolled.startY - scrolled.room / 2
    }

    /// Long replies at the largest text sizes are guessed so far off their height that the list could
    /// rest at its end with none of its rows drawn: an empty screen until you scrolled. Aimed at the
    /// last message's top, or the thread's, the rows find their height, and the end draws.
    private func drawEnd(_ proxy: ScrollViewProxy) {
        guard scrolled.drawingEnd == nil else { return }
        scrolled.drawingEnd = Task {
            defer { scrolled.drawingEnd = nil }
            for turn in 0..<10 {
                try? await Task.sleep(for: .milliseconds(50))
                guard !scrolled.endDrawn, followsLatest, !userIsScrolling, turn > 0 || scrolled.atEnd,
                      let last = conversation.entries.last?.id else { return }
                switch turn % 4 {
                case 0: proxy.scrollTo(last, anchor: .top)
                case 2: scroll.scrollTo(edge: .top)
                default: proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
        }
    }

    /// The question about notifications waits for its moment here.
    private var asksSoon: Bool { isMessages && model.notifyAsk.isWaiting }
    private var asksNow: Bool { isMessages && model.notifyAsk.isUp }
    private var canAsk: Bool {
        asksSoon && !focused && !conversation.isResponding && model.queuedAsks[conversation.threadID] == nil
    }

    @ViewBuilder
    private func row(_ entry: ChatEntry, index: Int, previous: ChatEntry?, entries: [ChatEntry]) -> some View {
        if let moved = entry.message.moved {
            // Where an exchange was before you moved it: the thread it went to, and Undo.
            // A batch's Undo opens room for it, then fades it in; a single one is as it was.
            let settle = moved.batch == true && !reduceMotion ? Theme.spring : nil
            MovedRow(moved: moved, title: threadName(moved.threadId, fallback: moved.title),
                     open: { model.open(threadID: moved.threadId) },
                     undo: { Task { await model.undoMove(conversation, markerID: entry.message.id, from: moved.threadId,
                                                         animation: settle) } })
        } else if entry.message.role == .person {
            // A message says how it came only when its `via` differs from the run before it.
            let doorChanged = previous?.message.via != entry.message.via || previous?.message.role != .person
            // Where a moved exchange came from, said once, on its first message.
            let movedHere = entry.message.movedFrom != nil && previous?.message.movedFrom != entry.message.movedFrom
            VStack(alignment: .leading, spacing: Theme.Message.spacing) {
                PersonBubble(message: entry.message, rowID: entry.id,
                           via: doorChanged && entry.message.via.isFallback ? entry.message.via : nil,
                           reply: entry.message.isStored ? { conversation.reply(to: entry.message) } : nil,
                           openQuote: { id in model.messageTarget = id },
                           quoteWords: entry.message.quote.map(conversation.quotedWords),
                           quoteOpen: conversation.unfolded.contains(entry.message.id),
                           toggleQuote: {
                               withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : Inset.unfold) {
                                   conversation.toggleQuote(on: entry.message.id)
                               }
                           },
                           actions: entry.message.isStored && !model.features.actions.isEmpty ? actions(for: entry.message) : nil,
                           threadTitle: { branch in threadName(branch.threadId, fallback: branch.title) },
                           openThread: { model.open(threadID: $0) },
                           showsMovedFrom: movedHere,
                           reduceMotion: reduceMotion)
                    // Compared on its data, as a reply is.
                    .equatable()
            }
        } else {
            let next = entries.dropFirst(index + 1).first
            // The agent's smart replies: only under the latest reply, once it's done, and not while
            // you're writing your own.
            let latest = index == entries.count - 1 && entry.turn?.isActive != true && !conversation.isResponding && !focused
            let movedHere = entry.message.movedFrom != nil && previous?.message.movedFrom != entry.message.movedFrom
            ReplyView(entry: entry, isMessages: isMessages,
                      cardContext: CardContext(answer: send, canSend: !conversation.isResponding,
                                               followUp: next?.message.role == .person ? next?.message.text : nil,
                                               at: entry.message.at, threadID: conversation.threadID),
                      retry: { conversation.retry(replyID: entry.id) },
                      react: { conversation.react(messageID: entry.message.id, reaction: $0?.rawValue) },
                      openThread: { model.open(threadID: $0) },
                      reply: entry.message.isStored ? { conversation.reply(to: entry.message) } : nil,
                      threadTitle: { branch in threadName(branch.threadId, fallback: branch.title) },
                      suggest: latest ? { send($0, nil) } : nil,
                      reduceMotion: reduceMotion,
                      actions: entry.message.isStored ? actions(for: entry.message) : nil,
                      showsMovedFrom: movedHere,
                      failure: Conversation.failureWords(entry, in: entries))
                // Compared on its data: with closures SwiftUI redrew every reply for each
                // streamed word; now only the one whose entry changed.
                .equatable()
        }
    }

    /// A thread's name now, from the list; the main thread takes the agent's name.
    private func threadName(_ id: String, fallback: String) -> String {
        MoveTargets.name(id, title: model.threads.first { $0.id == id }?.title ?? fallback)
    }

    /// What a stored message's menu and rows can do: Branch, Move To, Follow Up and its Cancel. Asking
    /// about a few of the agent's words is a tap on them now (InlineAsk).
    private func actions(for message: Message) -> MessageActions {
        let id = message.id
        let reduceMotion = reduceMotion
        return MessageActions(
            threadID: conversation.threadID,
            on: model.features.actions,
            branch: { Task { await model.branch(conversation, messageID: id) } },
            move: { thread in Task { await model.move(conversation, messageID: id, to: thread) } },
            select: { withAnimation(reduceMotion ? nil : Theme.spring) { conversation.beginSelecting(with: id) } },
            followUp: { moment in Task { await model.followUp(conversation, messageID: id, moment: moment) } },
            cancelFollowUp: { withAnimation(reduceMotion ? nil : Theme.spring) { model.cancelFollowUp(conversation, messageID: id) } })
    }

    /// A tap on a message while selecting: its exchange picked or let go, held to what one move takes.
    private func toggleSelected(_ id: String) {
        guard !conversation.movingSelected else { return }
        if !conversation.toggleSelected(id) { model.say("Up to \(Conversation.selectionLimit) at a time") }
    }

    private func loadOlder(_ proxy: ScrollViewProxy) {
        guard !conversation.isLoading else { return }
        let anchor = conversation.entries.first?.id
        Task {
            await conversation.loadOlder()
            if let anchor { proxy.scrollTo(anchor, anchor: .top) }
        }
    }
}

/// Where a reply that can't be seen whole begins, for the thread to come to rest on.
enum ReplyStart {
    /// The reply's own space, which its cards are measured in.
    static let space = "reply"

    static func words(_ row: String) -> String { "start-\(row)" }
    static func card(_ index: Int, in row: String) -> String { "start-\(row)#\(index)" }

    /// The reply's start when one of its cards is taller than the room for it, or the first such card's
    /// when what's over it would leave it less than half the room. Nil when every card fits.
    static func start(of row: String, cards: [CardSpots.Spot], room: CGFloat) -> String? {
        guard let card = cards.first(where: { $0.frame.height > room }) else { return nil }
        return card.frame.minY <= room / 2 ? words(row) : self.card(card.index, in: row)
    }
}

/// What a scroll to a start brings to the header's foot: the thread's own margin over the words or the
/// card, so they rest clear of the header's fade.
struct StartMark: ViewModifier {
    let id: String

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            Color.clear.frame(height: 1).alignmentGuide(.top) { $0[.top] + MessageList.topMargin }
                .id(id).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// The thread is the same when its conversation and focus are. What it reads from the conversation,
/// the model and its own state still redraws it.
extension MessageList: Equatable {
    nonisolated static func == (lhs: MessageList, rhs: MessageList) -> Bool {
        MainActor.assumeIsolated {
            lhs.conversation === rhs.conversation && lhs.isMessages == rhs.isMessages && lhs.focused == rhs.focused
        }
    }
}

/// Where the agent's first words are set in the thread, told to the welcome on its way in.
private struct FirstWordsSpot: ViewModifier {
    @Environment(AppModel.self) private var model
    let messageID: String

    func body(content: Content) -> some View {
        // Measured only while the welcome is on its way, so scrolling costs nothing after.
        let waiting = model.arrival.map { !$0.landed && $0.replyID == messageID } ?? false
        content.onGeometryChange(for: CGRect?.self) { waiting ? $0.frame(in: .global) : nil } action: {
            if let spot = $0 { model.arrival?.words = spot }
        }
    }
}

// MARK: Your messages

struct PersonBubble: View {
    @Environment(\.openURL) private var openURL
    let message: Message
    /// Its row's id, which stays as sent when the server gives the message its own id:
    /// the quote's flight lands by it, so the landing holds through `accepted`.
    let rowID: String
    /// Where it came in: `system` when the server wrote it on its own, `messages` when it was copied
    /// into a work thread from the home thread.
    let via: Message.Via?
    /// Reply to it: from its menu or a swipe right. Nil until the server has it.
    var reply: (() -> Void)?
    /// A long press on the message it replies to goes there.
    var openQuote: (String) -> Void = { _ in }
    /// The quoted message's whole words, and whether its inset is unfolded.
    var quoteWords: String?
    var quoteOpen = false
    /// A tap on the inset unfolds or folds it.
    var toggleQuote: () -> Void = {}
    /// Branch, Move To and Follow Up from your menu. Nil until the server has it, and when it
    /// lists none of them.
    var actions: MessageActions?
    /// A branch's name now, and opening a thread from its row.
    var threadTitle: (Message.Branch) -> String = { $0.title }
    var openThread: (String) -> Void = { _ in }
    /// The first of an exchange moved here says where from; the rest don't repeat it.
    var showsMovedFrom = true
    /// The screen's Reduce Motion, which its closures animate by: compared, so a change hands it
    /// fresh ones.
    var reduceMotion = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            bubble
            // What your menu left under it: the threads branched from it and its
            // follow-up, as the agent's replies show them, on your side. Outside the bubble's one
            // VoiceOver element, so each keeps its own button.
            ForEach(message.branches ?? [], id: \.threadId) { thread in
                QuietActionRow(systemImage: "arrow.triangle.branch", words: threadTitle(thread)) { openThread(thread.threadId) }
                    .accessibilityLabel("Branched into \(threadTitle(thread))")
            }
            MessageActionRows(message: message, alignment: .trailing, cancelFollowUp: actions?.cancelFollowUp ?? {})
                .padding(.trailing, 2)
        }
        .animation(reduceMotion ? nil : Theme.spring, value: message.followUp)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var bubble: some View {
        VStack(alignment: .trailing, spacing: 6) {
            // A reply with no words of its own (a photo, a memo) wears its quote at the top.
            if let quote = message.quote, words.isEmpty || isLongMemo {
                QuoteInsetControl(id: rowID, quote: quote, words: quoteWords, open: quoteOpen, radius: Inset.stripRadius,
                                  toggle: toggleQuote, jump: openQuote)
                    .frame(maxWidth: 280)
            }
            ForEach(message.images ?? [], id: \.self) { path in
                MessagePhoto(path: path)
                    .overlay(alignment: .topLeading) { if words.isEmpty, path == message.images?.first { tapback } }
                    .animation(reduceMotion ? nil : Theme.spring, value: message.reaction)
            }
            if let audio = message.audio {
                AudioBubble(source: .init(audio: audio))
                    .overlay(alignment: .topLeading) { if words.isEmpty, message.images?.isEmpty != false { tapback } }
                    .animation(reduceMotion ? nil : Theme.spring, value: message.reaction)
            }
            if isLongMemo {
                // A memo is too long to sit in the thread: its one
                // line of subjects, and the whole thing a tap away.
                MemoGist(gist: message.gist, words: words, reaction: message.reaction)
            } else if !words.isEmpty {
                HStack {
                    Spacer(minLength: 38)
                    // The message it replies to sits in an inset at the top of the bubble.
                    WordsBubble(id: rowID, words: PlainText.linked(words), quote: message.quote,
                                quoteWords: quoteWords, quoteOpen: quoteOpen,
                                toggle: toggleQuote, jump: openQuote)
                        // Your own words have a menu too. Not on the inset, whose long
                        // press goes to the quoted message.
                        .contentShape(.contextMenuPreview, .rect(cornerRadius: Theme.Message.bubbleRadius))
                        // The same as the agent's replies' menu: Copy and Share along the top, then
                        // Reply, then Branch, Move To and Follow Up.
                        .contextMenu {
                            ControlGroup {
                                Button { UIPasteboard.general.string = words } label: { Label("Copy", systemImage: "doc.on.doc") }
                                ShareLink(item: words) { Label("Share", systemImage: "square.and.arrow.up") }
                            }
                            .controlGroupStyle(.palette)
                            .menuActionDismissBehavior(.enabled)
                            if let reply {
                                Section { Button("Reply", systemImage: "arrowshape.turn.up.left", action: reply) }
                            }
                            if let actions { MessageActionsSection(actions: actions) }
                        }
                        .overlay(alignment: .topLeading) { tapback }
                        .animation(reduceMotion ? nil : Theme.spring, value: message.reaction)
                        .modifier(ReplySwipe(id: message.id, enabled: reply != nil, onReply: { reply?() }))
                }
            }
            if let via {
                Text(ViaLabel.text(via)).quietLabel().padding(.trailing, 6)
            }
            // Where it came from, when it was branched or moved here.
            if let origin {
                Text(origin)
                    .quietLabel()
                    .padding(.trailing, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(spoken)
    }

    /// What VoiceOver reads for it, in place of all that's in it.
    var spoken: String {
        let words = SpokenWords.message(message.body, photos: message.images?.count ?? 0)
        return "You\(via.map { ", via \(ViaLabel.text($0))" } ?? "")\(origin.map { ", " + $0.prefix(1).lowercased() + $0.dropFirst() } ?? ""): \(words)"
    }

    /// Where it was branched or moved from.
    private var origin: String? {
        guard let from = message.branchedFrom ?? (showsMovedFrom ? message.movedFrom : nil) else { return nil }
        return "\(message.branchedFrom != nil ? "Branched" : "Moved") from \(MoveTargets.name(from.threadId, title: from.title))"
    }

    /// The agent's tapback, on the bubble's corner the way iMessage wears one: on the words, or on the
    /// first photo or the player of a message with none, where it was lost.
    @ViewBuilder
    private var tapback: some View {
        if let reaction = message.reaction.flatMap(Reaction.init) {
            ReactionBadge(reaction: reaction)
                .offset(x: -12, y: -14)
                .transition(.scale.combined(with: .opacity))
                // What's under it keeps its whole tap.
                .allowsHitTesting(false)
        }
    }

    /// A voice memo shows its player, with the transcript under it rather than a label.
    private var words: String {
        message.audio == nil ? message.body : VoiceMemoText.words(message.body)
    }

    /// A memo recorded in the app, or any memo longer than a few lines.
    private var isLongMemo: Bool {
        message.audio != nil && !words.isEmpty && (message.gist != nil || message.audioSeconds != nil || words.count > 240)
    }
}

/// Your bubble is the same when its data is, as a reply is (ReplyView): each closure is built from
/// the same conversation and model and this row's ids.
extension PersonBubble: Equatable {
    nonisolated static func == (lhs: PersonBubble, rhs: PersonBubble) -> Bool {
        MainActor.assumeIsolated {
            lhs.message == rhs.message
                && lhs.rowID == rhs.rowID
                && lhs.via == rhs.via
                && lhs.quoteWords == rhs.quoteWords
                && lhs.quoteOpen == rhs.quoteOpen
                && (lhs.reply == nil) == (rhs.reply == nil)
                && lhs.actions?.on == rhs.actions?.on
                && lhs.showsMovedFrom == rhs.showsMovedFrom
                && lhs.reduceMotion == rhs.reduceMotion
        }
    }
}

/// A long memo's line in the thread: the gist the server wrote (its opening words until the gist
/// lands), and Transcript, which opens the whole of it.
struct MemoGist: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let gist: String?
    let words: String
    let reaction: String?
    @State private var reading = false

    var body: some View {
        HStack {
            Spacer(minLength: 38)
            VStack(alignment: .leading, spacing: 8) {
                Text(gist ?? words)
                    .font(Theme.Message.bubbleFont)
                    .lineSpacing(Theme.Message.bubbleLineSpacing)
                    .lineLimit(gist == nil ? 2 : 3)
                    .foregroundStyle(gist == nil ? Theme.quiet : Theme.ink)
                    .contentTransition(.opacity)
                transcriptDoor
            }
            .padding(Theme.Message.bubblePadding)
            .background(Theme.bubble, in: .rect(cornerRadius: Theme.Message.bubbleRadius))
            .overlay(alignment: .topLeading) {
                if let reaction = reaction.flatMap(Reaction.init) {
                    ReactionBadge(reaction: reaction).offset(x: -12, y: -14)
                }
            }
            .animation(reduceMotion ? nil : Theme.spring, value: gist)
        }
        .putAwayFromOutside { reading = false }
        .sheet(isPresented: $reading) {
            MemoTranscript(title: gist ?? "Voice memo", words: words)
        }
    }

    private var transcriptDoor: some View {
        Button { reading = true } label: {
            HStack(spacing: 4) {
                Text("Transcript")
                Image(systemName: "chevron.right")
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(Theme.accent)
            .footerTap()
        }
        .buttonStyle(.plain)
    }

}

/// A memo's whole transcript, to read, select and copy.
struct MemoTranscript: View {
    let title: String
    let words: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(words)
                    .font(.body)
                    .lineSpacing(5)
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
            }
            .background(Theme.paper)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// A message waiting for the reply in flight, in a queue: your bubble, dimmed, with its
/// photos, marked Queued, and a way to take it back.
struct QueuedBubble: View {
    let item: QueuedMessage
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            let photos = item.attachments.compactMap(\.preview)
            if !photos.isEmpty {
                HStack(spacing: 6) {
                    ForEach(photos.indices, id: \.self) { index in
                        Image(uiImage: photos[index])
                            .resizable()
                            .scaledToFill()
                            .frame(width: 64, height: 64)
                            .clipShape(.rect(cornerRadius: 12, style: .continuous))
                    }
                }
                .opacity(0.6)
                .accessibilityHidden(true)
            }
            if !item.text.isEmpty {
                HStack {
                    Spacer(minLength: 38)
                    // The message it replies to waits with it, in its inset.
                    // Only the bubble fades: faded with it, the words were too pale to read by day.
                    WordsBubble(id: "queued-\(item.id)", words: AttributedString(item.text), quote: item.quote, waiting: true)
                }
            }
            HStack(spacing: 12) {
                Text("Queued").quietLabel()
                Button(action: cancel) {
                    Text("Cancel").quietLabel().frame(minHeight: 36).fingerTap(height: 36)
                }
                .buttonStyle(.plain)
            }
            .padding(.trailing, 6)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spoken)
    }

    var spoken: String {
        let photos = item.attachments.count(where: \.isPhoto)
        return "Queued: " + SpokenWords.message(item.text, photos: photos, files: item.attachments.count - photos)
    }
}

/// A message of yours as VoiceOver reads it: what came with it, then its words. One with only a photo
/// was read as nothing.
enum SpokenWords {
    static func message(_ words: String, photos: Int, files: Int = 0) -> String {
        [count(photos, "photo"), count(files, "file"), words].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private static func count(_ n: Int, _ thing: String) -> String { n == 0 ? "" : n == 1 ? "1 \(thing)" : "\(n) \(thing)s" }
}

// MARK: The agent

struct ReplyView: View {
    let entry: ChatEntry
    let isMessages: Bool
    let cardContext: CardContext
    let retry: () -> Void
    var react: (Reaction?) -> Void = { _ in }
    var openThread: (String) -> Void = { _ in }
    /// Reply to it: from its menu or a swipe right. Nil until the server has it.
    var reply: (() -> Void)?
    /// A branch's name now: the server names it by its subject after it's made.
    var threadTitle: (Message.Branch) -> String = { $0.title }
    /// Set only for the latest reply: sends a smart reply as your message.
    var suggest: ((String) -> Void)?
    /// The screen's Reduce Motion, which its send closure animates by: compared, so a change
    /// hands the row a fresh closure.
    var reduceMotion = false
    /// Which of tapbacks, Branch, Move To and Follow Up its menu shows, and what they do. Nil until
    /// the server has it.
    var actions: MessageActions?
    /// The first of an exchange moved here says where from; the rest don't repeat it.
    var showsMovedFrom = true
    /// Why it has no answer, when it has none (Conversation.failureWords).
    var failure: String?
    @ScaledMetric(relativeTo: .title3) private var replySize: CGFloat = Theme.Message.replySize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    /// The agent's words' size in the thread, so they lift at the same measure. In a box only the
    /// lift reads: kept here, a reply drew again each time a word made it grow.
    @State private var wordsSize = WordsSize()

    private var message: Message { entry.message }
    /// A message the server has stored: one that can take a reaction or a branch.
    private var stored: Bool { !message.id.hasPrefix("pending-") && !message.id.hasPrefix("local-") }
    private var reaction: Reaction? { message.reaction.flatMap(Reaction.init) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                if let turn = entry.turn, StatusTrail.folds(turn, hasText: !message.body.isEmpty) {
                    // Who, then how long and how many steps, on one quiet line, as a proactive
                    // reply names itself: no stack of two quiet lines over the words.
                    StatusTrail(turn: turn, hasText: !message.body.isEmpty, lead: attribution)
                } else {
                    // The words say the name themselves; where it came from, only this does.
                    Text(attribution).quietLabel().accessibilityHidden(attribution == Brand.name)
                    if let turn = entry.turn {
                        StatusTrail(turn: turn, hasText: !message.body.isEmpty)
                    }
                }
                ForEach(message.images ?? [], id: \.self) { path in
                    MessagePhoto(path: path)
                }
                // The agent's voice: a voice memo, or a talk-mode reply spoken back.
                if let audio = message.audio {
                    AudioBubble(source: .init(audio: audio))
                }
                if SpokenAudio.shared.has(message.id) {
                    AudioBubble(source: .spoken(message.id), autoplay: SpokenAudio.shared.startsByItself(message.id))
                }
                if !(message.audio != nil && VoiceMemoText.words(message.body).isEmpty) && !message.body.isEmpty {
                    words
                        // A tap on a word picks it, to ask about (InlineAsk). Here only: the
                        // lift under the menu stays as it was.
                        .environment(\.inlineAskScope, actions.map { InlineAskScope(message: message, threadID: $0.threadID) })
                        // The reply's measure: a little short of the column, so a line never
                        // runs the full width. Cards below still reach the column's edge.
                        .padding(.trailing, 12)
                        .accessibilityElement(children: .combine)
                        // Made only with VoiceOver on: a streaming reply made it again for each word.
                        .accessibilityLabel("\(Brand.name): \(voiceOver ? MessageQuote.spoken(message) : message.body)")
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { wordsSize.size = $0 }
                        .modifier(FirstWordsSpot(messageID: message.id))
                        .contextMenu { menu } preview: { ReplyLift(size: wordsSize) { words } }
                        .modifier(ReplySwipe(id: message.id, enabled: reply != nil, alignment: .topLeading, onReply: { reply?() }))
                }
                // While the words stream in, the agent's road keeps turning at their tail, just above
                // the composer, so the rotating status shows near the input field where the streaming
                // response comes in.
                if let turn = entry.turn, case .writing = turn.phase, !message.body.isEmpty {
                    ThinkingView(label: nil, since: turn.startedAt)
                        .transition(.opacity)
                }
                if let cards = message.cards?.filter(\.isRenderable), !cards.isEmpty {
                    // The agent's links as a gallery that swipes, then the rest of its cards.
                    let links = cards.compactMap { if case .link(let link) = $0 { link } else { nil } }
                    if !links.isEmpty {
                        LinkGallery(links: links, fillsColumn: true)
                            .padding(.top, 2)
                    }
                    // A run of reminders is one deck, the soonest on top (ReminderStack.swift).
                    CardColumn(cards: cards, messageID: message.id, rowID: entry.id, context: cardContext)
                        .padding(.top, 2)
                } else if entry.turn?.isActive != true, let type = message.onlyUnknownCard {
                    // Once the reply is done: its words may still be on their way.
                    Text("This app couldn't show a \u{201C}\(type)\u{201D} card.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.quiet)
                }
            }
            if case .failed(let reason, let retryable) = entry.turn?.phase {
                FailureRow(message: failure ?? reason, retryable: retryable, retry: retry)
            }
            // Your tapback on it.
            if let reaction {
                ReactionBadge(reaction: reaction)
                    .transition(.scale.combined(with: .opacity))
            }
            ForEach(message.branches ?? [], id: \.threadId) { thread in
                Button { openThread(thread.threadId) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.branch").font(.system(size: 11))
                            .accessibilityHidden(true)
                        Text(threadTitle(thread)).lineLimit(1)
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.quiet)
                    .frame(minHeight: 32)
                    .fingerTap(height: 32)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Branched into \(threadTitle(thread))")
            }
            // Its follow-up.
            MessageActionRows(message: message, cancelFollowUp: actions?.cancelFollowUp ?? {})
            if let suggest, let suggestions = message.suggestions, !suggestions.isEmpty {
                SuggestionRow(suggestions: suggestions, send: suggest)
                    .transition(.opacity)
            }
        }
        .coordinateSpace(.named(ReplyStart.space))
        .animation(reduceMotion ? nil : Theme.spring, value: message.reaction)
        .animation(reduceMotion ? nil : Theme.spring, value: message.followUp)
    }

    /// What Copy and Share take: the words.
    private var copyText: String { message.body }

    /// The agent's words, as the thread shows them and as they lift under the menu.
    @ViewBuilder
    private var words: some View {
        Group {
            if message.markdown != nil {
                MarkdownView(message.body, style: .reply, messageID: message.id)
            } else {
                Text(PlainText.linked(message.body))
                    .font(.system(size: replySize))
                    .lineSpacing(Theme.Message.replyLineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .modifier(PickableWords(block: "0", text: PlainText.linked(message.body),
                                            size: replySize,
                                            lineSpacing: Theme.Message.replyLineSpacing))
            }
        }
        .foregroundStyle(Theme.ink)
    }

    /// The long-press menu. On the agent's words only: on the whole reply, a tap on a smart
    /// reply or a card that lingered a moment began the menu's lift, and the screen dimmed and
    /// held before the tap went through. Kept short on purpose: one row along the top, the heart,
    /// thumbs up and thumbs down, then Copy and Share; then Reply; then Branch,
    /// Move To and Follow Up. Asking about a few of the agent's words is a tap on
    /// them now (InlineAsk).
    @ViewBuilder
    private var menu: some View {
        let tapbacks = stored && actions?.on.contains(.reactions) == true
        if tapbacks || !copyText.isEmpty {
            // The one you have on it is in the accent, and tapped again takes it back.
            ControlGroup {
                if tapbacks {
                    ForEach(Reaction.palette) { choice in
                        Button { react(choice == reaction ? nil : choice) } label: {
                            Label { Text(choice.name) } icon: { ReactionBadge.icon(choice, chosen: choice == reaction) }
                        }
                    }
                }
                if !copyText.isEmpty {
                    Button { UIPasteboard.general.string = copyText } label: { Label("Copy", systemImage: "doc.on.doc") }
                    ShareLink(item: copyText) { Label("Share", systemImage: "square.and.arrow.up") }
                }
            }
            .controlGroupStyle(.palette)
            // A palette keeps its menu open after a tap, for quick toggles; a tapback is one
            // tap, so the menu goes with it (it stayed on the screen until a tap outside it).
            .menuActionDismissBehavior(.enabled)
        }
        // Reply to this one message, as in Messages.
        if let reply {
            Section { Button("Reply", systemImage: "arrowshape.turn.up.left", action: reply) }
        }
        if stored, let actions { MessageActionsSection(actions: actions) }
    }

    private var attribution: String {
        // A branch opens on the message it came from, and says where.
        if let from = message.branchedFrom {
            let source = from.threadId == AppModel.messagesThreadID ? "the main thread" : from.title
            return "\(Brand.name), branched from \(source)"
        }
        // Moved here from another thread, and a follow-up you booked coming back.
        if let from = message.movedFrom, showsMovedFrom {
            return "\(Brand.name), moved from \(MoveTargets.name(from.threadId, title: from.title))"
        }
        if message.followUpOf != nil { return "\(Brand.name), follow-up" }
        // Only a way in other than the app is named.
        guard message.via.isFallback else { return Brand.name }
        let via = ViaLabel.text(message.via)
        return "\(Brand.name), " + via.prefix(1).lowercased() + via.dropFirst()
    }
}

@MainActor @Observable
private final class WordsSize {
    var size: CGSize = .zero
}

/// What lifts under the long-press menu: the words on a card of the page with room
/// at its edges, the lines breaking as they do in the thread, and of a long reply only its
/// opening, fading out. The bare words lifted clipped at their edges, showed what was behind
/// them, and a long reply filled the screen under the menu.
private struct ReplyLift<Words: View>: View {
    let size: WordsSize
    @ViewBuilder let words: Words

    /// The tallest a reply lifts: about ten lines.
    private static var tallest: CGFloat { 300 }

    var body: some View {
        let size = size.size
        let long = size.height > Self.tallest
        words
            .frame(width: size.width > 12 ? size.width - 12 : nil, alignment: .leading)
            .frame(height: long ? Self.tallest : nil, alignment: .top)
            .clipped()
            .mask {
                if long {
                    LinearGradient(stops: [.init(color: .black, location: 0.7), .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                } else {
                    Rectangle()
                }
            }
            .padding(20)
            .background(Theme.paper)
    }
}

/// A reply is the same when its data is. The closures are left out: each is built
/// from the same conversation and model and this entry's ids, which are compared, plus the
/// screen's send, which changes only with Reduce Motion. What the cards read (can send, the
/// follow-up) counts only when there are cards. What the body reads from observed objects
/// (the thread titles, spoken audio) still redraws it on its own.
extension ReplyView: Equatable {
    nonisolated static func == (lhs: ReplyView, rhs: ReplyView) -> Bool {
        MainActor.assumeIsolated {
            let hasCards = !(lhs.entry.message.cards ?? []).isEmpty
            return lhs.entry == rhs.entry
                && lhs.isMessages == rhs.isMessages
                && lhs.reduceMotion == rhs.reduceMotion
                && (lhs.suggest == nil) == (rhs.suggest == nil)
                && lhs.actions?.on == rhs.actions?.on
                && lhs.showsMovedFrom == rhs.showsMovedFrom
                && lhs.failure == rhs.failure
                && lhs.cardContext.at == rhs.cardContext.at
                && lhs.cardContext.threadID == rhs.cardContext.threadID
                && (!hasCards || (lhs.cardContext.canSend == rhs.cardContext.canSend
                    && lhs.cardContext.followUp == rhs.cardContext.followUp))
        }
    }
}

/// While working: the current status and elapsed time.
/// After: one quiet line that opens into every step.
struct StatusTrail: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let turn: Turn
    let hasText: Bool
    /// The reply's name, when the line after the work carries it too ("<name> · 3 seconds,
    /// 2 steps"); nil keeps the line on its own, as the Ask panel shows it.
    var lead: String? = nil
    @State private var expanded = false

    /// The line after the work shows, with steps to open, and nobody stopped it:
    /// the reply's name can ride on it.
    static func folds(_ turn: Turn, hasText: Bool) -> Bool {
        guard !turn.steps.isEmpty else { return false }
        switch turn.phase {
        case .sending, .queued, .working, .stopped: return false
        case .writing: return hasText
        case .done, .failed: return true
        }
    }

    var body: some View {
        switch turn.phase {
        case .sending, .queued, .working:
            ThinkingView(label: label, since: turn.startedAt)
        case .writing:
            if !hasText { ThinkingView(label: "Writing", since: turn.startedAt) } else { completed }
        case .done, .failed, .stopped:
            completed
        }
    }

    @ViewBuilder
    private var completed: some View {
        if !turn.steps.isEmpty || turn.phase == .stopped {
            VStack(alignment: .leading, spacing: 10) {
                if turn.steps.isEmpty {
                    // Stopped before its first step: only words, with nothing to open.
                    line
                } else {
                    Button {
                        withAnimation(reduceMotion ? nil : Theme.spring) { expanded.toggle() }
                    } label: {
                        line.fingerTap(height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(spoken)
                    .accessibilityHint(expanded ? "Hides the steps" : "Shows each step")
                }
                if expanded {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(turn.steps) { step in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(step.text)
                                    .foregroundStyle(Theme.ink.opacity(0.8))
                                if let tool = step.tool {
                                    Text(tool).foregroundStyle(Theme.quiet)
                                }
                                Spacer(minLength: 0)
                                Text("\(Int(step.at.timeIntervalSince(turn.startedAt)))s")
                                    .monospacedDigit()
                                    .foregroundStyle(Theme.quiet)
                            }
                            .font(.caption)
                        }
                    }
                    .padding(.leading, 2)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    private var line: some View {
        Group {
            if let lead {
                Text("\(lead), \(shortSummary)").quietLabel()
            } else {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(Theme.quiet)
            }
        }
        .frame(minHeight: 28, alignment: .leading)
    }

    /// nil while the server hasn't said what the agent is doing: the row says it's working.
    private var label: String? {
        switch turn.phase {
        case .sending: "Sending"
        case .queued(let behind): behind == "home" ? "Finishing another reply first" : "Waiting in line"
        default: turn.currentStatus
        }
    }

    var summary: String {
        let steps = turn.steps.count == 1 ? "1 step" : "\(turn.steps.count) steps"
        switch turn.phase {
        case .done(let ms):
            let seconds = max(1, ms / 1000)
            return "Worked for \(seconds) second\(seconds == 1 ? "" : "s"), \(steps)"
        case .stopped:
            return "Stopped."
        case .writing:
            return "Writing, \(steps)"
        // The row under it says why; nobody stopped it.
        case .failed:
            return steps
        default:
            return "Stopped after \(steps)"
        }
    }

    /// What VoiceOver reads: with where the reply came from, when the line says that too.
    var spoken: String {
        guard let lead, lead != Brand.name else { return summary }
        return "\(lead), \(shortSummary)"
    }

    /// After the reply's name: "3 seconds, 2 steps", "Writing, 2 steps".
    var shortSummary: String {
        let steps = turn.steps.count == 1 ? "1 step" : "\(turn.steps.count) steps"
        switch turn.phase {
        case .done(let ms):
            let seconds = max(1, ms / 1000)
            return "\(seconds) second\(seconds == 1 ? "" : "s"), \(steps)"
        case .writing:
            return "Writing, \(steps)"
        case .failed:
            return steps
        default:
            return "Stopped after \(steps)"
        }
    }
}

/// The status line, with the seconds so a long turn never looks dead.
struct ThinkingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    /// What the agent is doing; nil says it's working.
    let label: String?

    /// The line while the server hasn't said what the agent is doing.
    static let working = "Working"
    var since: Date?

    var body: some View {
        // Words only; the island shows the work.
        TimelineView(.animation(minimumInterval: 1, paused: !isVisible || scenePhase != .active)) { context in
            HStack(spacing: 10) {
                let shown = label ?? Self.working
                Text(shown)
                    .font(.system(.subheadline))
                    .foregroundStyle(Theme.quiet)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.25), value: shown)
                if let since, context.date.timeIntervalSince(since) >= 8 {
                    Text("\(Int(context.date.timeIntervalSince(since)))s")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.quiet)
                }
            }
        }
        .frame(minHeight: 28, alignment: .leading)
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
        .onScrollVisibilityChange(threshold: 0.1) { isVisible = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Brand.name) is working: \(label ?? "on it")")
    }

}

struct FailureRow: View {
    let message: String
    let retryable: Bool
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(message, systemImage: "exclamationmark.circle")
                .font(.subheadline)
                .foregroundStyle(Theme.failure)
                .fixedSize(horizontal: false, vertical: true)
            if retryable {
                Button("Try again", action: retry)
                    .buttonStyle(ActionStyle())
                    .frame(maxWidth: 160)
            }
        }
    }
}

struct LoadErrorRow: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        FailureRow(message: "Couldn't load this thread. \(message)", retryable: true, retry: retry)
    }
}

// MARK: Labels

extension Message.Via {
    /// Talk copied in from the main thread: it says where it came from.
    var isFallback: Bool { self == .messages }
}

enum ViaLabel {
    static func text(_ via: Message.Via) -> String {
        switch via {
        case .app: "App"
        case .system: "On its own"
        case .messages: "From the main thread"
        }
    }
}

enum TimeSeparator {
    /// A centered time label when an hour or more passes between messages.
    /// `now` stands in for the clock.
    static func label(for message: Message, after previous: Message?, now: Date = .now) -> String? {
        if let previous, message.at.timeIntervalSince(previous.at) < 3600 { return nil }
        let calendar = Calendar.current
        let time = message.at.formatted(date: .omitted, time: .shortened)
        // Days on the calendar, not spans of 24 hours: last Tuesday at 11 PM,
        // read on a Tuesday evening, was under seven spans back and was headed with today's weekday.
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: message.at),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        if days == 0 { return "Today \(time)" }
        if days == 1 { return "Yesterday \(time)" }
        if days < 7 {
            return message.at.formatted(.dateTime.weekday(.wide)) + " \(time)"
        }
        return message.at.formatted(.dateTime.month(.abbreviated).day()) + " \(time)"
    }
}

enum PlainText {
    /// One for the app: building one per bubble render was the cost.
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Each message's words, looked through once: a bubble looked for links again on every pass over
    /// the thread. A long session's worth, then start over.
    @MainActor private static var kept: [String: AttributedString] = [:]

    /// Plain-text turns: make any URLs in them tappable.
    @MainActor
    static func linked(_ text: String) -> AttributedString {
        if let done = kept[text] { return done }
        if kept.count >= 1000 { kept.removeAll(keepingCapacity: true) }
        let made = found(in: text)
        kept[text] = made
        return made
    }

    private static func found(in text: String) -> AttributedString {
        var result = AttributedString(text)
        guard let detector else { return result }
        let ns = text as NSString
        for match in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let url = match.url, let range = Range(match.range, in: text),
                  let lower = AttributedString.Index(range.lowerBound, within: result),
                  let upper = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[lower..<upper].link = url
        }
        return result
    }
}
