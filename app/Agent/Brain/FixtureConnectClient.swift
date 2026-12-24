#if DEBUG
import Foundation

/// Practice connections, for the welcome with no server: every stage and every way it can go wrong,
/// at the pace a real one has. The events are the lines the contract gives, read by the same decoder.
///
/// `-demoWelcome <script>` opens the welcome on one (Script), `-demoStage <stage>` holds it at a
/// stage (`perch`, `code`, `scan`, `looking`, `found`, `trusted`, `waking`, `answering`), and
/// `-demoWelcomeAuto YES` goes through it all without a tap, trying again when it stops.
actor FixtureConnectClient: ConnectClient {
    enum Script: String, CaseIterable, Sendable {
        /// The whole of it, and the same over a slow line, to an agent that thinks for a while.
        case happy, thinking
        /// The home thread already holds a conversation; a server from before `connect`.
        case again, older
        /// Before hello. All but `offline` and `tailscale` work at the next try or the next code.
        case offline, unreachable, tailscale, stopped, unknown, expired, used
        /// After hello: the check fails, the reply fails, the reply takes over a minute, and the
        /// line drops and comes back.
        case key, signedOut, credit, busy, slow, dropped
    }

    nonisolated let script: Script
    /// Stops here, for a still.
    nonisolated let hold: Connecting.Stage?
    private var tries = 0
    /// The server behind it, paired at hello like a real one, whose home thread holds the agent's
    /// hello once it's said.
    nonisolated let brain = FixtureBrainClient(newlyPaired: ())

    init(script: Script, hold: Connecting.Stage? = nil) {
        self.script = script
        self.hold = hold
    }

    static let host = "sams-macbook-air.tail1234.ts.net"
    static let link = PairingLink(host: host, proof: .code("9f2c4be17a0d4c6e8b35d1f07a62c9e4", clientId: "practice"))
    static let words = "Hi Sam. The tomato bed is due for water today, and the garlic is ready to go in along the back fence. Want the week's list?"
    static let replyID = "m_hello"

    private static let hello = #"{"name":"\#(Brand.name)","mac":{"name":"Sam's MacBook Air","command":"~/halfwild/halfwild"},"phone":"p_3f9a21c0","token":"practice-token-practice-token-practice"}"#
    private static func agent(_ state: String) -> String {
        #"{"id":"codex","label":"Codex","state":"\#(state)","access":"look","folder":"garden"}"#
    }

    nonisolated func connect(_ link: PairingLink) -> AsyncThrowingStream<ConnectEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.play(link) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    nonisolated func health(_ link: PairingLink) async throws -> Health {
        Health(ok: true, name: Brand.name, model: "claude-sonnet-5-5", now: .now)
    }

    private func play(_ link: PairingLink, yield: @Sendable (ConnectEvent) -> Void) async throws {
        tries += 1
        let first = tries == 1
        func pause(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }
        func send(_ event: String, _ data: String) throws {
            if let event = try ConnectEvent.decode(event: event, data: Data(data.utf8)) { yield(event) }
        }
        func reach(_ stage: Connecting.Stage) async throws {
            if let hold, stage > hold { try await pause(3600) }
        }

        try await pause(0.4)
        if first {
            switch script {
            case .offline: throw ConnectFailure.offline
            case .unreachable, .tailscale:
                try await pause(3)
                throw ConnectFailure.unreachable
            case .stopped: throw ConnectFailure.notRunning
            case .unknown: throw ConnectFailure.unknownCode
            case .expired: throw ConnectFailure.refused("This code has run out. On your Mac, run ~/halfwild/halfwild pair for a new one.", newCode: true)
            case .used: throw ConnectFailure.refused("Another phone already used this code. On your Mac, run ~/halfwild/halfwild pair for a new one.", newCode: true)
            default: break
            }
        }
        if script == .older { throw ConnectFailure.unknownCode }

        try await reach(.found)
        yield(.answered)
        try await pause(0.05)
        try await reach(.trusted)
        try send("hello", Self.hello)
        try await reach(.waking)
        try send("agent", Self.agent("checking"))
        try await pause(1.1)
        if first {
            switch script {
            case .key: return try send("error", #"{"stage":"agent","code":"auth","message":"OpenAI didn't accept the key. On your Mac, run ~/halfwild/halfwild key.","retryable":true}"#)
            case .signedOut: return try send("error", #"{"stage":"agent","code":"auth","message":"Antigravity is signed out on your Mac. Run agy login there.","retryable":true}"#)
            case .credit: return try send("error", #"{"stage":"agent","code":"billing","message":"Your OpenAI account is out of credit. Add some at platform.openai.com.","retryable":true}"#)
            case .dropped: return
            default: break
            }
        }
        try send("agent", Self.agent("ready"))
        if script == .again { return try send("done", #"{"first":false}"#) }
        try await reach(.answering)
        try send("status", #"{"text":"Thinking"}"#)
        try await pause(script == .thinking ? 3 : 0.9)
        if script == .thinking {
            for (text, wait) in [("Looking through files", 3.5), ("Reading garden plan", 3.0)] {
                try send("status", #"{"text":"\#(text)"}"#)
                try await pause(wait)
            }
        }
        if script == .busy, first {
            return try send("error", #"{"stage":"hello","code":"busy","message":"OpenAI is having trouble right now. Try again in a minute.","retryable":true}"#)
        }
        if script == .slow { try await pause(first ? 75 : 1) }
        // Words come a few at a time, as a model sends them.
        let ends = Welcome.wordEnds(in: Self.words)
        for n in stride(from: 3, through: ends.count + 2, by: 3) {
            yield(.delta(markdown: Welcome.opening(of: Self.words, words: n), replace: true))
            try await pause(0.13)
        }
        await brain.greet(id: Self.replyID, words: Self.words)
        try send("done", #"{"id":"\#(Self.replyID)","first":true,"durationMs":2100}"#)
    }
}
#endif
