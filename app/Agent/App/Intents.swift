import SwiftUI

/// What a notification or a Live Activity asked of the app. The tap opens the app and leaves
/// the request here, and the app's model picks it up (at once if it's running, else on launch).
enum IntentAction: Equatable {
    /// A tapped push: the thread its reply landed in.
    case openThread(String)
    /// A tapped to-do from your agent: its own page, the To-dos list behind it.
    case openTodo(String)
    /// A reply's island's Reply, when the mic couldn't start away from the app: its
    /// thread opens with a memo recording there.
    case memoIn(String)
}

// The widget extension compiles the Live Activity's Reply intent, which the system runs in
// the app (allowedExecutionTargets: .main), so the inbox is app-only.
#if !WIDGET_EXTENSION
@MainActor
enum IntentInbox {
    private static var pending: IntentAction?

    /// Set by the root view, so a request that arrived before launch finished is delivered.
    static weak var model: AppModel? {
        didSet { deliver() }
    }

    static func post(_ action: IntentAction) {
        pending = action
        deliver()
    }

    private static func deliver() {
        guard let model, let action = pending else { return }
        pending = nil
        model.performFromOutside(action)
    }
}

extension View {
    /// What this puts over the chat goes when something is opened from outside the app: left up, a photo,
    /// the camera or a card hid the thread a notification had just opened.
    func putAwayFromOutside(_ putAway: @escaping () -> Void) -> some View { modifier(PutAwayFromOutside(putAway: putAway)) }
}

private struct PutAwayFromOutside: ViewModifier {
    @Environment(AppModel.self) private var model: AppModel?
    let putAway: () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: model?.outsideRequests) { putAway() }
    }
}
#endif
