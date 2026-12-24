import Foundation

/// The commit, branch and time this build was made. A build phase in project.yml
/// writes them into the built Info.plist (BuildCommit, BuildBranch, BuiltAt); a copy with no git
/// history (a downloaded ZIP) writes "unknown" for the commit and branch. Settings shows them; each launch leaves them in Application Support/build.json, so an
/// install script can read them off the phone before it installs over it, and never puts an
/// older build over a newer one without saying so.
struct BuildStamp: Codable, Equatable, Sendable {
    let commit: String
    let branch: String
    /// ISO 8601, UTC, as the build phase wrote it.
    let builtAt: String

    /// This build's stamp; nil for a build made without the phase (none should be).
    static let current: BuildStamp? = BuildStamp(info: Bundle.main.infoDictionary ?? [:])

    init(commit: String, branch: String, builtAt: String) {
        self.commit = commit
        self.branch = branch
        self.builtAt = builtAt
    }

    init?(info: [String: Any]) {
        guard let commit = info["BuildCommit"] as? String, !commit.isEmpty,
              let branch = info["BuildBranch"] as? String, let builtAt = info["BuiltAt"] as? String else { return nil }
        self.init(commit: commit, branch: branch, builtAt: builtAt)
    }

    var builtDate: Date? { try? Date(builtAt, strategy: .iso8601) }

    /// Built from a git checkout, so the commit is known.
    var hasCommit: Bool { commit != "unknown" }

    /// "Build 198aad2 · main · May 29, 7:44 PM", in the phone's own time zone. Without a commit,
    /// the app's version instead: "Version 0.1 · May 29, 7:44 PM".
    func line(timeZone: TimeZone = .current, version: String? = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) -> String {
        var parts = hasCommit ? ["Build \(commit)", branch] : ["Version \(version ?? "unknown")"]
        if let date = builtDate {
            var day = Date.FormatStyle.dateTime.month(.abbreviated).day()
            var time = Date.FormatStyle(date: .omitted, time: .shortened)
            day.timeZone = timeZone
            time.timeZone = timeZone
            parts.append("\(date.formatted(day)), \(date.formatted(time))")
        }
        return parts.joined(separator: "   ")
    }

    /// Where the launch leaves it: Library/Application Support/build.json in the app's container.
    static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "build.json")
    }

    /// Written each launch, only when it changed.
    func write(to url: URL = BuildStamp.file) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return }
        if (try? Data(contentsOf: url)) == data { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
