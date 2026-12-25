import Foundation
import Network
import Observation
import os
import SwiftUI
import UIKit

@MainActor
@Observable
final class AppModel {
    /// The thread a message goes to when nothing else is chosen.
    /// Nonisolated so it can be named off the main actor.
    nonisolated static let messagesThreadID = "messages"

    private(set) var client: any BrainClient
    /// Bumped when the client changes, so every screen rebuilds against it.
    private(set) var generation = 0
    /// The first minutes, while the phone isn't paired or is on its way to another Mac; nil the
    /// rest of the time.
    private(set) var welcome: Welcome?
    /// A pairing link for another Mac, opened while paired: the person is asked first.
    var newMac: PairingLink?
    /// Which agent answers and the Mac it runs on, as the server last said.
    private(set) var agent: AgentInfo?
    private(set) var mac: MacInfo?
    /// The model it answers with, for a server that names no agent.
    private(set) var modelName: String?
    /// The welcome's scene on its way up into the thinking island, until the island folds.
    private(set) var arrival: IslandArrival?
    /// Paired, and the agent never got to say hello (the app was closed as it woke, or it couldn't
    /// answer): the welcome takes up from there at the next launch.
    private(set) var helloWaits = false
    /// The host that hello is owed by.
    private static let helloKey = "connect.hello"
    /// Set by -demoTalk in a debug build; the composer's mic takes it and listens.
    var talkRequested = false
    /// A message to scroll to and highlight once its thread is on screen (from search).
    var messageTarget: String?
    /// Where the To-dos page opens: the list, or a card row tapped for a to-do's own page.
    var todosPageStart: TodosPageStart?
    /// A to-do to open in the panel, from its notification: the server's id.
    var todoRequest: String?
    /// Kept on the phone as they change, so a cold launch shows them before the server answers.
    private(set) var threads: [ThreadSummary] = [] {
        didSet { if keeping { offline?.save(threads: threads) } }
    }
    /// Off while what the phone kept is put back, so it isn't written straight out again.
    @ObservationIgnored private var keeping = true
    /// The last thread list didn't load: an empty panel then says so, with Try again,
    /// instead of "No threads yet.", so no signal never reads as no threads.
    private(set) var threadsFailed = false
    private(set) var currentThreadID = AppModel.messagesThreadID
    var showsThreads = false
    private(set) var cardMemory = CardMemory()
    /// What lets the server start a share's island.
    @ObservationIgnored var startToken = StartToken.shared
    /// What waits in each thread's field.
    private(set) var drafts: Drafts
    /// A short line the composer (and the threads panel) shows: one said for a few
    /// seconds, else the server out of reach, in plain words, until it's back.
    var notice: String? { passing ?? standing }
    /// The part of it that stays: the server out of reach, or turning this phone down.
    var standing: String? { reach.words(command: macCommand) ?? refusal?.words }
    /// The one said for a few seconds, over the field when words in it cover the placeholder.
    private(set) var passing: String?
    /// The server answering but refusing (a revoked pairing, its own failure), said in the notice
    /// until it answers again.
    private(set) var refusal: Reach.Refusal?
    /// Where the server stands. While it can't be reached, sends wait in the outbox.
    private(set) var reach = Reach.unknown
    /// The phone's copy of the threads, their newest pages and the outbox (live only).
    private(set) var offline: OfflineStore?
    @ObservationIgnored private var network: NWPathMonitor?
    @ObservationIgnored private var networkUp = true
    @ObservationIgnored private var probing: Task<Void, Never>?
    private var conversations: [String: Conversation] = [:]

    /// What the server answers past the core (Features): the list from GET health, less what
    /// answered 404. Every control for a feature asks here first.
    private(set) var features = Features.unknown {
        didSet { Features.current = features }
    }

    func has(_ name: Features.Name) -> Bool { features.has(name) }

    /// A feature's route answered 404: its controls go until the next pairing.
    func lacks(_ name: Features.Name) {
        guard !features.missing.contains(name) else { return }
        features.missing.insert(name)
    }

    /// The To-dos row in Pages, the card and the page: only with the feature and a list to show. A
    /// list that hasn't come yet shows nothing rather than a spinner.
    var showsTodos: Bool { has(.todos) && agentReminders != nil }

    /// The server's to-dos (GET /reminders), the To-dos page's whole list: the why, the moment,
    /// caught and acting, where it came from and how old it is. Kept
    /// here like Upcoming so the card opens with them in place: fetched when the chat appears,
    /// when the app comes back and on the server's "reminders" wake. Nil before the first fetch,
    /// and from a server without the route.
    var agentReminders: [AgentReminder]?
    var todoListHeight: CGFloat = 0
    /// Set while a to-do row leaves or changes shape, so the card follows it in the same
    /// spring instead of snapping to its new height.
    @ObservationIgnored var todosMoveUntil = Date.distantPast
    /// The last to-dos done or let go by hand, for the To-dos page's Undo (offerUndo).
    var todoUndo: TodoUndo?

    /// The server's list, fetched again.
    func refreshTodos() async {
        await refreshAgentReminders()
    }

    /// A message already on the phone, for a row's peek: the thread's newest when `id` is nil;
    /// nil when its thread hasn't loaded it.
    func loadedMessage(_ id: String?, in threadID: String) -> Message? {
        guard let entries = conversations[threadID]?.entries else { return nil }
        guard let id else { return entries.last?.message }
        return entries.last { $0.message.id == id }?.message
    }

    /// The tidy's Undo (PATCH /threads/:id, archived false): the thread back out of the archive.
    @discardableResult
    func unarchive(threadID: String) async -> Bool {
        do {
            let thread = try await client.updateThread(id: threadID, patch: ThreadPatch(archived: false))
            if let index = threads.firstIndex(where: { $0.id == threadID }) { threads[index] = thread } else { threads.append(thread) }
            return true
        } catch {
            return false
        }
    }

    /// Messages sent while a reply was streaming (words said or
    /// typed in the chat), by thread, in order. They show as Queued bubbles and go one
    /// at a time as each turn finishes. Sends made while the server can't be reached wait
    /// here too, and all of it is kept on disk: the outbox, sent when the server is back.
    private(set) var queuedAsks: [String: [QueuedMessage]] = [:] {
        didSet { if keeping { keepOutbox() } }
    }
    /// The retry key of every message this model has held in its outbox. One in the file it
    /// never held was written while the app was away (a notification's Reply); one it
    /// held and no longer does went, or was taken back, and isn't taken in again.
    @ObservationIgnored private var heldOutbox: Set<String> = []
    /// `OfflineStore.keptAway` as of the last look at the file.
    @ObservationIgnored private var keptAwaySeen = 0
    /// Threads whose reply landed while you were in another one: marked unread until you
    /// open it (the server's count stays 0 while the app is connected).
    private(set) var landedElsewhere: Set<String> = []
    /// Threads whose words came in with nobody looking, the threads over them or the app away: read once
    /// the thread is there to be seen.
    @ObservationIgnored private var leftUnread: Set<String> = []
    /// Messages that came straight back unsent, by retry key, and when each may go again. With a server
    /// that answered everything but the send, one went round and round with no pause.
    @ObservationIgnored private var cameStraightBack: [String: (times: Int, until: Date)] = [:]
    private var creatingThread = false
    /// The lists on their way, so an older answer never lands over a newer one.
    @ObservationIgnored private var threadLists = Asks()
    @ObservationIgnored var todoLists = Asks()
    @ObservationIgnored private let defaults: UserDefaults
    private let imageCache = NSCache<NSString, UIImage>()

    /// `offlineFolder`: where the phone keeps its copy; by default one folder per live
    /// server, and none for practice data.
    /// `defaults`: where a memo waiting for the server is kept.
    init(client: any BrainClient = BrainSource.makeClient(), offlineFolder: URL? = nil, defaults: UserDefaults = .standard) {
        self.client = client
        #if DEBUG
        if WelcomeDemo.isOn { self.client = UnpairedBrainClient() }
        #endif
        self.defaults = defaults
        drafts = Drafts(host: (client as? LiveBrainClient)?.base.host(), defaults: defaults)
        // The Share extension reads the pairing from a shared keychain group.
        if let live = client as? LiveBrainClient, let host = live.host {
            Keychain.shareWithExtensions(token: live.token, host: host)
        }
        let kept = offlineFolder.map(OfflineStore.init(folder:)) ?? OfflineStore.for(client)
        offline = kept
        cardMemory = CardMemory(file: kept?.folder.appending(path: "cards.json"))
        restore()
        Features.report = { [weak self] in self?.lacks($0) }
        // Kept photos and parsed replies go when iOS asks for memory back: held, iOS closed the app
        // instead. What's on screen keeps its own, and the rest is made again.
        _ = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil,
                                                   queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.imageCache.removeAllObjects()
                ParsedMarkdown.letGo()
            }
        }
        lookForHello()
    }

    /// What the phone kept from this server: the threads as last seen and the outbox.
    private func restore() {
        keeping = false
        threads = offline?.threads() ?? []
        keptAwaySeen = OfflineStore.keptAway
        queuedAsks = offline?.outbox() ?? [:]
        heldOutbox = Set(queuedAsks.values.joined().map(\.clientId))
        // The features this server listed last time, so the controls match before health answers.
        features = client is FixtureBrainClient ? .practice : liveHost.flatMap { Features.kept(for: $0, in: defaults) } ?? .unknown
        // The To-dos as last seen, so the tab draws with no signal.
        agentReminders = nil
        restoreTodos()
        keeping = true
        network?.cancel()
        network = offline == nil ? nil : Self.watchNetwork(for: self)
    }

    var needsPairing: Bool { client is UnpairedBrainClient }

    /// The screen's size, for the welcome's scene.
    private static var screen: CGSize {
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.bounds.size ?? CGSize(width: 402, height: 874)
    }

    /// A launch before the first unlock cannot read the Keychain, because the token is stored
    /// `AfterFirstUnlock`. The model took an `UnpairedBrainClient` and kept it for the life of
    /// the process, so after a reboot the app opened on the pairing screen until it was force
    /// quit. Coming to the front, it looks again, and connects only if the look
    /// turns up something other than unpaired.
    func lookForPairingAgain() {
        guard needsPairing else { return }
        #if DEBUG
        if WelcomeDemo.isOn { return }
        #endif
        let next = BrainSource.makeClient()
        guard !(next is UnpairedBrainClient) else { return }
        welcome?.stop()
        welcome = nil
        connect(next)
        lookForHello()
    }

    /// Whether this launch begins with the hello. Once they've said anything themselves the moment
    /// has passed.
    private func lookForHello() {
        guard isLive, let host = liveHost, defaults.string(forKey: Self.helloKey) == host else { return }
        let begun = offline?.page(Self.messagesThreadID)?.messages.isEmpty == false || queuedAsks[Self.messagesThreadID]?.isEmpty == false
        if begun { defaults.removeObject(forKey: Self.helloKey) } else { helloWaits = true }
    }
    var isLive: Bool { client is LiveBrainClient }
    /// What to type on the Mac to start the server: its own word, kept with the pairing for a launch that
    /// can't reach it.
    var macCommand: String { mac?.command ?? liveHost.flatMap { MacInfo.keptCommand(for: $0, in: defaults) } ?? "./halfwild" }
    var liveHost: String? { UserDefaults.standard.string(forKey: LiveBrainClient.hostKey) }

    // MARK: Pairing

    /// The welcome, once the app is really on screen and there is no pairing to be read: a launch
    /// before the phone's first unlock has one it can't read yet (lookForPairingAgain).
    func welcomeIfNeeded(at step: Welcome.Step = .perch) {
        guard welcome == nil else { return }
        if needsPairing { return startWelcome(at: step) }
        guard helloWaits else { return }
        helloWaits = false
        guard let live = client as? LiveBrainClient, let liveHost else { return }
        startWelcome(at: .connect)
        welcome?.begin(PairingLink(host: liveHost, proof: .token(live.token)), paired: true)
    }

    /// `client`: what reaches the server; a test's own.
    func startWelcome(at step: Welcome.Step, switching: Bool = false, client: (any ConnectClient)? = nil) {
        welcome?.stop()
        let next = Welcome(step: step, switching: switching, client: client ?? Self.connector, screen: Self.screen)
        next.adopt = { [weak self] link, connecting in self?.adopt(link, connecting) ?? false }
        next.layThread = { [weak self, weak next] in if let next { self?.layThread(under: next) } }
        next.threadIsIn = { [weak self] in self?.threadIsIn ?? true }
        next.end = { [weak self] opened in self?.endWelcome(opened: opened) }
        welcome = next
    }

    /// What reaches a server for the first time; practice in a debug build's -demoWelcome.
    private static var connector: any ConnectClient {
        #if DEBUG
        if let practice = WelcomeDemo.client { return practice }
        #endif
        let device = UIDevice.current
        return LiveConnectClient(phone: .init(name: device.name, model: DeviceModel.identifier,
                                              system: "\(device.systemName) \(device.systemVersion)"))
    }

    /// The server said hello: the token goes into the Keychain, and only then is anything else
    /// about the new pairing kept. Asked again with the same pairing, it changes nothing.
    private func adopt(_ link: PairingLink, _ connecting: Connecting) -> Bool {
        #if DEBUG
        if let practice = WelcomeDemo.client {
            if needsPairing { connect(practice.brain) }
            agent = connecting.agent
            mac = connecting.mac
            return true
        }
        #endif
        guard case .token(let token) = link.proof else { return false }
        letPracticeMemosGo()
        agent = connecting.agent
        mac = connecting.mac
        if let live = client as? LiveBrainClient, live.token == token, liveHost == link.host { return true }
        // The Mac the phone is leaving forgets it, once the new one has it.
        let leaving = isLive && liveHost != link.host ? client as? LiveBrainClient : nil
        Keychain.store(token, account: LiveBrainClient.tokenAccount)
        guard Keychain.load(account: LiveBrainClient.tokenAccount) == token else {
            if let old = client as? LiveBrainClient { Keychain.store(old.token, account: LiveBrainClient.tokenAccount) }
            return false
        }
        if let leaving {
            offline?.erase()
            drafts.forget()
            ReminderHandover.forget()
            IslandMemoQueue.forget(in: defaults)
            Task { try? await leaving.disconnect() }
        }
        UserDefaults.standard.set(link.host, forKey: LiveBrainClient.hostKey)
        Keychain.shareWithExtensions(token: token, host: link.host)
        BrainSource.choose(practice: false)
        // Owed from here until its words are in the thread. An older server never says one.
        if connecting.isOver { defaults.removeObject(forKey: Self.helloKey) } else { defaults.set(link.host, forKey: Self.helloKey) }
        dropRequests()
        connect(BrainSource.makeClient())
        return true
    }

    /// The welcome is over: up in the island with the thread under it, or let go of.
    private func endWelcome(opened: Bool) {
        guard let done = welcome else { return }
        done.stop()
        if done.arrival.landed {
            // The island has it now, until it folds.
            welcome = nil
        } else {
            withAnimation(.easeInOut(duration: 0.4)) { welcome = nil }
            arrival = nil
            if opened {
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    await considerNotifications()
                }
            }
        }
        if opened { Task { await probe() } }
    }

    /// The thread goes under the welcome, with the island open and waiting for its scene.
    private func layThread(under welcome: Welcome) {
        if welcome.connecting.stage == .ready { defaults.removeObject(forKey: Self.helloKey) }
        // Straight into practice data: they chose to look around.
        if needsPairing { usePracticeData(true) }
        welcome.arrival.folded = { [weak self] in
            guard let self, arrival != nil else { return }
            arrival = nil
            Task { await self.considerNotifications() }
        }
        // With Reduce Motion the scene only fades, so the island never opens for it.
        if !UIAccessibility.isReduceMotionEnabled { arrival = welcome.arrival }
    }

    /// Whether the thread under the welcome has what it will show.
    private var threadIsIn: Bool { currentConversation.loaded || currentConversation.loadError != nil }

    // MARK: Notifications

    /// This server can send some: it lists `liveActivity` once it has Apple's key.
    var sendsNotifications: Bool {
        isLive && Push.entitled && features.listed?.contains(Features.Name.liveActivity.rawValue) == true
    }

    /// The thread's question about notifications (NotifyCard).
    private(set) var notifyAsk = NotifyAsk()
    private static let laterKey = "notifications.later"

    /// Asked in the thread, after the agent's first words: only when iOS hasn't asked yet, they
    /// haven't said not now, and this server can send any.
    func considerNotifications() async {
        var able = sendsNotifications
        #if DEBUG
        able = able || WelcomeDemo.isOn
        #endif
        guard able, Push.entitled, !defaults.bool(forKey: Self.laterKey), await Push.status() == .notDetermined,
              isOnMessages, currentConversation.entries.contains(where: { $0.message.role == .agent }) else { return }
        notifyAsk.want()
    }

    /// The thread is quiet, so the question comes up.
    func showNotifyAsk() { notifyAsk.show() }

    /// A message went, so the question steps aside until its answer is in.
    func setNotifyAskAside() { notifyAsk.setAside() }

    func answerNotifications(_ yes: Bool) {
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : Theme.spring) { notifyAsk = NotifyAsk() }
        if yes { Task { await Push.enable() } } else { defaults.set(true, forKey: Self.laterKey) }
    }

    /// A pairing link, opened from the camera or by the Mac. Unpaired, the welcome takes it. Paired,
    /// a link to the same Mac changes nothing while that pairing works, and one to any other asks.
    func pair(link raw: String) {
        guard let link = PairingLink(raw) else {
            if let welcome { welcome.open(raw) } else { say("That isn't a \(Brand.name) link") }
            return
        }
        guard isLive, let live = client as? LiveBrainClient else {
            if let welcome { return welcome.begin(link) }
            startWelcome(at: .connect)
            welcome?.begin(link)
            return
        }
        guard liveHost == link.host else {
            newMac = link
            return
        }
        Task {
            do {
                _ = try await live.health()
            } catch BrainError.notFound, BrainError.unauthorized {
                // That Mac no longer knows this phone.
                switchMac(to: link)
            } catch {
                heard(error)
            }
        }
    }

    /// They said yes to another Mac. This pairing stays until the new one says hello.
    func switchMac(to link: PairingLink) {
        newMac = nil
        withAnimation(.easeInOut(duration: 0.4)) { startWelcome(at: .connect, switching: true) }
        welcome?.begin(link)
    }

    /// What hasn't reached your agent and would go with the pairing, in plain words ("3 messages
    /// and 1 to-do change haven't reached" and the agent's name): the outbox, what the server turned
    /// down and is kept for a Try again, the voice memos, and the to-dos' outbox. Nil with nothing waiting.
    var unsentBeforeUnpair: String? {
        Self.unsent(messages: queuedAsks.values.reduce(offline?.failedCount() ?? 0) { $0 + $1.count },
                    memos: IslandMemoQueue.all(in: defaults).count, todos: ReminderHandover.pending.count)
    }

    /// Voice memos and to-do changes too: they went with the pairing without a word.
    static func unsent(messages: Int, memos: Int = 0, todos: Int = 0) -> String? {
        let counts = [(messages, "message"), (memos, "voice memo"), (todos, "to-do change")].filter { $0.0 > 0 }
        guard !counts.isEmpty else { return nil }
        let parts = counts.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
        let named = parts.count == 1 ? parts[0] : parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
        let one = counts.count == 1 && counts[0].0 == 1
        return "\(named) \(one ? "hasn't" : "haven't") reached \(Brand.name)"
    }

    func unpair() {
        // The server forgets this phone too, if it can be told; nothing waits for it.
        if let live = client as? LiveBrainClient { Task { try? await live.disconnect() } }
        // What the phone kept from this server goes with the pairing, its to-do changes and voice memos
        // too: kept, they went to whichever server the phone paired with next.
        offline?.erase()
        offline = nil
        drafts.forget()
        ReminderHandover.forget()
        IslandMemoQueue.forget(in: defaults)
        Keychain.delete(account: LiveBrainClient.tokenAccount)
        Keychain.delete(account: Keychain.hostAccount)
        UserDefaults.standard.removeObject(forKey: LiveBrainClient.hostKey)
        defaults.removeObject(forKey: Self.helloKey)
        BrainSource.choose(practice: false)
        dropRequests()
        connect(BrainSource.makeClient())
        welcomeIfNeeded()
    }

    /// A memo still waiting in practice data is for nobody else: kept, it went to the Mac paired next.
    /// With a pairing under practice data, what waits may be for that Mac, and stays.
    private func letPracticeMemosGo() {
        guard client is FixtureBrainClient, liveHost == nil else { return }
        IslandMemoQueue.forget(in: defaults)
    }

    func usePracticeData(_ on: Bool) {
        letPracticeMemosGo()
        BrainSource.choose(practice: on)
        dropRequests()
        connect(BrainSource.makeClient())
        // Off, from Settings: they asked to pair, so the welcome starts at the code.
        if !on { welcomeIfNeeded(at: .code) }
    }

    /// What was asked for before another server (paired, unpaired, practice data): none of it is
    /// for the new one. A Talk asked for while pairing started the mic after, and a message or a
    /// to-do asked for named the old one's.
    private func dropRequests() {
        talkRequested = false
        MemoRecorder.shared.requested = false
        messageTarget = nil
        todosPageStart = nil
        todoRequest = nil
    }

    func connect(_ next: any BrainClient) {
        client = next
        // Each reply in flight lets go of its Live Activity first, and what was waiting
        // for the old connection goes with it. What the phone kept for the new
        // one (the same server, re-paired) comes back.
        for conversation in conversations.values { conversation.leave() }
        conversations = [:]
        TalkLoop.shared.stop()
        probing?.cancel()
        probing = nil
        reach = .unknown
        refusal = nil
        if !(next is LiveBrainClient) {
            agent = nil
            mac = nil
            modelName = nil
        }
        offline = OfflineStore.for(next)
        restore()
        landedElsewhere = []
        leftUnread = []
        cameStraightBack = [:]
        drafts = Drafts(host: (next as? LiveBrainClient)?.base.host(), defaults: defaults)
        cardMemory = CardMemory(file: offline?.folder.appending(path: "cards.json"))
        currentThreadID = Self.messagesThreadID
        showsThreads = false
        generation += 1
        Task { await loadThreads() }
        Task { await startToken.offer(to: next) }
    }

    var currentThread: ThreadSummary? { threads.first { $0.id == currentThreadID } }
    /// By id, not the thread list: a thread missing from the list (made while the app
    /// was away, or opened before the list loaded) is a work thread, not Messages.
    var isOnMessages: Bool { currentThreadID == Self.messagesThreadID }
    var messagesThread: ThreadSummary? { threads.first(where: \.isMessages) }
    var workThreads: [ThreadSummary] {
        threads.filter { !$0.isMessages }
            .sorted { ($0.isPinned ? 1 : 0, $0.updatedAt) > ($1.isPinned ? 1 : 0, $1.updatedAt) }
    }

    var currentConversation: Conversation { conversation(for: currentThreadID) }

    /// The thread on screen has nothing in it, and nothing waiting to go: a first message sent with the
    /// server out of reach is only in the outbox, and the empty screen hid it.
    var showsEmptyThread: Bool {
        let conversation = currentConversation
        return conversation.loaded && conversation.isEmpty && !conversation.isLoading && conversation.loadError == nil
            && queuedAsks[conversation.threadID] == nil
    }

    func conversation(for threadID: String) -> Conversation {
        if let existing = conversations[threadID] { return existing }
        let conversation = Conversation(threadID: threadID, client: client, offline: offline, defaults: defaults)
        conversation.onTurnFinished = { [weak self, weak conversation] in
            Task { await self?.loadThreads() }
            guard let self, let conversation else { return }
            // Under the open threads nobody saw a reply either: it counted as read there.
            if threadID != self.currentThreadID || (self.showsThreads && conversation.finishedWithReply) {
                self.landedElsewhere.insert(threadID)
            }
            // The agent added, completed or moved a to-do: the list is asked again, since without
            // push no reminders wake comes.
            if conversation.finishedWithTodoCard {
                Task { await self.refreshTodos() }
                // Asked for before a flight and sent after it, a to-do for a day pings by the clock there.
                if self.isLive { Task { await Push.register() } }
            }
            // Out of reach, the rest wait in the outbox until the server is back. A memo you made before
            // the first of them goes first: the thread starts it once this
            // returns, and they follow when its reply is done.
            if var queue = self.queuedAsks[threadID], !queue.isEmpty, self.reach.sends, !conversation.hungUp,
               !conversation.hasMemo(madeBefore: queue[0].queuedAt) {
                let next = queue.removeFirst()
                withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : Theme.spring) {
                    self.queuedAsks[threadID] = queue.isEmpty ? nil : queue
                    if !conversation.send(next.text, attachments: next.attachments, spoken: next.spoken,
                                          clientID: next.clientId, fromNotification: next.fromNotification, quote: next.quote,
                                          timeZone: next.timeZone) {
                        self.queuedAsks[threadID, default: []].insert(next, at: 0)
                    }
                }
            }
        }
        // The first message names a new thread as it's stored, so its name shows while the reply is on
        // its way.
        conversation.onAccepted = { [weak self] in
            guard let self, self.threads.first(where: { $0.id == threadID })?.title == ThreadSummary.unnamed else { return }
            Task { await self.loadThreads() }
        }
        conversation.isOnScreen = { [weak self] in
            UIApplication.shared.applicationState != .background && self?.currentThreadID == threadID
                && self?.showsThreads == false
        }
        conversation.onLeftUnread = { [weak self] in
            guard let self else { return }
            leftUnread.insert(threadID)
            // The threads are up over it: its row says so.
            if threadID == currentThreadID, showsThreads { Task { await self.loadThreads() } }
        }
        conversation.macCommand = { [weak self] in self?.macCommand ?? "./halfwild" }
        // Only this source's: a conversation left behind by a re-pairing set the new one's reach
        // with the old one's answer.
        conversation.onReach = { [weak self, generation] error in
            guard let self, self.generation == generation else { return }
            self.heard(error)
        }
        // A follow-up that ran lets go of its row in whichever open thread shows it.
        conversation.onFollowUpAnswers = { [weak self] answers in
            for open in self?.conversations.values.map({ $0 }) ?? [] { open.followUpsRan(answers) }
        }
        conversation.onUnsent = { [weak self] request, spoken in
            // Back in the outbox, first in line, with its retry key: the server takes it once
            // however many times it goes.
            var unsent = QueuedMessage(unsent: request, spoken: spoken)
            // It was on its way before anything here now, a memo made meanwhile too.
            unsent.queuedAt = .distantPast
            self?.queuedAsks[threadID, default: []].insert(unsent, at: 0)
            self?.rest(unsent.clientId)
        }
        conversations[threadID] = conversation
        return conversation
    }

    /// The first time a message comes back it may go again at once; then after 2 seconds, 4, 8, and 30 at most.
    private func rest(_ clientId: String) {
        let times = (cameStraightBack[clientId]?.times ?? 0) + 1
        let wait = times < 2 ? 0 : min(pow(2, Double(times - 1)), 30)
        cameStraightBack[clientId] = (times, .now.addingTimeInterval(wait))
        guard wait > 0 else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            if self?.reach.sends == true { self?.drainQueues() }
        }
    }

    /// Every send from the chat and from a notification: now, or queued behind the reply in flight
    /// or behind what's already waiting, or kept in the outbox while the server can't be
    /// reached. `threadID`: another thread than the one on screen, for a reply typed
    /// into a notification, which says so to the server (`fromNotification`). `quote`: the
    /// message you're replying to, kept with the send however long it waits. `card`: the card
    /// whose tap says these words.
    func send(_ text: String, attachments: [PendingAttachment] = [], spoken: Bool = false,
              in threadID: String? = nil, fromNotification: Bool = false, quote: MessageQuote? = nil, card: String? = nil) {
        let threadID = threadID ?? currentThreadID
        let conversation = conversation(for: threadID)
        conversation.resume()
        let clientID = card.map { _ in UUID().uuidString }
        if let card, let clientID { cardMemory.answers[card] = clientID }
        if conversation.isResponding || !reach.sends || queuedAsks[threadID] != nil {
            queue(text, attachments: attachments, spoken: spoken, in: threadID,
                  clientID: clientID, fromNotification: fromNotification, quote: quote)
            if !fromNotification { conversation.countSend() }
            if reach == .up { drainQueues() }
        } else {
            conversation.send(text, attachments: attachments, spoken: spoken, clientID: clientID,
                              fromNotification: fromNotification, quote: quote)
            // One with its own key counts as it's queued, and this one never was.
            if clientID != nil { conversation.countSend() }
        }
    }

    /// A send during a reply waits its turn: its own Queued bubble, sent in order.
    @discardableResult
    func queue(_ text: String, attachments: [PendingAttachment] = [], spoken: Bool = false,
               in threadID: String, clientID: String? = nil, fromNotification: Bool = false,
               quote: MessageQuote? = nil) -> QueuedMessage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return nil }
        let item = QueuedMessage(text: trimmed, attachments: attachments, spoken: spoken,
                                 clientId: clientID ?? UUID().uuidString, fromNotification: fromNotification, quote: quote)
        queuedAsks[threadID, default: []].append(item)
        return item
    }

    /// The outbox to disk, keeping what the file holds that this model never held: a
    /// notification's Reply written there while the app was away, which a plain write of this
    /// copy dropped unsent. Taken in by `takeInKeptOutbox`, never here, so a write
    /// never changes the queues under the code changing them. Kept off the main thread, the file
    /// and all.
    private func keepOutbox() {
        guard let offline else { return }
        heldOutbox.formUnion(queuedAsks.values.joined().map(\.clientId))
        offline.keep(outbox: queuedAsks, beside: heldOutbox)
    }

    /// What was kept in the outbox file while the app was away joins the end of its thread's
    /// queue, once: by retry key, so a message that went or was taken back isn't taken in again.
    /// Returns whether there was any. The file is read only once something was kept there beside this
    /// model: read each time, it held up a send and every return to the app, decoding each waiting photo.
    @discardableResult
    private func takeInKeptOutbox() -> Bool {
        guard let offline, OfflineStore.keptAway != keptAwaySeen else { return false }
        keptAwaySeen = OfflineStore.keptAway
        let unheld = Self.unheld(in: offline.outbox(), held: heldOutbox)
        guard !unheld.isEmpty else { return false }
        var queues = queuedAsks
        for (threadID, items) in unheld { queues[threadID, default: []].append(contentsOf: items) }
        queuedAsks = queues
        return true
    }

    /// The messages in `kept` whose retry key isn't in `held`, by thread, in order.
    private static func unheld(in kept: [String: [QueuedMessage]], held: Set<String>) -> [String: [QueuedMessage]] {
        kept.compactMapValues { items in
            let new = items.filter { !held.contains($0.clientId) }
            return new.isEmpty ? nil : new
        }
    }

    /// Takes a queued message back before it goes, and the card it answered can be answered again.
    func cancelQueued(_ id: UUID, in threadID: String) {
        if let item = queuedAsks[threadID]?.first(where: { $0.id == id }) {
            cardMemory.takeBack(item.clientId)
            conversation(for: threadID).tookBack(item.clientId)
        }
        queuedAsks[threadID]?.removeAll { $0.id == id }
        if queuedAsks[threadID]?.isEmpty == true { queuedAsks[threadID] = nil }
    }

    /// Back in the app: the thread on screen is read, and the icon's number drops
    /// to what's unread elsewhere. With the threads open over it, it's still theirs to read, and counts.
    func cameBack() async {
        cameStraightBack = [:]
        // A notification's Reply kept in the outbox while the app was away goes now.
        let kept = takeInKeptOutbox()
        // And what waited behind a reply that ran out of background time.
        let hungUp = conversations.values.filter(\.hungUp)
        hungUp.forEach { $0.resume() }
        if (kept && reach == .up) || (!hungUp.isEmpty && reach.sends) { drainQueues() }
        // What the server answers now: it may have been updated while the app was away.
        Task { await probe() }
        Task { await startToken.offer(to: client) }
        returns += 1
        let thisReturn = returns, paired = generation, here = currentThreadID
        // The thread on screen first: it waited behind the rest. Then read, before the list counts.
        await conversation(for: here).refreshLatest(readable: { here == currentThreadID && !showsThreads })
        guard paired == generation else { return }
        if showsThreads {
            leftUnread.insert(here)
        } else if here == currentThreadID {
            leftUnread.remove(here)
            try? await client.markRead(threadID: here)
        }
        await loadThreads()
        // A newer return has the number now.
        guard thisReturn == returns, paired == generation else { return }
        countUnread(besides: showsThreads ? nil : here)
    }

    /// The threads closed back onto the chat: what came in under them is there to be seen now, so it's
    /// read, and the icon's number drops by it.
    func chatUncovered() async {
        let here = currentThreadID, paired = generation
        guard !showsThreads, leftUnread.contains(here) || landedElsewhere.contains(here) else { return }
        leftUnread.remove(here)
        landedElsewhere.remove(here)
        do {
            try await client.markRead(threadID: here)
        } catch {
            // Tried again the next time they close.
            if paired == generation { leftUnread.insert(here) }
        }
        guard paired == generation else { return }
        await loadThreads()
        guard paired == generation, !showsThreads, here == currentThreadID else { return }
        countUnread(besides: here)
    }

    /// The icon's number: everything unread, but in the thread they're looking at.
    private func countUnread(besides here: String?) {
        setBadge(threads.filter { $0.archived != true && $0.id != here }.map(unread).reduce(0, +))
    }

    /// Each return to the app, counted.
    @ObservationIgnored private var returns = 0
    @ObservationIgnored private var badgeSetting: Task<Void, Never>?
    /// The number a return last gave the icon.
    @ObservationIgnored private(set) var iconCount: Int?

    /// Each number waits for the one before it, so the icon ends on the newest; nothing waits for iOS.
    private func setBadge(_ count: Int) {
        iconCount = count
        let before = badgeSetting
        badgeSetting = Task {
            await before?.value
            await AppBadge.set(count)
        }
    }

    /// A push arrived with the app open: when it's for the thread on screen, its words come in under
    /// the banner. Only the home thread asks on its own, so any other stayed as it was until a pull.
    /// `active` is asked again once the page is in, since they may have left the thread or the app.
    func pushLanded(in threadID: String, active: () -> Bool) async {
        func isHere() -> Bool { active() && threadID == currentThreadID }
        func readable() -> Bool { isHere() && !showsThreads }
        guard isHere() else { return }
        let conversation = currentConversation
        // Mid-reply, it's read once that reply is done.
        if conversation.isResponding { return await conversation.reload() }
        await conversation.refreshLatest(readable: readable)
        // Left for them to read: the list says so, and opening the thread reads it.
        if !readable() { await loadThreads() }
    }

    /// Unread, counting a reply that landed while you were in another thread.
    func unread(_ thread: ThreadSummary) -> Int {
        max(thread.unread, landedElsewhere.contains(thread.id) ? 1 : 0)
    }

    /// Your agent at work in a thread right now.
    func liveTurn(in threadID: String) -> Turn? {
        guard let turn = conversations[threadID]?.activeTurn, turn.isActive else { return nil }
        return turn
    }

    /// Another thread the agent is working in, for the island and the status line while you're
    /// somewhere else, so switching threads mid-reply keeps a sign of it.
    var workingElsewhere: (title: String, turn: Turn)? {
        for (id, conversation) in conversations where id != currentThreadID {
            guard let turn = conversation.activeTurn, turn.isActive else { continue }
            let title = id == Self.messagesThreadID ? Brand.name : threads.first { $0.id == id }?.title ?? "A thread"
            return (title, turn)
        }
        return nil
    }

    /// Shows `text` where the composer's placeholder is for a few seconds, and VoiceOver reads it:
    /// nothing you're on changes with it.
    func say(_ text: String) {
        passing = text
        VoiceOver.say(text)
        Task {
            try? await Task.sleep(for: .seconds(4))
            if passing == text { passing = nil }
        }
    }

    // MARK: Reaching the server

    /// What a request to the server just showed: an answer (nil), or a failure that may say
    /// the server can't be reached. Only a live server can be out of reach.
    func heard(_ error: Error?, threadList: Bool = false) {
        guard offline != nil else { return }
        guard let error else {
            refusal = nil
            return setReach(.up)
        }
        if let down = Reach.down(for: error) { setReach(networkUp ? down : .offline) }
        else if let refused = Reach.refusal(for: error, threadList: threadList) { refusal = refused }
    }

    /// Asks the server's health route; any answer at all means it's there. `limit`: how long it gets to
    /// answer, for a caller with little time of its own.
    func probe(within limit: Duration? = nil) async {
        guard offline != nil else { return }
        let current = generation
        do {
            let health = if let limit { try await client.health(within: limit) } else { try await client.health() }
            guard current == generation else { return }
            takeFeatures(from: health)
            heard(nil)
        } catch {
            guard current == generation else { return }
            heard(Reach.down(for: error) == nil ? nil : error)
            // Answered, so it's there; but a refusal says so.
            if let refused = Reach.refusal(for: error) { refusal = refused }
        }
    }

    /// Health's list, kept for the next launch.
    private func takeFeatures(from health: Health) {
        agent = health.agent
        mac = health.mac
        modelName = health.model
        let next = features.updated(from: health)
        if next != features { features = next }
        if let liveHost {
            Features.keep(next, for: liveHost, in: defaults)
            mac?.keepCommand(for: liveHost, in: defaults)
        }
    }

    private func setReach(_ next: Reach) {
        let was = reach
        guard next != was else { return }
        reach = next
        guard next == .up else { return watchForReturn() }
        probing?.cancel()
        probing = nil
        // Back: what waited goes, and the list and the thread on screen catch up.
        drainQueues()
        Task { await startToken.offer(to: client) }
        // Opened out of reach, after a flight say, it couldn't tell the server where the phone is.
        if isLive { Task { await Push.register() } }
        guard was != .unknown else { return }
        let conversation = currentConversation
        Task {
            await loadThreads()
            // Behind the open threads, or with the app away, it's still theirs to read.
            let readable = conversation.isOnScreen
            if conversation.loaded { await conversation.refreshLatest(readable: readable) } else { await conversation.reload(readable: readable) }
        }
    }

    /// Each thread's first waiting message goes; the rest follow as each reply finishes. And the
    /// to-dos' outbox, and the island's memos, which stayed on the phone until the app was next opened.
    private func drainQueues() {
        Task { await flushTodos() }
        IslandMemo.flush(client: client, defaults: defaults)
        // With what was kept while the app was away, taken in before the queues are read.
        takeInKeptOutbox()
        for conversation in conversations.values where !conversation.hungUp {
            // Words queued before a waiting memo go before it, as when a reply finishes.
            if let next = queuedAsks[conversation.threadID]?.first, !conversation.hasMemo(madeBefore: next.queuedAt) { continue }
            conversation.startWaiting()
        }
        for (threadID, queue) in queuedAsks {
            guard let next = queue.first, cameStraightBack[next.clientId].map({ $0.until <= .now }) ?? true else { continue }
            let conversation = conversation(for: threadID)
            guard !conversation.isResponding, !conversation.hungUp else { continue }
            withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : Theme.spring) {
                queuedAsks[threadID] = queue.count > 1 ? Array(queue.dropFirst()) : nil
                // Not taken (a reply started meanwhile): back first in line, never lost.
                if !conversation.send(next.text, attachments: next.attachments, spoken: next.spoken,
                                      clientID: next.clientId, fromNotification: next.fromNotification, quote: next.quote,
                                      timeZone: next.timeZone) {
                    queuedAsks[threadID, default: []].insert(next, at: 0)
                }
            }
        }
    }

    /// While the server is out of reach, asks again now and then, less often the longer it's
    /// gone, and never while there's no network at all (its return asks at once).
    private func watchForReturn() {
        guard probing == nil else { return }
        probing = Task { [weak self] in
            var wait = 4.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(wait))
                guard let self, !Task.isCancelled, !self.reach.sends else { break }
                wait = min(wait * 2, 60)
                if self.networkUp { await self.probe() }
            }
        }
    }

    private func networkChanged(_ up: Bool) {
        networkUp = up
        if !up { setReach(.offline) } else if !reach.sends { Task { await probe() } }
    }

    /// Off the main actor on purpose: the monitor answers on its own queue (Swift 6
    /// traps a main-actor callback called there), so each answer hops over explicitly.
    nonisolated private static func watchNetwork(for model: AppModel) -> NWPathMonitor {
        NetworkWatch.start { [weak model] up in
            Task { @MainActor in model?.networkChanged(up) }
        }
    }

    // MARK: Threads

    /// An answer from before another pairing, or older than the list already in, is dropped: it put
    /// the old Mac's threads on the new one, and its timeout said the new one was asleep.
    func loadThreads() async {
        let ask = threadLists.ask(), paired = generation
        do {
            // Only when it changed: the same list every time wrote it to disk and
            // redrew everything that reads it.
            let fresh = try await client.threads()
            guard paired == generation, threadLists.land(ask) else { return }
            if fresh != threads { threads = fresh }
            threadsFailed = false
            heard(nil)
        } catch {
            guard paired == generation, threadLists.isNewer(ask) else { return }
            threadsFailed = true
            heard(error, threadList: true)
        }
    }

    func open(threadID: String) {
        // First, from the panel's Search: sent down as the panel slid out, the keyboard came back up over
        // the thread, then went in one frame.
        if showsThreads { RootView.dropKeyboard() }
        // A thread selecting messages lets them go when you leave it.
        conversations[currentThreadID]?.endSelecting()
        currentThreadID = threadID
        showsThreads = false
        landedElsewhere.remove(threadID)
        if let index = threads.firstIndex(where: { $0.id == threadID }) {
            // New messages arrived since this thread last loaded; fetch them.
            if threads[index].unread > 0 {
                let conversation = conversation(for: threadID)
                // The threads may be open again before it's in.
                Task { await conversation.reload(readable: conversation.isOnScreen) }
                threads[index].unread = 0
            }
        } else {
            // Made while the app was away, or the list hasn't landed: fetch it for the title.
            Task { await loadThreads() }
        }
        if leftUnread.contains(threadID) { Task { await chatUncovered() } }
    }

    /// The message to go to in this thread, once it's the one on screen. The thread they're leaving
    /// looked for it too, didn't have it and let it go, so a search result opened at the thread's end.
    func messageTarget(in threadID: String) -> String? { threadID == currentThreadID ? messageTarget : nil }

    /// Opens a thread at one message, from a search result.
    func open(threadID: String, at messageID: String) {
        messageTarget = messageID
        open(threadID: threadID)
    }

    /// A work thread branched off a message, opened at once.
    func branch(_ conversation: Conversation, messageID: String) async {
        do {
            let thread = try await conversation.branch(messageID: messageID)
            if !threads.contains(where: { $0.id == thread.id }) { threads.append(thread) }
            open(threadID: thread.id)
        } catch {
            if error as? BrainError == .notFound { return lacks(.branch) }
            say("Couldn't branch that. \(Reach.why(error, short: true, command: macCommand))")
        }
    }

    // MARK: Message actions

    /// Where an exchange in this thread can go: the threads you keep, newest first.
    func moveTargets(from threadID: String) -> [ThreadSummary] {
        MoveTargets.list(threads, from: threadID)
    }

    /// The exchange moved to another thread; that thread, if it's been opened, reads it fresh.
    func move(_ conversation: Conversation, messageID: String, to thread: ThreadSummary) async {
        let log = Logger(subsystem: Brand.appID, category: "MessageActions")
        log.notice("move \(messageID, privacy: .public) to \(thread.id, privacy: .public)")
        do {
            _ = try await conversation.move(messageID: messageID, to: thread.id)
            if let other = conversations[thread.id], other.loaded { await other.reload() }
            await loadThreads()
            log.notice("moved \(messageID, privacy: .public)")
        } catch {
            // In the device log too, so a move that fails on the phone says why.
            log.error("move failed: \(String(describing: error), privacy: .public)")
            if error as? BrainError == .notFound { return lacks(.move) }
            say("Couldn't move that. \(Reach.why(error, short: true, command: macCommand))")
        }
    }

    /// The messages picked in a thread moved to another at once (bulk move): one request,
    /// one row in the thread, one Undo. A refusal says why where the bar's count is, and goes to
    /// the message that stopped it.
    func moveSelected(_ conversation: Conversation, to thread: ThreadSummary, animation: Animation? = nil) async {
        let log = Logger(subsystem: Brand.appID, category: "MessageActions")
        let count = conversation.selected.count
        log.notice("bulk move \(count) from \(conversation.threadID, privacy: .public) to \(thread.id, privacy: .public)")
        do {
            let result = try await conversation.moveSelected(to: thread.id, animation: animation)
            if let other = conversations[thread.id], other.loaded { await other.reload() }
            await loadThreads()
            log.notice("bulk moved \(result.moved.count) to \(thread.id, privacy: .public)")
        } catch let blocked as MoveBlocked {
            log.error("bulk move refused at \(blocked.messageId ?? "-", privacy: .public): \(blocked.error, privacy: .public)")
            say(blocked.error)
            if let id = blocked.messageId { messageTarget = id }
        } catch {
            log.error("bulk move failed: \(String(describing: error), privacy: .public)")
            if error as? BrainError == .notFound {
                conversation.endSelecting()
                return lacks(.move)
            }
            say("Couldn't move them. \(Reach.why(error, short: true, command: macCommand))")
        }
    }

    /// Undo on a "Moved to" row. `animation`: a batch's, the room opening in it.
    func undoMove(_ conversation: Conversation, markerID: String, from threadID: String, animation: Animation? = nil) async {
        do {
            try await conversation.undoMove(markerID: markerID, animation: animation)
            if let other = conversations[threadID], other.loaded { await other.reload() }
            await loadThreads()
        } catch {
            say("Couldn't put it back. \(Reach.why(error, short: true, command: macCommand))")
        }
    }

    func followUp(_ conversation: Conversation, messageID: String, moment: FollowUpMoment) async {
        do {
            try await conversation.followUp(messageID: messageID, moment: moment)
        } catch {
            if error as? BrainError == .notFound { return lacks(.followUp) }
            say("Couldn't book the follow-up. \(Reach.why(error, short: true, command: macCommand))")
        }
    }

    /// Cancel on a follow-up's row: gone from the thread at once.
    func cancelFollowUp(_ conversation: Conversation, messageID: String) {
        conversation.cancelFollowUp(messageID: messageID)
    }

    func newThread() async {
        // One at a time: a double tap made two threads.
        guard !creatingThread else { return }
        creatingThread = true
        defer { creatingThread = false }
        do {
            let thread = try await client.createThread(title: nil)
            // loadThreads may have brought it in already.
            if !threads.contains(where: { $0.id == thread.id }) { threads.append(thread) }
            conversation(for: thread.id).startsEmpty()
            open(threadID: thread.id)
        } catch {
            // Out of reach, it's one short line: the field cuts a long one off.
            let down = Reach.down(for: error)
            say(down == .unreachable ? "No new thread: can't reach your Mac." : "Couldn't start a thread. \(Reach.why(error, short: true, command: macCommand))")
        }
    }

    func rename(_ thread: ThreadSummary, to title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await patch(thread, ThreadPatch(title: trimmed), failed: "Couldn't rename the thread")
    }

    func setPinned(_ thread: ThreadSummary, _ pinned: Bool) async {
        await patch(thread, ThreadPatch(pinned: pinned), failed: pinned ? "Couldn't pin the thread" : "Couldn't unpin the thread")
    }

    func setArchived(_ thread: ThreadSummary, _ archived: Bool) async {
        // Out of the thread only once it's archived: a failed one moved you to Messages.
        guard await patch(thread, ThreadPatch(archived: archived),
                          failed: archived ? "Couldn't archive the thread" : "Couldn't unarchive the thread") else { return }
        if archived, currentThreadID == thread.id { currentThreadID = Self.messagesThreadID }
    }

    /// True when the server took it. A failure says so: a rename, pin or archive
    /// with a weak signal closed its card and changed nothing, without a word.
    @discardableResult
    private func patch(_ thread: ThreadSummary, _ patch: ThreadPatch, failed: String) async -> Bool {
        do {
            let updated = try await client.updateThread(id: thread.id, patch: patch)
            if let index = threads.firstIndex(where: { $0.id == thread.id }) { threads[index] = updated }
            return true
        } catch BrainError.notFound {
            // A server without rename, pin and archive: they go.
            lacks(.threadsManage)
            return false
        } catch {
            say("\(failed). \(Reach.why(error, short: true, command: macCommand))")
            return false
        }
    }

    // MARK: Photos

    /// A photo stored on the server, downscaled for the thread and cached for the session.
    func image(_ path: String) async -> UIImage? {
        if let local = LocalImageStore.get(path) { return local }
        // A photo sent from here whose preview was let go: the server's stored copy.
        let source = LocalImageStore.storedPath(for: path) ?? path
        if let cached = imageCache.object(forKey: source as NSString) { return cached }
        guard let data = try? await client.attachment(path: source), let full = UIImage(data: data) else { return nil }
        let longest = max(full.size.width, full.size.height)
        let scale = min(1, 1400 / max(longest, 1))
        let size = CGSize(width: full.size.width * scale, height: full.size.height * scale)
        let image = await full.byPreparingThumbnail(ofSize: size) ?? full
        imageCache.setObject(image, forKey: source as NSString)
        return image
    }

    // MARK: Requests from outside the app

    /// Each time something was opened from outside the app: a notification, an island, a link. What covers
    /// the chat goes then (`putAwayFromOutside`); a request from inside the app leaves it, but for a to-do's
    /// thread (`openThread(ofTodo:)`).
    private(set) var outsideRequests = 0

    func performFromOutside(_ action: IntentAction) {
        outsideRequests += 1
        perform(action)
    }

    /// The thread a to-do came from, or is being done in, from its row or its own page. The To-dos card and page go,
    /// as they do for a notification: with that thread on screen already nothing changed, and they stayed up over it.
    func openThread(ofTodo threadID: String) {
        // First, or it went in one frame with the row that was being written.
        RootView.dropKeyboard()
        performFromOutside(.openThread(threadID))
    }

    /// A request from a notification or a Live Activity (Intents.swift), or from inside the app.
    func perform(_ action: IntentAction) {
        // First, as in open(threadID:), which finds the panel closed already.
        if showsThreads { RootView.dropKeyboard() }
        showsThreads = false
        switch action {
        case .openThread(let id):
            open(threadID: id)
            // A push or Live Activity is news the cached list and page may not
            // have yet (unread counts aren't refetched on return to the app).
            let conversation = conversation(for: id)
            Task {
                await conversation.refreshLatest(readable: conversation.isOnScreen)
                await loadThreads()
            }
        case .openTodo(let id):
            // The panel, To-dos, and the to-do's own page. The server sent it, so the list is
            // asked again for its latest.
            todoRequest = id
            showsThreads = true
            Task { await refreshTodos() }
        case .memoIn(let id):
            open(threadID: id)
            MemoRecorder.shared.requested = true
        }
    }

    // MARK: Deep links (seam: \(Brand.scheme)://thread/<id>, \(Brand.scheme)://reminder/<id>)

    func handle(_ url: URL) {
        guard url.scheme == Brand.scheme else { return }
        switch url.host() {
        case "pair":
            // Never moves a paired app to another host without asking (pair), which can't come up under a photo.
            outsideRequests += 1
            pair(link: url.absoluteString)
        case "thread":
            // Through perform, so the panel closes first.
            if let id = opens(url.lastPathComponent) { performFromOutside(.openThread(id)) }
        case "reminder":
            // A to-do's link (reminder/<id>?thread=<id>): the thread its card is in, or the home
            // thread when the link names none.
            let thread = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "thread" }?.value
            performFromOutside(.openThread(thread.flatMap(opens) ?? Self.messagesThreadID))
        default:
            break
        }
    }

    /// The thread a link names: one on the list, or an id in an id's own characters. Any app or web
    /// page can open a link, and its id goes into the server's address.
    private func opens(_ id: String) -> String? {
        LinkPolicy.isThreadID(id) || threads.contains { $0.id == id } ? id : nil
    }
}

/// Requests for the same thing, counted, so a slow one's answer is known to be old.
struct Asks {
    private var asked = 0
    private var landed = 0

    mutating func ask() -> Int {
        asked += 1
        return asked
    }

    /// Whether nothing asked after it has answered yet.
    func isNewer(_ ask: Int) -> Bool { ask > landed }

    /// Its answer is in. False when a newer one already is.
    mutating func land(_ ask: Int) -> Bool {
        guard isNewer(ask) else { return false }
        landed = ask
        return true
    }
}

/// A message waiting for the reply in flight to finish, or for the server to be back.
struct QueuedMessage: Equatable, Identifiable {
    var id = UUID()
    var text: String
    var attachments: [PendingAttachment] = []
    /// Said with hold-to-talk: its reply answers out loud.
    var spoken = false
    /// Its retry key, kept in the outbox, so the server takes it once however often it goes.
    var clientId = UUID().uuidString
    /// Typed into a notification's Reply: the server pushes its answer.
    var fromNotification = false
    /// The message it replies to.
    var quote: MessageQuote?
    /// When it was queued, so a memo you made before it goes first. Not kept
    /// in the outbox: one taken back in is queued as of then.
    var queuedAt = Date.now
    /// The zone you wrote it in, which goes with it from wherever it's sent (SendRequest).
    var timeZone = TimeZone.current.identifier
}

/// What a tapped link may do: web links open the system way (the app that claims them, else
/// Safari), the app's own thread links (\(Brand.scheme)://thread/<id>) open that thread in place,
/// and every other scheme (shortcuts:, sms:, tel:, app deep links) does nothing.
enum LinkPolicy {
    enum Decision: Equatable { case thread(String), web, blocked }

    static func decide(_ url: URL) -> Decision {
        if let id = threadID(from: url) { return .thread(id) }
        switch url.scheme?.lowercased() {
        case "http", "https": return .web
        default: return .blocked
        }
    }

    /// The server writes these when a reply names one of your threads. Only
    /// the id's own characters, so a link can't carry anything else along.
    static func threadID(from url: URL) -> String? {
        guard url.scheme?.lowercased() == Brand.scheme, url.host() == "thread" else { return nil }
        let parts = url.path().split(separator: "/")
        guard parts.count == 1, let id = parts.first.map(String.init), isThreadID(id) else { return nil }
        return id
    }

    static func isThreadID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    static func route(_ url: URL, openThread: ((String) -> Void)? = nil) -> OpenURLAction.Result {
        switch decide(url) {
        case .thread(let id):
            guard let openThread else { return .discarded }
            openThread(id)
            return .handled
        case .web: return .systemAction
        case .blocked: return .discarded
        }
    }
}

/// Card interactions, kept outside the views so they survive rows being rebuilt.
/// Keyed by message id and card index. What you picked, checked and sent is kept on the phone too,
/// so after a relaunch a sent checklist doesn't offer itself again and send a second time.
@MainActor
@Observable
final class CardMemory {
    var picked: [String: String] = [:] { didSet { keep() } }
    /// A checklist's ticked rows, by their place in it.
    var ticked: [String: Set<Int>] = [:] { didSet { keep() } }
    /// Ticks kept by an older build, by the row's words.
    private var checked: [String: Set<String>] = [:]
    var sent: Set<String> = [] { didSet { keep() } }
    /// The message each card's answer went in, by its retry key, which stays the same however long it waits.
    var answers: [String: String] = [:] { didSet { keep() } }

    /// Where it's kept: beside the threads this server's phone copy keeps. Nil keeps nothing.
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private var loading = false

    private struct Kept: Codable {
        var picked: [String: String]
        var checked: [String: Set<String>]
        var sent: Set<String>
        /// Nil in one kept by an older build.
        var answers: [String: String]?
        var ticked: [String: Set<Int>]?
    }

    init(file: URL? = nil) {
        self.file = file
        guard let file, let data = try? Data(contentsOf: file),
              let kept = try? JSONDecoder().decode(Kept.self, from: data) else { return }
        loading = true
        picked = kept.picked
        checked = kept.checked
        sent = kept.sent
        answers = kept.answers ?? [:]
        ticked = kept.ticked ?? [:]
        loading = false
    }

    /// A checklist's ticks. An older build's are its words: each is the first row with them.
    func ticks(_ card: String, items: [String]) -> Set<Int> {
        (ticked[card] ?? Set((checked[card] ?? []).compactMap(items.firstIndex(of:)))).filter(items.indices.contains)
    }

    /// The answer in this message won't go: its card is as it was before the tap. It stayed answered for
    /// good, with every option dead, and a checklist said Sent.
    func takeBack(_ clientID: String) {
        for card in answers.filter({ $0.value == clientID }).keys {
            answers[card] = nil
            picked[card] = nil
            sent.remove(card)
        }
    }

    private func keep() {
        guard !loading, let file else { return }
        let kept = Kept(picked: picked, checked: checked, sent: sent, answers: answers, ticked: ticked)
        guard let data = try? JSONEncoder().encode(kept) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}

/// Says what shows on screen without being where VoiceOver is. Nothing with VoiceOver off.
@MainActor
enum VoiceOver {
    /// A test's own ear.
    static var says: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    static func say(_ words: String) { says(words) }

    /// VoiceOver or Switch Control is on, where stepping to a button takes longer than a button that
    /// leaves by itself stays. A test's own answer goes here.
    static var needsTime: () -> Bool = { UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning }
}
