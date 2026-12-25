import Foundation
import os

extension Logger {
    /// A failure nobody sees on screen, in the system log, where it can be read later: print only shows with
    /// Xcode attached. Its kind is there for anyone reading. The error's own words are private: the server's
    /// can quote a message, and the system's carry its address.
    func failed(_ what: String, _ error: any Error) {
        let kind = if case BrainError.server(let status, _) = error { "status \(status)" }
            else { "\((error as NSError).domain) \((error as NSError).code)" }
        self.error("\(what, privacy: .public): \(kind, privacy: .public), \(String(describing: error), privacy: .private)")
    }
}
