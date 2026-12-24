import SwiftUI
import UIKit

/// Where the app leaves the world's stills for the thinking island's Live Activity, which can't
/// draw the world live: the container the app and its widgets share (the App Group,
/// Brand.appGroup), one JPEG per light. WorldStills.swift renders them; this only reads, in the
/// app, the widget extension and the share extension. The App Group is used for nothing else.
/// Without it (an App ID with no App Group, or before the app has rendered them) the island shows
/// a plain sky for the hour instead (WorldStill.plainSky).
enum WorldStill {
    /// The four lights a still is rendered in.
    static let lights = ["night", "dawn", "day", "dusk"]

    nonisolated static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Brand.appGroup)?
            .appending(path: "WorldStills", directoryHint: .isDirectory)
    }

    nonisolated static func url(light: String) -> URL? {
        folder?.appending(path: "island-\(light).jpg")
    }

    nonisolated static func load(light: String) -> UIImage? {
        guard let url = url(light: light) else { return nil }
        return UIImage(contentsOfFile: url.path(percentEncoded: false))
    }

    /// The light at a moment, by the clock alone, as the world's sky follows it with no place
    /// (WorldSky.clock): the sun up at six and down at six, 52 degrees high at noon. Under 6
    /// degrees below the horizon is night; a low sun is dawn before noon and dusk after.
    nonisolated static func light(at date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let hour = Double(parts.hour ?? 12) + Double(parts.minute ?? 0) / 60
        let elevation = 52 * sin(.pi * (hour - 6) / 12)
        if elevation > 4 { return "day" }
        if elevation < -6 { return "night" }
        return hour < 12 ? "dawn" : "dusk"
    }

    /// The sky alone for a light, top to horizon, in the shader's own sky colors for that hour
    /// (wk_key in WorldKit.h): what the island shows when it has no still.
    nonisolated static func plainSky(light: String) -> LinearGradient {
        func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r / 255, green: g / 255, blue: b / 255) }
        let (top, horizon): (Color, Color) = switch light {
        case "day": (rgb(26, 90, 196), rgb(196, 222, 243))
        case "dawn": (rgb(26, 46, 112), rgb(255, 196, 138))
        case "dusk": (rgb(22, 38, 98), rgb(252, 168, 118))
        default: (rgb(6, 9, 26), rgb(26, 34, 74))
        }
        return LinearGradient(colors: [top, horizon], startPoint: .top, endPoint: .bottom)
    }
}

/// The thinking island's still, filling its frame; without one, a plain sky for the hour.
struct WorldStillImage: View {
    var date = Date.now
    /// The height in pixels to draw it at, for a small window such as the closed island's: the
    /// still is scaled down to it first, since WidgetKit drew a full-size still in a small frame
    /// as a grey placeholder.
    var pixelHeight: CGFloat? = nil

    var body: some View {
        let light = WorldStill.light(at: date)
        Group {
            if let image = WorldStill.load(light: light) {
                Image(uiImage: small(image))
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle().fill(WorldStill.plainSky(light: light))
            }
        }
        .accessibilityHidden(true)
    }

    private func small(_ image: UIImage) -> UIImage {
        guard let pixelHeight, image.size.height * image.scale > pixelHeight else { return image }
        let width = pixelHeight * image.size.width / image.size.height
        return image.preparingThumbnail(of: CGSize(width: width, height: pixelHeight)) ?? image
    }
}
