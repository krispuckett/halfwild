import SwiftUI

/// A blur-scroll for live transcripts: as voice transcription fills a card and the text
/// goes up, the top lines blur away. The content
/// never truncates: it rides a window of `lines` lines, lifted by exactly what it has
/// outgrown so the newest line sits at the foot. The lines leaving at the top dissolve
/// through stacked copies, each softer one owning a band nearer the top, so a line
/// loses its edges a little, then more, then fades. The defaults: a band of 2.6
/// lines, four copies at radii 3, 8, 16 and 30, bleeding 28 points past the sides.
struct BlurScroll<Content: View>: View {
    /// The window's height, in lines.
    let lines: Int
    let lineHeight: CGFloat
    @ViewBuilder var content: Content

    var bandLines: Double = 2.6
    var maxRadius: Double = 30
    var layers = 4
    var curve: Double = 2
    var bleed: CGFloat = 28
    var fade: Double = 0.22

    @State private var contentHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// voiceSnap: each new line lifts on a quick, settled spring.
    static var snap: Animation { .interpolatingSpring(stiffness: 420, damping: 36) }

    var body: some View {
        let cap = CGFloat(lines) * lineHeight
        let height = min(max(contentHeight, lineHeight), cap)
        let lift = max(contentHeight - cap, 0)
        // The band scales with the lift as it runs out, so it thins away instead of snapping.
        let band = lift > 0 ? min(lineHeight * bandLines / max(height, 1), 0.7) * min(lift / lineHeight, 1) : 0
        let radii: [(radius: CGFloat, solidTo: CGFloat, clearAt: CGFloat)] = (1...max(2, min(layers, 6))).map { i in
            let count = Double(max(2, min(layers, 6)))
            let t = Double(i) / count
            let solidTo = 0.6 * (1 - t) + 0.06
            return (CGFloat(max(1.5, maxRadius * pow(t, curve))), CGFloat(solidTo),
                    CGFloat(max(solidTo + 0.12, 1 - 0.96 * (t - 1 / count))))
        }

        ZStack {
            window(height: height, lift: lift, measure: true)
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .clear, location: band * 0.3),
                                           .init(color: .black, location: band), .init(color: .black, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
            if band > 0 {
                ForEach(radii.indices, id: \.self) { index in
                    let layer = radii[index]
                    window(height: height, lift: lift, measure: false)
                        .blur(radius: layer.radius)
                        .mask {
                            LinearGradient(stops: [.init(color: .black, location: 0),
                                                   .init(color: .black, location: band * layer.solidTo),
                                                   .init(color: .clear, location: band * layer.clearAt),
                                                   .init(color: .clear, location: 1)],
                                           startPoint: .top, endPoint: .bottom)
                                .padding(.horizontal, -bleed)
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        // Everything fades to nothing at the very top edge, so the window blends in.
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0),
                                   .init(color: .black, location: max(band * fade, 0.001)),
                                   .init(color: .black, location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .padding(.horizontal, -bleed)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
    }

    /// One window: exactly the body's height, the content riding it lifted by what it
    /// has outgrown, so every layer's mask is drawn in window space and stays put. Every
    /// layer is the same window, so the soft copies wrap exactly as the sharp words do;
    /// their blur spreads past the sides on its own, and the masks reach `bleed` past them
    /// to keep it. (The clip was meant to widen by `bleed`, but the padding round it
    /// narrowed it instead, so the first and last words of a leaving line never blurred
    /// when the input text wrapped.)
    private func window(height: CGFloat, lift: CGFloat, measure: Bool) -> some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .overlay(alignment: .topLeading) {
                content
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if measure { contentHeight = $0 } }
                    .offset(y: -lift)
                    .animation(reduceMotion ? nil : Self.snap, value: lift)
            }
            .clipped()
    }
}
