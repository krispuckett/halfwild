import SwiftUI

/// What a card can do in the thread it lives in.
struct CardContext {
    /// The words, and the card they answer.
    var answer: (String, String) -> Void = { _, _ in }
    var canSend = true
    /// For a choice: what you sent next, if it was one of the options.
    var followUp: String?
    /// Message id and card index, for state that must outlive the row.
    var key = ""
    /// When the message came, and the thread it's in: a reminder card goes into Reminders
    /// on sight only while recent, with a link back to this thread.
    var at: Date?
    var threadID: String?

    /// Sends what a tap on the card says, tied to it: cancelled before it goes, the card can be answered again.
    func send(_ text: String) { answer(text, key) }

    func keyed(_ key: String) -> CardContext {
        var copy = self
        copy.key = key
        return copy
    }
}

/// Maps a card to its native view. Unknown types render nothing, and the
/// reply's text never depends on a card being present.
struct CardView: View {
    let card: Card
    var context = CardContext()

    var body: some View {
        switch card {
        case .link(let link): LinkCard(card: link)
        case .choice(let choice): ChoiceCard(card: choice, context: context)
        case .checklist(let checklist): ChecklistCard(card: checklist, context: context)
        case .place(let place): PlaceCard(card: place)
        case .decision(let decision): DecisionCard(card: decision, context: context)
        case .reminder(let reminder): ReminderCard(card: reminder, context: context)
        case .reminderUpdate(let update): ReminderUpdateCard(card: update, context: context)
        case .thread(let thread): ThreadCard(card: thread)
        case .threadUpdate(let update): ThreadUpdateCard(card: update)
        case .unknown: EmptyView()
        }
    }
}

// MARK: Thread

/// A work thread the agent started from a reply: the agent can make new threads in the
/// app. The page card's anatomy: the thread's title, its latest
/// line beneath, and a tap goes there.
struct ThreadCard: View {
    @Environment(AppModel.self) private var model
    let card: Card.ThreadLink

    private var thread: ThreadSummary? { model.threads.first { $0.id == card.id } }

    var body: some View {
        Button {
            model.open(threadID: card.id)
        } label: {
            VStack(alignment: .leading, spacing: Theme.Card.dividedGap) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(thread?.title ?? card.title)
                        .font(.system(.title3, weight: .semibold))
                        .tracking(-0.5)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Image(systemName: "text.bubble")
                        .font(.system(size: 17, weight: .light))
                        .foregroundStyle(Theme.quiet)
                        .frame(width: Theme.Card.iconColumn)
                        .accessibilityHidden(true)
                }
                Rectangle().fill(Theme.line).frame(height: 0.5)
                HStack {
                    Text(meta).font(.caption).foregroundStyle(Theme.quiet).lineLimit(1)
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.right").font(.system(size: 15)).frame(width: Theme.Card.iconColumn)
                        .accessibilityHidden(true)
                }
            }
            .multilineTextAlignment(.leading)
            .cardSurface()
            .contentShape(.rect(cornerRadius: Theme.Radius.card))
        }
        .buttonStyle(PressStyle())
        // Made this turn, so the list may not have it yet.
        .task(id: card.id) { if thread == nil { await model.loadThreads() } }
        .accessibilityLabel("Open the thread \(thread?.title ?? card.title)")
        .accessibilityHint("Goes to the thread")
    }

    private var meta: String {
        guard let thread, !thread.preview.isEmpty else { return "Thread" }
        return thread.preview
    }
}

// MARK: Link

struct LinkCard: View {
    @Environment(\.openURL) private var openURL
    let card: Card.Link

    var body: some View {
        Button { openURL(card.url) } label: {
            VStack(alignment: .leading, spacing: Theme.Card.dividedGap) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(card.title)
                        .font(.system(.title3, weight: .semibold))
                        .tracking(-0.5)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Image(systemName: "link")
                        .font(.system(size: 16, weight: .light))
                        .foregroundStyle(Theme.quiet)
                        .frame(width: Theme.Card.iconColumn)
                        .accessibilityHidden(true)
                }
                if let summary = card.summary {
                    Text(summary)
                        .font(.subheadline)
                        .lineSpacing(3)
                        .foregroundStyle(Theme.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Rectangle().fill(Theme.line).frame(height: 0.5)
                HStack {
                    Text(card.url.host(percentEncoded: false) ?? card.url.absoluteString)
                        .font(.caption).foregroundStyle(Theme.quiet)
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.up.right").font(.system(size: 15)).frame(width: Theme.Card.iconColumn)
                        .accessibilityHidden(true)
                }
            }
            .multilineTextAlignment(.leading)
            .cardSurface()
            .contentShape(.rect(cornerRadius: Theme.Radius.card))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Open \(card.title)")
    }
}

// MARK: Choice

struct ChoiceCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    let card: Card.Choice
    let context: CardContext

    private var chosen: String? {
        model.cardMemory.picked[context.key] ?? context.followUp.flatMap { card.options.contains($0) ? $0 : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Card.gap) {
            // Set as the decision card asks, one way to ask a question with options.
            Text(card.question)
                .font(.system(.body, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                ForEach(card.options, id: \.self) { option in
                    Button {
                        model.cardMemory.picked[context.key] = option
                        context.send(option)
                    } label: {
                        HStack(spacing: 12) {
                            Text(option)
                                .font(.system(.body, weight: .semibold))
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 8)
                            if chosen == option {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 20))
                                    .foregroundStyle(Theme.ink)
                                    .transition(.scale.combined(with: .opacity))
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                        .background(Theme.highlight, in: .rect(cornerRadius: Theme.Radius.option))
                        .contentShape(.rect(cornerRadius: Theme.Radius.option))
                        .opacity(chosen == nil || chosen == option ? 1 : 0.4)
                    }
                    .buttonStyle(PressStyle())
                    .disabled(chosen != nil || !context.canSend)
                    .accessibilityAddTraits(chosen == option ? .isSelected : [])
                }
            }
        }
        .cardSurface()
        .animation(reduceMotion ? nil : Theme.spring, value: chosen)
    }
}

// MARK: Checklist

struct ChecklistCard: View {
    @Environment(AppModel.self) private var model
    let card: Card.Checklist
    let context: CardContext

    /// The rows ticked, by their place: the same words can be there twice.
    private var checked: Set<Int> { model.cardMemory.ticks(context.key, items: card.items) }
    private var sent: Bool { model.cardMemory.sent.contains(context.key) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Card.dividedGap) {
            Text(card.title).font(.system(.title3, weight: .semibold)).tracking(-0.5)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(card.items.enumerated()), id: \.offset) { row, item in
                    let ticked = checked.contains(row)
                    Button {
                        model.cardMemory.ticked[context.key] = checked.symmetricDifference([row])
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 20))
                                .foregroundStyle(ticked ? Theme.accent : Theme.quiet)
                                .contentTransition(.symbolEffect(.replace))
                            Text(item)
                                .font(.body)
                                .foregroundStyle(ticked ? Theme.quiet : Theme.ink)
                                .strikethrough(ticked, color: Theme.quiet)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        // Two rows of two lines each ran together into one paragraph.
                        .padding(.vertical, 6)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(sent)
                    .accessibilityAddTraits(ticked ? .isSelected : [])
                }
            }
            // The house's footer: what's checked in quiet words, and Send in the
            // footer's ink, quiet until there's something to send. It was an ink slab.
            Rectangle().fill(Theme.line).frame(height: 0.5)
            HStack(spacing: 8) {
                Text(sent ? "Sent" : checked.isEmpty ? "Nothing checked" : "\(checked.count) checked")
                    .font(.caption)
                    .foregroundStyle(Theme.quiet)
                Spacer(minLength: 8)
                if !sent {
                    FooterWord("Send") {
                        let lines = checked.sorted().map { "- \(card.items[$0])" }
                        context.send("\(card.title), checked:\n" + lines.joined(separator: "\n"))
                        model.cardMemory.sent.insert(context.key)
                    }
                    .disabled(checked.isEmpty || !context.canSend)
                }
            }
        }
        .cardSurface()
    }
}

// MARK: Place

struct PlaceCard: View {
    @Environment(\.openURL) private var openURL
    let card: Card.Place

    var body: some View {
        Button { if let url = mapsURL { openURL(url) } } label: {
            VStack(alignment: .leading, spacing: Theme.Card.dividedGap) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(card.name)
                            .font(.system(.title3, weight: .semibold))
                            .tracking(-0.5)
                        Text(card.address)
                            .font(.subheadline)
                            .foregroundStyle(Theme.quiet)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Image(systemName: "mappin.and.ellipse")
                        .font(.system(size: 17, weight: .light))
                        .foregroundStyle(Theme.quiet)
                        .frame(width: Theme.Card.iconColumn)
                        .accessibilityHidden(true)
                }
                if let note = card.note {
                    Text(note).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                }
                Rectangle().fill(Theme.line).frame(height: 0.5)
                HStack {
                    Text("Open in Maps").font(.caption).foregroundStyle(Theme.quiet)
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.up.right").font(.system(size: 15)).frame(width: Theme.Card.iconColumn)
                        .accessibilityHidden(true)
                }
            }
            .multilineTextAlignment(.leading)
            .cardSurface()
            .contentShape(.rect(cornerRadius: Theme.Radius.card))
        }
        .buttonStyle(PressStyle())
        .contextMenu {
            if let url = card.url {
                Button("Open website", systemImage: "safari") { openURL(url) }
            }
        }
        .accessibilityLabel("\(card.name), \(card.address). Opens Maps.")
    }

    private var mapsURL: URL? {
        var components = URLComponents(string: "https://maps.apple.com/")
        components?.queryItems = [URLQueryItem(name: "q", value: card.name),
                                  URLQueryItem(name: "address", value: card.address)]
        return components?.url
    }
}

