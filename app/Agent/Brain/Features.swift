import Foundation

/// What a server answers past the core (CONTRACT.md, Health): the names GET health lists in
/// `features`, less any feature whose route answered 404. A server that sends no list goes by the
/// 404 rule alone: everything shows until its route answers 404, except the four message actions,
/// each of which shows only when a server lists it.
struct Features: Equatable, Sendable {
    enum Name: String, CaseIterable, Sendable {
        /// Rename, pin, archive and unread.
        case threadsManage = "threads.manage"
        case search
        case todos
        /// Photos in a send, and pictures in a reply.
        case images
        case files
        case memos
        /// The server's own voice for talk. Without it the phone reads replies out itself.
        case speech
        /// A turn's island kept up to date by push after the person leaves the app.
        case liveActivity
        /// Tapbacks: your heart, thumbs up or thumbs down on a reply.
        case reactions
        /// A new thread from one message.
        case branch
        /// An exchange to another thread, one or several at once.
        case move
        /// The agent comes back to a message later.
        case followUp
    }

    /// The four actions in a message's long-press menu.
    static let messageActions: Set<Name> = [.reactions, .branch, .move, .followUp]
    /// The one name for all four, from a server made before they were split.
    private static let allActions = "messageActions"

    /// What health listed, as sent (names the app doesn't know are kept and ignored). Nil when
    /// the server sent no list.
    var listed: Set<String>?
    /// Features whose route answered 404 since this server was connected.
    var missing: Set<Name> = []

    func has(_ name: Name) -> Bool {
        if missing.contains(name) { return false }
        let action = Self.messageActions.contains(name)
        guard let listed else { return !action }
        return listed.contains(name.rawValue) || (action && listed.contains(Self.allActions))
    }

    /// The message actions to show.
    var actions: Set<Name> { Self.messageActions.filter(has) }

    /// A server not heard from yet: the 404 rule.
    static let unknown = Features(listed: nil)
    /// Practice data answers what this repo's server answers: of the message actions, branching
    /// alone, so practice shows the app a stranger's own server will give them.
    static let practice = Features(listed: Set(Name.allCases.map(\.rawValue))
        .subtracting([Name.reactions, .move, .followUp].map(\.rawValue)))

    /// The list GET health sent, kept as the server's own word; nil keeps the 404 rule.
    init(listed: Set<String>?, missing: Set<Name> = []) {
        self.listed = listed
        self.missing = missing
    }

    init(health: Health) {
        self.init(listed: health.features.map(Set.init))
    }

    /// The same server's list fresh from health, keeping what has answered 404 meanwhile.
    func updated(from health: Health) -> Features {
        Features(listed: health.features.map(Set.init), missing: missing)
    }

    /// The app's current server, for code outside the views (a conversation's voice, a turn's
    /// island). AppModel keeps it in step.
    @MainActor static var current = Features.unknown
    /// A feature's route answered 404 somewhere outside the views; AppModel hides it.
    @MainActor static var report: (Name) -> Void = { _ in }
}

extension Features {
    /// Kept per server, so a cold launch shows the same controls before health answers.
    static func kept(for host: String, in defaults: UserDefaults = .standard) -> Features? {
        guard let names = defaults.array(forKey: key(host)) as? [String] else { return nil }
        return Features(listed: Set(names))
    }

    /// Only a server's own list is kept; with none, the 404 rule holds from scratch next launch.
    static func keep(_ features: Features, for host: String, in defaults: UserDefaults = .standard) {
        if let listed = features.listed {
            defaults.set(listed.sorted(), forKey: key(host))
        } else {
            defaults.removeObject(forKey: key(host))
        }
    }

    private static func key(_ host: String) -> String { "features." + host }
}
