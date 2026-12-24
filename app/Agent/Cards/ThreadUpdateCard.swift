import SwiftUI

// MARK: Thread changed

/// A work thread the agent renamed, pinned or archived. The server already did it, with
/// the phone closed or open, so the card is one quiet line saying what changed, and Undo puts
/// it back through the same call the thread list's own Rename, Pin and Archive use.
struct ThreadUpdateCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    let card: Card.ThreadUpdate
    @State private var undoing = false
    /// The thread list has been read since the card showed. Until then a list from before the
    /// change would look like it had been undone.
    @State private var current = false
    /// Cards that have fetched the thread list this run. One whose change was since
    /// undone never matches the list, and fetched it again every time it came into view. Keyed
    /// by the whole card: its id is the thread's, shared by every change to that thread.
    private static var fetched: Set<Card.ThreadUpdate> = []

    private var thread: ThreadSummary? { model.threads.first { $0.id == card.id } }
    /// Read from the thread list, so it holds across launches and after an Undo.
    private var undone: Bool { current && (thread.map(card.isUndone(in:)) ?? false) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 15))
                .foregroundStyle(Theme.quiet)
                .frame(width: Theme.Card.iconColumn)
                .accessibilityHidden(true)
            Text(card.line)
                .font(.system(.body, weight: .medium))
                .foregroundStyle(undone ? Theme.quiet : Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if undone {
                Text("Undone")
                    .font(.caption)
                    .foregroundStyle(Theme.quiet)
                    .transition(.opacity)
            } else {
                Button {
                    Task { await undo() }
                } label: {
                    Text("Undo")
                        .font(.system(.caption, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .frame(minWidth: 44, minHeight: 36, alignment: .trailing)
                        .fingerTap(height: 36)
                }
                .buttonStyle(PressStyle())
                .disabled(undoing)
                .transition(.opacity)
            }
        }
        .multilineTextAlignment(.leading)
        .cardSurface()
        .animation(reduceMotion ? nil : Theme.spring, value: undone)
        // Seen before the list caught up (a reply streaming in, or stored while the app was
        // away): fetch it, so the thread list and this thread's title say what the server did.
        .task(id: card.id) {
            if let thread, card.isApplied(in: thread) { current = true; return }
            if Self.fetched.insert(card).inserted { await model.loadThreads() }
            current = true
        }
    }

    private var systemImage: String {
        if card.renamed { return "pencil" }
        if let archived = card.archived { return archived ? "archivebox" : "tray.and.arrow.up" }
        return card.pinned == false ? "pin.slash" : "pin"
    }

    private func undo() async {
        undoing = true
        defer { undoing = false }
        await Self.undo(card, in: model)
    }

    /// Each change taken back; the list's own rows update as each call answers.
    static func undo(_ card: Card.ThreadUpdate, in model: AppModel) async {
        if !model.threads.contains(where: { $0.id == card.id }) { await model.loadThreads() }
        guard let thread = model.threads.first(where: { $0.id == card.id }) else { return }
        if let from = card.from, card.renamed { await model.rename(thread, to: from) }
        if let pinned = card.pinned { await model.setPinned(thread, !pinned) }
        if let archived = card.archived { await model.setArchived(thread, !archived) }
    }
}
