import SwiftUI
import UserNotifications

/// A reminder from your agent, as its push carries it: the
/// reminder's id, its words, where it came from, when, its thread, and its next moments.
struct ReminderNote: Equatable, Sendable {
    let id: String
    let title: String
    var why: String? = nil
    var moment: ReminderMoment? = nil
    /// The server's own words for the moment ("Today 3:00 PM", "Arriving home"), when it sends them.
    var dueLabel: String? = nil
    var threadId: String? = nil
    var later: [ReminderLater] = []

    /// Nil without an id; the title is the push's, else the alert's words.
    init?(_ userInfo: [AnyHashable: Any], body: String) {
        func string(_ key: String) -> String? {
            (userInfo[key] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        guard let id = string("reminderId") else { return nil }
        let words = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let title = string("title") ?? (words.isEmpty ? nil : words) else { return nil }
        let moment = ReminderMoment(payload: userInfo["moment"])
        self.init(id: id, title: title, why: string("why"), moment: moment, dueLabel: string("dueLabel"),
                  threadId: string("threadId"), later: ReminderLater.list(userInfo["later"], pinged: moment?.date))
    }

    init(id: String, title: String, why: String? = nil, moment: ReminderMoment? = nil, dueLabel: String? = nil,
         threadId: String? = nil, later: [ReminderLater] = []) {
        self.id = id
        self.title = title
        self.why = why
        self.moment = moment
        self.dueLabel = dueLabel
        self.threadId = threadId
        self.later = later
    }

    var when: String? { dueLabel ?? moment?.words() }
}

/// What the view's choices do, and how it goes: the server, from the extension itself.
@MainActor
@Observable
final class ReminderNoteModel {
    enum Phase: Equatable {
        case open
        case done
        /// Moved, to this label's moment.
        case moved(String)
        case failed
    }

    private(set) var note: ReminderNote?
    private(set) var phase = Phase.open
    private(set) var working = false
    /// Done or Later, on the server; true when it took it.
    var answer: (ReminderNote, ReminderLater?) async -> Bool = ReminderNoteModel.live
    /// Called a moment after a choice lands, so the check or the new moment is seen first.
    var finished: () -> Void = {}

    func show(_ note: ReminderNote) {
        self.note = note
        self.note?.later = ReminderLater.ahead(note.later, pinged: note.moment?.date)
        phase = .open
    }

    func done() { choose(nil) }

    func later(_ next: ReminderLater) { choose(next) }

    private func choose(_ next: ReminderLater?) {
        guard let note, !working, phase == .open || phase == .failed else { return }
        working = true
        // The check fills at once; the server's answer follows.
        if next == nil { phase = .done }
        Task {
            let ok = await answer(note, next)
            working = false
            guard ok else {
                phase = .failed
                return
            }
            if let next { phase = .moved(next.label) }
            try? await Task.sleep(for: .seconds(0.9))
            finished()
        }
    }

    /// The paired server, as the app shared it.
    static func live(_ note: ReminderNote, _ next: ReminderLater?) async -> Bool {
        guard let client = LiveBrainClient.sharedPairing() else { return false }
        do {
            if let next {
                _ = try await client.reminderLater(id: note.id, moment: next.moment)
            } else {
                _ = try await client.reminderDone(id: note.id)
            }
            return true
        } catch {
            return false
        }
    }
}

/// The long-press view: the To-dos row grown up. The check and the words, when, and
/// where it came from; then Done and the next moments, a row each, its symbol under the check and its
/// words under the title. Reply is the system's, under the view.
struct ReminderNoteView: View {
    let model: ReminderNoteModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 21
    @ScaledMetric(relativeTo: .largeTitle) private var largeColumn: CGFloat = 42

    private var isDone: Bool { model.phase == .done }

    var body: some View {
        if let note = model.note {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Button(action: model.done) {
                        DoneMark(done: isDone, font: .title2)
                            .frame(width: column, height: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 7 }
                    .accessibilityLabel("Done")
                    VStack(alignment: .leading, spacing: 5) {
                        StruckText(text: note.title, progress: isDone ? 1 : 0,
                                   font: .system(size: titleSize, weight: .semibold))
                        if let when = when(note) {
                            Text(when)
                                .font(.system(.subheadline, weight: .medium))
                                .foregroundStyle(Theme.quiet)
                                .contentTransition(.opacity)
                        }
                        if let why = note.why {
                            Text(why)
                                .font(.subheadline)
                                .foregroundStyle(Theme.quiet)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 2)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    row("Done", systemImage: "checkmark", strong: true, action: model.done)
                        .disabled(model.working || model.phase != .open && model.phase != .failed)
                    ForEach(note.later, id: \.self) { choice in
                        row(choice.label, systemImage: choice.moment.symbol(), strong: model.phase == .moved(choice.label)) {
                            model.later(choice)
                        }
                        .disabled(model.working || isDone)
                        .accessibilityLabel("Later: \(choice.label)")
                    }
                    if model.phase == .failed {
                        Label("Couldn't reach \(Brand.name).", systemImage: "exclamationmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(Theme.failure)
                            .padding(.top, 4)
                    }
                }
                // The last row's own air stands in for some of the card's.
                .padding(.bottom, -8)
            }
            .padding(Theme.Card.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(reduceMotion ? nil : DoneMark.animation, value: model.phase)
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.7), trigger: isDone)
        }
    }

    /// The moment, or where Later moved it.
    private func when(_ note: ReminderNote) -> String? {
        if case .moved(let label) = model.phase { return label }
        return note.when
    }

    /// The check's column: the rows' symbols sit in it. It grows with them at the largest text sizes, where
    /// they stood on the words.
    private var column: CGFloat { dynamicTypeSize.isAccessibilitySize ? largeColumn : 36 }

    private func row(_ label: String, systemImage: String, strong: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 0) {
                Image(systemName: systemImage)
                    .foregroundStyle(strong ? Theme.ink : Theme.quiet)
                    .frame(width: column, alignment: .leading)
                    .accessibilityHidden(true)
                Text(label)
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 0)
            }
            .font(.system(.body, weight: strong ? .semibold : .regular))
            // Two lines to a choice there: air between it and the next.
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 8 : 0)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}
