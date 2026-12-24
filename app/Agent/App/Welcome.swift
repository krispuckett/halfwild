import Observation
import SwiftUI
import UIKit

/// The first minutes: a wren on its twig, a code from the Mac, the flight while the phone finds
/// its agent, and the agent's first words. It runs the connection (ConnectClient) into the state
/// machine (Connecting), holds each stage long enough to read (StagePace), and tells the wren
/// (WelcomeSim.cues) and the screen (WelcomeView) what is so. At the end the whole scene
/// goes up into the thinking island (IslandArrival), and the thread is under it.
@MainActor
@Observable
final class Welcome {
    enum Step: Equatable {
        /// The first screen: the wren, one line, one button.
        case perch
        /// What to do on the Mac, and the two ways to bring its code here.
        case code
        /// The camera is looking for the code.
        case scan
        /// A link in hand: the flight, the first words, or what stopped them.
        case connect
    }

    private(set) var step: Step
    private(set) var connecting = Connecting()
    private(set) var pace = StagePace(at: 0)
    /// The line under the wren.
    private(set) var line: String?
    /// As much of the agent's first words as the wren has sung.
    private(set) var words = ""
    /// How many words that is, and how far in the newest one is.
    private(set) var wordsShown = 0.0
    /// All of them, and nothing left to wait for.
    private(set) var sung = false
    /// The thread is mounted under the scene, ready to be seen.
    private(set) var threadReady = false
    /// When the scene began to go up into the island.
    private(set) var handoff: Date?
    /// A scanned or pasted text that wasn't a link.
    private(set) var badLink = false
    /// The flight has gone on long enough to offer a way out of it.
    private(set) var offersWayOut = false

    /// The phone is paired already and the person said yes to another Mac: they can still go back.
    let switching: Bool
    @ObservationIgnored let runner: IslandSimRunner<WelcomeSim>
    let arrival: IslandArrival

    /// The hello came: keeps the pairing, and says whether it could.
    @ObservationIgnored var adopt: (PairingLink, Connecting) -> Bool = { _, _ in false }
    /// Puts the thread under the welcome, called before `threadReady` lets it mount: the island
    /// has to know the scene is coming when it first appears.
    @ObservationIgnored var layThread: () -> Void = {}
    /// The thread under the welcome has its messages.
    @ObservationIgnored var threadIsIn: () -> Bool = { true }
    /// Over: the scene is in the island, or was let go. `opened`: into the thread.
    @ObservationIgnored var end: (_ opened: Bool) -> Void = { _ in }

    @ObservationIgnored private let client: any ConnectClient
    @ObservationIgnored private var link: PairingLink?
    /// The link as it was opened; `link` moves on to the phone's own token.
    @ObservationIgnored private var opened: PairingLink?
    @ObservationIgnored private var stream: Task<Void, Never>?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var heardAt = Date.distantPast
    /// When this flight began, less any time the app was away.
    @ObservationIgnored private var flownAt = Date.distantPast
    /// When the person last came back to the app, until it has been worth another try.
    @ObservationIgnored private var backAt: Date?
    @ObservationIgnored private var landedAt: Date?
    @ObservationIgnored private var sungAt: Date?
    @ObservationIgnored private var tickedAt = Date.distantPast
    /// The wren's beats: one for each stage shown.
    @ObservationIgnored private var beats: Float = 0
    @ObservationIgnored private var beatAt = Date.distantPast

    /// Nothing for this long after hello, and the screen says so.
    static let patience: TimeInterval = 60
    /// An answer with no hello in it for this long isn't going to have one: a hello comes at once.
    static let helloPatience: TimeInterval = 15
    /// How long the wren flies before a way out shows: sooner while it's still looking for the Mac
    /// than once the agent is waking, which can take a while and still be well.
    static func wayOut(at stage: Connecting.Stage) -> TimeInterval { stage < .trusted ? 8 : 20 }
    /// How long the landing takes, from the first word heard to the first one sung.
    static let landing: TimeInterval = 1.5

    init(step: Step = .perch, switching: Bool = false, client: any ConnectClient, screen: CGSize) {
        self.step = step
        self.switching = switching
        self.client = client
        runner = IslandSimRunner(perchedIn: WelcomeStage.frame(for: screen))
        arrival = IslandArrival(runner: runner)
    }

    // MARK: What the person does

    func askForCode() { step = .code }

    func scan() {
        badLink = false
        step = .scan
    }

    func stopScanning() { if step == .scan { step = .code } }

    /// A scanned, pasted or opened link. False for anything else, which the screen then says.
    @discardableResult
    func open(_ raw: String) -> Bool {
        guard let link = PairingLink(raw) else {
            if step == .perch { step = .code }
            badLink = true
            announce(Connecting.trouble(.badLink, host: "").words)
            return false
        }
        begin(link)
        return true
    }

    /// `paired`: the phone is in already, and only the agent's hello is still to come.
    func begin(_ link: PairingLink, paired: Bool = false) {
        guard handoff == nil else { return }
        badLink = false
        if let opened, opened.isSame(as: link) {
            // On its way with this one already.
            if step == .connect, connecting.trouble == nil { return }
        } else {
            opened = link
            self.link = link
            connecting = Connecting(paired: paired)
        }
        step = .connect
        connecting.tryAgain()
        pace = StagePace(at: now)
        takeOff()
        run()
    }

    func tryAgain() {
        if connecting.trouble?.fix == .newCode {
            runner.sim.cues?.watching = false
            scan()
            return
        }
        connecting.tryAgain()
        pace.tryAgain(at: now)
        takeOff()
        run()
    }

    /// Back from Tailscale, Settings or a locked phone: what stopped may be mended, so it tries
    /// again by itself. A spent code waits for a new one.
    func cameBack() {
        guard step == .connect, handoff == nil else { return }
        backAt = .now
        guard let trouble = connecting.trouble, trouble.fix == .tryAgain else { return }
        if pace.troubled { return tryAgain() }
        // Not said yet, so the flight just goes on.
        connecting.tryAgain()
        run()
    }

    /// Another code, from a link that didn't work, or a flight they called off.
    func startOver() {
        stream?.cancel()
        clock?.cancel()
        runner.sim.cues = .init()
        step = .code
    }

    /// Into the app without the agent's first words: they said open it anyway.
    func openAnyway() {
        stream?.cancel()
        runner.sim.cues?.flying = false
        runner.sim.cues?.watching = false
        lay()
        goUp(after: runner.sim.isUp ? Self.landing : 0)
    }

    /// Practice data: the same way in, with nothing to say yet.
    func lookAround() {
        lay()
        goUp(after: 0)
    }

    /// Back to the Mac the phone was paired with.
    func cancel() {
        stop()
        end(false)
    }

    /// The words are done, and the person tapped.
    func tapped() { if sung { goUp(after: 0) } }

    func stop() {
        stream?.cancel()
        clock?.cancel()
    }

    private func lay() {
        layThread()
        threadReady = true
    }

    // MARK: The connection

    private func run() {
        heardAt = .now
        stream?.cancel()
        stream = Task { [weak self] in await self?.connect() }
        clock?.cancel()
        clock = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick(.now)
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    private func connect() async {
        var tries = 0
        while !Task.isCancelled, var link {
            do {
                for try await event in client.connect(link) {
                    guard !Task.isCancelled else { return }
                    heardAt = .now
                    if case .hello(_, _, _, let token) = event {
                        // The phone's own token from here on, for this try and the next.
                        if let token { link.proof = .token(token) }
                        var greeted = connecting
                        greeted.take(event)
                        guard adopt(link, greeted) else { throw ConnectFailure.notSaved }
                        self.link = link
                    }
                    connecting.take(event)
                    if connecting.isOver { return }
                }
                throw ConnectFailure.dropped
            } catch let failure as ConnectFailure {
                // A connection lost halfway is asked for again before a word is said.
                if failure == .dropped || (failure == .unreachable && tries > 0), tries < 3 {
                    tries += 1
                    try? await Task.sleep(for: .seconds(2))
                    continue
                }
                if failure == .unknownCode, case .token = link.proof, await olderServer(link) { return }
                guard !Task.isCancelled else { return }
                // Its time ran out while the app was away: once more, now that they're back.
                if let backAt, Date.now.timeIntervalSince(backAt) < 2, Connecting.trouble(failure, host: link.host).fix == .tryAgain {
                    self.backAt = nil
                    tries = 0
                    continue
                }
                connecting.fail(failure, host: link.host)
                return
            } catch {
                return
            }
        }
    }

    /// A server from before `connect` answers 404 to it, and answers health to the same token.
    private func olderServer(_ link: PairingLink) async -> Bool {
        guard let health = try? await client.health(link), !Task.isCancelled else { return false }
        var greeted = connecting
        greeted.takeOlderServer(health)
        guard adopt(link, greeted) else { return false }
        connecting = greeted
        return true
    }

    // MARK: What it looks like

    private var now: TimeInterval { Date.now.timeIntervalSinceReferenceDate }

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    /// The turn as the wren reads it: each stage shown is a step.
    func life(at date: Date) -> IslandLife {
        IslandLife(step: Float(min(max(date.timeIntervalSince(beatAt), 0), 1000)), steps: beats)
    }

    private func takeOff() {
        runner.sim.cues = .init(flying: true)
        beats = 0
        beatAt = .distantPast
        landedAt = nil
        sungAt = nil
        sung = false
        words = ""
        wordsShown = 0
        tickedAt = .now
        flownAt = .now
        offersWayOut = false
        say(at: .looking)
    }

    private func land() {
        guard landedAt == nil else { return }
        landedAt = .now
        runner.sim.cues?.flying = false
    }

    private func tick(_ date: Date) {
        let gap = date.timeIntervalSince(tickedAt), dt = min(gap, 0.25)
        tickedAt = date
        // Time the app spent away isn't time the Mac was quiet.
        if gap > 1 {
            heardAt += gap
            flownAt += gap
        }
        if connecting.stage == .found, !connecting.isOver, date.timeIntervalSince(heardAt) > Self.helloPatience, let link {
            stream?.cancel()
            connecting.fail(.quiet, host: link.host)
        }
        if !connecting.isOver, connecting.paired, !connecting.slow, date.timeIntervalSince(heardAt) > Self.patience {
            connecting.grewSlow()
            announce(Connecting.slowWords)
        }
        // Set only when it moves on, so the screen isn't drawn again for every tick.
        var next = pace
        if next.advance(connecting, at: date.timeIntervalSinceReferenceDate) {
            pace = next
            moved(at: date)
        }
        let wayOut = date.timeIntervalSince(flownAt) > Self.wayOut(at: pace.shown)
        if wayOut != offersWayOut { offersWayOut = wayOut }
        let fresh = date.timeIntervalSince(beatAt) < StagePace.hold(pace.shown)
        let now = connecting.line(at: pace.shown, fresh: fresh)
        if now != line { line = now }
        guard let landedAt, !pace.troubled else { return }
        guard date.timeIntervalSince(landedAt) >= (reduceMotion ? 0.3 : Self.landing) else { return }
        sing(for: dt, at: date)
    }

    /// The screen moved on a stage.
    private func moved(at date: Date) {
        if pace.troubled {
            runner.sim.cues = .init(watching: true)
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            if let trouble = connecting.trouble { announce(trouble.words) }
            return
        }
        beats += 1
        beatAt = date
        if pace.shown >= .answering { land() } else { UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.7) }
        say(at: pace.shown)
    }

    /// The words, a few at a time at the pace they're sung: a little quicker the further behind
    /// the agent they are.
    private func sing(for dt: TimeInterval, at date: Date) {
        let all = connecting.reply
        let count = Self.wordEnds(in: all).count
        // The last few wait for the ones after them, which can still move them to the next line.
        let settled = Double(connecting.stage == .ready ? count : max(count - 3, min(count, 1)))
        let behind = settled - wordsShown
        if behind > 0 {
            wordsShown = min(wordsShown + max(9, behind * 1.4) * dt, settled)
            let shown = Self.opening(of: all, words: Int(wordsShown.rounded(.up)))
            if shown != words { words = shown }
        }
        let done = connecting.stage == .ready && pace.shown == .ready && wordsShown >= settled
        let singing = !all.isEmpty && !done
        if runner.sim.cues?.singing != singing { runner.sim.cues?.singing = singing }
        guard done else { return }
        if sungAt == nil {
            arrival.replyID = connecting.replyID
            lay()
            sungAt = date
            sung = true
            if !all.isEmpty { announce("\(Brand.name): \(all)") }
        }
        // VoiceOver reads the words in its own time, and goes on with a tap.
        guard let sungAt, !UIAccessibility.isVoiceOverRunning else { return }
        if date.timeIntervalSince(sungAt) > Self.reading(count) { goUp(after: 0) }
    }

    /// How long the words stay once they're all there.
    nonisolated static func reading(_ words: Int) -> TimeInterval {
        words == 0 ? 0.7 : min(2 + Double(words) * 0.08, 6.5)
    }

    /// Where each word ends, spaces with it.
    nonisolated static func wordEnds(in text: String) -> [String.Index] {
        var ends: [String.Index] = []
        var inWord = false
        for i in text.indices {
            let space = text[i].isWhitespace
            if space && inWord { ends.append(i) }
            inWord = !space
        }
        if inWord { ends.append(text.endIndex) }
        return ends
    }

    nonisolated static func opening(of text: String, words: Int) -> String {
        let ends = wordEnds(in: text)
        guard words > 0, !ends.isEmpty else { return "" }
        return words >= ends.count ? text : String(text[..<ends[words - 1]])
    }

    // MARK: Into the island

    /// The scene goes up into the island once the thread under it is laid out, with the first
    /// words in it.
    private func goUp(after wait: TimeInterval) {
        guard handoff == nil else { return }
        clock?.cancel()
        clock = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            // A thread slow to come is not worth more than a moment's wait.
            var waited = 0
            while !(threadIsIn() && (reduceMotion || arrival.isReady)), waited < 60 {
                try? await Task.sleep(for: .milliseconds(25))
                waited += 1
            }
            // Its messages fade in as they come.
            if connecting.replyID == nil { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            guard !reduceMotion else { return end(true) }
            runner.sim.cues = .init(riding: true)
            handoff = .now
            try? await Task.sleep(for: .seconds(Handoff.duration))
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            arrival.land()
            end(true)
        }
    }

    // MARK: VoiceOver

    private func say(at stage: Connecting.Stage) {
        guard let next = connecting.line(at: stage, fresh: true) else { return }
        line = next
        announce(next)
    }

    private func announce(_ words: String) {
        AccessibilityNotification.Announcement(words).post()
    }
}
