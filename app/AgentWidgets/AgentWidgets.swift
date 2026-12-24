import SwiftUI
import WidgetKit

/// The app's surfaces outside it: the thinking island while your agent works away from the app,
/// and the voice memo's island while one records.
@main
struct AgentWidgets: WidgetBundle {
    var body: some Widget {
        TurnActivityWidget()
        MemoActivityWidget()
    }
}
