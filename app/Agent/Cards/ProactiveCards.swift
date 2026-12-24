import SwiftUI

// The proactive cards: what
// the server's own jobs bring you arrives as something to act on, not a paragraph.

// MARK: Decision

/// A decision the server researched: each option with the fact that decides it, and its
/// page when there is one. A tap answers, sent with the question so the agent knows
/// exactly what you picked.
struct DecisionCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let card: Card.Decision
    let context: CardContext

    /// Matched whole against your next message, not by the label inside it
    /// ("No" was found in "Not now").
    private var chosen: String? {
        let next = context.followUp?.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.cardMemory.picked[context.key] ?? card.options.first { next == answer($0) }?.label
    }

    /// What a tap sends: the question with the pick, so the agent knows exactly what you chose.
    private func answer(_ option: Card.Decision.Option) -> String {
        "\(card.question) \(option.label).".trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Card.gap) {
            Text(card.question)
                .font(.system(.body, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                ForEach(card.options, id: \.self) { option(for: $0) }
            }
        }
        .cardSurface()
        .animation(reduceMotion ? nil : Theme.spring, value: chosen)
    }

    private func option(for option: Card.Decision.Option) -> some View {
        let picked = chosen == option.label
        return HStack(alignment: .center, spacing: 4) {
            Button {
                model.cardMemory.picked[context.key] = option.label
                context.send(answer(option))
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(option.label)
                            .font(.system(.body, weight: .semibold))
                        if let detail = option.detail {
                            Text(detail)
                                .font(.subheadline)
                                .foregroundStyle(Theme.quiet)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if picked {
                        DoneMark(done: true).transition(.scale.combined(with: .opacity))
                    }
                }
                .padding(.vertical, 12)
                .padding(.leading, 16)
                .padding(.trailing, option.url == nil ? 16 : 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(chosen != nil || !context.canSend)
            if let url = option.url {
                Button { openURL(url) } label: {
                    Image(systemName: "arrow.up.right")
                        .foregroundStyle(Theme.quiet)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .padding(.trailing, 6)
                .accessibilityLabel("Open \(option.label)")
            }
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .background(Theme.highlight, in: .rect(cornerRadius: Theme.Radius.option))
        .opacity(chosen == nil || picked ? 1 : 0.4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

// MARK: Reminder

/// Something for you to do, on the agent's own list (the server kept
/// it when the card came). The card reads its row from the
/// server's list by the card's id and says where it stands, and can take it back.
struct ReminderCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    let card: Card.Reminder
    var context = CardContext()

    /// Where it stands, by its row on the server's list, else what you last did with it here.
    enum Footer: Equatable {
        /// Kept and open: "In To-dos", Undo.
        case inTodos
        /// Taken back: "Removed", Add.
        case removed
        case done
        case letGo
        /// Nothing known (the list not here yet, or the server let go of it elsewhere): no line.
        case none

        /// `putBack`: an Add still on its way to the server, with no row here to show for it yet. It
        /// reads In To-dos; read as nothing known, Add after Undo took the whole footer away.
        static func of(_ id: String, list: [AgentReminder]?, outcome: ReminderHandover.Outcome?,
                       putBack: @autoclosure () -> Bool) -> Footer {
            if let row = list?.first(where: { $0.id == id }) {
                switch row.state {
                case .open: return .inTodos
                case .done: return .done
                case .letgo: return .letGo
                }
            }
            switch outcome {
            case .removed: return .removed
            case .letGo: return .letGo
            case .done: return .done
            case nil: return putBack() ? .inTodos : .none
            }
        }
    }

    var body: some View {
        let footer = Footer.of(card.id, list: model.agentReminders, outcome: ReminderHandover.outcome(card.id),
                               putBack: ReminderHandover.putsBack(card.id))
        VStack(alignment: .leading, spacing: Theme.Card.dividedGap) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(card.title)
                        .font(.system(.title3, weight: .semibold))
                        .tracking(-0.5)
                    // The time.
                    if let line = Self.when(card.due) {
                        Text(line)
                            .font(.subheadline)
                            .foregroundStyle(Theme.quiet)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: "bell")
                    .font(.system(size: 17, weight: .light))
                    .foregroundStyle(Theme.quiet)
                    .frame(width: Theme.Card.iconColumn)
                    .accessibilityHidden(true)
            }
            if let notes = card.notes {
                Text(notes).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            if footer != .none {
                Rectangle().fill(Theme.line).frame(height: 0.5)
                HStack(spacing: 8) {
                    switch footer {
                    case .inTodos:
                        Text("In To-dos").font(.caption).foregroundStyle(Theme.quiet)
                        Spacer(minLength: 8)
                        footerButton("Undo") { change(.remove) }
                    case .removed:
                        Text("Removed").font(.caption).foregroundStyle(Theme.quiet)
                        Spacer(minLength: 8)
                        footerButton("Add") { change(.reopen(nil)) }
                    case .done:
                        Text("Done").font(.caption).foregroundStyle(Theme.quiet)
                        Spacer(minLength: 8)
                    case .letGo:
                        Text("Let go").font(.caption).foregroundStyle(Theme.quiet)
                        Spacer(minLength: 8)
                    case .none:
                        EmptyView()
                    }
                }
            }
        }
        .multilineTextAlignment(.leading)
        .cardSurface()
        .animation(reduceMotion ? nil : Theme.spring, value: footer)
    }

    private func footerButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(.caption, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(minWidth: 44, alignment: .trailing)
                .footerTap()
        }
        .buttonStyle(PressStyle())
    }

    /// Undo, or Add after it: through the to-dos' outbox, shown at once.
    private func change(_ change: TodoChange) {
        withAnimation(reduceMotion ? nil : Theme.spring) { _ = model.changeTodo(card.id, change) }
    }

    /// "Tonight, 8:00 PM", "Tomorrow", or a weekday with its date and time further out.
    static func when(_ due: String?) -> String? {
        guard let due, let parts = TodoDue.parts(due), let date = TodoDue.calendar().date(from: parts) else { return nil }
        let calendar = Calendar.current
        let timed = parts.hour != nil
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) {
            guard timed else { return "Today" }
            return (parts.hour ?? 0) >= 17 ? "Tonight, \(time)" : "Today, \(time)"
        }
        if calendar.isDateInTomorrow(date) { return timed ? "Tomorrow, \(time)" : "Tomorrow" }
        let day = date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        return timed ? "\(day), \(time)" : day
    }
}

// MARK: Reminder changed

/// The agent changing one of your to-dos: done, moved, renamed or let go. The server
/// applied it to the row once when the card came; the card asks
/// the server what happened (POST reminders/update), says what changed and why, and can take
/// it back and do it again there.
struct ReminderUpdateCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    let card: Card.ReminderUpdate
    var context = CardContext()
    @State private var answer: TodoUpdateAnswer?
    @State private var working = false
    /// The last Undo or Redo didn't reach the server: the footer says so until the next tap.
    @State private var unreached = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Card.dividedGap) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.headline(card, answer))
                        .font(.system(.title3, weight: .semibold))
                        .tracking(-0.5)
                    if let moved = movedLine {
                        Text(moved)
                            .font(.subheadline)
                            .foregroundStyle(Theme.quiet)
                    } else if let why = card.why {
                        Text(why)
                            .font(.subheadline)
                            .foregroundStyle(Theme.quiet)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: systemImage)
                    .font(.system(size: 17, weight: .light))
                    .foregroundStyle(Theme.quiet)
                    .frame(width: Theme.Card.iconColumn)
                    .accessibilityHidden(true)
            }
            // Moved, it reads as the reminder card beside it: the to-do as its
            // title, the new time on the quiet line, and the why where a reminder keeps its notes.
            if movedLine != nil, let why = card.why {
                Text(why).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            if let footer = Self.footer(card.action, answer, now: now, unreached: unreached) {
                Rectangle().fill(Theme.line).frame(height: 0.5)
                HStack(spacing: 8) {
                    Text(footer.words).font(.caption).foregroundStyle(Theme.quiet)
                    Spacer(minLength: 8)
                    if let button = footer.button {
                        footerButton(button) { take(footer.op) }
                            .disabled(working)
                    }
                }
            }
        }
        .multilineTextAlignment(.leading)
        .cardSurface()
        .animation(reduceMotion ? nil : Theme.spring, value: answer)
        .animation(reduceMotion ? nil : Theme.spring, value: unreached)
        // What the server did with it, asked once a run for each card, and once more when its to-do
        // has left the list by no hand of yours.
        .task(id: Asked(card: card, left: left)) {
            if !left, let known = ReminderUpdateAnswers.shared.answers[card] {
                answer = known
                return
            }
            guard let heard = try? await model.client.reminderUpdate(card: card, op: .state) else { return }
            ReminderUpdateAnswers.shared.answers[card] = heard
            answer = heard
        }
    }

    private struct Asked: Hashable {
        let card: Card.ReminderUpdate
        let left: Bool
    }

    /// Where its to-do stands since: its row on the phone's list, what you last did with it here,
    /// else the server's word when it answered.
    private var now: ReminderCard.Footer {
        guard let row = answer?.reminder else { return .none }
        let here = ReminderCard.Footer.of(row.id, list: model.agentReminders, outcome: ReminderHandover.outcome(row.id),
                                          putBack: ReminderHandover.putsBack(row.id))
        return here == .none ? .of(row.id, list: [row], outcome: nil, putBack: false) : here
    }

    /// The list is here without its to-do, and nothing you did says why.
    private var left: Bool {
        guard let id = answer?.reminder?.id, let list = model.agentReminders else { return false }
        return !list.contains { $0.id == id } && ReminderHandover.outcome(id) == nil
    }

    /// Undo or Redo, on the server; the list catches up.
    private func take(_ op: TodoUpdateOp) {
        working = true
        unreached = false
        Task {
            if let heard = try? await model.client.reminderUpdate(card: card, op: op) {
                ReminderUpdateAnswers.shared.answers[card] = heard
                withAnimation(reduceMotion ? nil : Theme.spring) { answer = heard }
            } else {
                unreached = true
            }
            working = false
            await model.refreshTodos()
        }
    }

    /// The footer the server's answer gives: applied, "In To-dos" and Undo ("Done" or "Let go" for
    /// one the agent did or let go); taken back, "Undone" and Redo; nothing it matched, or no answer yet, none.
    /// `now`: where a renamed or moved one stands since. One that's finished says so, with no button:
    /// Undo there gives back only the old name or time, and beside "Let go" it read as bringing the
    /// to-do back. `unreached`: the button didn't get there.
    static func footer(_ action: Card.ReminderUpdate.Action, _ answer: TodoUpdateAnswer?, now: ReminderCard.Footer = .none,
                       unreached: Bool = false) -> (words: String, button: String?, op: TodoUpdateOp)? {
        let missed = unreached ? "Couldn't reach \(Brand.name)." : nil
        let finished: String? = switch (action, now) {
        case (.move, .letGo), (.rename, .letGo): "Let go"
        case (.move, .done), (.rename, .done): "Done"
        case (.move, .removed), (.rename, .removed): "Removed"
        default: nil
        }
        let made = switch action {
        case .complete: "Done"
        case .letgo: "Let go"
        case .move, .rename: "In To-dos"
        }
        return switch answer?.state {
        case .applied: if let finished { (finished, nil, .undo) } else { (missed ?? made, "Undo", .undo) }
        case .undone: (missed ?? "Undone", "Redo", .redo)
        case .notFound, nil: nil
        }
    }

    /// "Done: Call the dentist", "Call the dentist" (moved), "Renamed: Call Dr. Chen", "Let go: Fix
    /// the porch light"; before the server answers, what it does; nothing matched, it says so.
    static func headline(_ card: Card.ReminderUpdate, _ answer: TodoUpdateAnswer?) -> String {
        let words = card.match.isEmpty ? "the to-do" : card.match
        switch answer?.state {
        case .notFound?:
            return "Couldn't find \(card.match.isEmpty ? "it" : card.match) in To-dos."
        case nil:
            return switch card.action {
            case .complete: "Mark done: \(words)"
            case .move: "Move: \(words)" + (when(card.due).map { " to \($0)" } ?? "")
            case .rename: "Rename: \(words)" + (card.title.map { " to \($0)" } ?? "")
            case .letgo: "Let go: \(words)"
            }
        case .applied?, .undone?:
            let title = answer?.reminder?.title ?? (card.action == .rename ? card.title : nil) ?? words
            return switch card.action {
            case .complete: "Done: \(title)"
            case .move: title
            case .rename: "Renamed: \(title)"
            case .letgo: "Let go: \(title)"
            }
        }
    }

    /// A move that went through, on the quiet line under the to-do: "Moved to" and the new time.
    private var movedLine: String? {
        guard card.action == .move, answer?.state == .applied || answer?.state == .undone else { return nil }
        return "Moved" + (Self.when(card.due).map { " to \($0)" } ?? "")
    }

    private var systemImage: String {
        switch card.action {
        case .complete: "checkmark"
        case .move: "calendar"
        case .rename: "pencil"
        case .letgo: "xmark"
        }
    }

    /// The reminder card's words for a time, mid-sentence: "to tomorrow", "to tonight, 8:00 PM".
    static func when(_ due: String?) -> String? {
        guard let when = ReminderCard.when(due) else { return nil }
        for day in ["Today", "Tonight", "Tomorrow"] where when.hasPrefix(day) {
            return day.lowercased() + when.dropFirst(day.count)
        }
        return when
    }

    private func footerButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(.caption, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(minWidth: 44, alignment: .trailing)
                .footerTap()
        }
        .buttonStyle(PressStyle())
    }
}

/// What the server said of each reminder-update card this run, so a deck folding and fanning
/// out asks once.
@MainActor
final class ReminderUpdateAnswers {
    static let shared = ReminderUpdateAnswers()
    var answers: [Card.ReminderUpdate: TodoUpdateAnswer] = [:]
}
