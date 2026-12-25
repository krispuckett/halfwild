import SwiftUI
import UIKit

@main
struct AgentApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
    }
}

enum Appearance: String, CaseIterable {
    case light, dark, system

    var colorScheme: ColorScheme? {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: nil
        }
    }
}

/// What a launch leaves until the app is in front. The server's silent wakes launch it in the
/// background too, and those need only the model and the push token: loading the threads and Vision
/// then spent the battery and the time iOS gives a wake.
@MainActor
final class LaunchGate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// The app is in front: what waited goes.
    func open() {
        isOpen = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }

    /// Whether to go on, once the app has been in front: not when the task was let go of meanwhile,
    /// since the one that took its place does the rest.
    func opened() async -> Bool {
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
        return !Task.isCancelled
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appearance") private var appearance = Appearance.system
    /// The finger's live offset while the threads panel is dragged. A GestureState
    /// resets itself when the gesture ends OR is cancelled (a scroll view taking the
    /// touch mid-swipe), so the panel can never be left parked mid-screen.
    @GestureState(resetTransaction: Transaction(animation: Theme.panelExpand))
    private var drag: CGFloat = 0
    /// This swipe has already sent the keyboard away.
    @State private var droppedKeyboard = false
    /// The threads panel stays mounted this long after it closes, through its slide out.
    @State private var panelHeld = false
    /// The panel shows its own first screen, not a page pushed over it: a swipe right to left
    /// there closes it.
    @State private var panelAtRoot = true
    /// How far a swipe right to left has pulled the open panel back (never past zero).
    @State private var closing: CGFloat = 0
    @State private var launchGate = LaunchGate()

    var body: some View {
        ZStack {
            // Under the welcome: nothing, until the agent's first words are in. On the way to
            // another Mac, the old one's thread until the new one says hello.
            if !model.needsPairing, model.welcome.map({ $0.threadReady || ($0.switching && !$0.connecting.paired) }) ?? !model.helloWaits {
                shell.id(model.generation)
                    .accessibilityHidden(model.welcome != nil)
            } else if model.welcome == nil {
                // The launch screen's own color until the welcome comes up out of it.
                LaunchPaper().ignoresSafeArea()
            } else {
                Color.black.ignoresSafeArea()
            }
            if let welcome = model.welcome {
                WelcomeView(welcome: welcome)
                    .id(ObjectIdentifier(welcome))
                    .transition(.opacity)
            }
        }
        .alert("Connect to another Mac?", item: Bindable(model).newMac) { link in
            Button("Connect") { model.switchMac(to: link) }
            Button("Cancel", role: .cancel) {}
        } message: { link in
            Text(Self.switching(to: link.host, from: model.mac?.name ?? model.liveHost, unsent: model.unsentBeforeUnpair))
        }
        // One ink: text that sets no color of its own (the header, replies, pushed titles) takes
        // the palette's ink, not the system's black and white.
        .foregroundStyle(Theme.ink)
        .preferredColorScheme(appearance.colorScheme)
        // The share sheet and the reminder note wear the same appearance (Keychain.shareLook).
        .task(id: appearance) {
            Keychain.shareLook(appearance: appearance.rawValue)
            // The world's stills for the thinking island's Live Activity.
            if await launchGate.opened() { await WorldStills.renderIfNeeded() }
        }
        .onOpenURL { model.handle($0) }
        // The person is at their Mac while the phone waits for a code or an answer.
        .onChange(of: model.welcome.map { $0.step != .perch } ?? false) { _, waiting in
            UIApplication.shared.isIdleTimerDisabled = waiting
        }
        .onChange(of: scenePhase, initial: true) { _, phase in if phase == .active { launchGate.open() } }
        .onChange(of: scenePhase) { _, phase in
            // Back in the app: clear whatever Live Activities are left over, and send what waits.
            if phase == .active {
                // Before anything that takes the client: a launch before the first unlock could
                // not read the pairing out of the Keychain.
                model.lookForPairingAgain()
                model.welcomeIfNeeded()
                model.welcome?.cameBack()
                Task { await TurnLiveActivity.sweep() }
                // A memo island the app was closed under, and island memos the server doesn't have yet.
                Task { await MemoRecorder.sweep(keeping: MemoRecorder.shared.activityID) }
                IslandMemo.flush(client: model.client)
                // A memo the app died under, to the thread it started in.
                Task {
                    let rescued = await MemoRescue.rescue(keeping: MemoRecorder.shared.underwayFile)
                    if !rescued.isEmpty { IslandMemo.flush(client: model.client) }
                }
                Task { await model.cameBack() }
                // The phone may have landed in another time zone, which its to-dos for a day go by.
                if model.isLive { Task { await Push.register() } }
                // Every to-do change made while the server was out of reach, sent before the list is
                // fetched again.
                Task { await model.flushTodos() }
                // Where you are now, for the world's sky (Settings > Location).
                if LocationReporter.isOn { LocationReporter.shared.foreground() }
                // Out of reach when you left: ask again now rather than at the next try.
                if !model.reach.sends { Task { await model.probe() } }
            }
        }
    }

    /// What another Mac's link would change, said before it does.
    static func switching(to host: String, from old: String?, unsent: String?) -> String {
        let leaves = "The link is for \(host). This iPhone leaves \(old ?? "its Mac") once the new one answers."
        return unsent.map { "\(leaves) \($0), and won't." } ?? leaves
    }

    private var shell: some View {
        @Bindable var model = model
        return GeometryReader { geometry in
            // The panel covers the whole screen: nothing of the chat peeks at its edge.
            let width = max(0, geometry.size.width)
            let reveal = min(max((model.showsThreads ? width : 0) + drag + closing, 0), width)
            let progress = width > 0 ? reveal / width : 0

            ZStack(alignment: .topLeading) {
                // Chat is the whole screen; threads live in the panel.
                ChatScreen()
                .environment(\.chatReveal, reveal)
                .modifier(ChatCover(reveal: reveal, width: width))
                .tint(Theme.ink)
                .overlay {
                    // The chat pushed aside. Always present, so nothing pops in or out
                    // mid-animation; only touchable while the panel is open.
                    Theme.ink.opacity(0.06 * progress)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .allowsHitTesting(model.showsThreads)
                        .onTapGesture { setThreads(open: false) }
                        .gesture(closeDrag(width: width))
                }
                .offset(x: reveal)
                .simultaneousGesture(openDrag(width: width), including: model.showsThreads ? .subviews : .all)
                .accessibilityHidden(model.showsThreads)

                // Mounted only while open, pulled in, or sliding out: closed, it still
                // redrew its list for every word of a reply.
                if panelHeld || model.showsThreads || drag != 0 {
                    // Handed over as one that compares equal while nothing it shows changed:
                    // its closures are made anew each time this draws, every frame of a swipe, and the
                    // whole panel drew again with them.
                    PanelHost(reduceMotion: reduceMotion, close: { setThreads(open: false) }, atRoot: { panelAtRoot = $0 })
                        .equatable()
                        .frame(width: width)
                        .background(Theme.paper.ignoresSafeArea())
                        .offset(x: reveal - width)
                        // Rows can't catch the tail of the swipe that is opening the panel.
                        .allowsHitTesting(model.showsThreads && drag == 0)
                        // Swiped back from right to left on its first screen, it follows the
                        // finger out; pushed screens keep the system's back swipe. A UIKit pan, so
                        // the swipe takes the touch from the row it began on and the list still scrolls.
                        .gesture(PanelCloseSwipe(enabled: model.showsThreads && panelAtRoot,
                                                 changed: { closing = $0 },
                                                 ended: { endClose(translation: $0, velocity: $1, width: width) }))
                        .accessibilityHidden(!model.showsThreads)
                        // Opened with a tap it arrives already open, so it slides in from the
                        // edge here, with the chat. Let go of offscreen, it simply goes.
                        .transition(.asymmetric(insertion: .offset(x: -width), removal: .identity))
                }
            }
            .background(Theme.paper.ignoresSafeArea())
            // Opening a thread from the panel closes it through the model; animate that too.
            .animation(reduceMotion ? nil : Theme.panelExpand, value: model.showsThreads)
            // Let go of a second after it's closed, once the slide out has settled.
            .task(id: model.showsThreads || drag != 0) {
                guard !model.showsThreads, drag == 0 else { return panelHeld = true }
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { panelHeld = false }
            }
            // Its switches that act on the phone, heard while it's closed too.
            .modifier(PanelSwitchWatch())
        }
        .environment(\.openURL, OpenURLAction { url in
            LinkPolicy.route(url, openThread: { model.perform(.openThread($0)) })
        })
        .onChange(of: model.showsThreads) { _, open in
            // Either way the keyboard goes: opening, the composer's (the threads button, or a
            // swipe that began off the edge); leaving, the panel's search.
            Self.dropKeyboard()
            Task { if open { await model.loadThreads() } else { await model.chatUncovered() } }
        }
        // The picked animal, ready before the first new thread, reply or take shows it.
        .task {
            guard await launchGate.opened() else { return }
            let animal = IslandAnimal.named(UserDefaults.standard.string(forKey: IslandAnimal.key) ?? "")
            await AnimalShaders.prepare([animal])
            await TalkStage.prepare(animal)
        }
        .task {
            // Before the inbox: a Talk waiting in it starts a conversation, which sends through the model.
            TalkLoop.shared.model = model
            IntentInbox.model = model
            await TurnLiveActivity.sweep()
            if model.isLive { await Push.register() }
            // The rest is for someone who's here.
            guard await launchGate.opened() else { return }
            await model.loadThreads()
            // The question about notifications, for someone who left before it came.
            if model.welcome == nil, model.arrival == nil { await model.considerNotifications() }
            // Vision's models, loaded before the first screenshot you send needs them.
            PhotoWords.warm()
            #if DEBUG
            await DemoLaunch.run(model)
            #endif
        }
    }

    /// Only a mostly-horizontal drag that starts at the chat's left edge opens the panel.
    private func isEdgeSwipe(_ value: DragGesture.Value) -> Bool {
        !model.showsThreads && value.startLocation.x < 30
            && value.translation.width > abs(value.translation.height)
    }

    /// Drag right from the left edge of the chat to pull the threads panel in.
    private func openDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($drag) { value, state, transaction in
                guard isEdgeSwipe(value) || state > 0 else { return }
                transaction.animation = nil // the panel follows the finger exactly
                state = max(0, value.translation.width)
            }
            // Swiping to the threads puts the keyboard away as soon as you start pulling the
            // panel in.
            .onChanged { value in
                guard !droppedKeyboard, isEdgeSwipe(value), value.translation.width > 16 else { return }
                droppedKeyboard = true
                Task {
                    // The panel laid out first: in the middle of the keyboard's own animation it
                    // faded up out of the system's white, or black at night.
                    UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.layoutIfNeeded()
                    Self.dropKeyboard()
                }
            }
            .onEnded { value in
                droppedKeyboard = false
                guard value.startLocation.x < 30, !model.showsThreads else { return }
                setThreads(open: value.predictedEndTranslation.width > width * 0.4)
            }
    }

    /// The swipe right to left let go: past a third of the way (with its speed), the panel closes;
    /// short of it, it settles open again.
    private func endClose(translation: CGFloat, velocity: CGFloat, width: CGFloat) {
        let predicted = translation + velocity * 0.25
        if predicted <= -width * 0.3 { Self.dropKeyboard() }
        withAnimation(reduceMotion ? nil : Theme.panelExpand) {
            closing = 0
            model.showsThreads = predicted > -width * 0.3
        }
    }

    /// Drag the pushed-aside chat back to the left to close.
    private func closeDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .updating($drag) { value, state, transaction in
                transaction.animation = nil
                state = min(0, value.translation.width)
            }
            .onEnded { value in setThreads(open: value.predictedEndTranslation.width > -width * 0.3) }
    }

    static func dropKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func setThreads(open: Bool) {
        // First, as in AppModel.open(threadID:).
        if !open { Self.dropKeyboard() }
        withAnimation(reduceMotion ? nil : Theme.panelExpand) {
            model.showsThreads = open
        }
    }
}
/// The threads panel as the root hands it over: equal while Reduce Motion is, the one thing
/// its closures read that can change, so a swipe's every frame doesn't draw it again.
private struct PanelHost: View, Equatable {
    let reduceMotion: Bool
    let close: () -> Void
    let atRoot: (Bool) -> Void

    var body: some View { ThreadsPanel(close: close, atRoot: atRoot) }

    nonisolated static func == (a: PanelHost, b: PanelHost) -> Bool { a.reduceMotion == b.reduceMotion }
}

/// The open panel's swipe back to the chat: a pan that begins only for a mostly
/// horizontal move to the left, so a vertical scroll is the list's and a tap is the row's. Once it
/// begins it cancels the touch in the row, so a swipe never opens what it started on.
struct PanelCloseSwipe: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let changed: (CGFloat) -> Void
    let ended: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.isEnabled = enabled
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in: nil).x
        switch recognizer.state {
        case .began, .changed:
            changed(min(0, translation))
        case .ended, .cancelled, .failed:
            ended(translation, recognizer.velocity(in: nil).x)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: nil)
            return velocity.x < 0 && abs(velocity.x) > abs(velocity.y) * 1.2
        }
    }
}

#if DEBUG
/// Launch arguments for simulator screenshots, e.g. `-demoThread t_capture -demoSend "..."`.
enum DemoLaunch {
    @MainActor
    static func run(_ model: AppModel) async {
        let defaults = UserDefaults.standard
        if let thread = defaults.string(forKey: "demoThread") { model.open(threadID: thread) }
        // -demoNewThread YES: a new thread, before its first message.
        if defaults.bool(forKey: "demoNewThread") { await model.newThread() }
        // -demoMessage <id>: the thread scrolled to one message, as a search hit opens it.
        if let target = defaults.string(forKey: "demoMessage") { model.messageTarget = target }
        // -demoNotifications YES: practice data never asks for notifications, and simctl push
        // is refused until they're allowed (scripts/voice-push.apns).
        if defaults.bool(forKey: "demoNotifications") { await Push.enable() }
        if let path = defaults.string(forKey: "demoVoiceNote") { await VoiceNoteDemo.post(path) }
        // -demoTalk YES: the composer's mic listening, on practice words. -demoMemo YES: a memo
        // recording in the thread on screen.
        let arguments = ProcessInfo.processInfo.arguments
        // -demoTalkFor 5, with any of these: it starts a moment after launch and ends by itself after
        // that many seconds, to watch the bar change and change back. The memo is sent.
        let length = defaults.double(forKey: "demoTalkFor")
        if length > 0 { try? await Task.sleep(for: .seconds(2)) }
        if arguments.contains("-demoTalk") || arguments.contains("-demoTalkLong") { model.talkRequested = true }
        if arguments.contains("-demoMemo") {
            MemoRecorder.shared.requested = true
            if length > 0 {
                try? await Task.sleep(for: .seconds(length))
                await MemoRecorder.shared.send()
            }
        }
        if defaults.bool(forKey: "demoThreads") { model.showsThreads = true }
        if let text = defaults.string(forKey: "demoSend") {
            let conversation = model.currentConversation
            await conversation.loadIfNeeded()
            try? await Task.sleep(for: .milliseconds(600))
            // -demoSpoken YES: as if said with hold-to-talk, so the reply is voiced.
            conversation.send(text, spoken: defaults.bool(forKey: "demoSpoken"))
        }
    }
}

#endif
