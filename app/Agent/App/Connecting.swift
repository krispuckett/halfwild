import Foundation

/// A phone on its way to its agent, as a state machine: the server's events go in, and out come
/// the stage, the line under the wren, and what to do when it stops. Every stage begins with
/// something that happened (CONTRACT.md, Connect), and nothing here waits or draws.
struct Connecting: Equatable, Sendable {
    enum Stage: Int, Comparable, Sendable, CaseIterable {
        case looking, found, trusted, waking, answering, ready
        static func < (a: Stage, b: Stage) -> Bool { a.rawValue < b.rawValue }
    }

    /// What went wrong, in words, and the one button that helps.
    struct Trouble: Equatable, Sendable {
        enum Fix: Equatable, Sendable { case tryAgain, newCode }
        let words: String
        var fix = Fix.tryAgain
    }

    private(set) var stage = Stage.looking
    /// The stages this try has been through, in order: a server that skips one never shows it.
    private(set) var passed: [Stage] = [.looking]
    private(set) var trouble: Trouble?
    /// The server said hello: the phone is paired, whatever comes after.
    private(set) var paired = false
    /// Nothing has come for a while.
    private(set) var slow = false
    private(set) var mac: MacInfo?
    private(set) var agent: AgentInfo?
    /// What the agent is doing before its first words.
    private(set) var status: String?
    /// The agent's first words so far, and the id they're stored under.
    private(set) var reply = ""
    private(set) var replyID: String?

    /// `paired`: the phone was let in before, and only the hello is still to come.
    init(paired: Bool = false) { self.paired = paired }

    /// Whether the connection has ended, well or not.
    var isOver: Bool { stage == .ready || trouble != nil }

    mutating func take(_ event: ConnectEvent) {
        guard trouble == nil else { return }
        slow = false
        switch event {
        case .answered:
            enter(.found)
        case .hello(_, let mac, _, _):
            paired = true
            self.mac = mac ?? self.mac
            enter(.trusted)
        case .agent(let agent):
            self.agent = agent
            if agent.state == .checking { enter(.waking) }
        case .status(let text):
            status = text
        case .delta(let markdown, let replace):
            reply = replace ? markdown : reply + markdown
            enter(.answering)
        case .done(let id, let first):
            if first { replyID = id } else { reply = "" }
            enter(.ready)
        case .error(_, let message):
            trouble = Trouble(words: message)
        }
    }

    /// An older server, with no `connect`: it answered to the token, so the phone is paired and
    /// there is no hello to wait for.
    mutating func takeOlderServer(_ health: Health) {
        paired = true
        agent = health.agent
        mac = health.mac
        enter(.ready)
    }

    mutating func fail(_ failure: ConnectFailure, host: String) {
        trouble = Self.trouble(failure, host: host, command: mac?.command ?? "./halfwild")
    }

    /// Nothing for a minute after hello.
    mutating func grewSlow() {
        if paired, !isOver { slow = true }
    }

    /// The person tries again: from the start, keeping what the phone already has.
    mutating func tryAgain() {
        trouble = nil
        slow = false
        status = nil
        reply = ""
        stage = .looking
        passed = [.looking]
    }

    private mutating func enter(_ next: Stage) {
        guard next > stage else { return }
        stage = next
        passed.append(next)
    }

    // MARK: Words

    /// The one line under the wren at a stage; nil once the agent's own words are there. `fresh`:
    /// the stage has only just come up, and says its own name before what the agent is doing.
    func line(at stage: Stage, fresh: Bool = false) -> String? {
        switch stage {
        case .looking: "Looking for your Mac"
        case .found: "Found your Mac"
        case .trusted: mac.map { "Connected to \($0.name)" } ?? "Connected to your Mac"
        case .waking: (fresh ? nil : status) ?? "Waking \(waking)"
        case .answering: nil
        case .ready: reply.isEmpty ? "Connected" : nil
        }
    }

    /// Who is waking. Practice replies go by the agent's own name, since nobody is behind them.
    private var waking: String {
        guard let agent, agent.id != "fake" else { return Brand.name }
        return agent.label
    }

    static let slowWords = "\(Brand.name) is taking a while. It may still answer."

    /// The app's own words, for when the server has none.
    static func trouble(_ failure: ConnectFailure, host: String, command: String = "./halfwild") -> Trouble {
        switch failure {
        case .badLink:
            Trouble(words: "That isn't a \(Brand.name) link. On your Mac, run \(command) pair.", fix: .newCode)
        case .offline:
            Trouble(words: "This iPhone is offline.")
        case .unreachable, .dropped:
            Trouble(words: host.lowercased().hasSuffix(".ts.net")
                ? "Can't reach your Mac. Open Tailscale on this iPhone and check it's connected."
                : "Can't reach your Mac. Check it's awake, then run \(command) there.")
        case .quiet:
            Trouble(words: "Your Mac answered, then went quiet. On your Mac, run \(command).")
        case .notRunning:
            Trouble(words: "Your Mac is there, and \(Brand.name) isn't running. On your Mac, run \(command).")
        case .unknownCode:
            Trouble(words: "Your Mac answered, and it doesn't know this code. On your Mac, run \(command) pair.", fix: .newCode)
        case .refused(let words, let newCode):
            Trouble(words: words, fix: newCode ? .newCode : .tryAgain)
        case .notSaved:
            Trouble(words: "This iPhone couldn't keep the pairing. Unlock it, then try again.")
        }
    }
}

/// What the screen shows of a connection: the same stages, each held long enough to be read and
/// never before it's true. A stage already seen on an earlier try goes by at once.
struct StagePace: Equatable, Sendable {
    private(set) var shown = Connecting.Stage.looking
    private(set) var troubled = false
    private var since: TimeInterval
    /// The furthest stage an earlier try showed.
    private var seen: Connecting.Stage?

    init(at now: TimeInterval) { since = now }

    /// Long enough for the wren to answer it. Looking is longer: it has to get off its twig.
    static func hold(_ stage: Connecting.Stage) -> TimeInterval { stage == .looking ? 1.3 : 0.9 }

    /// Moves on by at most one stage; true when what's shown changed.
    mutating func advance(_ connecting: Connecting, at now: TimeInterval) -> Bool {
        guard !troubled else { return false }
        let quick = shown != .looking && seen.map { shown <= $0 } ?? false
        guard now - since >= (quick ? 0 : Self.hold(shown)) else { return false }
        if let next = connecting.passed.first(where: { $0 > shown }) {
            shown = next
            since = now
            return true
        }
        if connecting.trouble != nil {
            troubled = true
            return true
        }
        return false
    }

    mutating func tryAgain(at now: TimeInterval) {
        seen = max(seen ?? shown, shown)
        shown = .looking
        troubled = false
        since = now
    }
}
