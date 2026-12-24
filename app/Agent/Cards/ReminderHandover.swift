import Foundation

/// The outbox for to-dos: every change to one. A new one, Done, Later, Undo of Done or Let go and
/// Add after a card's Undo (reopen), Let go, new words or a new time, a card's or a catch's Undo
/// (remove: the server marks it removed, so no ping), and Stop. Each is written
/// down on the phone first, sent at once, and sent again when the app comes back, when the
/// network does and after the server's "reminders" wake, until the server answers; none waits
/// on the network. Kept as an ordered list: each to-do's actions go one at a time, oldest
/// first, so a new one then its Done arrive in that order. An action is let go only when it's
/// the same as the one queued last for that to-do.
@MainActor
enum ReminderHandover {
    struct Pending: Codable, Hashable {
        let id: String
        let change: TodoChange

        /// `id`: the to-do's; one just typed gets its own from the change.
        init(id: String, change: TodoChange) {
            self.id = change.id(for: id)
            self.change = change
        }
    }

    /// What a flush heard: the rows the server kept as it answered, and whether one was let go as
    /// the server no longer knows its to-do (a 404), when the list is worth fetching again.
    struct Flushed: Equatable {
        var kept: [AgentReminder] = []
        var dropped = false
        var sent = 0
        /// What the server turned down, each let go.
        var refused: [Pending] = []
    }

    static let key = "reminderHandover.pending"
    /// Each to-do being sent, by its outbox's suite and id.
    private static var inFlight: Set<String> = []
    /// The UserDefaults suite the outbox keeps to, when a task sets one; otherwise the standard
    /// one, which the app uses.
    @TaskLocal static var suite: String?

    private static var defaults: UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }
    private static func flightKey(_ id: String) -> String { (suite ?? "") + "|" + id }

    /// What the server hasn't taken yet, in the order it was made.
    static var pending: [Pending] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Pending].self, from: data)) ?? []
    }

    /// Unpaired: what waits for this server goes with it.
    static func forget() {
        defaults.removeObject(forKey: key)
    }

    private static func keep(_ list: [Pending]) {
        defaults.set(try? JSONEncoder().encode(list), forKey: key)
    }

    /// Written down after anything already waiting for its to-do, then everything waiting is sent.
    @discardableResult
    static func queue(_ item: Pending, client: any BrainClient) async -> Flushed {
        hold(item)
        return await flush(client: client)
    }

    /// Written down only, for the next flush: what a notification's button couldn't send.
    static func hold(_ item: Pending) {
        var list = pending
        // The same as the last one waiting for this to-do (a double tap): once is enough.
        if list.last(where: { $0.id == item.id }) != item { list.append(item) }
        keep(list)
        remember(item)
    }

    /// What you last did with a to-do on this phone: how a card whose row the server no longer
    /// lists reads, taken back, let go or done.
    enum Outcome: String, Codable { case removed, letGo, done }

    private static let outcomesKey = "reminderHandover.outcomes"

    static func outcome(_ id: String) -> Outcome? {
        (defaults.dictionary(forKey: outcomesKey) as? [String: String])?[id].flatMap(Outcome.init(rawValue:))
    }

    /// What `item` says you did with its to-do: nil for one that puts it back, none for one that
    /// says nothing about it.
    private static func written(by item: Pending) -> Outcome?? {
        switch item.change {
        case .remove: .some(.removed)
        case .letgo: .some(.letGo)
        case .done: .some(.done)
        case .reopen, .later, .create: .some(nil)
        default: .none
        }
    }

    private static func remember(_ item: Pending) {
        guard let outcome = written(by: item) else { return }
        var kept = defaults.dictionary(forKey: outcomesKey) as? [String: String] ?? [:]
        kept[item.id] = outcome?.rawValue
        defaults.set(kept, forKey: outcomesKey)
    }

    /// Whether the last thing waiting for a to-do puts it back on the list: an Add after Undo.
    static func putsBack(_ id: String) -> Bool {
        guard let last = pending.last(where: { $0.id == id }) else { return false }
        return written(by: last) == .some(nil)
    }

    /// The server turned it down: it isn't what you last did with the to-do any more, unless
    /// something since took its place (a refused Done read as done on its card for good).
    private static func unremember(_ item: Pending) {
        guard case .some(.some(let outcome)) = written(by: item), self.outcome(item.id) == outcome else { return }
        var kept = defaults.dictionary(forKey: outcomesKey) as? [String: String] ?? [:]
        kept[item.id] = nil
        defaults.set(kept, forKey: outcomesKey)
    }

    /// The phone's copy with what's waiting made on it, in order, so a Done made offline
    /// stays done on screen. Each change reads the same made twice, so a copy that already has
    /// some of them is fine.
    static func overlay(_ list: [AgentReminder]) -> [AgentReminder] {
        pending.reduce(list) { apply($1, to: $0) }
    }

    static func apply(_ item: Pending, to list: [AgentReminder]) -> [AgentReminder] {
        item.change.apply(item.id, to: list)
    }

    /// Each to-do waiting, its actions sent one at a time, oldest first; one that came while the
    /// last was on its way goes right after it. What the server didn't answer waits for the next
    /// flush.
    @discardableResult
    static func flush(client: any BrainClient) async -> Flushed {
        var ids: [String] = []
        for item in pending where !inFlight.contains(flightKey(item.id)) && !ids.contains(item.id) { ids.append(item.id) }
        inFlight.formUnion(ids.map(flightKey))
        var flushed = Flushed()
        for id in ids {
            sending: while let next = pending.first(where: { $0.id == id }) {
                let outcome = await send(next, client: client)
                switch outcome {
                case .unreachable:
                    // No way to the server: the rest wait too, rather than each waiting out its own timeout.
                    inFlight.subtract(ids.map(flightKey))
                    return flushed
                case .waiting:
                    break sending
                case .taken(let row):
                    flushed.sent += 1
                    if let row { flushed.kept.append(row) }
                case .dropped:
                    flushed.dropped = true
                    flushed.refused.append(next)
                    unremember(next)
                }
                var list = pending
                if let index = list.firstIndex(of: next) { list.remove(at: index) }
                keep(list)
            }
            inFlight.remove(flightKey(id))
        }
        return flushed
    }

    private enum Sent { case taken(AgentReminder?), dropped, waiting, unreachable }

    /// Whether the server took it. A remove the server doesn't know the id for has nothing left to
    /// undo; a change to a to-do the server doesn't know is let go, and the list is fetched again.
    /// A new one the server has no route for (an older server) waits.
    private static func send(_ item: Pending, client: any BrainClient) async -> Sent {
        do {
            return .taken(try await item.change.send(item.id, client: client))
        } catch BrainError.notFound {
            switch item.change {
            case .remove: return .taken(nil)
            case .create: return .waiting
            default: return .dropped
            }
        } catch BrainError.server(let status, _) where status == 400 || status == 409 {
            // The server turned it down for good (a later on a let-go row, a due it can't read): sending
            // it again won't change that. Let go, and the list fetched again.
            return .dropped
        } catch {
            return Reach.down(for: error) == nil ? .waiting : .unreachable
        }
    }
}

extension TodoChange: Codable {
    private enum Keys: String, CodingKey { case kind, clientId, title, due, at, moment, nextStep }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let moment = try c.decodeIfPresent(ReminderMoment.self, forKey: .moment)
        switch try c.decode(String.self, forKey: .kind) {
        case "create":
            self = .create(clientId: try c.decode(String.self, forKey: .clientId), title: try c.decode(String.self, forKey: .title),
                           due: try c.decodeIfPresent(String.self, forKey: .due), at: try c.decodeIfPresent(Date.self, forKey: .at) ?? .now)
        case "done": self = .done(at: try c.decodeIfPresent(Date.self, forKey: .at) ?? .now)
        case "later":
            guard let moment else { throw DecodingError.dataCorruptedError(forKey: .moment, in: c, debugDescription: "Later needs its moment") }
            self = .later(moment)
        case "reopen": self = .reopen(moment)
        case "letgo": self = .letgo
        case "patch":
            self = .patch(title: try c.decodeIfPresent(String.self, forKey: .title), due: try c.decodeIfPresent(String.self, forKey: .due),
                          nextStep: try c.decodeIfPresent(String.self, forKey: .nextStep))
        case "remove": self = .remove
        case "stop": self = .stop
        case let kind: throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown change \(kind)")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .create(let clientId, let title, let due, let at):
            try c.encode("create", forKey: .kind)
            try c.encode(clientId, forKey: .clientId)
            try c.encode(title, forKey: .title)
            try c.encodeIfPresent(due, forKey: .due)
            try c.encode(at, forKey: .at)
        case .done(let at):
            try c.encode("done", forKey: .kind)
            try c.encode(at, forKey: .at)
        case .later(let moment):
            try c.encode("later", forKey: .kind)
            try c.encode(moment, forKey: .moment)
        case .reopen(let moment):
            try c.encode("reopen", forKey: .kind)
            try c.encodeIfPresent(moment, forKey: .moment)
        case .letgo: try c.encode("letgo", forKey: .kind)
        case .patch(let title, let due, let nextStep):
            try c.encode("patch", forKey: .kind)
            try c.encodeIfPresent(title, forKey: .title)
            try c.encodeIfPresent(due, forKey: .due)
            try c.encodeIfPresent(nextStep, forKey: .nextStep)
        case .remove: try c.encode("remove", forKey: .kind)
        case .stop: try c.encode("stop", forKey: .kind)
        }
    }
}
