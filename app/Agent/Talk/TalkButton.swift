import SwiftUI

/// The composer's round button. A tap does what the icon says (send, stop, or start
/// dictating into the field). A hold always talks: words stream into the field as
/// you speak, and letting go sends them. Sliding left before letting go cancels, and
/// sliding up locks the take into a voice memo that keeps going hands-free.
struct TalkButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    let listener: Listener
    @Binding var text: String
    /// Whose field `text` is.
    let threadID: String
    /// Set while a hold would cancel, so the field can say so.
    @Binding var cancelArmed: Bool
    let isResponding: Bool
    let canSend: Bool
    let willTalk: () -> Void
    let onSend: () -> Void
    /// Hold-to-talk's send: the reply answers out loud. A tap-send stays onSend.
    var onSpokenSend: (() -> Void)?
    let onStop: () -> Void
    /// The small mic inside the bar: no glass of its own.
    var compact = false
    /// Told when a take starts and ends, so the bar can hold its shape meanwhile.
    var onActiveChange: (Bool) -> Void = { _ in }
    /// Talk asked for from outside the composer (a demo launch): start a conversation.
    var talkRequested = false
    var consumeTalkRequest: () -> Void = {}
    /// Bumped by the composer's send while dictating: end the take and send it in one tap,
    /// with no need to leave voice mode first.
    var finishAndSend = 0
    /// Tells the composer a dictation (tap, not hold) is running, so it can offer send.
    var onDictating: (Bool) -> Void = { _ in }
    /// The server takes voice memos: only then does a slide up lock a hold into one.
    var memos = true

    private enum Mode { case hold, dictate, memo }

    /// How far up a hold slides to lock into a memo.
    static let lockDistance: CGFloat = 64

    @State private var mode: Mode?
    @State private var pressed = false
    /// Resets when the touch ends for any reason, including when the system takes it
    /// (a permission alert, Siri), which never reaches onEnded.
    @GestureState private var touching = false
    @State private var holdTimer: Task<Void, Never>?
    /// A take ended under a finger still down: letting go then does nothing, rather
    /// than read as a tap that starts dictating.
    @State private var spent = false
    /// What was already in the field when talking started.
    @State private var base = ""
    /// A send mid-dictation is ending the take.
    @State private var finishing = false
    /// The take is ending already: let go, tapped off or sent.
    @State private var ending = false
    /// Bumped as another thread's field takes this one's place, so a take still ending writes
    /// nothing into it.
    @State private var left = 0
    /// The take running is a talk conversation's (TalkLoop), which starts and ends
    /// its own takes; this wears them as a dictation, and its words join the loop's text.
    @State private var looped = false
    /// How far up the finger is during a hold, for the lock above the button.
    @State private var lift: CGFloat = 0
    /// This button's frame, global: the lock above a hold sits on it.
    @State private var faceFrame: CGRect = .zero

    private var loop: TalkLoop { .shared }
    @AppStorage("handsFreeTalk") private var handsFree = false
    private var takeBase: String { looped ? loop.base : base }

    private var symbol: String {
        if mode != nil { return "waveform" }
        if isResponding { return "stop.fill" }
        return canSend ? "arrow.up" : "mic"
    }

    private var label: String {
        if loop.isOn { return "End conversation" }
        if mode == .dictate { return "Stop dictating" }
        // A take from VoiceOver's Talk: the next tap sends it.
        if mode == .hold { return "Send" }
        if isResponding { return "Stop" }
        return canSend ? "Send" : "Talk"
    }

    /// The olive deepens with your voice while you talk.
    private var tint: Color {
        guard mode != nil else { return Theme.Composer.sendTint }
        return Theme.accent.opacity(0.46 + 0.34 * listener.level)
    }

    @ViewBuilder private var face: some View {
        if compact {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .regular))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(mode != nil ? Theme.accent : Theme.quiet)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        } else {
            Image(systemName: symbol)
                .font(.system(size: symbol == "stop.fill" ? 14 : 20, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(Theme.ink)
                .frame(width: Theme.Composer.height, height: Theme.Composer.height)
                .contentShape(Circle())
                .glassEffect(.regular.tint(tint).interactive(), in: .circle)
        }
    }

    private var holdScale: CGFloat {
        mode == .hold && !reduceMotion ? 1.06 + 0.06 * listener.level : 1
    }

    private func feedback(for newMode: Mode?) -> SensoryFeedback? {
        switch newMode {
        case .hold: .impact(weight: .medium)
        case .memo: .impact(weight: .heavy)
        default: nil
        }
    }

    var body: some View {
        face
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                MemoRecorder.shared.micFrame = frame
                faceFrame = frame
                if mode == .hold { MemoRecorder.shared.lockAnchor = frame }
            }
            // The lock above a hold is drawn by the composer, outside the bar's glass, which
            // clipped it to the bar so it never showed. This tells it where.
            .onChange(of: mode) { _, now in
                if now == .hold {
                    MemoRecorder.shared.lockAnchor = faceFrame
                    MemoRecorder.shared.lockLastLift = 0
                }
                MemoRecorder.shared.lockLift = now == .hold && memos ? lift : nil
            }
            .onChange(of: lift) { _, now in
                guard mode == .hold, memos else { return }
                MemoRecorder.shared.lockLastLift = now
                MemoRecorder.shared.lockLift = now
            }
            .onDisappear { if mode == .hold { MemoRecorder.shared.lockLift = nil } }
            .scaleEffect(holdScale)
            .animation(.easeOut(duration: 0.12), value: listener.level)
            .animation(reduceMotion ? nil : Theme.spring, value: mode)
            .gesture(press)
            .onChange(of: mode) { _, m in
                onActiveChange(m != nil)
                onDictating(m == .dictate)
                // A memo asked for during a take starts once the take is over.
                if m == nil { takeMemoRequest() }
            }
            .onChange(of: touching) { _, isTouching in
                guard !isTouching else { return }
                // A real release ran onEnded and cleared `pressed`; if not, the system
                // took the touch (Siri, Control Center), so end the hold rather than listen
                // with no finger down. The words heard stay in the field, unsent.
                Task { @MainActor in
                    guard pressed else { return }
                    pressed = false
                    MemoRecorder.shared.micTouched = false
                    lift = 0
                    holdTimer?.cancel()
                    if mode == .hold, !ending {
                        cancelArmed = false
                        await endHold(cancel: false, send: false)
                    }
                }
            }
            .onChange(of: listener.phase) { _, phase in
                // The take ended under us: a call, Siri or a new route stopped the mic. The words heard so far stay in the field,
                // unsent, and a finger still down lets go without starting another take.
                // A conversation's takes all end here; what it sent has left its text.
                guard phase == .idle, mode != nil else { return }
                // A memo ended (sent or thrown away) by its card: the field goes back to what
                // was typed before, never the memo's words.
                if mode == .memo {
                    text = base
                    mode = nil
                    return
                }
                if pressed { spent = true }
                holdTimer?.cancel()
                cancelArmed = false
                text = joined(takeBase, listener.transcript)
                mode = nil
                looped = false
            }
            // Home, or the phone locked, with a take left running: the mic went on writing down the room
            // until you came back.
            .onChange(of: scenePhase) { _, phase in if phase == .background { endTakeLeftRunning() } }
            // A conversation's take, started by the loop: worn as a dictation, the words
            // streaming into the field and a tap ending it.
            .onChange(of: listener.isActive, initial: true) { _, active in
                guard active, mode == nil, loop.isOn else { return }
                willTalk()
                looped = true
                mode = .dictate
            }
            .onChange(of: talkRequested, initial: true) { _, wanted in
                guard wanted else { return }
                consumeTalkRequest()
                // Talk asked for is a conversation: it listens, sends when you stop, speaks
                // the reply and listens again. One already running carries on.
                // Behind Settings > Hands-free talk; off, it starts a dictation.
                guard mode == nil, !loop.isOn else { return }
                if !handsFree || !loop.start(listener: listener, draft: text) { startTalking(.dictate) }
            }
            // A memo asked for (the island's Reply, when it has to open the app): a take locked
            // into a memo at once, as a flick up from the mic makes one.
            .onChange(of: MemoRecorder.shared.requested, initial: true) { _, _ in takeMemoRequest() }
            .onChange(of: threadID) { leaveThread() }
            .onChange(of: listener.transcript) { _, words in
                guard mode != nil, mode != .memo else { return }
                text = joined(takeBase, words)
            }
            .onChange(of: finishAndSend) { _, _ in finishDictation() }
            #if DEBUG
            // -demoTalkFor (DemoLaunch): the tap that ends the take.
            .task(id: mode) {
                let length = UserDefaults.standard.double(forKey: "demoTalkFor")
                guard mode == .dictate, length > 0 else { return }
                try? await Task.sleep(for: .seconds(length))
                if !Task.isCancelled { tap() }
            }
            #endif
            .sensoryFeedback(trigger: mode) { _, new in feedback(for: new) }
            .sensoryFeedback(.selection, trigger: cancelArmed)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { tap() }
            // What a hold and a slide up do: VoiceOver had only the tap, so
            // a spoken reply and a memo were out of reach from the field.
            .accessibilityAction(named: "Talk") {
                guard mode == nil, !isResponding, !loop.isOn else { return }
                startTalking(.hold)
            }
            .accessibilityAction(named: "Record a voice memo") {
                guard memos, mode == nil, !MemoRecorder.shared.isOn else { return }
                startTalking(.hold)
                lockMemo()
            }
    }

    /// Another thread's field is on screen now. What was said so far is in the first one's, unsent,
    /// and the take ends there, a conversation with it. A memo keeps recording, and gives this field
    /// back its own words.
    private func leaveThread() {
        left += 1
        if mode == .memo {
            base = text
            return
        }
        let talking = mode != nil && !looped
        mode = nil
        looped = false
        cancelArmed = false
        if pressed { spent = true }
        if loop.isOn { loop.stop() }
        if talking { Task { await listener.cancel() } }
    }

    private var press: some Gesture {
        // Measured on the screen, not the button: the bar grows its talk strip when a hold
        // starts and carries the button up under the finger, which read as a slide down and
        // kept the lock out of reach.
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($touching) { _, state, _ in state = true }
            .onChanged { value in
                if !pressed {
                    pressed = true
                    MemoRecorder.shared.micTouched = true
                    spent = false
                    holdTimer = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(280))
                        guard !Task.isCancelled, pressed, mode == nil, !isResponding else { return }
                        startTalking(.hold)
                    }
                }
                // A quick flick up from the mic, before the hold has begun: a memo, locked.
                if memos, mode == nil, !isResponding, -value.translation.height > Self.lockDistance,
                   abs(value.translation.width) < 90 {
                    holdTimer?.cancel()
                    startTalking(.hold)
                    lockMemo()
                }
                if mode == .hold {
                    let t = value.translation
                    lift = max(0, -t.height)
                    if -t.height > Self.lockDistance, abs(t.width) < 90 {
                        lockMemo()
                    } else {
                        let far = t.width < -90
                        if far != cancelArmed { cancelArmed = far }
                    }
                }
            }
            .onEnded { _ in
                pressed = false
                MemoRecorder.shared.micTouched = false
                lift = 0
                holdTimer?.cancel()
                if spent {
                    spent = false
                } else if mode == .hold {
                    let cancel = cancelArmed
                    cancelArmed = false
                    Task { await endHold(cancel: cancel) }
                } else {
                    tap()
                }
            }
    }

    private func tap() {
        // A tap ends a conversation, whatever it's doing.
        if loop.isOn {
            loop.stop()
            return
        }
        // A take from VoiceOver's Talk goes as a hold's does when you let go, answered out loud.
        // A finger's hold never gets here: its lift ends it.
        if mode == .hold {
            Task { await endHold(cancel: false) }
            return
        }
        if mode == .dictate {
            ending = true
            Task {
                let from = left
                let words = await listener.finish()
                guard left == from else { return }
                text = joined(base, words)
                mode = nil
            }
        } else if isResponding {
            onStop()
        } else if canSend {
            onSend()
        } else if !handsFree || !loop.start(listener: listener, draft: text) {
            // With Settings > Hands-free talk on, a tap starts a conversation (TalkLoop).
            startTalking(.dictate)
        }
    }

    /// Send tapped mid-dictation: the words so far go in the field, then out. Guarded
    /// before the await: a quick second tap got past the mode check while the first was
    /// finishing, and sent the typed part again.
    private func finishDictation() {
        // In a conversation, what you said goes now instead of at the pause.
        if looped {
            loop.sendNow()
            return
        }
        guard mode == .dictate, !finishing else { return }
        finishing = true
        ending = true
        Task {
            let from = left
            let words = await listener.finish()
            finishing = false
            guard left == from else { return }
            text = joined(base, words)
            mode = nil
            onSend()
        }
    }

    /// A dictation or a hold with the app gone from under it ends as a tapped one does, its words in
    /// the field, unsent. A memo goes on recording, and so does a conversation (TalkLoop). Only once the
    /// app is in the background: a permission alert makes it inactive, with the take still wanted.
    private func endTakeLeftRunning() {
        guard mode == .dictate || mode == .hold, !looped, !ending else { return }
        ending = true
        // The last words take a moment to settle, and the mic no longer keeps the app awake.
        let time = BackgroundHold("Dictation")
        Task {
            let from = left
            let words = await listener.finish()
            time.end()
            guard left == from else { return }
            text = joined(base, words)
            mode = nil
        }
    }

    /// A memo asked for (the island's Reply, when it has to open the app): a memo, locked at
    /// once, as a flick up makes one. During a take it waits for the take to end; it was used up
    /// before that check, so a memo asked for during dictation never came.
    private func takeMemoRequest() {
        switch MemoRecorder.request(asked: MemoRecorder.shared.requested, taking: mode != nil, recording: MemoRecorder.shared.isOn) {
        case .none, .waits:
            return
        case .already:
            MemoRecorder.shared.requested = false
        case .starts:
            MemoRecorder.shared.requested = false
            guard memos else { return }
            startTalking(.hold)
            lockMemo()
        }
    }

    /// Slid up: the take is a voice memo now. It keeps going when the finger lifts, its
    /// words stay out of the field, and the composer's memo card takes over.
    private func lockMemo() {
        guard mode == .hold, memos else { return }
        cancelArmed = false
        spent = true
        lift = 0
        MemoRecorder.shared.lock(listener)
        text = base
        mode = .memo
    }

    private func startTalking(_ newMode: Mode) {
        // A hold between a conversation's takes ends it: the mic is yours again.
        loop.stop()
        willTalk()
        base = text
        // Only a hold can become a memo, so only a hold keeps its audio.
        listener.recordsAudio = newMode == .hold && memos
        ending = false
        mode = newMode
        Task {
            // Setup failed (no mic, no model): put the button and field back.
            guard await listener.begin() == false, mode == newMode else { return }
            // The finger still down has had its answer: letting go sent what was typed, or tried again.
            if pressed { spent = true }
            mode = nil
            text = base
        }
    }

    private func endHold(cancel: Bool, send: Bool = true) async {
        ending = true
        let from = left
        let words = cancel ? "" : await listener.finish()
        if cancel { await listener.cancel() }
        guard left == from else { return }
        text = joined(base, words)
        mode = nil
        // Letting go without a word said sends nothing, even if something was typed.
        guard send, !words.isEmpty else { return }
        (onSpokenSend ?? onSend)()
    }

    private func joined(_ base: String, _ words: String) -> String {
        guard !words.isEmpty else { return base }
        guard !base.isEmpty else { return words }
        return base.last?.isWhitespace == true ? base + words : base + " " + words
    }
}


/// The lock above a hold: a small glass pill with the lock and an arrow up, filling toward
/// solid as the finger slides up to it.
struct MemoLockHint: View {
    let progress: CGFloat

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: progress >= 1 ? "lock.fill" : "lock")
                .font(.system(size: 13, weight: .semibold))
            Image(systemName: "chevron.up")
                .font(.system(size: 10, weight: .semibold))
                .opacity(1 - progress)
        }
        .foregroundStyle(progress >= 1 ? Theme.accent : Theme.ink.opacity(0.55 + 0.45 * progress))
        .frame(width: 30, height: 44)
        .glassEffect(.regular, in: .capsule)
        .scaleEffect(1 + 0.12 * progress)
        .accessibilityHidden(true)
    }
}
