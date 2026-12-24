import SwiftUI

/// A card's footer word (the reminder card's Undo): caption
/// weight in ink, at least 44 points wide, its finger's height kept out of the layout.
struct FooterWord: View {
    let title: String
    let action: () -> Void
    /// Quiet while it can't act, as a card's Send with nothing to send.
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(.caption, weight: .semibold))
                .foregroundStyle(isEnabled ? Theme.ink : Theme.quiet)
                .fixedSize()
                .frame(minWidth: 44, alignment: .trailing)
                .footerTap()
        }
        .buttonStyle(PressStyle())
    }
}
