import SwiftUI

// A message's long-press actions: Move To another thread, Follow Up at a natural moment, and
// Branch. Asking about a passage is a tap on the words (InlineAsk).
// The server does each; here are the submenus and the quiet rows they leave in the thread,
// styled like the "Branched into" row: a small symbol, a caption in the quiet ink, and where
// there's a way back, the word for it in ink.

/// The threads an exchange can move to from one: the ones you keep, newest first, never the one
/// it's in. The main thread is always there, under the agent's name; work threads are held to
/// the fourteen most recent, so the menu stays a list you can read.
enum MoveTargets {
    static let limit = 15

    static func list(_ threads: [ThreadSummary], from threadID: String) -> [ThreadSummary] {
        let open = threads.filter { $0.id != threadID && !$0.isArchived }
            .sorted { $0.updatedAt > $1.updatedAt }
        let work = open.filter { !$0.isMessages }.prefix(limit - 1)
        let main = open.first { $0.isMessages }
        return (Array(work) + (main.map { [$0] } ?? [])).sorted { $0.updatedAt > $1.updatedAt }
    }

    /// A thread's name in the menu and on its rows: the main thread takes the agent's name, as its
    /// header and the threads panel name it.
    static func name(_ id: String, title: String) -> String {
        id == AppModel.messagesThreadID ? Brand.name : title
    }
}

/// A follow-up's row: "Follow-up tomorrow, 9 AM", "Follow-up tonight, 7:30 PM",
/// "Follow-up Saturday, 9:30 AM", and past six days the short month and day, then the time.
enum FollowUpLabel {
    static func text(_ at: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        // "9 AM" on the hour, "9:30 AM" off it.
        let time = calendar.component(.minute, from: at) == 0 ? at.formatted(.dateTime.hour())
                                                                : at.formatted(date: .omitted, time: .shortened)
        let day: String
        if calendar.isDate(at, inSameDayAs: now) {
            day = calendar.component(.hour, from: at) >= 17 ? "tonight" : "today"
        } else if calendar.isDate(at, inSameDayAs: calendar.date(byAdding: .day, value: 1, to: now) ?? now) {
            day = "tomorrow"
        } else if at > now, at.timeIntervalSince(now) < 6 * 86_400 {
            day = at.formatted(.dateTime.weekday(.wide))
        } else {
            day = at.formatted(.dateTime.month(.abbreviated).day())
        }
        return "Follow-up \(day), \(time)"
    }
}

/// What a stored message's menu can do, and its rows undo: built for each message by
/// the thread's list, from its conversation and the model.
struct MessageActions {
    let threadID: String
    /// The ones the server lists (Features): the menu shows these and no others.
    var on: Set<Features.Name> = []
    var branch: () -> Void = {}
    var move: (ThreadSummary) -> Void = { _ in }
    /// The thread starts selecting, with this message's exchange picked (bulk move).
    var select: () -> Void = {}
    var followUp: (FollowUpMoment) -> Void = { _ in }
    var cancelFollowUp: () -> Void = {}
}

// MARK: Submenus

/// The long-press menu's own section: Branch, Move To, Select and Follow Up, each when it's on.
/// With none on there's no section at all.
struct MessageActionsSection: View {
    let actions: MessageActions

    var body: some View {
        if !actions.on.isDisjoint(with: [.branch, .move, .followUp]) {
            Section {
                if actions.on.contains(.branch) {
                    Button("Branch", systemImage: "arrow.triangle.branch", action: actions.branch)
                }
                if actions.on.contains(.move) {
                    MoveToMenu(threadID: actions.threadID, move: actions.move)
                    // Several at once: the thread starts selecting with this one.
                    Button("Select", systemImage: "circle", action: actions.select)
                }
                if actions.on.contains(.followUp) {
                    FollowUpMenu(followUp: actions.followUp)
                }
            }
        }
    }
}

/// Move To: the threads you keep, newest first. Its own view, reading the thread list itself, so
/// it stays current while the reply around it holds still (ReplyView compares on its data).
struct MoveToMenu: View {
    @Environment(AppModel.self) private var model
    let threadID: String
    let move: (ThreadSummary) -> Void
    /// As a footer word, in the selection bar, rather than a row of the long-press menu.
    var asFooterWord = false

    var body: some View {
        let targets = model.moveTargets(from: threadID)
        if !targets.isEmpty {
            Menu {
                ForEach(targets) { thread in
                    Button(MoveTargets.name(thread.id, title: thread.title)) { move(thread) }
                }
            } label: {
                if asFooterWord {
                    FooterWordLabel(title: "Move To")
                } else {
                    Label("Move To", systemImage: "arrow.right")
                }
            }
        }
    }
}

/// A footer word's look for a control that isn't a plain button (Move To's menu): the
/// caption in ink, quiet while it can't act, at least 44 points wide.
struct FooterWordLabel: View {
    let title: String
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Text(title)
            .font(.system(.caption, weight: .semibold))
            .foregroundStyle(isEnabled ? Theme.ink : Theme.quiet)
            .fixedSize()
            .frame(minWidth: 44, alignment: .trailing)
            .footerTap()
    }
}

// MARK: Selecting several (bulk move)

/// The bar that takes the composer's place while the thread selects, for moving many messages at
/// once: how many are picked in the quiet words, then Move To, the same threads as the long-press
/// menu, and Cancel, as the app's footer words. The composer puts it in its own glass.
struct SelectionBar: View {
    @Environment(AppModel.self) private var model
    let threadID: String
    let count: Int
    let moving: Bool
    let move: (ThreadSummary) -> Void
    let cancel: () -> Void

    private var countWords: String {
        count == 0 ? "Nothing selected" : count == 1 ? "1 message" : "\(count) messages"
    }

    var body: some View {
        // At the largest text sizes the count goes above the words, as the tracked-changes card does.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                status
                Spacer(minLength: 8)
                words
            }
            VStack(alignment: .trailing, spacing: 10) {
                status.frame(maxWidth: .infinity, alignment: .leading)
                words
            }
            .padding(.vertical, 12)
        }
        .padding(.horizontal, 20)
        .frame(minHeight: Theme.Composer.height)
    }

    /// The count, or what the server said when it refused (the composer's placeholder carries it
    /// otherwise).
    private var status: some View {
        Text(model.notice ?? countWords)
            .font(.subheadline)
            .foregroundStyle(Theme.quiet)
            .lineLimit(2)
            .contentTransition(.numericText(value: Double(count)))
            .animation(Theme.content, value: count)
    }

    private var words: some View {
        HStack(spacing: 18) {
            MoveToMenu(threadID: threadID, move: move, asFooterWord: true)
                .disabled(count == 0 || moving)
            // FooterWord's look, from its label.
            Button(action: cancel) { FooterWordLabel(title: "Cancel") }
                .buttonStyle(PressStyle())
                .disabled(moving)
        }
    }
}

/// A row while the thread selects (bulk move): the To-dos' ring in the margin, filling
/// in the To-dos' own motion when it's picked, and the whole row one tap that picks it. The
/// agent's replies step aside for the ring, sliding, never rewrapping; your own bubbles sit on
/// the right with room to spare.
struct SelectableRow: ViewModifier {
    enum Side { case person, agent }

    let selecting: Bool
    let selectable: Bool
    let selected: Bool
    let side: Side
    var toggle: () -> Void = {}

    /// How far the ring sits into the margin, and how far the agent's replies step aside for it.
    static let ringInset: CGFloat = 16
    static let step: CGFloat = 16

    /// The square's middle on the first line: your bubble's first line of words, or the name over a reply.
    private var ringTop: CGFloat { side == .person ? 15 : -1 }

    func body(content: Content) -> some View {
        content
            .offset(x: selecting && side == .agent ? Self.step : 0)
            .allowsHitTesting(!selecting)
            .overlay(alignment: .topLeading) {
                if selecting && selectable {
                    DoneMark(done: selected)
                        .animation(DoneMark.animation, value: selected)
                        .offset(x: -Self.ringInset, y: ringTop)
                        .transition(.opacity)
                }
            }
            .overlay {
                if selecting && selectable {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(perform: toggle)
                        .accessibilityHidden(true)
                }
            }
            // VoiceOver reads the message as it is, picked or not, with the pick as its action.
            .accessibilityAddTraits(selecting && selected ? .isSelected : [])
            .accessibilityActions {
                if selecting && selectable {
                    Button(selected ? "Deselect" : "Select", action: toggle)
                }
            }
    }
}

/// Follow Up: the natural moments still open today.
struct FollowUpMenu: View {
    let followUp: (FollowUpMoment) -> Void

    var body: some View {
        Menu {
            ForEach(FollowUpMoment.open()) { moment in
                Button(moment.label) { followUp(moment) }
            }
        } label: {
            Label("Follow Up", systemImage: "bell")
        }
    }
}

// MARK: Rows

/// One quiet line under a message: a symbol and its words, a tap going somewhere, and maybe a way
/// back beside it.
struct QuietActionRow: View {
    let systemImage: String
    let words: String
    var open: (() -> Void)?
    var actionWord: String?
    var action: (() -> Void)?
    /// Words that may run to a second line (a memory's), the symbol on the first.
    var lines = 1

    var body: some View {
        HStack(spacing: 10) {
            Button { open?() } label: {
                HStack(alignment: lines > 1 ? .firstTextBaseline : .center, spacing: 6) {
                    Image(systemName: systemImage).font(.system(size: 11))
                        .accessibilityHidden(true)
                    Text(words).lineLimit(lines).multilineTextAlignment(.leading)
                }
                .frame(minHeight: 32)
                .fingerTap(height: 32)
            }
            .buttonStyle(PressStyle())
            .disabled(open == nil)
            if let actionWord, let action {
                Button(action: action) {
                    Text(actionWord)
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.ink)
                        .frame(minWidth: 44, minHeight: 32)
                        .fingerTap(height: 32)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("\(actionWord), \(words)")
            }
        }
        .font(.caption)
        .foregroundStyle(Theme.quiet)
    }
}

/// Where an exchange was, once you moved it: "Moved to <thread>", which opens it, and Undo.
struct MovedRow: View {
    let moved: Message.Moved
    /// The thread's name now; the server's from the move until the list says otherwise.
    let title: String
    let open: () -> Void
    let undo: () -> Void

    var body: some View {
        QuietActionRow(systemImage: "arrow.right", words: Self.words(moved, title: title), open: open, actionWord: "Undo", action: undo)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "Moved to <title>"; several moved at once say how many (bulk move).
    static func words(_ moved: Message.Moved, title: String) -> String {
        moved.batch == true ? "Moved \(moved.count ?? 0) to \(title)" : "Moved to \(title)"
    }
}

/// The row a message's actions leave under it: its follow-up with Cancel.
struct MessageActionRows: View {
    let message: Message
    /// Your side or the agent's.
    var alignment: HorizontalAlignment = .leading
    var cancelFollowUp: () -> Void = {}

    var body: some View {
        if let followUp = message.followUp {
            VStack(alignment: alignment, spacing: 0) {
                QuietActionRow(systemImage: "bell", words: FollowUpLabel.text(followUp.at), actionWord: "Cancel", action: cancelFollowUp)
                    .transition(.opacity)
            }
        }
    }
}
