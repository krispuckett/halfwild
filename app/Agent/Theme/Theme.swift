import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Every color, size, radius and motion in the app lives here: the app's
/// design language. Views never hard-code their own.
enum Theme {
    // MARK: Color

    // From the palette (Palette, at the foot of this file). Each is made once, so SwiftUI sees
    // the same color on every read.
    static let paper = Palette.current.color(\.paper)
    static let ink = Palette.current.color(\.ink)
    static let quiet = Palette.current.color(\.quiet)
    static let bubble = Palette.current.color(\.bubble)
    static let accent = Palette.current.color(\.accent)
    static var line: Color { quiet.opacity(0.17) }

    /// Hairlines, washes and the quote rule inside floating glass panels.
    static let panelLine = Palette.current.color(\.panelLine)
    static let panelWash = Palette.current.color(\.panelWash)
    static let quoteRule = Palette.current.color(\.quoteRule)
    static var highlight: Color { ink.opacity(0.07) }
    /// Under a stock list's own tick and swiped word, white day and night: ink by day, and at night the
    /// day's accent, since ink is near white then.
    static let ticked = dynamic(light: Palette.current.ink.light, dark: Palette.current.accent.light)
    static let failure = dynamic(light: (150, 72, 52), dark: (224, 150, 128))

    // MARK: Type

    enum Header {
        static let title = Font.system(.title2, weight: .semibold)
        static let titleTracking: CGFloat = -0.6
        /// A page's own name at its top (Threads, To-dos): Large Title's 34 points, growing with your text size as the words
        /// under it do. macOS keeps its 34 fixed.
        #if os(macOS)
        static let page = Font.system(size: 34, weight: .semibold)
        #else
        static let page = Font.system(.largeTitle, weight: .semibold)
        #endif
        static let pageTracking: CGFloat = -1.2
        static let status = Font.system(.caption, weight: .regular)
    }

    /// Small quiet labels: message attribution, meta lines, section names.
    /// Sentence case. Set `uppercase` and `tracking` here to try tracked capitals.
    enum Label {
        #if os(macOS)
        static let font = Font.system(size: 11.5, weight: .medium)
        static let sectionFont = Font.system(size: 13, weight: .medium)
        #else
        static let font = Font.system(.caption, weight: .medium)
        static let sectionFont = Font.system(.subheadline, weight: .medium)
        #endif
        static let uppercase = false
        static let tracking: CGFloat = 0
    }

    enum Message {
        static let spacing: CGFloat = 29
        static let horizontalPadding: CGFloat = 26
        static let maxWidth: CGFloat = 620
        #if os(macOS)
        /// Just under a reply's size, as on the phone (17 under 19).
        static let bubbleFont = Font.system(size: 14.5)
        #else
        static let bubbleFont = Font.body
        #endif
        static let bubbleLineSpacing: CGFloat = 3
        static let bubblePadding = EdgeInsets(top: 13, leading: 18, bottom: 13, trailing: 18)
        /// The card's radius, one value with it (was 23).
        static let bubbleRadius: CGFloat = Theme.Radius.card
        /// 21 suits one-line replies; 19 leaves room for tables and research. The Mac reads
        /// at arm's length on a 13pt system, so 16 there.
        #if os(macOS)
        static let replySize: CGFloat = 16
        #else
        static let replySize: CGFloat = 19
        #endif
        static let replyLineSpacing: CGFloat = 4
    }

    enum Reader {
        static let titleSize: CGFloat = 39
        static let titleTracking: CGFloat = -1.7
        #if os(macOS)
        static let bodySize: CGFloat = 16
        #else
        static let bodySize: CGFloat = 18
        #endif
        static let bodyLineSpacing: CGFloat = 6
        static let padding: CGFloat = 28
        static let maxWidth: CGFloat = 620
    }

    // MARK: Space

    /// Floating glass sits this far in from the screen's sides: the composer and the To-dos card
    /// it pours into and the empty thread's starters, on the header circles' and the panel's margin (16, the system toolbar's
    /// own). Content keeps its own margin, 26. macOS keeps its 19.
    #if os(macOS)
    static let glassInset: CGFloat = 19
    #else
    static let glassInset: CGFloat = 16
    #endif

    // MARK: Shape

    enum Radius {
        static let card: CGFloat = 24
        static let panel: CGFloat = 28
        /// The near twins unified: the field takes the panel's 28 (was 29), the row
        /// the card's 24 (was 23).
        static let field: CGFloat = panel
        static let row: CGFloat = card
        static let action: CGFloat = 18
        static let input: CGFloat = 14
        static let option: CGFloat = 16
        /// The ask pill, wherever it is raised: in the chat, and under picked words on a page.
        /// It was the same 22 in both places and unnamed in both, so naming it is all this is.
        static let pill: CGFloat = 22
    }

    enum Composer {
        static let height: CGFloat = 56
        static let fieldPadding = EdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20)
        static var sendTint: Color { Theme.accent.opacity(0.38) }
        /// Keeps the field one even surface when a photo or dark card scrolls under it.
        static var fieldTint: Color { Theme.paper.opacity(0.8) }
    }

    /// The agent's own mark, beside "is on it" on a to-do it's doing.
    static let agentSymbol = "bird"

    /// The voice lines: a memo's waveform, the island's meter and the talk field, round capped.
    /// Widths in points; each is drawn in whole pixels at the screen's scale.
    enum Wave {
        /// Beside a small play button: a memo's waveform and the island's meter.
        static let line: CGFloat = 1
        /// The talk field's lines, a little heavier at its larger size.
        static let talkLine: CGFloat = 4.0 / 3
    }

    enum Card {
        /// A card's kind icon and its arrow share this column, so they stack on one center line.
        static let iconColumn: CGFloat = 20
        /// The card stack's own gap, one rule for every card: a stack that brackets the
        /// card's hairline takes 16, a plain title to body stack takes 12. A divider earns the
        /// extra air. The eight cards in CardViews alone held five values in this one slot
        /// (15, 15, 12, 14, 10, 12, 12, 15), and eighteen stacks across the app disagreed.
        static let gap: CGFloat = 12
        static let dividedGap: CGFloat = 16
        /// Every card's title, as the checklist card sets it. Link tiles
        /// keep their smaller size.
        static let title = Font.system(.title3, weight: .semibold)
        static let titleTracking: CGFloat = -0.5
        #if os(macOS)
        static let padding: CGFloat = 18
        #else
        static let padding: CGFloat = 22
        #endif
        static var fill: Color { Theme.bubble.opacity(0.38) }
        static var strongFill: Color { Theme.bubble.opacity(0.6) }
        static let stroke: CGFloat = 0.7
        /// How far a footer word's tap reaches past its line: the row lays out at the
        /// caption's own height, as the cards without an action do, and the tap stays 36pt.
        static let footerTapOutset: CGFloat = 10
    }

    // MARK: Motion

    static let spring = Animation.spring(response: 0.36, dampingFraction: 0.88)
    static let panelExpand = Animation.spring(response: 0.42, dampingFraction: 0.9)
    /// iOS's own keyboard spring, for what changes size as the keyboard comes and goes.
    static let keyboard = Animation.interpolatingSpring(mass: 3, stiffness: 1000, damping: 500)
    static let panelCollapse = Animation.spring(response: 0.3, dampingFraction: 0.94)
    static let content = Animation.easeOut(duration: 0.2)

    // MARK: Helpers

    private static func dynamic(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Palette.adaptive(light: light, dark: dark)
    }
}

/// Press: a slight dip in opacity and scale.
struct PressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.62 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

/// Panel buttons: outlined, or filled ink when primary.
struct ActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @ScaledMetric(relativeTo: .subheadline) private var labelSize: CGFloat = 13
    var isPrimary = false

    func makeBody(configuration: Configuration) -> some View {
        // A primary that can't act yet goes quiet in place (a wash, quiet words)
        // instead of fading its ink slab to a muddy grey.
        let waiting = isPrimary && !isEnabled
        configuration.label
            .font(.system(size: labelSize, weight: .medium))
            .multilineTextAlignment(.center)
            .foregroundStyle(waiting ? Theme.quiet : isPrimary ? Theme.paper : Theme.ink)
            .padding(.horizontal, 13)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(waiting ? Theme.panelWash : isPrimary ? Theme.ink : .clear,
                        in: .rect(cornerRadius: Theme.Radius.action))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.action)
                    .strokeBorder(isPrimary && !waiting ? Theme.ink : Theme.panelLine, lineWidth: 1)
            }
            .contentShape(.rect(cornerRadius: Theme.Radius.action))
            .opacity(waiting ? 1 : !isEnabled ? 0.45 : configuration.isPressed ? 0.72 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension View {
    /// A quiet label in the house style.
    func quietLabel() -> some View {
        font(Theme.Label.font)
            .tracking(Theme.Label.tracking)
            .textCase(Theme.Label.uppercase ? .uppercase : nil)
            .foregroundStyle(Theme.quiet)
    }

    /// A card footer word's tap area: a finger's height, kept out of the layout.
    func footerTap() -> some View {
        padding(.vertical, Theme.Card.footerTapOutset)
            .contentShape(Rectangle())
            .padding(.vertical, -Theme.Card.footerTapOutset)
    }

    /// A tap area grown to a finger's 44 points around what's drawn at `width` by `height`, kept out
    /// of the layout: nothing moves.
    func fingerTap(width: CGFloat = 44, height: CGFloat) -> some View {
        let x = max(0, (44 - width) / 2), y = max(0, (44 - height) / 2)
        return padding(.horizontal, x)
            .padding(.vertical, y)
            .contentShape(Rectangle())
            .padding(.horizontal, -x)
            .padding(.vertical, -y)
    }

    /// Card surface: a faint bubble wash with a hairline.
    func cardSurface(strong: Bool = false) -> some View {
        padding(Theme.Card.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(strong ? Theme.Card.strongFill : Theme.Card.fill, in: .rect(cornerRadius: Theme.Radius.card))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.card)
                    .strokeBorder(Theme.line, lineWidth: Theme.Card.stroke)
            }
    }
}

/// The app's colors: a summer sky. By day, cloud white with a breath of blue, navy ink and a
/// clear cerulean accent; at night, a deep blue sky with cloud-white words and a moonlit blue.
/// Each value is red, green and blue from 0 to 255, light then dark. Change the numbers here to
/// make the app yours: every screen, the share sheet and the Live Activities read them.
struct Palette: Sendable {
    typealias RGB = (Double, Double, Double)
    typealias Pair = (light: RGB, dark: RGB)

    var paper: Pair = ((243, 246, 250), (12, 20, 36))
    var ink: Pair = ((18, 32, 56), (232, 238, 246))
    var quiet: Pair = ((88, 102, 126), (140, 158, 184))
    var bubble: Pair = ((223, 233, 245), (27, 40, 64))
    var accent: Pair = ((40, 104, 182), (128, 176, 238))
    var panelLine: Pair = ((218, 226, 238), (40, 56, 84))
    var panelWash: Pair = ((234, 239, 246), (20, 31, 52))
    var quoteRule: Pair = ((110, 160, 214), (168, 198, 238))

    /// The palette the app wears.
    static let current = Palette()

    /// One of its colors, following the appearance.
    func color(_ key: KeyPath<Palette, Pair>) -> Color {
        let pair = self[keyPath: key]
        return Self.adaptive(light: pair.light, dark: pair.dark)
    }

    /// A color that follows the appearance: UIKit's trait collection on the phone,
    /// AppKit's appearance on macOS.
    static func adaptive(light: RGB, dark: RGB) -> Color {
        #if os(iOS)
        Color(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0 / 255, green: c.1 / 255, blue: c.2 / 255, alpha: 1)
        })
        #elseif os(macOS)
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0 / 255, green: c.1 / 255, blue: c.2 / 255, alpha: 1)
        })
        #else
        // Any other platform is always the palette at night.
        Color(red: dark.0 / 255, green: dark.1 / 255, blue: dark.2 / 255)
        #endif
    }

    /// The palette at night, whatever the appearance: the Dynamic Island is always dark.
    func night(_ key: KeyPath<Palette, Pair>) -> Color {
        let c = self[keyPath: key].dark
        return Color(red: c.0 / 255, green: c.1 / 255, blue: c.2 / 255)
    }
}
