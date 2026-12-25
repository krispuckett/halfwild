import SwiftUI

/// The welcome on screen (Welcome.swift): one black scene, the wren in the middle of it, and under
/// it whatever is so right now. It is always dark, whatever the app wears, and at the end all of it
/// draws in to the thinking island over the thread.
struct WelcomeView: View {
    let welcome: Welcome
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var safe = EdgeInsets()
    /// Where the words sit in the welcome, before they go down to their place in the thread.
    @State private var wordsAt: CGRect?
    @State private var wordsMoved: CGSize = .zero
    /// How tall the words about a wrong code are, with their space over them.
    @State private var wrongCode: CGFloat = 0
    /// The first screen comes up out of the launch screen rather than cutting to black.
    @State private var dawn = 1.0

    var body: some View {
        GeometryReader { geo in
            let screen = geo.size
            let perch = perch(in: screen)
            ZStack(alignment: .topLeading) {
                WelcomeScene(welcome: welcome, screen: screen, safeTop: safe.top, perch: perch, still: still)
                    .animation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.92), value: perch)
                VStack(spacing: 0) {
                    Color.clear.frame(height: perch + WelcomeStage.below + 12)
                    panel(screen: screen)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                .padding(.bottom, max(safe.bottom, 16) + 8)
            }
            .mask { HandoffMask(welcome: welcome, screen: screen, safeTop: safe.top, perch: perch) }
            // The words are done: a tap anywhere goes on.
            .contentShape(Rectangle())
            .onTapGesture { welcome.tapped() }
        }
        .overlay {
            LaunchPaper().opacity(dawn).allowsHitTesting(false)
        }
        .ignoresSafeArea()
        .onAppear {
            // Over the old Mac's thread there's no launch screen to come up out of.
            guard !welcome.switching else { return dawn = 0 }
            withAnimation(.easeInOut(duration: 0.55)) { dawn = 0 }
        }
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: {
            safe = $0
            welcome.arrival.hasIsland = $0.top >= IslandGeometry.islandSafeTop
        }
        .foregroundStyle(Theme.ink)
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .allowsHitTesting(welcome.handoff == nil)
        .accessibilityAddTraits(.isModal)
        #if DEBUG
        .task { await WelcomeDemo.run(welcome) }
        #endif
        .onChange(of: welcome.handoff) { _, start in
            guard start != nil else { return }
            settleWords()
        }
    }

    /// Where the twig sits: the middle, a little higher while the camera or a page of large words
    /// needs the room.
    private func perch(in screen: CGSize) -> CGFloat {
        // The command to type is the last line over three buttons: at a larger text size a short iPhone
        // needs the wren higher still, or the command is out of sight.
        if welcome.step == .code, typeSize >= .xxxLarge, screen.height < 700 {
            return screen.height * (typeSize.isAccessibilitySize ? 0.17 : 0.30)
        }
        if typeSize.isAccessibilitySize { return screen.height * 0.23 }
        return screen.height * (welcome.step == .scan ? 0.30 : 0.44)
    }

    /// The picture with Reduce Motion: at rest, looking at you, or singing.
    private var still: WelcomeStill? {
        guard reduceMotion else { return nil }
        if welcome.pace.troubled { return .looking }
        return welcome.words.isEmpty ? .resting : .singing
    }

    // MARK: Under the wren

    @ViewBuilder
    private func panel(screen: CGSize) -> some View {
        // A stack, since a Group hands its children on and their fades never run.
        ZStack(alignment: .top) {
            switch welcome.step {
            case .perch: first.transition(Self.handOver)
            case .code: code.transition(Self.handOver)
            case .scan: scan.transition(Self.handOver)
            case .connect: connect(screen: screen).transition(Self.handOver)
            }
        }
        .frame(maxWidth: Theme.Message.maxWidth)
        .frame(maxWidth: .infinity)
        .animation(.easeOut(duration: 0.3), value: welcome.step)
        .animation(.easeOut(duration: 0.3), value: welcome.badLink)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: wrongCode)
        .animation(.easeOut(duration: 0.3), value: welcome.pace)
        .animation(.easeOut(duration: 0.3), value: welcome.connecting.slow)
        .animation(.easeOut(duration: 0.3), value: welcome.line)
        .animation(.easeOut(duration: 0.3), value: welcome.offersWayOut)
        .opacity(welcome.handoff != nil && welcome.words.isEmpty ? 0 : 1)
        .animation(.easeOut(duration: 0.2), value: welcome.handoff)
    }

    /// The old words are gone before the new ones are read: both sit in the same place.
    private static let handOver = AnyTransition.asymmetric(
        insertion: .opacity.animation(.easeOut(duration: 0.26).delay(0.12)),
        removal: .opacity.animation(.easeOut(duration: 0.14)))

    private var first: some View {
        WelcomePanel {
            Text("Talk to the agent on your Mac.")
                .font(Theme.Header.title)
                .tracking(Theme.Header.titleTracking)
                .accessibilityAddTraits(.isHeader)
        } actions: {
            Button("Connect your agent") { welcome.askForCode() }
                .buttonStyle(WelcomeButton())
            quiet("Look around first") { welcome.lookAround() }
                .accessibilityHint("Opens the app with practice data")
        }
    }

    /// The most letters of a command that a line holds, with a full stop after it, on the narrowest
    /// iPhone (311 points between the margins). Fewer as the text grows, and none at the largest sizes.
    private var longestCommand: Int {
        switch typeSize {
        case ...DynamicTypeSize.large: 24
        case .xLarge: 22
        case .xxLarge: 20
        case .xxxLarge: 18
        default: 0
        }
    }

    private var code: some View {
        WelcomePanel {
            VStack(spacing: 14) {
                Text("Scan the code on your Mac.")
                    .font(Theme.Header.title)
                    .tracking(Theme.Header.titleTracking)
                Text(welcome.badLink ? AttributedString(Connecting.trouble(.badLink, host: "").words)
                     : CommandWords.styled("No code there?\nIn \(Brand.name)'s folder, run ./halfwild pair.", size: .body, longest: longestCommand))
                    .font(.body)
                    .lineSpacing(3)
                    .foregroundStyle(welcome.badLink ? Theme.failure : Theme.quiet)
            }
            .accessibilityElement(children: .combine)
        } actions: {
            Button("Scan the code") { welcome.scan() }
                .buttonStyle(WelcomeButton())
            paste
            wayBack
        }
    }

    private var scan: some View {
        WelcomePanel {
            // As big as the room over the buttons, less the words about a wrong code: on a small iPhone they
            // came up under the square, out of sight.
            PairScanner { welcome.open($0) }
                .aspectRatio(1, contentMode: .fit)
                .containerRelativeFrame(.vertical) { room, _ in
                    min(300, max(140, room - 16 - (welcome.badLink ? wrongCode : 0)))
                }
            if welcome.badLink {
                Text(CommandWords.unbroken(Connecting.trouble(.badLink, host: "").words, longest: longestCommand))
                    .font(.body)
                    .foregroundStyle(Theme.failure)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { wrongCode = $0 }
            }
        } actions: {
            paste
            quiet("Back") { welcome.stopScanning() }
        }
    }

    private func connect(screen: CGSize) -> some View {
        ZStack(alignment: .top) { state(screen: screen) }
    }

    @ViewBuilder
    private func state(screen: CGSize) -> some View {
        if welcome.pace.troubled, let trouble = welcome.connecting.trouble {
            WelcomePanel {
                Text(CommandWords.styled(trouble.words, longest: longestCommand))
                    .font(.system(.title3))
                    .lineSpacing(3)
            } actions: {
                Button(trouble.fix == .newCode ? "Scan the new code" : "Try again") { welcome.tryAgain() }
                    .buttonStyle(WelcomeButton())
                if welcome.connecting.paired {
                    quiet("Open \(Brand.name) anyway") { welcome.openAnyway() }
                } else if welcome.switching {
                    wayBack
                } else if trouble.fix == .tryAgain {
                    quiet("Use another code") { welcome.startOver() }
                }
            }
            .transition(Self.handOver)
        } else if welcome.connecting.slow {
            WelcomePanel {
                Text(Connecting.slowWords)
                    .font(.system(.title3))
                    .lineSpacing(3)
            } actions: {
                Button("Open \(Brand.name) anyway") { welcome.openAnyway() }
                    .buttonStyle(WelcomeButton())
            }
            .transition(Self.handOver)
        } else if !welcome.words.isEmpty {
            spoken(screen: screen)
        } else if let line = welcome.line {
            WelcomePanel {
                ZStack {
                    Text(line)
                        .font(.body)
                        .foregroundStyle(Theme.quiet)
                        .id(line)
                        .transition(Self.handOver)
                }
            } actions: {
                if welcome.offersWayOut { wayOut.transition(.opacity) }
            }
            .transition(Self.handOver)
        }
    }

    /// Out of a flight that has gone on a while.
    @ViewBuilder
    private var wayOut: some View {
        if welcome.connecting.paired {
            quiet("Open \(Brand.name) anyway") { welcome.openAnyway() }
        } else if welcome.switching {
            quiet("Go back") { welcome.cancel() }
        } else {
            quiet("Cancel") { welcome.startOver() }
        }
    }

    /// The agent's first words, set as the thread sets them: the same type, at the same measure, so
    /// they can come to rest in it.
    private func spoken(screen: CGSize) -> some View {
        let column = min(screen.width, Theme.Message.maxWidth) - 2 * Theme.Message.horizontalPadding - 12
        return ScrollView {
            MarkdownView(welcome.connecting.reply, style: .reply, shown: welcome.wordsShown)
                .foregroundStyle(Theme.ink)
                .frame(width: column, alignment: .leading)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { if welcome.handoff == nil { wordsAt = $0 } }
                .padding(.trailing, 12)
                .offset(wordsMoved)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(Brand.name): \(welcome.words)")
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .defaultScrollAnchor(.top)
        .simultaneousGesture(TapGesture().onEnded { welcome.tapped() })
        // A way on that VoiceOver can find; everyone else taps, or waits.
        .overlay(alignment: .bottom) {
            if voiceOver, welcome.sung {
                Button("Open the thread") { welcome.tapped() }.buttonStyle(WelcomeButton()).padding(.horizontal, 24)
            }
        }
    }

    /// The words go down to exactly where the thread holds them, ahead of the black's edge, which
    /// then crosses them: light on the dark above it, ink on the paper below.
    private func settleWords() {
        guard let from = wordsAt, let to = welcome.arrival.words else { return }
        withAnimation(.timingCurve(0.5, 0, 0.2, 1, duration: 0.42)) {
            wordsMoved = CGSize(width: to.minX - from.minX, height: to.minY - from.minY)
        }
    }

    // MARK: Small parts

    private var paste: some View {
        PasteButton(payloadType: String.self) { strings in
            guard let link = strings.first else { return }
            Task { @MainActor in welcome.open(link) }
        }
        .buttonBorderShape(.capsule)
        .labelStyle(.titleAndIcon)
        .tint(Theme.bubble)
        .controlSize(.large)
        .frame(minHeight: 50)
        .accessibilityHint("Pastes the link from ./halfwild pair")
    }

    @ViewBuilder
    private var wayBack: some View {
        if welcome.switching {
            quiet("Go back") { welcome.cancel() }
        } else {
            quiet("Look around first") { welcome.lookAround() }
                .accessibilityHint("Opens the app with practice data")
        }
    }

    private func quiet(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // The whole 44-point row takes the tap, not only the line of words.
            Text(title)
                .font(.subheadline)
                .foregroundStyle(Theme.quiet)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

/// The launch screen's own color, in the phone's appearance: the system's plain background.
struct LaunchPaper: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
        view.backgroundColor = UIColor.systemBackground.resolvedColor(with: screen?.traitCollection ?? .current)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

/// Words under the wren, and what to tap at the foot of the screen. At the largest text sizes the
/// words scroll and the buttons stay.
private struct WelcomePanel<Words: View, Actions: View>: View {
    @ViewBuilder let words: Words
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) { words }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 32)
                    .padding(.bottom, 16)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            // Words too long for the room fade out over the buttons rather than being cut.
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 16)
                }
            }
            VStack(spacing: 8) { actions }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                // At the very largest sizes the buttons stop growing, so the words keep some room.
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .padding(.horizontal, 24)
        }
    }
}

/// The one main button of a welcome screen.
private struct WelcomeButton: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, weight: .semibold))
            .foregroundStyle(Theme.paper)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .frame(maxWidth: 360, minHeight: 52)
            .background(Theme.ink, in: .capsule)
            .contentShape(.capsule)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

/// A sentence with a command in it: the command in the type it's typed in.
enum CommandWords {
    static func styled(_ words: String, size: Font.TextStyle = .title3, longest: Int = 24) -> AttributedString {
        var styled = AttributedString(words)
        // From the end, so a command made whole doesn't move the ones before it.
        for match in commands(in: words).reversed() {
            guard let range = Range(match.range, in: styled) else { continue }
            var command = AttributedString(whole(String(match.output), longest: longest))
            command.font = .system(size, design: .monospaced)
            command.foregroundColor = Theme.accent
            styled.replaceSubrange(range, with: command)
        }
        return styled
    }

    /// The same sentence with its command on one line, in the type and color of the words around it.
    static func unbroken(_ words: String, longest: Int = 24) -> String {
        var words = words
        for match in commands(in: words).reversed() {
            words.replaceSubrange(match.range, with: whole(String(match.output), longest: longest))
        }
        return words
    }

    private static func commands(in words: String) -> [Regex<Substring>.Match] {
        words.matches(of: /(?:~|\.)\/[^\s,]*?halfwild(?: (?:pair|key|agent|limit|setup|server|phones))?(?=[\s.,]|$)/)
    }

    /// A command stays on one line: it's read off the screen and typed. One over `longest`, the letters
    /// a line can hold at this text size, wraps before its last word, and a path that long anywhere.
    private static func whole(_ command: String, longest: Int) -> String {
        guard command.prefix(while: { $0 != " " }).count <= longest else { return command }
        let path = command.replacingOccurrences(of: "/", with: "/\u{2060}")
        return command.count <= longest ? path.replacingOccurrences(of: " ", with: "\u{A0}") : path
    }
}

// MARK: The scene

/// The black and the wren, filling the screen: at the welcome's size, or on its way up.
private struct WelcomeScene: View, Animatable {
    let welcome: Welcome
    let screen: CGSize
    let safeTop: CGFloat
    var perch: CGFloat
    /// One picture, for Reduce Motion.
    let still: WelcomeStill?

    nonisolated var animatableData: CGFloat {
        get { perch }
        set { perch = newValue }
    }

    var body: some View {
        Group {
            if let still {
                TimelineView(.everyMinute) { context in
                    draw(WelcomeSim.perched(still, size: welcome.runner.size), at: context.date)
                }
                .id(still)
                .transition(.opacity)
            } else {
                TimelineView(.animation) { context in draw(stepped(to: context.date), at: context.date) }
            }
        }
        .animation(.easeInOut(duration: 0.35), value: still)
        .accessibilityHidden(true)
    }

    private func stepped(to date: Date) -> [Float] {
        welcome.runner.advance(to: date.timeIntervalSinceReferenceDate, life: welcome.life(at: date))
        return welcome.runner.field
    }

    private func draw(_ field: [Float], at date: Date) -> some View {
        var origin = WelcomeStage.origin(columns: welcome.runner.sim.cells.columns, screen: screen, perch: perch)
        var art = WelcomeStage.art
        if let start = welcome.handoff {
            let frame = Handoff.into(welcome, screen: screen, safeTop: safeTop, perch: perch).frame(at: date.timeIntervalSince(start))
            origin = frame.origin
            art = frame.art
        }
        return Rectangle()
            .fill(.black)
            .colorEffect(IslandAnimal.welcome.drawing(field: field, sky: WorldSky.at(date), solid: WelcomeStage.solid,
                                                       origin: origin, art: art, setting: .welcome))
    }
}

/// The scene's edge: the whole screen, until it draws in to the island.
private struct HandoffMask: View {
    let welcome: Welcome
    let screen: CGSize
    let safeTop: CGFloat
    let perch: CGFloat

    var body: some View {
        if let start = welcome.handoff {
            let handoff = Handoff.into(welcome, screen: screen, safeTop: safeTop, perch: perch)
            TimelineView(.animation) { context in
                let frame = handoff.frame(at: context.date.timeIntervalSince(start))
                RoundedRectangle(cornerRadius: frame.corner, style: .continuous)
                    .frame(width: frame.shape.width, height: frame.shape.height)
                    .offset(x: frame.shape.minX, y: frame.shape.minY)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        } else {
            Rectangle()
        }
    }
}

extension Handoff {
    /// This welcome's way up, on this screen.
    @MainActor
    static func into(_ welcome: Welcome, screen: CGSize, safeTop: CGFloat, perch: CGFloat) -> Handoff {
        // No island: up off the top of the screen, the same size.
        let open = welcome.arrival.open
            ?? CGRect(x: (screen.width - 204) / 2, y: -110, width: 204, height: 92)
        let inside = welcome.arrival.offset(in: open)
        let cells = welcome.runner.sim.cells
        return Handoff(screen: screen, open: open,
                       from: WelcomeStage.origin(columns: cells.columns, screen: screen, perch: perch),
                       to: CGPoint(x: open.minX + inside.x, y: open.minY + inside.y),
                       body: CGPoint(x: cells.perch, y: cells.rows - 17))
    }
}
