import SwiftUI

/// The To-dos page the swipe-up card turns into: keep pulling up from the names at the top
/// of the card and it becomes the to-do page. The panel's TodosPage, in its own
/// stack for a to-do's page, drawn on the card's own glass (Composer.todosPage). Back into the card:
/// the chevron, or a pull down past the list's top.
struct TodosFullPage: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void

    @State private var route: [PanelRoute] = []

    var body: some View {
        NavigationStack(path: $route) {
            TodosPage(open: { route.append(.todo($0)) }, pullDownToClose: close, onGlass: true)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Close", systemImage: "chevron.down", action: close)
                    }
                }
                .navigationDestination(for: PanelRoute.self) { next in
                    switch next {
                    case .todo(let id): TodoDetail(id: id)
                    default: EmptyView()
                    }
                }
        }
        .foregroundStyle(Theme.ink)
        .tint(Theme.ink)
        // A row that opens its thread takes you there.
        .onChange(of: model.currentThreadID) { close() }
        // A card row opened for its own page: the page comes up on it, the list behind its back.
        .onChange(of: model.todosPageStart, initial: true) { _, start in
            guard let start else { return }
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                switch start {
                case .list: route = []
                case .todo(let id): route = [.todo(id)]
                }
            }
            model.todosPageStart = nil
        }
    }
}
