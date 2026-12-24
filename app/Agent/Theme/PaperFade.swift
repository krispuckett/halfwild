import SwiftUI

/// The page's words going under the foot: a soft fade to paper,
/// 28 points tall, never a hard edge.
struct PaperFade: View {
    var height: CGFloat = 28

    var body: some View {
        LinearGradient(colors: [Theme.paper.opacity(0), Theme.paper], startPoint: .top, endPoint: .bottom)
            .frame(height: height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
