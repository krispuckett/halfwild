// The voice in lines: a faint field of upright lines, one to a column, each lit by its voice
// band (VoiceBands) from the middle out, so a word swells the field and silence leaves it calm.
// Every line is the talk line's weight (Theme.Wave) with round caps, and the field's edges fade into the paper.

import SwiftUI

struct VoiceField: View {
    var bands: VoiceBands
    var cell: CGFloat = 3
    var gap: CGFloat = 1
    /// The lit lines at night (by day they're the deepened accent).
    var tint: Color = .white

    /// The field's rows: the strip keeps the height it always had.
    static let fieldRows = 16

    static func height(cell: CGFloat = 3, gap: CGFloat = 1) -> CGFloat {
        CGFloat(fieldRows) * (cell + gap) - gap
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            // The field never moves: drawn once, and again only when its size or colors
            // change, instead of every one of its lines on each step of the bands.
            Canvas { ctx, size in drawField(ctx: ctx, size: size) }
            // The bands step at 30 a second (VoiceBands): only the lit lines are drawn each step.
            let heights = bands.heights
            ZStack {
                // The field goes from under the lit lines, so each lit line reads clean over the paper.
                Canvas { ctx, size in drawVoice(ctx: ctx, size: size, heights: heights, erasing: true) }
                    .blendMode(.destinationOut)
                Canvas { ctx, size in drawVoice(ctx: ctx, size: size, heights: heights, erasing: false) }
            }
        }
        .compositingGroup()
        .accessibilityHidden(true)
    }

    /// The columns: how many across, where the first one's middle sits so the field is
    /// centered, and the field's top.
    private func grid(_ size: CGSize) -> (columns: Int, x: CGFloat, y: CGFloat) {
        let step = cell + gap
        let columns = max(1, Int((size.width + gap) / step))
        return (columns, (size.width - (CGFloat(columns) * step - gap)) / 2 + cell / 2,
                (size.height - (CGFloat(Self.fieldRows) * step - gap)) / 2)
    }

    /// The talk field's line, in points, whole pixels wide.
    private var lineWidth: CGFloat {
        let scale = max(displayScale, 1)
        return max(1, (Theme.Wave.talkLine * scale).rounded()) / scale
    }

    /// A column's middle, moved so the line's two edges fall on pixel boundaries.
    private func snapped(_ x: CGFloat) -> CGFloat {
        let scale = max(displayScale, 1)
        let px = lineWidth * scale
        let offset: CGFloat = Int(px.rounded()) % 2 == 1 ? 0.5 : 0
        return (((x * scale) - offset).rounded() + offset) / scale
    }

    private static func smooth(_ t: Double) -> Double { let t = min(1, max(0, t)); return t * t * (3 - 2 * t) }

    /// The field is mist, never a box: every edge fades out.
    private static func fade(_ i: Int, of count: Int, over share: Double) -> Double {
        let x = Double(i) + 0.5
        return smooth(min(x, Double(count) - x) / (Double(count) * share))
    }

    /// Brightness levels, in fortieths: the lines are gathered by brightness, one stroke each.
    private static let levels = 40.0

    /// The field's fade from its top to its foot, as a gradient's stops: the rows' fade.
    private static let fieldStops: [Gradient.Stop] = (0...fieldRows).map { i in
        let t = Double(i) / Double(fieldRows)
        let x = t * Double(fieldRows)
        return Gradient.Stop(color: .black.opacity(smooth(min(x, Double(fieldRows) - x) / (Double(fieldRows) * 0.34))),
                             location: t)
    }

    private func drawField(ctx: GraphicsContext, size: CGSize) {
        let step = cell + gap
        let (columns, x0, y0) = grid(size)
        let top = y0 + cell / 2
        let bottom = y0 + CGFloat(Self.fieldRows - 1) * step + cell / 2
        // The field is a faint ghost, day and night, so only the voice reads.
        let field = Color(Theme.quiet.resolve(in: ctx.environment))
        let fieldAlpha = scheme == .light ? 0.2 : 0.13
        let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round)
        var lines: [Int: Path] = [:]
        for column in 0..<columns {
            let a = fieldAlpha * Self.fade(column, of: columns, over: 0.16)
            guard a > 0.004 else { continue }
            let x = snapped(x0 + CGFloat(column) * step)
            var line = Path()
            line.move(to: CGPoint(x: x, y: top))
            line.addLine(to: CGPoint(x: x, y: bottom))
            lines[Int((a * Self.levels).rounded()), default: Path()].addPath(line)
        }
        // Faded top and foot: the strokes masked by the rows' own fade.
        var masked = ctx
        masked.clipToLayer { layer in
            layer.fill(Path(CGRect(origin: .zero, size: size)),
                       with: .linearGradient(Gradient(stops: Self.fieldStops),
                                             startPoint: CGPoint(x: 0, y: y0), endPoint: CGPoint(x: 0, y: y0 + CGFloat(Self.fieldRows) * step)))
        }
        for (level, path) in lines {
            masked.stroke(path, with: .color(field.opacity(Double(level) / Self.levels)), style: style)
        }
    }

    /// The voice, over the field: each column's band lights its line up and down from the middle,
    /// as far as the band reaches, so a band rising lengthens its line by degrees.
    /// `erasing`: the same lines, solid, to take the field away under them.
    private func drawVoice(ctx: GraphicsContext, size: CGSize, heights: [Double], erasing: Bool) {
        guard !heights.isEmpty else { return }
        let step = cell + gap
        let (columns, x0, y0) = grid(size)
        let half = Double(Self.fieldRows / 2)
        // The middle of the field, between its two middle rows.
        let middle = y0 + CGFloat(half) * step - gap / 2
        let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round)
        var lines: [Int: Path] = [:]
        for column in 0..<columns {
            // The bands spread across the field, the low ones at its middle and the high ones out
            // to both edges, as a voice reads.
            let fromMiddle = abs(Double(column) + 0.5 - Double(columns) / 2) / (Double(columns) / 2)
            let band = min(heights.count - 1, Int(fromMiddle * Double(heights.count)))
            let reach = min(1, max(0, heights[band])) * half + 0.6
            // As far as the rows the dots once lit: whole rows, and the next by degrees.
            let rows = (0..<Int(half)).reduce(0.0) { $0 + Self.smooth(reach - Double($1)) }
            guard rows > 0.01 else { continue }
            let edge = Self.fade(column, of: columns, over: 0.16)
            let a = erasing ? 1 : 0.98 * edge
            // Out to where the lit rows ended, the round cap included, and never shorter than a dash.
            let length = max(CGFloat(rows) * step - gap / 2 - lineWidth / 2, lineWidth)
            let x = snapped(x0 + CGFloat(column) * step)
            var line = Path()
            line.move(to: CGPoint(x: x, y: middle - length))
            line.addLine(to: CGPoint(x: x, y: middle + length))
            lines[Int((a * Self.levels).rounded()), default: Path()].addPath(line)
        }
        for (level, path) in lines {
            let a = Double(level) / Self.levels
            // By day the voice is the accent deepened toward ink; at night it's `tint`.
            let ink = scheme == .light ? Theme.accent.mix(with: Theme.ink, by: 0.45) : tint
            ctx.stroke(path, with: .color((erasing ? Color.black : ink).opacity(a)), style: style)
        }
    }
}
