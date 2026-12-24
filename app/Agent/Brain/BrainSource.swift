import Foundation

/// The one switch between the real server and practice data. The phone is live unless
/// practice data was chosen. AGENT_SOURCE=fixtures in the launch environment (`./halfwild sim`
/// sets it) starts in practice data, until the person makes a choice in the app (pairing, Settings
/// > Pair this phone, or Use practice data instead): from then on their choice wins.
enum BrainSource {
    static let key = "brain.source"
    /// Set once the person has chosen in the app.
    static let chosenKey = "brain.sourceChosen"

    static var usesPracticeData: Bool {
        let defaults = UserDefaults.standard
        let stored = defaults.string(forKey: key)
        if defaults.bool(forKey: chosenKey) { return stored == "fixtures" }
        return (ProcessInfo.processInfo.environment["AGENT_SOURCE"] ?? stored) == "fixtures"
    }

    /// The person's choice: practice data, or the real server (paired or not yet).
    static func choose(practice: Bool) {
        let defaults = UserDefaults.standard
        if practice { defaults.set("fixtures", forKey: key) } else { defaults.removeObject(forKey: key) }
        defaults.set(true, forKey: chosenKey)
    }

    static func makeClient() -> any BrainClient {
        if usesPracticeData { return FixtureBrainClient.shared }
        // Live never falls back to fixtures: fake threads must not pass for real ones.
        return LiveBrainClient.paired() ?? UnpairedBrainClient()
    }
}

/// Live mode before pairing, or when the Keychain can't be read yet. Every call says so.
struct UnpairedBrainClient: BrainClient {
    func health() async throws -> Health { throw BrainError.notPaired }
    func threads() async throws -> [ThreadSummary] { throw BrainError.notPaired }
    func createThread(title: String?) async throws -> ThreadSummary { throw BrainError.notPaired }
    func updateThread(id: String, patch: ThreadPatch) async throws -> ThreadSummary { throw BrainError.notPaired }
    func markRead(threadID: String) async throws { throw BrainError.notPaired }
    func markUnseen(threadID: String, message: String?) async throws -> Int { throw BrainError.notPaired }
    func messages(threadID: String, before: String?, limit: Int) async throws -> MessagePage { throw BrainError.notPaired }
    // A to-do taken back: waits on the phone until there's a server.
    func removeReminder(id: String) async throws { throw BrainError.notPaired }
    // To-dos: each waits in the outbox until there's a server.
    func reminderDone(id: String) async throws -> AgentReminder? { throw BrainError.notPaired }
    func reminderLater(id: String, moment: ReminderMoment) async throws -> AgentReminder? { throw BrainError.notPaired }
    func stopReminder(id: String) async throws { throw BrainError.notPaired }
    func createReminder(clientId: String, title: String, due: String?, notes: String?) async throws -> AgentReminder? { throw BrainError.notPaired }
    func reopenReminder(id: String, moment: ReminderMoment?) async throws -> AgentReminder? { throw BrainError.notPaired }
    func letGoReminder(id: String) async throws -> AgentReminder? { throw BrainError.notPaired }
    func patchReminder(id: String, title: String?, notes: String?, nextStep: String?, due: String?) async throws
        -> AgentReminder? { throw BrainError.notPaired }
    func reminderUpdate(card: Card.ReminderUpdate, op: TodoUpdateOp) async throws -> TodoUpdateAnswer { throw BrainError.notPaired }
    func send(_ request: SendRequest, threadID: String) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { $0.finish(throwing: BrainError.notPaired) }
    }
    func stop(threadID: String, clientId: String) async throws -> Bool { throw BrainError.notPaired }
    func react(threadID: String, messageID: String, reaction: String?) async throws { throw BrainError.notPaired }
    func branch(threadID: String, messageID: String) async throws -> ThreadSummary { throw BrainError.notPaired }
    func searchMessages(_ query: String, limit: Int) async throws -> [MessageHit] { throw BrainError.notPaired }
    func attachment(path: String) async throws -> Data { throw BrainError.notPaired }
    func uploadAudio(clientID: String, file: URL) async throws -> String { throw BrainError.notPaired }
    func speak(text: String) async throws -> Data { throw BrainError.notPaired }
    func registerActivity(token: String, clientId: String) async throws { throw BrainError.notPaired }
    /// Nothing to start an island for before pairing.
    func registerStartToken(_ token: String) async throws {}
}
