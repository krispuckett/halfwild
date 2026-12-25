import SwiftUI
import Testing
@testable import Agent

/// The thread as it draws on screen.
@MainActor
@Suite(.serialized)
struct ThreadViewTests {
    /// Long replies at the largest text sizes: the thread opens on its last words. It opened on an
    /// empty screen, at the end of a list that had drawn none of its rows.
    @Test(arguments: [DynamicTypeSize.large, .accessibility4, .accessibility5])
    func aThreadOpensOnItsLastWords(_ size: DynamicTypeSize) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for count in [4, 6, 9, 14, 30, 50] {
            let client = StandInClient()
            let page = (0..<count).map { n in
                let words = (0..<(n % 7 == 3 ? 8 : 1 + n % 3)).map { "Line \($0) of a long, slow reply, so there's time." }
                return Message(id: "m_\(n)", role: n % 2 == 0 ? .person : .agent, via: .app, at: .now.addingTimeInterval(Double(n - count) * 40),
                               text: n % 2 == 0 ? "Message \(n)" : nil, markdown: n % 2 == 0 ? nil : words.joined(separator: "\n\n"))
            }
            await client.set(page: page, in: AppModel.messagesThreadID)
            let model = AppModel(client: client, offlineFolder: folder)
            let conversation = model.currentConversation
            await conversation.reload()
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView:
                MessageList(conversation: conversation, isMessages: true, focused: false, send: { _, _ in })
                    .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 110) }
                    .environment(model).environment(\.dynamicTypeSize, size))
            window.isHidden = false
            defer { window.isHidden = true }
            var drawn = false
            await until { drawn = Self.drawsWords(window); return drawn }
            #expect(drawn, "\(count) messages")
        }
    }

    /// The bar's prompt is whole where it fits, and "Message" where it would be cut: at the largest text, on a
    /// small iPhone sooner, and with a long name at any size.
    @Test func thePromptIsNeverCut() {
        func fits(_ words: String, _ phone: CGFloat, _ size: DynamicTypeSize) -> Bool { Composer.fits(words, in: phone - 32, at: size) }
        #expect(fits("Message this thread", 402, .large) && fits("Message this thread", 375, .xxxLarge))
        #expect(fits("Message this thread", 402, .accessibility2) && !fits("Message this thread", 375, .accessibility3))
        #expect(!fits("Message this thread", 402, .accessibility5) && fits("Message", 375, .accessibility5))
        #expect(!fits("Message Bartholomew the Magnificent, Keeper of Lists", 402, .large))
    }

    /// Where the thread comes to rest as a reply lands in it, and as it opens on one.
    enum Reply: CaseIterable {
        case tallCard, wordsThenTallCard, shortCard, longWords

        var words: String {
            switch self {
            case .tallCard, .shortCard: "Here it is."
            case .wordsThenTallCard, .longWords: (0..<14).map { "Line \($0) of a long, slow reply, so there's time." }.joined(separator: "\n\n")
            }
        }
        var card: Card? {
            switch self {
            case .tallCard, .wordsThenTallCard: .checklist(.init(title: "Soup", items: (1...30).map { "Step \($0)" }))
            case .shortCard: .checklist(.init(title: "Bag", items: ["Charger", "Shoes"]))
            case .longWords: nil
            }
        }
        /// A card that can't be seen whole rests on its start. Everything else rests at the thread's end.
        var restsAtEnd: Bool { self == .shortCard || self == .longWords }
    }

    /// A recipe opened on its last steps.
    @Test(arguments: Reply.allCases, [true, false])
    func aTallCardRestsOnItsStart(_ reply: Reply, landing: Bool) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        var page = (0..<4).flatMap { n in
            let at = Date.now.addingTimeInterval(Double(n - 20))
            return [Message(id: "m_\(n)", role: .person, via: .app, at: at, text: "Message \(n)"),
                    Message(id: "m_\(n)a", role: .agent, via: .app, at: at, markdown: "Two lines.\n\nThat's all.")]
        }
        let last = Message(id: "m_reply", role: .agent, via: .app, at: .now, markdown: reply.words, cards: reply.card.map { [$0] })
        if !landing { page.append(last) }
        await client.set(page: page, in: AppModel.messagesThreadID)
        let model = AppModel(client: client, offlineFolder: folder)
        let conversation = model.currentConversation
        await conversation.reload()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView:
            MessageList(conversation: conversation, isMessages: true, focused: false, send: { _, _ in })
                .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 110) }
                .environment(model))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(400))
        let scroll = try #require(Self.scrollView(in: window))
        let before = scroll.contentSize.height
        if landing {
            var events: [StreamEvent] = [.delta(markdown: reply.words, replace: false)]
            if let card = reply.card { events.append(.card(card)) }
            events.append(.done(id: "m_reply", durationMs: 10))
            await client.set(send: .answers(events))
            conversation.send("Go on")
            await until { !conversation.isResponding }
            page += [Message(id: conversation.entries[8].message.id, role: .person, via: .app, at: .now, text: "Go on"), last]
            await client.set(page: page, in: AppModel.messagesThreadID)
        }
        try await Task.sleep(for: .milliseconds(600))
        // At the thread's end its bottom margin, 16 points, is still under the composer.
        let toEnd = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.maxY
        #expect((toEnd < 20) == reply.restsAtEnd, "\(toEnd) from the end")
        let top = scroll.contentOffset.y + scroll.adjustedContentInset.top
        if landing, !reply.restsAtEnd {
            // Past what was there and the message sent: the reply's first words, or its card under them.
            #expect(reply == .tallCard ? (0...120).contains(top - before) : top - before > 600, "\(top - before) past the thread")
        }
        // Read again from the server, whose ids the rows take, it stays where it was.
        await conversation.reload()
        try await Task.sleep(for: .milliseconds(400))
        #expect(abs(scroll.contentOffset.y + scroll.adjustedContentInset.top - top) < 2)
    }

    /// What can change the thread's height while someone reads part way down a tall card.
    enum Change: CaseIterable { case message, field }

    /// Scrolled part way down a recipe, the thread is where they left it: the next thing to change its
    /// height threw them back to the reply's start.
    @Test(arguments: Change.allCases)
    func aTallCardStaysWhereTheyScrolledIt(_ change: Change) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        var reply = Message(id: "m_reply", role: .agent, via: .app, at: .now, markdown: Reply.tallCard.words,
                            cards: Reply.tallCard.card.map { [$0] })
        reply.suggestions = ["Thanks", "How long does it keep?"]
        // On its own, as a branch opens: a row going past the top changes the thread's height by itself.
        let page = [reply]
        await client.set(page: page, in: AppModel.messagesThreadID)
        let model = AppModel(client: client, offlineFolder: folder)
        let conversation = model.currentConversation
        await conversation.reload()
        func list(focused: Bool) -> some View {
            MessageList(conversation: conversation, isMessages: true, focused: focused, send: { _, _ in })
                .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 110) }
                .environment(model)
        }
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: list(focused: false))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(600))
        let scroll = try #require(Self.scrollView(in: window))
        let start = scroll.contentOffset.y
        // As a finger does it, which the list hears from the scroll view's delegate.
        scroll.delegate?.scrollViewWillBeginDragging?(scroll)
        for step in 1...6 {
            scroll.contentOffset.y = start + CGFloat(step) * 50
            scroll.delegate?.scrollViewDidScroll?(scroll)
            try await Task.sleep(for: .milliseconds(16))
        }
        scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
        try await Task.sleep(for: .milliseconds(200))
        #expect(abs(scroll.contentOffset.y - start - 300) < 2)
        let height = scroll.contentSize.height
        switch change {
        case .message:
            await client.set(page: page + [Message(id: "m_two", role: .person, via: .app, at: .now.addingTimeInterval(1), text: "From the iPad")],
                             in: AppModel.messagesThreadID)
            await conversation.refreshLatest()
        case .field: host.rootView = list(focused: true)
        }
        try await Task.sleep(for: .milliseconds(600))
        #expect(scroll.contentSize.height != height)
        #expect(abs(scroll.contentOffset.y - start - 300) < 2, "\(scroll.contentOffset.y - start) down the card")
    }

    /// The first reply in a new thread lands with the keyboard still up from the send. A card that fits
    /// once it's away lands at the thread's end, as it does anywhere else.
    @Test func aCardThatFitsWithoutTheKeyboardRestsAtTheEnd() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        let model = AppModel(client: client, offlineFolder: folder)
        let conversation = model.currentConversation
        await conversation.reload()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView:
            MessageList(conversation: conversation, isMessages: true, focused: true, send: { _, _ in })
                .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 420) }
                .environment(model))
        window.isHidden = false
        defer { window.isHidden = true }
        let card = Card.checklist(.init(title: "Bag", items: (1...8).map { "Thing \($0)" }))
        await client.set(send: .answers([.delta(markdown: "Here it is.", replace: false), .card(card), .done(id: "m_reply", durationMs: 10)]))
        conversation.send("Pack")
        await until { !conversation.isResponding }
        try await Task.sleep(for: .milliseconds(600))
        let scroll = try #require(Self.scrollView(in: window))
        let room = scroll.bounds.height - scroll.adjustedContentInset.top - scroll.adjustedContentInset.bottom
        #expect(scroll.contentSize.height > room)
        let toEnd = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.maxY
        #expect(toEnd < 20, "\(toEnd) from the end")
    }

    /// The start is the reply's own, unless its words would leave the card little room.
    @Test func whereATallCardStarts() {
        func spot(_ index: Int, y: CGFloat, height: CGFloat) -> CardSpots.Spot {
            .init(index: index, frame: CGRect(x: 0, y: y, width: 350, height: height))
        }
        #expect(ReplyStart.start(of: "r", cards: [spot(0, y: 100, height: 590)], room: 592) == nil)
        #expect(ReplyStart.start(of: "r", cards: [spot(0, y: 100, height: 600)], room: 592) == "start-r")
        #expect(ReplyStart.start(of: "r", cards: [spot(0, y: 400, height: 600)], room: 592) == "start-r#0")
        // Two that fit are as they were, and of several the first that doesn't fit is where to begin.
        #expect(ReplyStart.start(of: "r", cards: [spot(0, y: 100, height: 400), spot(1, y: 510, height: 400)], room: 592) == nil)
        #expect(ReplyStart.start(of: "r", cards: [spot(0, y: 100, height: 200), spot(1, y: 310, height: 700), spot(2, y: 1020, height: 900)],
                                 room: 592) == "start-r#1")
    }

    private static func scrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        for child in view.subviews { if let found = scrollView(in: child) { return found } }
        return nil
    }

    /// A photo asked for with the Mac out of reach is asked for again once it's back, and only then. It
    /// said "Photo unavailable" until its row was made again.
    @Test func aPhotoComesInWhenTheMacIsBack() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        await client.set(away: true)
        let model = AppModel(client: client, offlineFolder: folder)
        model.heard(URLError(.cannotConnectToHost))
        let path = "/app/v1/uploads/\(UUID().uuidString).jpg"
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: MessagePhoto(path: path).environment(model))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        func asked() async -> Int { await client.log.count { $0 == "photo \(path)" } }
        await until { await asked() == 1 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(await asked() == 1)
        // The row's own size says whether the photo is in: it gives way to little room, and the wait for one doesn't.
        func isIn() -> Bool { host.sizeThatFits(in: CGSize(width: 20, height: 20)).width < 200 }
        #expect(!isIn())

        let picture = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { $0.fill(CGRect(x: 0, y: 0, width: 40, height: 40)) }
        await client.set(photo: picture.pngData())
        await client.set(away: false)
        model.heard(nil)
        await until { await asked() == 2 }
        #expect(await asked() == 2)
        // In already, it isn't asked for again. The model isn't asked whether it's in: that was a third time
        // when it wasn't yet.
        await until { isIn() }
        #expect(isIn())
        model.heard(URLError(.cannotConnectToHost))
        model.heard(nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(await asked() == 2)
    }

    /// Pressed as soon as it's on screen.
    private struct Pressed: PrimitiveButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label.onAppear { configuration.trigger() } }
    }

    /// The + menu's Open Settings, inside the shell, whose openURL takes only the links in replies: it did
    /// nothing. A reply still can't open Settings.
    @Test func openSettingsOpensSettings() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let opens = SettingsApp.opens
        var opened: [String] = []
        SettingsApp.opens = { opened.append($0.absoluteString) }
        defer { SettingsApp.opens = opens }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: OpenSettingsButton().buttonStyle(Pressed())
            .environment(\.openURL, OpenURLAction { LinkPolicy.route($0) }))
        window.isHidden = false
        defer { window.isHidden = true }
        await until { !opened.isEmpty }
        #expect(opened == [UIApplication.openSettingsURLString])
        // The Notifications row in Settings goes the same way.
        SettingsApp.openNotifications()
        #expect(opened.last == UIApplication.openNotificationSettingsURLString)
        for page in opened { #expect(try LinkPolicy.decide(#require(URL(string: page))) == .blocked) }
    }

    /// Something opened from outside with the panel's Search still being typed in: the keyboard is told to go
    /// before the panel closes. Told after, it came back up over the thread.
    @Test(arguments: [IntentAction.openThread(AppModel.messagesThreadID), .openTodo("r_1")])
    func theKeyboardGoesBeforeThePanel(_ action: IntentAction) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel(client: StandInClient(), offlineFolder: folder), search = UITextField()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(search)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        model.showsThreads = true
        #expect(search.becomeFirstResponder())
        model.performFromOutside(action)
        #expect(!search.isFirstResponder)
    }

    /// A sheet or a full screen photo left open.
    private struct Covered: View {
        let sheet: Bool
        @State private var up = true

        var body: some View {
            Color.clear
                .putAwayFromOutside { up = false }
                .sheet(isPresented: Binding { sheet && up } set: { up = $0 }) { Text("Transcript") }
                .fullScreenCover(isPresented: Binding { !sheet && up } set: { up = $0 }) { Text("Photo") }
        }
    }

    /// Opened from outside the app (a notification, an island, a link), a thread or a to-do is there to be
    /// seen: a photo or a memo's transcript stood over it. What's opened from inside leaves them, and so does
    /// a link to nowhere.
    @Test(arguments: [true, false]) func whatCoversTheChatGoesForTheOutside(sheet: Bool) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let model = AppModel(client: StandInClient()), inboxs = IntentInbox.model
        IntentInbox.model = model
        defer { IntentInbox.model = inboxs }
        let asks: [() throws -> Void] = [
            { IntentInbox.post(.openThread(AppModel.messagesThreadID)) },
            { IntentInbox.post(.openTodo("r_1")) },
            { model.handle(try #require(URL(string: "\(Brand.scheme)://thread/t_garden"))) },
            { model.handle(try #require(URL(string: "\(Brand.scheme)://reminder/r_1"))) },
        ]
        for ask in asks {
            let window = UIWindow(windowScene: scene)
            let host = UIHostingController(rootView: Covered(sheet: sheet).environment(model))
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            await until { host.presentedViewController?.isBeingPresented == false }
            try #require(host.presentedViewController != nil)
            model.perform(.openThread(AppModel.messagesThreadID))
            model.handle(try #require(URL(string: "\(Brand.scheme)://thread/..%2Fsettings")))
            try await Task.sleep(for: .milliseconds(100))
            #expect(host.presentedViewController?.isBeingDismissed == false)
            try ask()
            await until { host.presentedViewController == nil }
            #expect(host.presentedViewController == nil)
        }
    }

    /// What only showed on screen is said too: a notice, a reply that failed, the same reason again, and
    /// the Mac going out of reach. Another thread coming on screen says nothing.
    @Test func voiceOverHearsWhatWentWrong() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var heard: [String] = []
        let post = VoiceOver.says
        VoiceOver.says = { heard.append($0) }
        defer { VoiceOver.says = post }
        let client = StandInClient()
        await client.set(send: .answers([.error(message: "The kettle broke", retryable: true)]))
        let model = AppModel(client: client, offlineFolder: folder)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ChatScreen().environment(model))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(200))

        func times(_ words: String) -> Int { heard.count { $0 == words } }
        model.say("Too big to send, 6 MB max")
        #expect(times("Too big to send, 6 MB max") == 1)
        for n in 1...2 {
            model.send("Tea?")
            await until { times("The kettle broke") == n }
            #expect(times("The kettle broke") == n)
        }
        let conversation = model.currentConversation
        model.open(threadID: "t_other")
        try await Task.sleep(for: .milliseconds(100))
        model.open(threadID: conversation.threadID)
        try await Task.sleep(for: .milliseconds(100))
        #expect(times("The kettle broke") == 2)
        model.heard(URLError(.cannotConnectToHost))
        await until { times("Can't reach your Mac.") == 1 }
        #expect(times("Can't reach your Mac.") == 1)
    }

    /// Whether anything but one flat color shows in the middle of the window.
    private static func drawsWords(_ window: UIWindow) -> Bool {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 0.25
        let area = window.bounds.insetBy(dx: 0, dy: window.bounds.height * 0.2)
        let image = UIGraphicsImageRenderer(bounds: area, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.cgImage?.dataProvider?.data as Data?, data.count > 4 else { return false }
        let paper = [UInt8](data.prefix(4))
        let ink = data.enumerated().count { abs(Int($0.element) - Int(paper[$0.offset % 4])) > 60 }
        return ink > data.count / 200
    }
}

/// A checklist with the same words twice ("Stretch" first and last) has a tick for each: one tap ticked both.
@MainActor
@Suite struct ChecklistTests {
    @Test func theSameWordsTwiceAreTwoRows() throws {
        let folder = scratchFolder(), file = folder.appending(path: "cards.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        let items = ["Stretch", "Run", "Stretch"]
        // Kept by an older build, by its words: the first row with them.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"picked":{},"checked":{"m_1#0":["Stretch"]},"sent":[],"saved":[]}"#.utf8).write(to: file)
        let memory = CardMemory(file: file)
        #expect(memory.ticks("m_1#0", items: items) == [0])
        #expect(memory.ticks("m_2#0", items: items).isEmpty)
        // One row at a time, and kept.
        memory.ticked["m_1#0"] = [1, 2]
        #expect(CardMemory(file: file).ticks("m_1#0", items: items) == [1, 2])
        #expect(CardMemory(file: file).ticks("m_1#0", items: ["Stretch"]).isEmpty)
        memory.ticked["m_1#0"] = []
        #expect(CardMemory(file: file).ticks("m_1#0", items: items).isEmpty)
    }
}

/// A photo opened full screen.
@Suite struct PhotoZoomTests {
    /// It keeps the size a pinch left, moves as far as its edges and no further, and goes back to the
    /// middle at its own size.
    @Test func aPhotoMovesToItsEdges() {
        var zoom = PhotoZoom()
        zoom.room = CGSize(width: 400, height: 800)
        zoom.photo = CGSize(width: 400, height: 300)
        zoom.move(to: CGSize(width: 50, height: 50))
        #expect(zoom.offset == .zero)

        zoom.scale(to: 2)
        zoom.move(to: CGSize(width: 900, height: 900))
        // Wider than the screen by 400, and still shorter than it.
        #expect(zoom.scale == 2 && zoom.offset == CGSize(width: 200, height: 0))
        zoom.scale(to: 9)
        zoom.move(to: CGSize(width: -900, height: -900))
        #expect(zoom.scale == 4 && zoom.offset == CGSize(width: -600, height: -200))

        // Smaller again, what was in the middle stays there, as far as the edges let it.
        zoom.scale(to: 2)
        #expect(zoom.offset == CGSize(width: -200, height: 0))
        zoom.scale(to: 0.3)
        #expect(zoom.scale == 1 && zoom.offset == .zero)
    }
}

/// Colors that have to read on each other, by day and at night.
@Suite struct ThemeTests {
    /// The words of a message waiting to go, and the seconds beside Working, as they're drawn. Both were
    /// faded, under the 4.5 to 1 the palette is held to.
    @MainActor @Test(arguments: [ColorScheme.light, .dark])
    func quietWordsStillRead(_ scheme: ColorScheme) throws {
        let words = "Water the beans and the tomatoes before it gets dark, then call Sam about Friday"
        let queued = QueuedBubble(item: QueuedMessage(text: words), cancel: {}).foregroundStyle(Theme.ink).frame(width: 300)
        // Inside the bubble, over Queued.
        #expect(try contrast(of: queued, scheme, in: CGRect(x: 0.3, y: 0.1, width: 0.6, height: 0.4)) > 4.5)
        let working = ThinkingView(label: nil, since: .now.addingTimeInterval(-20)).fixedSize()
        #expect(try contrast(of: working, scheme, in: CGRect(x: 0.8, y: 0, width: 0.2, height: 1)) > 4.5)
    }

    /// The most a pixel in that part of the view stands out from the color most of it is.
    @MainActor private func contrast(of view: some View, _ scheme: ColorScheme, in part: CGRect) throws -> CGFloat {
        let renderer = ImageRenderer(content: view.background(Theme.paper).environment(\.colorScheme, scheme))
        renderer.scale = 6
        let whole = try #require(renderer.cgImage)
        let (w, h) = (CGFloat(whole.width), CGFloat(whole.height))
        let image = try #require(whole.cropping(to: CGRect(x: part.minX * w, y: part.minY * h, width: part.width * w, height: part.height * h)))
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        func linear(_ v: UInt8) -> CGFloat { let c = CGFloat(v) / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let lights = stride(from: 0, to: pixels.count, by: 4).map {
            0.2126 * linear(pixels[$0]) + 0.7152 * linear(pixels[$0 + 1]) + 0.0722 * linear(pixels[$0 + 2])
        }
        // Most of it is what the words are on: their bubble, or the page.
        let ink = scheme == .light ? lights.min()! : lights.max()!
        let under = lights.sorted()[lights.count / 2]
        return (max(ink, under) + 0.05) / (min(ink, under) + 0.05)
    }

    /// A stock list draws its tick white whatever the theme: at night ink, near white, hid it.
    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func aTickReadsOnItsCircle(_ style: UIUserInterfaceStyle) {
        let color = UIColor(Theme.ticked).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        var parts = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        color.getRed(&parts.0, green: &parts.1, blue: &parts.2, alpha: &parts.3)
        func linear(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let light = 0.2126 * linear(parts.0) + 0.7152 * linear(parts.1) + 0.0722 * linear(parts.2)
        #expect(1.05 / (light + 0.05) > 4.5)
    }
}
