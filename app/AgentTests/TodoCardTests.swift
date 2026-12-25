import SwiftUI
import Testing
import UIKit
@testable import Agent

/// The to-do card behind the message bar, and the fields a to-do's words are typed in.
@MainActor
@Suite(.serialized)
struct TodoCardTests {
    @MainActor @Observable fileprivate final class Look {
        var size = DynamicTypeSize.large
    }

    fileprivate struct Screen: View {
        let look: Look
        var body: some View { ChatScreen().dynamicTypeSize(look.size) }
    }

    /// The thread's screen with these to-dos, and the height the card would open at.
    @MainActor private final class Shown {
        let model: AppModel
        let look = Look()
        let window: UIWindow
        init(_ todos: [AgentReminder], in scene: UIWindowScene, folder: URL, size: DynamicTypeSize = .large, width: CGFloat? = nil) async {
            let client = StandInClient()
            await client.set(todos: todos)
            await client.set(features: ["todos"])
            model = AppModel(client: client, offlineFolder: folder)
            model.agentReminders = todos
            look.size = size
            window = UIWindow(windowScene: scene)
            if let width { window.frame.size.width = width }
            window.rootViewController = UIHostingController(rootView: Screen(look: look).environment(model))
            window.isHidden = false
        }
        func height() async -> CGFloat {
            try? await Task.sleep(for: .milliseconds(400))
            return model.todoListHeight
        }
        isolated deinit { window.isHidden = true }
    }

    /// The unseen card isn't measured again for each letter typed, and is whenever its height could change:
    /// after each change it's as tall as one that has just been made with the same to-dos.
    @Test func theCardIsMeasuredWhenItsHeightCanChange() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shown = await Shown((0..<3).map { AgentReminder(id: "r\($0)", title: "Call Sam \($0)") }, in: scene, folder: folder)
        func fresh() async -> CGFloat {
            let list = shown.model.agentReminders ?? []
            return await Shown(list, in: scene, folder: folder.appending(path: UUID().uuidString), size: shown.look.size,
                               width: shown.window.frame.width).height()
        }
        var last = await shown.height()
        try #require(last > 64)
        func changed(_ what: String, up: Bool) async {
            let now = await shown.height(), new = await fresh()
            #expect(up ? now > last + 5 : now < last - 5, "\(what): \(last) to \(now)")
            #expect(abs(now - new) < 1, "\(what): \(now), and \(new) made anew")
            last = now
        }
        shown.model.agentReminders?.append(AgentReminder(id: "r9", title: "Water the beans"))
        await changed("added", up: true)
        shown.model.agentReminders?[0].title = "Call Sam about the long list of things for Saturday morning"
        await changed("edited", up: true)
        shown.model.agentReminders?.removeAll { $0.id == "r1" }
        await changed("finished", up: false)
        shown.look.size = .accessibility2
        await changed("larger text", up: true)
        shown.look.size = .large
        await changed("smaller text", up: false)
        shown.window.frame.size.width = 300
        await changed("narrower", up: true)
    }

    /// The unseen card is the same while its room is, whatever closures the bar was made with.
    @Test func typingLeavesTheUnseenCardAlone() {
        func card(_ height: CGFloat, page: Bool = true) -> MeasuredCard {
            MeasuredCard(card: UpcomingCardContent(maxListHeight: height, onTopChange: { _ in }, close: {}, openFull: page ? { _ in } : nil))
        }
        #expect(card(480) == card(480))
        #expect(card(480) != card(400) && card(480) != card(480, page: false))
    }

    /// Return on the keyboard puts a to-do's field down, its words as they were. It added a line.
    @Test func returnIsDoneOnATodosPage() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel(client: StandInClient(), offlineFolder: folder)
        model.agentReminders = [AgentReminder(id: "r1", title: "Call the plumber", nextStep: "Find the number")]
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: NavigationStack { TodoDetail(id: "r1") }.environment(model))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(500))
        for words in ["Call the plumber", "Find the number"] {
            let field = try #require(Self.fields(in: window).first { $0.text == words })
            #expect(field.becomeFirstResponder())
            try await Task.sleep(for: .milliseconds(200))
            field.selectedRange = NSRange(location: 4, length: 0)
            field.insertText("\n")
            try await Task.sleep(for: .milliseconds(300))
            #expect(field.text == words && !field.isFirstResponder)
        }
        #expect(model.agentReminders?.first?.title == "Call the plumber")
    }

    /// A to-do's Undo leaves by itself after six seconds, and waits for VoiceOver and Switch Control:
    /// until the next one, or until the page is left. It's said either way.
    @Test func theUndoWaitsForVoiceOver() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var heard: [String] = []
        let (says, needsTime) = (VoiceOver.says, VoiceOver.needsTime)
        VoiceOver.says = { heard.append($0) }
        defer { (VoiceOver.says, VoiceOver.needsTime) = (says, needsTime) }
        let model = AppModel(client: StandInClient(), offlineFolder: folder), quick = AppModel(client: StandInClient(), offlineFolder: folder)
        model.agentReminders = [AgentReminder(id: "r3", title: "Water the beans")]
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: NavigationStack { TodosPage(open: { _ in }) }.environment(model))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        VoiceOver.needsTime = { false }
        quick.offerUndo(.done(["Call Sam"], ids: ["r1"]))
        VoiceOver.needsTime = { true }
        model.offerUndo(.letGo("Call Ana", id: "r2"))
        #expect(heard == ["Done: Call Sam. Undo is available.", "Let go: Call Ana. Undo is available."])
        try await Task.sleep(for: .seconds(6.5))
        #expect(quick.todoUndo == nil && model.todoUndo?.ids == ["r2"])
        model.offerUndo(.done(["Water the beans"], ids: ["r3"]))
        #expect(model.todoUndo?.ids == ["r3"])
        // Turned off before the page is left: the Undo stayed for good.
        VoiceOver.needsTime = { false }
        window.rootViewController = nil
        await until { model.todoUndo == nil }
        #expect(model.todoUndo == nil)
    }

    /// The headings on both pages scroll away with their rows. A List holds a Section's under the bar, and the
    /// rows going by showed through it.
    @Test(arguments: [true, false])
    func theHeadingsScrollAway(list: Bool) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        await client.set(features: ["todos"])
        let model = AppModel(client: client, offlineFolder: folder)
        model.agentReminders = (0..<30).map { AgentReminder(id: "r\($0)", title: "Call Sam \($0)") }
        let window = UIWindow(windowScene: scene)
        let page = NavigationStack { if list { TodosPage(open: { _ in }) } else { TodoDetail(id: "r1") } }
        window.rootViewController = UIHostingController(rootView: page.environment(model))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func find(in view: UIView) -> UICollectionView? {
            view as? UICollectionView ?? view.subviews.lazy.compactMap { find(in: $0) }.first
        }
        var rows: UICollectionView?
        await until { rows = find(in: window); return (rows?.numberOfSections ?? 0) > 0 && rows!.visibleCells.count > 3 }
        let shown = try #require(rows)
        #expect(shown.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionHeader).isEmpty)
    }

    /// The quick card's: one offered with VoiceOver on goes as the next is done though VoiceOver is off by then,
    /// and one that has its own clock is left to it though VoiceOver is on.
    @Test func theCardsUndoIsSettledAsItsOffered() {
        let needsTime = VoiceOver.needsTime
        defer { VoiceOver.needsTime = needsTime }
        var undos = CardUndos()
        VoiceOver.needsTime = { true }
        undos.offer("r1")
        VoiceOver.needsTime = { false }
        undos.offer("r2")
        #expect(undos.waiting == ["r1"])
        VoiceOver.needsTime = { true }
        #expect(undos.waiting == ["r1"] && undos.contains("r1") && undos.contains("r2"))
        undos.remove("r1")
        #expect(undos.waiting.isEmpty && !undos.contains("r1") && undos.contains("r2"))
    }

    /// "Is on it" and a to-do's From and Tried, with their thread on screen already: the card goes, as for any
    /// other thread. It stayed up, and the tap did nothing.
    @Test(arguments: [AppModel.messagesThreadID, "t_garden"])
    func aTodosThreadShowsUnderTheCard(_ thread: String) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let folder = scratchFolder(), key = "demoUpcoming", was = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set("YES", forKey: key)
        defer {
            try? FileManager.default.removeItem(at: folder)
            UserDefaults.standard.set(was, forKey: key)
        }
        let client = StandInClient()
        await client.set(features: ["todos"])
        let model = AppModel(client: client, offlineFolder: folder)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ChatScreen().environment(model))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        // The bar's own field is only there with the card away.
        func cardIsUp() -> Bool { Self.fields(in: window).isEmpty }
        try await Task.sleep(for: .milliseconds(600))
        try #require(cardIsUp())
        model.openThread(ofTodo: thread)
        await until { !cardIsUp() }
        #expect(!cardIsUp() && model.currentThreadID == thread)
        // From To-dos in the panel, the panel goes.
        model.showsThreads = true
        model.openThread(ofTodo: thread)
        #expect(!model.showsThreads && model.currentThreadID == thread)
    }

    private static func fields(in view: UIView) -> [UITextView] {
        (view as? UITextView).map { [$0] } ?? view.subviews.flatMap(fields)
    }

    @Test func aBreakInTheWords() {
        #expect(ReturnIsDone.line("Call Sam", was: "Call Sa") == nil)
        #expect(ReturnIsDone.line("Call Sam\n", was: "Call Sam") == "Call Sam")
        #expect(ReturnIsDone.line("Call\n Sam", was: "Call Sam") == "Call Sam")
        #expect(ReturnIsDone.line("\n", was: "") == "")
        // Pasted, the lines are kept apart.
        #expect(ReturnIsDone.line("Call Sam\r\nand Ana\n", was: "") == "Call Sam and Ana")
        // One that was there already isn't a Return.
        #expect(ReturnIsDone.line("Call\nSam!", was: "Call\nSam") == nil)
    }

    /// A row of the threads panel the foot would cut is unseen to a finger, and never to VoiceOver.
    @Test func aCutRowIsThereForVoiceOver() {
        let row = CGRect(x: 0, y: 580, width: 370, height: 60)
        #expect(WholeAtRest.cuts(row, at: 600, readOut: false))
        #expect(!WholeAtRest.cuts(row, at: 600, readOut: true))
        #expect(!WholeAtRest.cuts(row, at: 640, readOut: false) && !WholeAtRest.cuts(row, at: nil, readOut: false))
    }

    /// While a reply comes, the round button stops it only with nothing in the field and nothing on its way there.
    @Test func aPhotoStillLoadingKeepsSend() {
        #expect(Composer.stops(isResponding: true, canSend: false, loading: false))
        #expect(!Composer.stops(isResponding: true, canSend: false, loading: true))
        #expect(!Composer.stops(isResponding: true, canSend: true, loading: false))
        #expect(!Composer.stops(isResponding: false, canSend: false, loading: true))
    }
}
