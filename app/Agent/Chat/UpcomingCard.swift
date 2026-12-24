import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Your to-dos, over the thread. The composer is the door: a swipe up on it makes its glass
/// pour into this card, and a swipe down or a tap on the scrim runs it back (Composer and
/// ChatScreen own the glass, the gestures and the scrim).
///
/// This holds the card's CONTENT only: its name, the rows and their states. The glass, the
/// border and the dismiss belong to the morph. The list lives on the model, fetched ahead, so
/// the words are there the moment it opens; each open refreshes it in place.
struct UpcomingCardContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The list's tallest before it scrolls, so the card stays on the screen.
    var maxListHeight: CGFloat = 480
    /// Told whether the list rests at its top: the swipe down only runs the card back from
    /// there, so a long list can still scroll back up.
    var onTopChange: (Bool) -> Void = { _ in }
    /// The hidden copy the closed bar carries only to measure the list ahead of time: it
    /// neither loads nor answers anything.
    var measuring = false
    /// Puts the card away, before a row goes to its thread.
    var close: () -> Void = {}
    /// The full To-dos page: a pull up on the card's name pours the card's glass into the page's.
    /// With a to-do's id, the page opens on it.
    var openFull: ((TodosPageStart) -> Void)? = nil

    /// The row whose words are being changed.
    @FocusState private var editing: String?
    /// The row whose time picker is showing.
    @State private var picking: String?
    @State private var atTop = true
    /// A pull up on the name has opened the page, once per pull.
    @State private var pulled = false
    #if os(iOS)
    /// The rows' long press and its peek.
    @State private var peekHost = PeekHost()
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
                .simultaneousGesture(pullUp, isEnabled: openFull != nil && !measuring)
            scroller(list)
            // The long press and its peek, on the card that shows; the one measured has none.
            #if os(iOS)
            .environment(\.peekHost, measuring ? nil : peekHost)
            .onAppear {
                guard !measuring else { return }
                peekHost.model = model
            }
            #endif
            // Its own height up to about two thirds of the room, then it scrolls.
            .frame(height: min(max(model.todoListHeight, 64), maxListHeight))
            .clipped()
            // A list taller than its room fades into the card's foot, where its last row was cut in half
            // at the edge; scrolled, it fades under the name too, where its top row was cut through its
            // letters.
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: atTop ? 0 : edgeFade)
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: fadesFoot(model.todoListHeight) ? edgeFade : 0)
                }
            }
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .padding(.bottom, 10)
        .padding(.top, 10)
        .foregroundStyle(Theme.ink)
        .tint(Theme.ink)
        // A tap anywhere else in the card puts down what's being changed, and keeps it.
        .contentShape(Rectangle())
        .onTapGesture(perform: putDown)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("To-dos")
        .task { if !measuring { await model.refreshTodos() } }
    }

    // MARK: Pulled into the page

    /// Up on the card's name: a trigger, never a scrub (a glass reshaped by hand every frame
    /// fights the compositor's own morph). Past a short pull the
    /// page opens mid-gesture, as the bar's swipe opens the card.
    private var pullUp: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { value in
                let up = -value.translation.height
                guard !pulled, up > 36, up > abs(value.translation.width), let openFull else { return }
                pulled = true
                openFull(.list)
            }
            .onEnded { _ in pulled = false }
    }

    /// The unseen copy for measuring (Composer): laid out at the card's width, drawn by no one.
    func measuringOnly() -> some View {
        var copy = self
        copy.measuring = true
        return MeasuredCard(card: copy)
            .equatable()
            .fixedSize(horizontal: false, vertical: true)
            .hidden()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// The list in its own scroll. Its height is measured as it lays out, with no animation of
    /// its own; while a row leaves as you check it off (todosMoveUntil), the card follows it in
    /// the same spring instead of snapping.
    private func scroller(_ content: some View) -> some View {
        ScrollView {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { new in
                    guard abs(model.todoListHeight - new) > 0.5 else { return }
                    if !measuring, Date.now < model.todosMoveUntil {
                        withAnimation(reduceMotion ? nil : Theme.spring) { model.todoListHeight = new }
                        return
                    }
                    var still = Transaction()
                    still.disablesAnimations = true
                    withTransaction(still) { model.todoListHeight = new }
                }
        }
        .scrollIndicators(.hidden)
        // A list that fades at the card's foot ends clear of the fade.
        .contentMargins(.bottom, fadesFoot(model.todoListHeight) ? edgeFade : 0, for: .scrollContent)
        // A short list stays put, so a swipe down on it runs the card back instead of
        // stretching it; pull-to-reload went with that, since opening reloads.
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.immediately)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top <= 1 } action: { _, top in
            atTop = top
            onTopChange(top)
        }
    }

    private func putDown() {
        editing = nil
        if picking != nil { withAnimation(reduceMotion ? nil : Theme.content) { picking = nil } }
    }

    // MARK: Header

    /// The card's name, in ink.
    private var header: some View {
        Text("To-dos")
            .font(.system(.headline, weight: .semibold))
            .frame(minHeight: 44, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    /// The fade at a long list's ends: the app's 28 points, grown with the text so it spans a
    /// letter's height at every size.
    @ScaledMetric(relativeTo: .headline) private var edgeFade: CGFloat = 28

    /// A list this tall fades at the card's foot: past its room.
    private func fadesFoot(_ height: CGFloat) -> Bool { height > maxListHeight }

    // MARK: The list

    private var list: some View {
        TodoList(editing: $editing, picking: $picking, open: openFull == nil ? nil : { openTodo($0) })
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 4)
    }

    /// A to-do on its own page in the To-dos page, by the server's id. One no longer on the list
    /// opens the list.
    private func openTodo(_ id: String) {
        guard let openFull else { return }
        putDown()
        openFull(model.agentReminders?.contains(where: { $0.id == id }) == true ? .todo(id) : .list)
    }
}

/// The unseen copy, equal while what the bar gives it leaves its height alone: its closures are made
/// anew with every letter typed, and each letter drew every to-do again behind the bar. The to-dos and the
/// text size it reads for itself, and a new width lays it out again, so those are still measured.
struct MeasuredCard: View, Equatable {
    let card: UpcomingCardContent

    var body: some View { card }

    nonisolated static func == (a: MeasuredCard, b: MeasuredCard) -> Bool {
        MainActor.assumeIsolated { a.card.maxListHeight == b.card.maxListHeight && (a.card.openFull == nil) == (b.card.openFull == nil) }
    }
}

// MARK: Rows

/// How many new things wait behind a tab: the threads list's unread count, in
/// accent-tinted Liquid Glass, a pure glass tint rather than colored dots, which didn't fit
/// the app's design language.
struct GlassBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    let count: Int
    /// Just taller than the tab name's capitals (12.7 points at the default size), and centered
    /// on them, not on its line (at 17 points it overhung both edges by two). A pixel above their
    /// middle, because the glass's shadow weighs its lower edge. Both scale with the name.
    @ScaledMetric(relativeTo: .headline) private var side: CGFloat = 15
    @ScaledMetric(relativeTo: .headline) private var capitalsMiddle: CGFloat = 6.45

    var body: some View {
        // Read here, on the main actor: the alignment closure below may run off it.
        let middle = capitalsMiddle
        numeral
            // Ink by day, paper at night: the light one of each read faintly on the glass.
            .foregroundStyle(colorScheme == .dark ? Theme.paper : Theme.ink)
            .padding(.horizontal, side * 0.3)
            .frame(minWidth: side, minHeight: side)
            // Tinted, with the glass still showing through (at full tint it read as a solid fill).
            .glassEffect(.regular.tint(Theme.accent.opacity(0.6)), in: .capsule)
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + middle }
            .accessibilityHidden(true)
    }

    /// The count, growing with the name.
    private var numeral: some View {
        Text("\(count)").font(.system(size: side * 0.68, weight: .semibold).monospacedDigit())
    }
}

// MARK: Words

/// When an upcoming thing happens, in plain words: "Today 4:15 PM", "Tomorrow 7:15 AM",
/// "Fri 9:00 AM" within the week, the month and day past it.
enum PlainWhen {
    static func text(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        switch days(from: now, to: date, calendar: calendar) {
        case 0: return "Today \(time)"
        case 1: return "Tomorrow \(time)"
        case -1: return "Yesterday \(time)"
        case 2...6: return date.formatted(.dateTime.weekday(.abbreviated)) + " \(time)"
        default: return date.formatted(.dateTime.month(.abbreviated).day())
        }
    }

    /// A day with no time: "Today", "Tomorrow", "Sun" within the week, the month and day past it.
    static func day(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        switch days(from: now, to: date, calendar: calendar) {
        case 0: return "Today"
        case 1: return "Tomorrow"
        case -1: return "Yesterday"
        case 2...6: return date.formatted(.dateTime.weekday(.abbreviated))
        default: return date.formatted(.dateTime.month(.abbreviated).day())
        }
    }

    private static func days(from now: Date, to date: Date, calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
    }
}

// MARK: Opening a row

/// Words that show their first lines and open in place to all of them: a tap on a cut row
/// smoothly expands it to show the rest. Both layouts are drawn, the cut one with its "…" and
/// the whole one, and the words take a height between them. Opening grows that height in the
/// row's spring, the rows below riding down with it, while the whole words crossfade in over the
/// cut ones: the lines already showing never move or dim, the "…" goes at once, and the new
/// lines come up as the height uncovers them. Under Reduce Motion the height jumps and only the
/// crossfade plays.
struct OpeningText<Words: View>: View {
    /// The lines it shows folded; nil shows them all.
    let lines: Int?
    let open: Bool
    /// Told whether the words run past their lines, whenever that changes.
    var cut: (Bool) -> Void = { _ in }
    @ViewBuilder let words: () -> Words

    @State private var cutHeight: CGFloat = 0
    @State private var wholeHeight: CGFloat = 0

    private var isCut: Bool { lines != nil && wholeHeight > cutHeight + 1 }
    /// Words that fit stay as they are: only cut words have anything to open.
    private var showsWhole: Bool { open && isCut }

    var body: some View {
        OpeningLayout(progress: showsWhole ? 1 : 0) {
            // The crossfade's curve holds for the opacity alone: the words' place follows the row.
            words()
                .lineLimit(lines)
                .animation(Theme.content) { $0.opacity(showsWhole ? 0 : 1) }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cutHeight = $0 }
            words()
                .lineLimit(nil)
                .animation(Theme.content) { $0.opacity(showsWhole ? 1 : 0) }
                // Added onto the cut words, so where the two agree the ink stays whole through
                // the fade, and only the "…" and the lines past it change.
                .blendMode(.plusLighter)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { wholeHeight = $0 }
                // The cut words already speak all of them.
                .accessibilityHidden(true)
        }
        .compositingGroup()
        .clipped()
        .onChange(of: isCut, initial: true) { cut(isCut) }
    }
}

/// The cut words set the height while folded and the whole words while open; in between, a
/// height between the two. Both start at the top, so their first lines sit as one.
private struct OpeningLayout: Layout {
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    nonisolated func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return subviews.first?.sizeThatFits(proposal) ?? .zero }
        let free = ProposedViewSize(width: proposal.width, height: nil)
        let cut = subviews[0].sizeThatFits(free)
        let whole = subviews[1].sizeThatFits(free)
        return CGSize(width: max(cut.width, whole.width),
                      height: cut.height + max(0, whole.height - cut.height) * progress)
    }

    nonisolated func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let free = ProposedViewSize(width: bounds.width, height: nil)
        for subview in subviews { subview.place(at: bounds.origin, anchor: .topLeading, proposal: free) }
    }

    /// The first line's baseline, so a row's time and marks line up with it as before.
    nonisolated func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                                       subviews: Subviews, cache: inout ()) -> CGFloat? {
        guard guide == .firstTextBaseline, let first = subviews.first else { return nil }
        return bounds.minY + first.dimensions(in: ProposedViewSize(width: bounds.width, height: nil))[guide]
    }
}

// MARK: The page

/// Where the card pours into the To-dos page: the list, or a to-do's own page by the server's id.
enum TodosPageStart: Hashable, Sendable {
    case list
    case todo(String)
}

// MARK: Peek

/// What a row's long press lifts, a peek before you go: where its tap lands.
enum PeekPreview: Hashable, Sendable {
    case todo(String)
    /// A message in its thread, or the thread's newest when nil.
    case message(String?, thread: String)
}

/// One item in a card row's long-press menu.
struct PeekItem {
    let title: String
    let systemImage: String
    let action: () -> Void
}

extension View {
    /// A card row's long press: on the phone's card, a peek at where its tap lands lifts over
    /// its menu, and pressing the peek opens it; with nothing to show, the row itself lifts. Elsewhere
    /// (the panel's To-dos page), the menu alone, and none when it's empty.
    func peek(_ id: String, _ preview: PeekPreview?, items: [PeekItem], open: (() -> Void)?) -> some View {
        modifier(PeekModifier(id: id, preview: preview, items: items, open: open))
    }
}

private struct PeekModifier: ViewModifier {
    let id: String
    let preview: PeekPreview?
    let items: [PeekItem]
    let open: (() -> Void)?
    #if os(iOS)
    @Environment(\.peekHost) private var host
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        if let host {
            content.background(PeekAnchor(host: host, id: id, row: .init(preview: preview, items: items, open: open)))
        } else {
            menu(content)
        }
        #else
        menu(content)
        #endif
    }

    @ViewBuilder
    private func menu(_ content: Content) -> some View {
        if items.isEmpty {
            content
        } else {
            content.contextMenu {
                ForEach(items.indices, id: \.self) { index in
                    Button(items[index].title, systemImage: items[index].systemImage, action: items[index].action)
                }
            }
        }
    }
}

#if os(iOS)
extension EnvironmentValues {
    /// The card's long press, for its rows; nil off the card.
    @Entry var peekHost: PeekHost? = nil
}

/// The swipe-up card's long press: a peek before you go, and pressing the peek opens it,
/// as Mail and Messages do. UIKit's own long-press menu on each of the card's lists, since SwiftUI's
/// can't open its preview: a row says where it lands, what its menu holds and how it opens, from a
/// view behind it; a long press finds the row under the finger, lifts it, and shows its peek over the
/// menu. A peek shows only what the phone already has; with nothing to show, the row itself lifts.
@MainActor
final class PeekHost: NSObject, UIContextMenuInteractionDelegate {
    struct Row {
        var preview: PeekPreview?
        var items: [PeekItem]
        var open: (() -> Void)?
        weak var anchor: UIView?
    }

    /// The card's model, for what the phone already has.
    weak var model: AppModel?
    /// How a peek draws: the card's own environment.
    var environment = EnvironmentValues()
    private var rows: [String: Row] = [:]
    private let lists = NSHashTable<UIView>.weakObjects()

    func set(_ id: String, _ row: Row) { rows[id] = row }

    func remove(_ id: String, anchor: UIView) {
        if rows[id]?.anchor === anchor { rows[id] = nil }
    }

    /// The list a row sits in takes the long press, once.
    func attach(from anchor: UIView) {
        var view = anchor.superview
        while let next = view, !(next is UIScrollView) { view = next.superview }
        guard let list = view, !lists.contains(list) else { return }
        lists.add(list)
        list.addInteraction(UIContextMenuInteraction(delegate: self))
    }

    private func row(at point: CGPoint, in list: UIView) -> (id: String, row: Row)? {
        rows.first { _, row in
            guard let anchor = row.anchor, anchor.window != nil, anchor.isDescendant(of: list) else { return false }
            return anchor.convert(anchor.bounds, to: list).contains(point)
        }.map { ($0.key, $0.value) }
    }

    /// Its peek, when the phone has what it shows.
    private func content(_ preview: PeekPreview) -> AnyView? {
        guard let model else { return nil }
        switch preview {
        case .todo(let id):
            guard model.agentReminders?.contains(where: { $0.id == id }) == true else { return nil }
            return AnyView(TodoPeek(id: id))
        case .message(let message, let thread):
            guard let found = model.loadedMessage(message, in: thread) else { return nil }
            return AnyView(MessagePeek(message: found))
        }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let list = interaction.view, let (id, row) = row(at: location, in: list) else { return nil }
        let peek = row.preview.flatMap(content)
        guard peek != nil || !row.items.isEmpty else { return nil }
        let width = list.bounds.width
        let room = max(560, (list.window?.bounds.height ?? 0) - 300)
        let environment = environment
        return UIContextMenuConfiguration(
            identifier: id as NSString,
            previewProvider: peek.map { view in { Self.controller(view, environment: environment, width: width, room: room) } },
            actionProvider: { _ in
                UIMenu(children: row.items.map { item in
                    UIAction(title: item.title, image: UIImage(systemName: item.systemImage)) { _ in item.action() }
                })
            })
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        lifted(identifier, in: interaction)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        lifted(identifier, in: interaction)
    }

    /// Pressing the peek opens where it shows.
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
                                animator: any UIContextMenuInteractionCommitAnimating) {
        guard let id = configuration.identifier as? String, let open = rows[id]?.open else { return }
        animator.preferredCommitStyle = .dismiss
        animator.addCompletion { open() }
    }

    /// The row as it reads in the list, lifted on paper.
    private func lifted(_ identifier: any NSCopying, in interaction: UIContextMenuInteraction) -> UITargetedPreview? {
        guard let id = identifier as? String, let anchor = rows[id]?.anchor, anchor.window != nil,
              let list = interaction.view else { return nil }
        let rect = anchor.convert(anchor.bounds, to: list).insetBy(dx: -10, dy: 0)
        guard let snapshot = list.resizableSnapshotView(from: rect, afterScreenUpdates: false, withCapInsets: .zero) else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = UIColor(Theme.paper)
        parameters.visiblePath = UIBezierPath(roundedRect: CGRect(origin: .zero, size: rect.size), cornerRadius: 14)
        return UITargetedPreview(view: snapshot, parameters: parameters,
                                 target: UIPreviewTarget(container: list, center: CGPoint(x: rect.midX, y: rect.midY)))
    }

    /// `room`: the screen's height less what the menu and the status bar take (three long
    /// choices outgrew a fixed 560).
    private static func controller(_ view: AnyView, environment: EnvironmentValues, width: CGFloat, room: CGFloat) -> UIViewController {
        let host = UIHostingController(rootView: AnyView(view
            .frame(width: width, alignment: .leading)
            .environment(\.self, environment)))
        host.view.backgroundColor = UIColor(Theme.paper)
        let fitted = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        host.preferredContentSize = CGSize(width: width, height: min(fitted.height, room))
        // Still taller than its room, a peek shows its top and is cut at the bottom, as Mail's are;
        // squeezed, its choices' words spilled out of their rows.
        host.rootView = AnyView(view
            .frame(width: width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            // minHeight 0, or the frame grows to its content and is centered, cut at the top too.
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .clipped()
            .environment(\.self, environment))
        return host
    }
}

/// The view behind a row that says where it is and what its long press holds.
private struct PeekAnchor: UIViewRepresentable {
    let host: PeekHost
    let id: String
    let row: PeekHost.Row

    func makeUIView(context: Context) -> PeekAnchorView {
        let view = PeekAnchorView()
        view.isUserInteractionEnabled = false
        view.host = host
        return view
    }

    func updateUIView(_ view: PeekAnchorView, context: Context) {
        if !view.id.isEmpty, view.id != id { host.remove(view.id, anchor: view) }
        view.id = id
        var row = row
        row.anchor = view
        host.set(id, row)
        host.environment = context.environment
    }

    static func dismantleUIView(_ view: PeekAnchorView, coordinator: ()) {
        view.host?.remove(view.id, anchor: view)
    }
}

final class PeekAnchorView: UIView {
    weak var host: PeekHost?
    var id = ""

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { host?.attach(from: self) }
    }
}
#endif
