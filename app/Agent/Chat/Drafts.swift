import Foundation
import Observation

/// What you've written and picked in each thread and not sent yet. One field once served every
/// thread, so words typed in one waited in the next, and all of it went with the app. The words are
/// kept on the phone for the server they're for; photos and files stay in memory.
@MainActor
@Observable
final class Drafts {
    private(set) var words: [String: String]
    var attachments: [String: [PendingAttachment]] = [:]
    @ObservationIgnored private let defaults: UserDefaults
    /// Nil with practice data, which keeps nothing.
    @ObservationIgnored private let key: String?

    init(host: String?, defaults: UserDefaults) {
        self.defaults = defaults
        key = host.map { "drafts." + $0 }
        words = key.flatMap { defaults.dictionary(forKey: $0) as? [String: String] } ?? [:]
    }

    /// The field's words now; an empty field keeps nothing.
    func write(_ text: String, in threadID: String) {
        guard text != words[threadID, default: ""] else { return }
        words[threadID] = text.isEmpty ? nil : text
        if let key { defaults.set(words, forKey: key) }
    }

    /// Unpaired: they were for that server.
    func forget() {
        words = [:]
        attachments = [:]
        if let key { defaults.removeObject(forKey: key) }
    }
}
