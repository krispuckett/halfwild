import SwiftUI
import UIKit

/// A selectable passage: UIKit keeps the system selection handles and
/// exact range, and adds an Ask item for your agent to the edit menu. Links route through
/// SwiftUI's openURL.
struct SelectableText: UIViewRepresentable {
    let markdown: String
    let size: CGFloat
    var lineSpacing: CGFloat = 6
    var color: Color = Theme.ink
    let onAsk: (String) -> Void

    @Environment(\.openURL) private var openURL

    func makeCoordinator() -> Coordinator { Coordinator(onAsk: onAsk, openURL: openURL) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.linkTextAttributes = [.underlineStyle: NSUnderlineStyle.single.rawValue]
        view.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: String(localized: "Ask \(Brand.name) about this passage")) {
                [weak coordinator = context.coordinator, weak view] _ in
                guard let view, let coordinator else { return false }
                coordinator.onAsk(view.text)
                return true
            }
        ]
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.onAsk = onAsk
        context.coordinator.openURL = openURL
        // Built only when its words or look changed: each redraw of the reader,
        // Ask opening or closing among them, parsed and built every paragraph again.
        let shown = Shown(markdown: markdown, size: size, lineSpacing: lineSpacing, color: color)
        if let content = context.coordinator.content(for: shown), !view.attributedText.isEqual(to: content) {
            view.attributedText = content
        }
        view.tintColor = UIColor(Theme.ink)
    }

    /// What the passage shows, to tell a redraw that changes it from one that doesn't.
    struct Shown: Equatable {
        let markdown: String
        let size: CGFloat
        let lineSpacing: CGFloat
        let color: Color
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }

    /// Maps Foundation's inline intents to UIKit fonts.
    static func attributedString(_ markdown: String, size: CGFloat,
                                 lineSpacing: CGFloat, color: UIColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        let base = UIFont.systemFont(ofSize: size)
        let output = NSMutableAttributedString()
        let inline = InlineMarkdown.attributed(markdown)
        for run in inline.runs {
            var font = base
            if let intent = run.inlinePresentationIntent {
                var traits: UIFontDescriptor.SymbolicTraits = []
                if intent.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
                if intent.contains(.emphasized) { traits.insert(.traitItalic) }
                if intent.contains(.code) {
                    font = .monospacedSystemFont(ofSize: size * 0.9, weight: .regular)
                } else if !traits.isEmpty, let descriptor = base.fontDescriptor.withSymbolicTraits(traits) {
                    font = UIFont(descriptor: descriptor, size: size)
                }
            }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: color, .paragraphStyle: paragraph,
            ]
            if let link = run.link { attributes[.link] = link }
            output.append(NSAttributedString(string: String(inline[run.range].characters), attributes: attributes))
        }
        return output
    }

    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        var onAsk: (String) -> Void
        var openURL: OpenURLAction
        /// What the view was last given; nil before its first build.
        private var shown: Shown?

        /// The passage built for `next`, or nil when the view already has it.
        func content(for next: Shown) -> NSAttributedString? {
            guard next != shown else { return nil }
            shown = next
            return SelectableText.attributedString(next.markdown, size: next.size,
                                                   lineSpacing: next.lineSpacing, color: UIColor(next.color))
        }

        init(onAsk: @escaping (String) -> Void, openURL: OpenURLAction) {
            self.onAsk = onAsk
            self.openURL = openURL
        }

        func textView(_ textView: UITextView, editMenuForTextInRanges ranges: [NSValue],
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard ranges.count == 1,
                  let range = ranges.first?.rangeValue,
                  range.location != NSNotFound, range.length > 0,
                  NSMaxRange(range) <= (textView.text as NSString).length else { return nil }
            let quote = (textView.text as NSString).substring(with: range)
            guard !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let ask = UIAction(title: String(localized: "Ask \(Brand.name)"), image: UIImage(systemName: "text.bubble")) {
                [weak self, weak textView] _ in
                textView?.resignFirstResponder()
                self?.onAsk(quote)
            }
            return UIMenu(children: [ask] + suggestedActions)
        }

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem,
                      defaultAction: UIAction) -> UIAction? {
            guard case .link(let url) = textItem.content else { return defaultAction }
            return UIAction { [openURL] _ in openURL(url) }
        }
    }
}
