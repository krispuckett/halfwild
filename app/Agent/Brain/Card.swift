import Foundation
import os

/// The model-authored card types from the contract. The server validates cards
/// before they reach the phone; the app checks again and turns anything
/// malformed or unfamiliar into `.unknown`, which renders nothing. Each one dropped
/// leaves one line in the log (category "cards"), naming its type.
enum Card: Hashable, Sendable {
    /// A work thread the agent started from a reply; the server made it before the
    /// card arrived, so it always has an id.
    struct ThreadLink: Hashable, Sendable { let id: String; let title: String }
    /// A work thread the agent renamed, pinned or archived; the server applied it before
    /// the card arrived. `thread` is its name now. Only what changed is set: `title` and `from`
    /// for a rename (the new name and the old one), and what `pinned` and `archived` became.
    struct ThreadUpdate: Hashable, Sendable {
        let id: String
        let thread: String
        var title: String? = nil
        var from: String? = nil
        var pinned: Bool? = nil
        var archived: Bool? = nil

        var renamed: Bool { title != nil && from != nil }

        /// "Renamed to Read Next", "Pinned Read Next", "Archived Slow Saturday"; more than one
        /// change reads as one line: "Renamed to Read Next and pinned".
        var line: String {
            var changes: [String] = []
            if renamed, let title { changes.append("renamed to \(title)") }
            if let archived { changes.append(archived ? "archived" : "unarchived") }
            if let pinned { changes.append(pinned ? "pinned" : "unpinned") }
            guard let first = changes.first else { return thread }
            var line = first.prefix(1).uppercased() + first.dropFirst()
            if !renamed { line += " \(thread)" }
            for change in changes.dropFirst() { line += " and \(change)" }
            return line
        }

        /// The thread as it was before: every change taken back (Undo).
        func isUndone(in thread: ThreadSummary) -> Bool {
            (!renamed || thread.title == from) && (pinned.map { thread.isPinned != $0 } ?? true)
                && (archived.map { thread.isArchived != $0 } ?? true)
        }

        /// The thread as the card says: every change still there.
        func isApplied(in thread: ThreadSummary) -> Bool {
            (!renamed || thread.title == title) && (pinned.map { thread.isPinned == $0 } ?? true)
                && (archived.map { thread.isArchived == $0 } ?? true)
        }
    }
    /// A link. `price` as the listing shows it, `image` its photo, `site` the store's name,
    /// for the gallery's cards.
    struct Link: Hashable, Sendable {
        let url: URL
        let title: String
        let summary: String?
        var price: String? = nil
        var image: URL? = nil
        var site: String? = nil
    }
    struct Choice: Hashable, Sendable { let question: String; let options: [String] }
    struct Checklist: Hashable, Sendable { let title: String; let items: [String] }
    struct Place: Hashable, Sendable { let name: String; let address: String; let note: String?; let url: URL? }
    /// A decision the server looked into: each option with the fact that decides it; a tap
    /// answers.
    struct Decision: Hashable, Sendable {
        struct Option: Hashable, Sendable { let label: String; let detail: String?; let url: URL? }
        let question: String
        let options: [Option]
    }
    /// Something for you to do, on the server's to-do list. `id` is how it is never added
    /// twice; `due` is your local time, a bare date meaning the day.
    struct Reminder: Hashable, Sendable {
        let id: String
        let title: String
        var due: String?
        let notes: String?
        /// Optional: `moment` when it comes up, `why` in plain words, `caught` when your server
        /// caught it from something said (its Undo removes it), `acting` when the agent does it itself.
        var moment: ReminderMoment? = nil
        var why: String? = nil
        var caught = false
        var acting = false
        var threadId: String? = nil
    }
    /// The agent changing one of your reminders (it manages the list with you).
    /// Applied by the phone on its own, like a reminder card. `match` is words from the
    /// reminder's title; `id`, when the agent made it, is its own reminder id. `due` is your
    /// local time for a move (a bare date meaning the day); `title` the new words for a rename.
    /// `letgo`: the reminder was let go; the server applied it to the row, and the card says so.
    struct ReminderUpdate: Hashable, Sendable {
        enum Action: String, Hashable, Sendable { case complete, move, rename, letgo }
        let match: String
        let id: String?
        let action: Action
        var due: String? = nil
        var title: String? = nil
        var why: String? = nil
    }

    case link(Link)
    case choice(Choice)
    case checklist(Checklist)
    case place(Place)
    case decision(Decision)
    case reminder(Reminder)
    case reminderUpdate(ReminderUpdate)
    case thread(ThreadLink)
    case threadUpdate(ThreadUpdate)
    // Seam: `approval` (server-authored, phase 2) decodes as unknown until it is built.
    case unknown(type: String)

    var isRenderable: Bool {
        if case .unknown = self { return false }
        return true
    }
}

extension Card: Codable {
    private enum Key: String, CodingKey {
        case type, path, url, title, summary, question, options, items, name, address, note, source
        case price, image, site
        case id, due, notes, why, match, action, at
        case moment, caught, acting, threadId
        case thread, from, pinned, archived
    }

    /// A decision option on the wire: a label, and maybe its deciding fact and page.
    private struct OptionWire: Codable {
        let label: String
        let detail: String?
        let url: String?
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let type = (try? c.decode(String.self, forKey: .type)) ?? ""
        if let card = Card.parse(type: type, c) {
            self = card
        } else {
            Card.logDropped(type: type)
            self = .unknown(type: type)
        }
    }

    private static let log = Logger(subsystem: Brand.appID, category: "cards")

    /// One line, so a card that never shows can be found in the log (Xcode's console, or
    /// Console.app filtered to the category "cards"). A new card type needs a case in `parse`
    /// below and one in `CardView` (CardViews.swift).
    private static func logDropped(type: String) {
        log.notice("Dropped a card of type \"\(type, privacy: .public)\": Card.parse has no case for that type, or a required field is missing or not valid (see Cards in CONTRACT.md).")
    }

    private static func parse(type: String, _ c: KeyedDecodingContainer<Key>) -> Card? {
        func string(_ key: Key) -> String? {
            guard let value = try? c.decode(String.self, forKey: key) else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        func webURL(_ key: Key) -> URL? {
            guard let raw = string(key), let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
            return url
        }

        switch type {
        case "thread":
            guard let id = string(.id), let title = string(.title) else { return nil }
            return .thread(ThreadLink(id: id, title: title))
        case "thread-update":
            // Only once the server has applied it (it has an id), and only with something changed.
            // A rename needs both names, or Undo couldn't put it back.
            guard let id = string(.id), let thread = string(.thread) else { return nil }
            let title = string(.title), from = string(.from)
            let renamed = title != nil && from != nil
            let pinned = try? c.decodeIfPresent(Bool.self, forKey: .pinned)
            let archived = try? c.decodeIfPresent(Bool.self, forKey: .archived)
            guard renamed || pinned != nil || archived != nil else { return nil }
            return .threadUpdate(ThreadUpdate(id: id, thread: thread, title: renamed ? title : nil, from: renamed ? from : nil,
                                              pinned: pinned, archived: archived))
        case "link":
            guard let url = webURL(.url), let title = string(.title) else { return nil }
            return .link(Link(url: url, title: title, summary: string(.summary), price: string(.price),
                              image: webURL(.image), site: string(.site)))
        case "choice":
            guard let question = string(.question),
                  let options = try? c.decode([String].self, forKey: .options),
                  (2...5).contains(options.count) else { return nil }
            return .choice(Choice(question: question, options: options))
        case "checklist":
            guard let title = string(.title) else { return nil }
            let items = (try? c.decode([String].self, forKey: .items)) ?? []
            guard !items.isEmpty else { return nil }
            return .checklist(Checklist(title: title, items: items))
        case "place":
            guard let name = string(.name), let address = string(.address) else { return nil }
            // A present but non-http url drops the card, per the contract.
            if c.contains(.url), webURL(.url) == nil { return nil }
            return .place(Place(name: name, address: address, note: string(.note), url: webURL(.url)))
        case "decision":
            guard let question = string(.question),
                  let wires = try? c.decode([OptionWire].self, forKey: .options) else { return nil }
            let options = wires.compactMap { wire -> Decision.Option? in
                let label = wire.label.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !label.isEmpty else { return nil }
                let url = wire.url.flatMap(URL.init(string:)).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
                return Decision.Option(label: label, detail: wire.detail?.trimmingCharacters(in: .whitespacesAndNewlines), url: url)
            }
            guard (2...4).contains(options.count) else { return nil }
            return .decision(Decision(question: question, options: options))
        case "reminder":
            guard let id = string(.id), let title = string(.title) else { return nil }
            return .reminder(Reminder(id: id, title: title, due: string(.due), notes: string(.notes),
                                      moment: try? c.decodeIfPresent(ReminderMoment.self, forKey: .moment),
                                      why: string(.why),
                                      caught: (try? c.decodeIfPresent(Bool.self, forKey: .caught)) ?? false,
                                      acting: (try? c.decodeIfPresent(Bool.self, forKey: .acting)) ?? false,
                                      threadId: string(.threadId)))
        case "reminder-update":
            // Tolerant of case and of a model saying "done"; a move needs a when, a rename
            // new words, and each needs something to find the reminder by.
            let action: ReminderUpdate.Action? = switch string(.action)?.lowercased() {
            case "complete", "completed", "done": .complete
            case "move", "reschedule": .move
            case "rename": .rename
            case "letgo", "let-go", "let go": .letgo
            default: nil
            }
            guard let action else { return nil }
            let match = string(.match) ?? ""
            let id = string(.id)
            guard !match.isEmpty || id != nil else { return nil }
            let due = string(.due)
            let title = string(.title)
            if action == .move, due == nil { return nil }
            if action == .rename, title == nil { return nil }
            return .reminderUpdate(ReminderUpdate(match: match, id: id, action: action, due: due, title: title,
                                                  why: string(.why)))
        default:
            return nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .link(let v):
            try c.encode("link", forKey: .type); try c.encode(v.url.absoluteString, forKey: .url)
            try c.encode(v.title, forKey: .title); try c.encodeIfPresent(v.summary, forKey: .summary)
            try c.encodeIfPresent(v.price, forKey: .price); try c.encodeIfPresent(v.image?.absoluteString, forKey: .image)
            try c.encodeIfPresent(v.site, forKey: .site)
        case .choice(let v):
            try c.encode("choice", forKey: .type); try c.encode(v.question, forKey: .question)
            try c.encode(v.options, forKey: .options)
        case .checklist(let v):
            try c.encode("checklist", forKey: .type); try c.encode(v.title, forKey: .title)
            try c.encode(v.items, forKey: .items)
        case .place(let v):
            try c.encode("place", forKey: .type); try c.encode(v.name, forKey: .name)
            try c.encode(v.address, forKey: .address); try c.encodeIfPresent(v.note, forKey: .note)
            try c.encodeIfPresent(v.url?.absoluteString, forKey: .url)
        case .decision(let v):
            try c.encode("decision", forKey: .type); try c.encode(v.question, forKey: .question)
            try c.encode(v.options.map { OptionWire(label: $0.label, detail: $0.detail, url: $0.url?.absoluteString) }, forKey: .options)
        case .reminder(let v):
            try c.encode("reminder", forKey: .type); try c.encode(v.id, forKey: .id); try c.encode(v.title, forKey: .title)
            try c.encodeIfPresent(v.due, forKey: .due); try c.encodeIfPresent(v.notes, forKey: .notes)
            try c.encodeIfPresent(v.moment, forKey: .moment); try c.encodeIfPresent(v.why, forKey: .why)
            if v.caught { try c.encode(true, forKey: .caught) }
            if v.acting { try c.encode(true, forKey: .acting) }
            try c.encodeIfPresent(v.threadId, forKey: .threadId)
        case .reminderUpdate(let v):
            try c.encode("reminder-update", forKey: .type); try c.encode(v.match, forKey: .match)
            try c.encode(v.id ?? "", forKey: .id); try c.encode(v.action.rawValue, forKey: .action)
            try c.encodeIfPresent(v.due, forKey: .due); try c.encodeIfPresent(v.title, forKey: .title)
            try c.encodeIfPresent(v.why, forKey: .why)
        case .thread(let v):
            try c.encode("thread", forKey: .type); try c.encode(v.id, forKey: .id); try c.encode(v.title, forKey: .title)
        case .threadUpdate(let v):
            try c.encode("thread-update", forKey: .type); try c.encode(v.id, forKey: .id); try c.encode(v.thread, forKey: .thread)
            try c.encodeIfPresent(v.title, forKey: .title); try c.encodeIfPresent(v.from, forKey: .from)
            try c.encodeIfPresent(v.pinned, forKey: .pinned); try c.encodeIfPresent(v.archived, forKey: .archived)
        case .unknown(let type):
            try c.encode(type, forKey: .type)
        }
    }
}
