import CryptoKit
import Foundation
import os
import Synchronization

// Types mirror the contract (CONTRACT.md).
// Where the contract is silent, the assumption is marked ASSUMPTION
// so the server's side can confirm or correct it.

/// A list from the server read one row at a time: a row that doesn't decode is left out and
/// logged with its decoding error, and the rest of the list still shows.
enum LossyRows {
    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "agent", category: "decode")

    /// Reads past one row without looking at it.
    private struct Skip: Decodable {
        init(from decoder: Decoder) throws {}
    }

    /// The rows under `key`, each read on its own. The list itself must be there.
    static func decode<Row: Decodable, Key: CodingKey>(_ type: Row.Type, in container: KeyedDecodingContainer<Key>,
                                                       forKey key: Key) throws -> [Row] {
        var rows = try container.nestedUnkeyedContainer(forKey: key)
        var kept: [Row] = []
        while !rows.isAtEnd {
            let index = rows.currentIndex
            do {
                kept.append(try rows.decode(Row.self))
                continue
            } catch {
                log.error("Left out \(String(describing: Row.self), privacy: .public) \(index): \(String(describing: error), privacy: .public)")
            }
            // A failed row stays where it was: step past it (a null row with decodeNil).
            if (try? rows.decodeNil()) != true { _ = try? rows.decode(Skip.self) }
            if rows.currentIndex == index { break }
        }
        return kept
    }
}

struct Health: Codable, Sendable {
    let ok: Bool
    let name: String
    let model: String
    let now: Date
    /// The features past the core this server answers (Features); nil from a server that
    /// sends no list.
    var features: [String]? = nil
    /// Which agent answers and whether it can right now, and the Mac it runs on; nil from a
    /// server that doesn't say.
    var agent: AgentInfo? = nil
    var mac: MacInfo? = nil
}

extension Health {
    /// `agent` and `mac` are each read on their own, so one the app can't read never fails health.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        name = try c.decode(String.self, forKey: .name)
        model = try c.decode(String.self, forKey: .model)
        now = try c.decode(Date.self, forKey: .now)
        features = try c.decodeIfPresent([String].self, forKey: .features)
        agent = try? c.decodeIfPresent(AgentInfo.self, forKey: .agent)
        mac = try? c.decodeIfPresent(MacInfo.self, forKey: .mac)
    }
}

/// The agent behind the server (CONTRACT.md, Health): the same shape in health and in the
/// `agent` event of a connection.
struct AgentInfo: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case checking, ready, problem }
    struct Problem: Codable, Equatable, Sendable {
        var code: String?
        let message: String
    }

    /// `codex`, `claude` and the rest. Only `label` is shown, so a new one needs no change here.
    var id = ""
    /// Its name for a person.
    let label: String
    /// Anything the app doesn't know reads as ready.
    var state = State.ready
    var problem: Problem?
    /// `look` or `full`, and the folder's own name: only for an agent in a folder.
    var access: String?
    var folder: String?
}

extension AgentInfo {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.decode(String.self, forKey: .label)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        state = (try? c.decodeIfPresent(String.self, forKey: .state)).flatMap(State.init) ?? .ready
        problem = try? c.decodeIfPresent(Problem.self, forKey: .problem)
        access = try? c.decodeIfPresent(String.self, forKey: .access)
        folder = try? c.decodeIfPresent(String.self, forKey: .folder)
    }
}

/// The Mac the server runs on: its name, and the command to type there.
struct MacInfo: Codable, Equatable, Sendable {
    let name: String
    var command: String?

    static func keptCommand(for host: String, in defaults: UserDefaults) -> String? { defaults.string(forKey: "mac.command." + host) }

    func keepCommand(for host: String, in defaults: UserDefaults) {
        if let command { defaults.set(command, forKey: "mac.command." + host) }
    }
}

// MARK: Threads

struct ThreadSummary: Codable, Identifiable, Hashable, Sendable {
    /// What the server calls a thread until its first message names it (CONTRACT.md, Threads).
    /// The server's copy of these words is `UNNAMED` in store.ts, so change both.
    static let unnamed = "New thread"

    /// `home` is the main thread (id "messages"); every other thread is `work`. An unknown kind
    /// reads as `work`, so one odd row never breaks the whole list.
    enum Kind: String, Codable, Sendable {
        case home, work
        init(from decoder: Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .work
        }
    }

    let id: String
    let kind: Kind
    var title: String
    var updatedAt: Date
    var preview: String
    var unread: Int
    var pinned: Bool?
    // ASSUMPTION: archived threads come back in the list with this flag set.
    var archived: Bool?

    var isPinned: Bool { pinned ?? false }
    var isArchived: Bool { archived ?? false }
    var isMessages: Bool { kind == .home }
}

struct ThreadList: Codable, Sendable {
    let threads: [ThreadSummary]
}

extension ThreadList {
    /// One odd thread row is left out (LossyRows), never the whole list.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        threads = try LossyRows.decode(ThreadSummary.self, in: c, forKey: .threads)
    }
}

/// Your tapback on a message, or null to take it back.
struct ReactionRequest: Codable, Sendable {
    let reaction: String?

    /// null is sent, never left out: leaving it out would read as no change.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(reaction, forKey: .reaction)
    }
}

struct NewThreadRequest: Codable, Sendable {
    var title: String?
}

struct ThreadPatch: Codable, Sendable {
    var title: String?
    var pinned: Bool?
    var archived: Bool?
}

// MARK: Messages

struct Message: Codable, Identifiable, Hashable, Sendable {
    /// The Agent SDK's names read the same: `user` is the person, `assistant` the agent. Any other
    /// role leaves the message out of its page (LossyRows).
    enum Role: String, Codable, Sendable {
        case person, agent
        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            switch raw {
            case "person", "user": self = .person
            case "agent", "assistant": self = .agent
            default:
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown role \(raw)"))
            }
        }
    }
    /// How a message came in. `system`: the server wrote it on its own. `messages`: copied into a
    /// work thread from the main thread. An unknown value reads as `app`, so one odd row never
    /// breaks a whole page.
    enum Via: String, Codable, Sendable {
        case app, system, messages
        init(from decoder: Decoder) throws {
            self = Via(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .app
        }
    }

    let id: String
    let role: Role
    let via: Via
    let at: Date
    var text: String?
    var markdown: String?
    var images: [String]?
    var cards: [Card]?
    /// App turns the server stored with the steps they took.
    var steps: [StoredStep]?
    var durationMs: Int?
    /// A voice memo's audio, by its /app/v1/attachments path.
    var audio: String?
    /// The other side's tapback on it: yours on a reply, the agent's on one of
    /// your messages. One of Reaction's names, the iMessage six.
    var reaction: String?
    /// Replies you might send next, written by the agent with the reply.
    var suggestions: [String]?
    /// Work threads branched off this message.
    var branches: [Branch]?
    /// On a branch's first message: the thread it was branched from.
    var branchedFrom: Branch?
    /// A voice memo's subjects in one line, written by the server after it lands.
    var gist: String?
    /// A voice memo's length, for memos recorded in the app.
    var audioSeconds: Double?
    /// On your message: the one you were replying to, as iMessage shows a reply.
    var quote: MessageQuote?
    /// The long-press actions. `moved`: this row only marks where an exchange was before
    /// you moved it to another thread, "Moved to <title>", with no words of its own. `movedFrom`:
    /// on a moved message, where it came from. `followUp`: the follow-up booked on it.
    /// `followUpOf`: on a follow-up's answer, the message it came back to.
    var moved: Moved?
    var movedFrom: Branch?
    var followUp: FollowUp?
    var followUpOf: String?

    struct Branch: Codable, Hashable, Sendable {
        let threadId: String
        let title: String
    }

    /// Where an exchange went, and how many messages went with it. `batch`: several moved at
    /// once (bulk move), so the row says how many.
    struct Moved: Codable, Hashable, Sendable {
        let threadId: String
        let title: String
        var count: Int?
        var batch: Bool?
    }

    /// A follow-up turn the server runs on a message at a natural moment.
    struct FollowUp: Codable, Hashable, Sendable {
        let id: String
        let at: Date
    }

    /// Markdown for app turns, plain text for others. Both render.
    var body: String { markdown ?? text ?? "" }

    /// The agent's without anything just sent: a follow-up's answer, or a message the server wrote on its
    /// own. Never the reply to the message before it.
    var saidByItself: Bool { role == .agent && (followUpOf != nil || via == .system) }

    /// The type of a card the app can't show, when the reply holds nothing else: said in its place,
    /// where the agent's name stood over an empty space.
    var onlyUnknownCard: String? {
        guard body.isEmpty, images?.isEmpty != false, audio == nil, let cards, !cards.contains(where: \.isRenderable) else { return nil }
        return cards.lazy.compactMap { if case .unknown(let type) = $0 { type } else { nil } }.first
    }

    /// The same message under the id the server gave it.
    func withID(_ newID: String) -> Message {
        Message(id: newID, role: role, via: via, at: at, text: text, markdown: markdown, images: images,
                cards: cards, steps: steps, durationMs: durationMs, audio: audio,
                reaction: reaction, suggestions: suggestions, branches: branches, branchedFrom: branchedFrom,
                gist: gist, audioSeconds: audioSeconds, quote: quote, moved: moved, movedFrom: movedFrom,
                followUp: followUp, followUpOf: followUpOf)
    }

    /// The server has stored it, so it can be reacted to, branched from or replied to.
    var isStored: Bool { !id.hasPrefix("pending-") && !id.hasPrefix("local-") }
}

/// The message you're replying to: its id, whose it was, and its first words in
/// plain text. Sent with your message (the server keeps it only when the id is in the same
/// thread) and read back on it.
struct MessageQuote: Codable, Hashable, Sendable {
    let id: String
    let role: Message.Role
    let excerpt: String
    /// A few words you selected in the message and asked about (Ask About a Passage):
    /// `excerpt` is those words rather than the message's opening. Sent and read back as
    /// `{id, role, excerpt, passage: true}`.
    var passage: Bool? = nil

    var isPassage: Bool { passage == true }

    /// A reminder quoted by a Reply from its notification: "reminder:<id>".
    static let reminderPrefix = "reminder:"

    static func reminderID(_ quote: MessageQuote) -> String? {
        guard quote.id.hasPrefix(reminderPrefix) else { return nil }
        let id = String(quote.id.dropFirst(reminderPrefix.count))
        return id.isEmpty ? nil : id
    }
    /// Held to what the server keeps of one, so your bubble reads the same after a refresh.
    static let passageLimit = 1000

    /// Words you selected in a message, as Ask puts them over the field: one line of
    /// them, held to what the server keeps.
    static func passage(_ words: String, in message: Message) -> MessageQuote {
        var words = words.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if words.count > passageLimit {
            words = String(words.prefix(passageLimit - 1)).trimmingCharacters(in: .whitespaces) + "\u{2026}"
        }
        return MessageQuote(id: message.id, role: message.role, excerpt: words, passage: true)
    }
}

/// What moving an exchange came to (POST threads/:id/messages/:mid/move): the row that
/// marks where it was, the messages as they now stand in the other thread, and that thread.
/// A bulk move (POST threads/:id/messages/move {ids, to}) answers the same.
struct MoveResult: Decodable, Sendable {
    let marker: Message
    let moved: [Message]
    let to: ThreadSummary
}

/// A bulk move the server refused (its 409): its reason, and the message that stopped it,
/// one whose answer is still coming or that isn't in the thread anymore. Nothing moved.
struct MoveBlocked: LocalizedError, Decodable, Sendable {
    let error: String
    let messageId: String?

    var errorDescription: String? { error }
}

/// The natural moments a follow-up can come at, as the server names them; the server picks the
/// time in your day, clear of your calendar. Tonight is 7:30 while it's before 6:30 PM; this
/// weekend is Saturday morning (Sunday's, on a Saturday, and none on a Sunday); next week is
/// Monday morning.
enum FollowUpMoment: String, CaseIterable, Codable, Sendable, Identifiable {
    case tonight
    case tomorrow
    case weekend
    case nextWeek = "next-week"

    var id: String { rawValue }

    /// The menu's words.
    var label: String {
        switch self {
        case .tonight: "Tonight"
        case .tomorrow: "Tomorrow Morning"
        case .weekend: "This Weekend"
        case .nextWeek: "Next Week"
        }
    }

    /// The moments open now, in the menu's order.
    static func open(at now: Date = .now, calendar: Calendar = .current) -> [FollowUpMoment] {
        let parts = calendar.dateComponents([.hour, .minute, .weekday], from: now)
        let minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        return allCases.filter { moment in
            switch moment {
            case .tonight: minutes < 18 * 60 + 30
            case .weekend: parts.weekday != 1
            case .tomorrow, .nextWeek: true
            }
        }
    }
}

struct StoredStep: Codable, Hashable, Sendable {
    let text: String
    var tool: String?
    let at: Date
}

struct MessagePage: Codable, Sendable {
    let messages: [Message]
    let before: String?
}

extension MessagePage {
    /// One odd message is left out (LossyRows), never the whole page.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messages = try LossyRows.decode(Message.self, in: c, forKey: .messages)
        before = try? c.decodeIfPresent(String.self, forKey: .before)
    }
}

struct SendRequest: Codable, Sendable {
    let text: String
    /// Base64 JPEGs (contract).
    var images: [String]?
    /// What the phone read off each of those photos (PhotoWords), in the same order, empty
    /// where it read nothing. The server keeps it beside the message, so the agent can read a
    /// screenshot's words exactly. Left out when no photo had words on it.
    var imageText: [String]?
    let clientId: String
    /// Other files, base64 with their names.
    var files: [FilePayload]?
    /// A voice memo: its audio is uploaded first (ref), then sent with the words
    /// the phone heard. No ref yet means the upload is still to do.
    var memo: MemoPayload?
    /// Typed into a notification's Reply: the server pushes the answer even while the
    /// stream stays open, since nobody is watching it. Left out otherwise.
    var fromNotification: Bool?
    /// The message you're replying to. The server reads its id; its role and words ride
    /// along so a send kept in the outbox still shows the quote.
    var quote: MessageQuote?
    /// Typed into a reminder's Reply: which reminder, so the agent moves or completes
    /// that one. It rides on the quote ("reminder:<id>") through the queue and the outbox.
    var reminderId: String?
    /// The zone you wrote it in ("America/New_York"), so "remind me at 6" is 6 where you are when the
    /// Mac is at home. Only its name. It's the one from then however long the send waits; nil in one
    /// kept by an older build, which the server hears as the Mac's.
    var timeZone: String? = TimeZone.current.identifier
    /// The zone the phone is in as it goes out, when that's another: a to-do for a day pings by the clock
    /// there. Set by `sent()`, and kept nowhere.
    private(set) var phoneZone: String?

    /// As it goes to the server now, from wherever the phone is.
    func sent(from zone: String = TimeZone.current.identifier) -> SendRequest {
        var request = self
        request.phoneZone = timeZone == nil || timeZone == zone ? nil : zone
        return request
    }

    /// The quote for your words, as the server takes it: a message's by its id.
    mutating func carry(_ quote: MessageQuote?) {
        self.quote = quote
        reminderId = quote.flatMap(MessageQuote.reminderID)
    }

    /// The quote your bubble shows for this send.
    var shownQuote: MessageQuote? { quote }

    struct MemoPayload: Codable, Sendable {
        var ref: String?
        let transcript: String
        let seconds: Double
    }

    struct FilePayload: Codable, Sendable {
        let name: String
        let data: String
    }
}

// MARK: Streaming

enum StreamEvent: Sendable, Equatable {
    case accepted(id: String)
    case queued(behind: String)
    case status(text: String, tool: String?)
    /// `replace` means the text so far is superseded (the server sends it when a step
    /// turns out to be a preamble, on a retry, and with the final linted reply).
    case delta(markdown: String, replace: Bool)
    case card(Card)
    /// `images`: the reply's pictures (a chart, a photo), as /app/v1/uploads refs.
    /// `suggestions`: replies you might send next.
    case done(id: String, durationMs: Int, images: [String]? = nil, suggestions: [String]? = nil)
    /// The agent's tapback on one of your messages; nil takes it back.
    case reaction(id: String, reaction: String?)
    /// A voice memo's one-line gist, for your message with this id.
    case gist(id: String, gist: String)
    case error(message: String, retryable: Bool)

    /// Decodes one SSE event by name. Unknown event names return nil and are skipped.
    static func decode(event: String, data: Data) throws -> StreamEvent? {
        let decoder = JSONDecoder()
        switch event {
        case "accepted":
            struct P: Decodable { let id: String }
            return .accepted(id: try decoder.decode(P.self, from: data).id)
        case "queued":
            struct P: Decodable { let behind: String }
            return .queued(behind: try decoder.decode(P.self, from: data).behind)
        case "status":
            struct P: Decodable { let text: String; let tool: String? }
            let p = try decoder.decode(P.self, from: data)
            return .status(text: p.text, tool: p.tool)
        case "delta":
            struct P: Decodable { let markdown: String; let replace: Bool? }
            let p = try decoder.decode(P.self, from: data)
            return .delta(markdown: p.markdown, replace: p.replace ?? false)
        case "card":
            return .card(try decoder.decode(Card.self, from: data))
        case "done":
            struct P: Decodable { let id: String; let durationMs: Int; let images: [String]?; let suggestions: [String]? }
            let p = try decoder.decode(P.self, from: data)
            let images = p.images?.filter { !$0.isEmpty }
            let suggestions = p.suggestions?.filter { !$0.isEmpty }
            return .done(id: p.id, durationMs: p.durationMs, images: images?.isEmpty == false ? images : nil,
                         suggestions: suggestions?.isEmpty == false ? suggestions : nil)
        case "reaction":
            struct P: Decodable { let id: String; let reaction: String? }
            let p = try decoder.decode(P.self, from: data)
            return .reaction(id: p.id, reaction: p.reaction)
        case "gist":
            struct P: Decodable { let id: String; let gist: String }
            let p = try decoder.decode(P.self, from: data)
            return .gist(id: p.id, gist: p.gist)
        case "error":
            struct P: Decodable { let message: String; let retryable: Bool? }
            let p = try decoder.decode(P.self, from: data)
            return .error(message: p.message, retryable: p.retryable ?? false)
        default:
            return nil
        }
    }

    /// Every event one SSE event holds: what `decode` reads, or nothing for a name it skips.
    static func decodeAll(event: String, data: Data) throws -> [StreamEvent] {
        [try decode(event: event, data: data)].compactMap { $0 }
    }
}

// MARK: Search

/// A message anywhere: a work thread or the home thread.
struct MessageHit: Codable, Identifiable, Hashable, Sendable {
    let threadId: String
    let threadTitle: String
    let messageId: String
    let role: Message.Role
    let at: Date
    let snippet: String
    var id: String { messageId }
}

struct MessageSearchResponse: Codable, Sendable {
    let hits: [MessageHit]
}

// MARK: Dates

extension JSONDecoder {
    private static let whole = Date.ISO8601FormatStyle()
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// ISO 8601 with offset, with or without fractional seconds. The server writes milliseconds and
    /// the phone's own files don't: the likely one first, so each date is read once.
    static var brain: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let raw = try c.decode(String.self)
            for style in raw.contains(".") ? [fractional, whole] : [whole, fractional] {
                if let date = try? Date(raw, strategy: style) { return date }
            }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Bad date \(raw)")
        }
        return decoder
    }
}

extension JSONEncoder {
    static var brain: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

// MARK: Reminders

/// When a reminder comes up, as the server decides it: a time. On the wire `{kind: "time", at}`;
/// any other kind reads as no moment.
enum ReminderMoment: Hashable, Sendable {
    case time(Date)

    var date: Date? { if case .time(let at) = self { at } else { nil } }

    /// "Today 3:00 PM", "Tomorrow 9:00 AM", "Friday 9:00 AM".
    func words(now: Date = .now, calendar: Calendar = .current) -> String {
        switch self {
        case .time(let at):
            let time = at.formatted(date: .omitted, time: .shortened)
            if calendar.isDate(at, inSameDayAs: now) { return "Today \(time)" }
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: at)).day ?? 0
            if days == 1 { return "Tomorrow \(time)" }
            if days == -1 { return "Yesterday \(time)" }
            let day = (0..<7).contains(days) ? at.formatted(.dateTime.weekday(.wide))
                                             : at.formatted(.dateTime.month(.abbreviated).day())
            return "\(day) \(time)"
        }
    }

    /// Its symbol beside a choice: a day further off, tomorrow morning, an evening, or a time.
    func symbol(now: Date = .now, calendar: Calendar = .current) -> String {
        switch self {
        case .time(let at):
            let hour = calendar.component(.hour, from: at)
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: at)).day ?? 0
            if days > 1 { return "calendar" }
            if hour < 12, !calendar.isDate(at, inSameDayAs: now) { return "sunrise" }
            return hour >= 17 ? "moon" : "clock"
        }
    }

    /// Read off a push's userInfo, where it arrives as plain JSON.
    init?(payload: Any?) {
        guard let object = payload as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: object),
              let moment = try? JSONDecoder.brain.decode(ReminderMoment.self, from: data) else { return nil }
        self = moment
    }

    /// How far ahead of UTC the clock was that wrote an `at`, in seconds: "-07:00". Nil for one that
    /// doesn't say, and for "Z", which many servers write whatever their clock.
    static func offset(_ raw: String) -> Int? {
        guard let match = raw.wholeMatch(of: /.+T.+([+-])(\d{2}):?(\d{2})/), let hours = Int(match.2), let minutes = Int(match.3) else { return nil }
        return (match.1 == "-" ? -1 : 1) * (hours * 60 + minutes) * 60
    }

    /// A moment's `at`: ISO 8601 with an offset, or your local time without one.
    static func date(_ raw: String) -> Date? {
        if let date = try? Date(raw, strategy: .iso8601) { return date }
        if let date = try? Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return date }
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.timeZone = .current
        local.dateFormat = raw.count > 16 ? "yyyy-MM-dd'T'HH:mm:ss" : "yyyy-MM-dd'T'HH:mm"
        return local.date(from: raw)
    }
}

extension ReminderMoment: Codable {
    private enum Keys: String, CodingKey { case kind, at }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let kind = (try? c.decode(String.self, forKey: .kind)) ?? ""
        switch kind {
        case "time":
            // A string read here, so it parses the same whatever decoder carries it.
            if let raw = try? c.decode(String.self, forKey: .at), let at = Self.date(raw) {
                self = .time(at)
            } else if let at = try? c.decode(Date.self, forKey: .at) {
                self = .time(at)
            } else {
                throw DecodingError.dataCorruptedError(forKey: .at, in: c, debugDescription: "A time moment needs its at")
            }
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown moment \(kind)")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .time(let at):
            try c.encode("time", forKey: .kind)
            try c.encode(at.formatted(.iso8601), forKey: .at)
        }
    }
}

/// One of the next natural moments a reminder can move to ("In an hour", "Tomorrow morning"),
/// from its push's `later` and the rich notification's small choices.
struct ReminderLater: Codable, Hashable, Sendable {
    let label: String
    let moment: ReminderMoment

    /// The push's `later`, each read loosely: one the server gets wrong is left out, not the rest.
    /// On this phone's clock, wherever the server is (`onThisClock`). `pinged`: when its to-do was due.
    static func list(_ payload: Any?, pinged: Date? = nil, calendar: Calendar = .current) -> [ReminderLater] {
        guard let items = payload as? [[String: Any]] else { return [] }
        var fromElsewhere = false
        let choices: [ReminderLater] = items.compactMap { item in
            guard let label = (item["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty,
                  let moment = ReminderMoment(payload: item["moment"]) else { return nil }
            if let at = moment.date, let raw = (item["moment"] as? [String: Any])?["at"] as? String,
               let ahead = ReminderMoment.offset(raw), ahead != calendar.timeZone.secondsFromGMT(for: at) { fromElsewhere = true }
            return ReminderLater(label: label, moment: moment)
        }
        return fromElsewhere ? onThisClock(choices, pinged: pinged, calendar: calendar) : choices
    }

    /// The starter server's choices, worked out again on this phone's clock. Away from the Mac, its "This
    /// evening" is 6 there, which can be 2 in the morning here, and only the label shows. A server with
    /// words of its own keeps the moments it sent.
    private static func onThisClock(_ choices: [ReminderLater], pinged: Date?, calendar: Calendar) -> [ReminderLater] {
        let evening = "This evening", morning = "Tomorrow morning", weekend = "This weekend", week = "Next week"
        guard let anHour = choices.first(where: { $0.label == inAnHour }), let hour = anHour.moment.date,
              Set(choices.map(\.label)).isSubset(of: [inAnHour, evening, morning, weekend, week]) else { return choices }
        // When the push went: an hour before its "In an hour", which may have been rounded up by five minutes.
        let anHourBefore = hour.addingTimeInterval(-3600)
        let made = pinged.flatMap { (0..<300).contains(anHourBefore.timeIntervalSince($0)) ? $0 : nil } ?? anHourBefore
        func on(_ days: Int, _ hour: Int) -> ReminderMoment {
            let day = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: made)) ?? made
            return .time(calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day)
        }
        let weekday = calendar.component(.weekday, from: made) // 1 is Sunday
        var here = [anHour]
        if calendar.component(.hour, from: made) < 16 { here.append(ReminderLater(label: evening, moment: on(0, 18))) }
        here.append(ReminderLater(label: morning, moment: on(1, 9)))
        here.append((2...5).contains(weekday) ? ReminderLater(label: weekend, moment: on(7 - weekday, 10))
                                              : ReminderLater(label: week, moment: on(weekday == 1 ? 1 : 9 - weekday, 9)))
        return here
    }

    /// The server's words for the choice counted from now.
    static let inAnHour = "In an hour"

    /// An hour from `now`, up to the next five minutes, as the server counts it.
    static func hour(from now: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: ((now.timeIntervalSinceReferenceDate + 3600) / 300).rounded(.up) * 300)
    }

    /// Where Later on a notification moves it: the first choice still ahead, or an hour from now with none
    /// left. A push keeps the choices it went with, and moved into the past a to-do never pings again.
    static func next(in choices: [ReminderLater], now: Date = .now) -> ReminderMoment {
        choices.first { $0.isAhead(of: now) }?.moment ?? .time(hour(from: now))
    }

    /// The choices to show for a push that may be hours old: "In an hour" counted from now, those that have
    /// passed left out, and never none of them. From an earlier day, each says its own day and time: last
    /// night's "Tomorrow morning" is this morning. `pinged`: when its to-do was due, for a push with no
    /// "In an hour" to tell its day by.
    static func ahead(_ choices: [ReminderLater], pinged: Date? = nil, now: Date = .now, calendar: Calendar = .current) -> [ReminderLater] {
        let anHour = ReminderLater(label: inAnHour, moment: .time(hour(from: now)))
        // An hour before that one, and the five minutes it may have been rounded up by.
        let made = choices.first { $0.label == inAnHour }?.moment.date?.addingTimeInterval(-3900) ?? pinged
        let isOld = made.map { !calendar.isDate($0, inSameDayAs: now) } ?? false
        let left = choices.filter { $0.label == inAnHour || $0.isAhead(of: now) }.map { choice in
            if choice.label == inAnHour { return anHour }
            return isOld ? ReminderLater(label: choice.moment.words(now: now, calendar: calendar), moment: choice.moment) : choice
        }
        return left.isEmpty && !choices.isEmpty ? [anHour] : left
    }

    private func isAhead(of now: Date) -> Bool { moment.date.map { $0 > now } ?? true }
}

/// Where a to-do came from (to-dos on the agent's own list): `kind` is thread, memo, typed
/// or card, kept as the server's word so one added later still reads; `label` is plain words
/// for the row ("Tuesday's memo", "You added it").
struct TodoOrigin: Codable, Hashable, Sendable {
    var kind: String
    var label: String
    var threadId: String? = nil
    var messageId: String? = nil
}

/// Something the agent did on a to-do: a draft or research, say, with when and where. The
/// server keeps the newest ten, newest last.
struct TodoTried: Codable, Hashable, Sendable {
    var at: Date?
    var kind: String
    var label: String
    var threadId: String? = nil
    var messageId: String? = nil
}

/// How many times the server's nudges brought a to-do up, and when last (its ledger).
struct TodoRaised: Codable, Hashable, Sendable {
    var count: Int
    var last: Date?
}

/// A reminder as the server keeps it (GET /reminders): the reminder card's fields and its
/// state. `caught`: the server caught it from something you said or got, and its Undo removes it.
/// `acting`: the agent is doing it itself. It's also
/// a to-do on the agent's own list, the one list: where it came from, when it first came up, its
/// smallest next step, what the agent tried, how often it was raised, and its next moments.
struct AgentReminder: Identifiable, Hashable, Sendable {
    /// `letgo` is never listed; read so a stray one doesn't throw.
    enum State: String, Codable, Sendable { case open, done, letgo }
    /// The server's grouping when it sends one; the app works it out the same way without.
    enum Group: String, Codable, Sendable { case now, today, later, done }

    let id: String
    var title: String
    var due: String? = nil
    var notes: String? = nil
    var moment: ReminderMoment? = nil
    var why: String? = nil
    var caught = false
    var acting = false
    var threadId: String? = nil
    var actingThreadId: String? = nil
    var state = State.open
    var group: Group? = nil
    var dueLabel: String? = nil
    var at: Date? = nil
    var doneAt: Date? = nil
    var origin: TodoOrigin? = nil
    var firstSeen: Date? = nil
    var nextStep: String? = nil
    var tried: [TodoTried] = []
    var raised: TodoRaised? = nil
    var later: [ReminderLater] = []

    var isDone: Bool { state == .done }
    var isOpen: Bool { state == .open }
    /// When it first came up: the server's first seen, else when it was made.
    var since: Date? { firstSeen ?? at }
}

extension AgentReminder: Codable {
    private enum Keys: String, CodingKey {
        case id, title, due, notes, moment, why, caught, acting, threadId, actingThreadId
        case state, group, dueLabel, at, doneAt
        case origin, firstSeen, nextStep, tried, raised, later
    }

    /// One of a list read on its own, so one the server gets wrong is left out, not the rest.
    private struct Loose<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    /// Read loosely: only an id and a title are needed; a field the server gets wrong is left out.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        func string(_ key: Keys) -> String? {
            (try? c.decodeIfPresent(String.self, forKey: key)).flatMap {
                let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
        }
        func date(_ key: Keys) -> Date? { string(key).flatMap(ReminderMoment.date) }
        guard let id = string(.id), let title = string(.title) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "A reminder needs an id and a title"))
        }
        self.id = id
        self.title = title
        due = string(.due)
        notes = string(.notes)
        moment = try? c.decodeIfPresent(ReminderMoment.self, forKey: .moment)
        why = string(.why)
        caught = (try? c.decodeIfPresent(Bool.self, forKey: .caught)) ?? false
        acting = (try? c.decodeIfPresent(Bool.self, forKey: .acting)) ?? false
        // A Bool from the server; 1 or 0 read the same.
        threadId = string(.threadId)
        actingThreadId = string(.actingThreadId)
        state = string(.state).flatMap(State.init(rawValue:)) ?? .open
        group = string(.group).flatMap(Group.init(rawValue:))
        dueLabel = string(.dueLabel)
        at = date(.at)
        doneAt = date(.doneAt)
        origin = (try? c.decodeIfPresent(Loose<TodoOrigin>.self, forKey: .origin))?.value.flatMap(Self.clean)
        firstSeen = date(.firstSeen)
        nextStep = string(.nextStep)
        tried = ((try? c.decodeIfPresent([Loose<TodoTriedWire>].self, forKey: .tried)) ?? []).compactMap { $0.value?.tried }
        raised = (try? c.decodeIfPresent(Loose<TodoRaisedWire>.self, forKey: .raised))?.value?.raised
        later = ((try? c.decodeIfPresent([Loose<ReminderLater>].self, forKey: .later)) ?? []).compactMap(\.value)
    }

    /// An origin needs its kind and its words; anything else reads as none.
    private static func clean(_ origin: TodoOrigin) -> TodoOrigin? {
        let kind = origin.kind.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = origin.label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kind.isEmpty, !label.isEmpty else { return nil }
        return TodoOrigin(kind: kind, label: label, threadId: origin.threadId.flatMap { $0.isEmpty ? nil : $0 },
                          messageId: origin.messageId.flatMap { $0.isEmpty ? nil : $0 })
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(due, forKey: .due)
        try c.encodeIfPresent(notes, forKey: .notes)
        try c.encodeIfPresent(moment, forKey: .moment)
        try c.encodeIfPresent(why, forKey: .why)
        try c.encode(caught, forKey: .caught)
        try c.encode(acting, forKey: .acting)
        try c.encodeIfPresent(threadId, forKey: .threadId)
        try c.encodeIfPresent(actingThreadId, forKey: .actingThreadId)
        try c.encode(state.rawValue, forKey: .state)
        try c.encodeIfPresent(group?.rawValue, forKey: .group)
        try c.encodeIfPresent(dueLabel, forKey: .dueLabel)
        try c.encodeIfPresent(at?.formatted(.iso8601), forKey: .at)
        try c.encodeIfPresent(doneAt?.formatted(.iso8601), forKey: .doneAt)
        try c.encodeIfPresent(origin, forKey: .origin)
        try c.encodeIfPresent(firstSeen?.formatted(.iso8601), forKey: .firstSeen)
        try c.encodeIfPresent(nextStep, forKey: .nextStep)
        if !tried.isEmpty { try c.encode(tried.map(TodoTriedWire.init), forKey: .tried) }
        try c.encodeIfPresent(raised.map(TodoRaisedWire.init), forKey: .raised)
        if !later.isEmpty { try c.encode(later, forKey: .later) }
    }
}

/// A tried entry on the wire, its time read as the server writes any (ISO, with or without
/// fractions).
private struct TodoTriedWire: Codable {
    var at: String?
    var kind: String
    var label: String
    var threadId: String?
    var messageId: String?

    init(_ tried: TodoTried) {
        at = tried.at?.formatted(.iso8601)
        kind = tried.kind
        label = tried.label
        threadId = tried.threadId
        messageId = tried.messageId
    }

    var tried: TodoTried? {
        let kind = kind.trimmingCharacters(in: .whitespacesAndNewlines), label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kind.isEmpty, !label.isEmpty else { return nil }
        return TodoTried(at: at.flatMap(ReminderMoment.date), kind: kind, label: label, threadId: threadId, messageId: messageId)
    }
}

private struct TodoRaisedWire: Codable {
    var count: Int
    var last: String?

    init(_ raised: TodoRaised) {
        count = raised.count
        last = raised.last?.formatted(.iso8601)
    }

    var raised: TodoRaised { TodoRaised(count: count, last: last.flatMap(ReminderMoment.date)) }
}

/// GET /reminders: `{reminders: [...]}`, each read on its own so one bad row loses only itself.
/// Written back the same way for the phone's copy (todos.json).
struct RemindersResponse: Codable, Sendable {
    let reminders: [AgentReminder]

    private enum Keys: String, CodingKey { case reminders }
    private struct Loose: Decodable {
        let value: AgentReminder?
        init(from decoder: Decoder) throws { value = try? AgentReminder(from: decoder) }
    }

    init(reminders: [AgentReminder]) { self.reminders = reminders }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        reminders = ((try? c.decode([Loose].self, forKey: .reminders)) ?? []).compactMap(\.value)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(reminders, forKey: .reminders)
    }
}

/// done, later and remove answer `{reminder}`; an answer without it is still a yes.
struct ReminderAnswer: Decodable, Sendable {
    let reminder: AgentReminder?

    private enum Keys: String, CodingKey { case reminder }

    init(reminder: AgentReminder?) { self.reminder = reminder }

    init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: Keys.self)
        reminder = try? c?.decodeIfPresent(AgentReminder.self, forKey: .reminder)
    }
}

// MARK: To-dos on the agent's own list

/// A typed to-do's id, as the server makes it from the outbox's clientId: "t-" and the first
/// twelve hex digits of its SHA-1. The phone works it out too, so the row it shows at once is
/// the row the server keeps.
enum TodoID {
    static func typed(clientId: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(clientId.utf8))
        return "t-" + digest.map { String(format: "%02x", $0) }.joined().prefix(12)
    }
}

/// A reminder-update card's question to the server (POST reminders/update): what happened to it,
/// or take it back, or do it again.
enum TodoUpdateOp: String, Codable, Sendable { case state, undo, redo }

/// What the server says of a reminder-update card: applied, nothing it matched, or taken back;
/// and the row as it stands, when there is one.
struct TodoUpdateAnswer: Decodable, Hashable, Sendable {
    enum State: String, Codable, Sendable { case applied, notFound, undone }

    let state: State
    var reminder: AgentReminder? = nil

    private enum Keys: String, CodingKey { case state, reminder }

    init(state: State, reminder: AgentReminder? = nil) {
        self.state = state
        self.reminder = reminder
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        state = try c.decode(State.self, forKey: .state)
        reminder = try? c.decodeIfPresent(AgentReminder.self, forKey: .reminder)
    }
}
