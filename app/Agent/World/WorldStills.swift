import SwiftUI
import WidgetKit

/// The world's stills for the thinking island's Live Activity, which can't draw it live:
/// rendered here from the same shader and the island's own layout, one per light, into the
/// container the app shares with its widgets (WorldStill.swift). Once, and again when `version`
/// goes up.
@MainActor
enum WorldStills {
    /// Raised when the world's drawing changes, so every phone renders its stills again.
    static let version = 3
    private static let doneKey = "worldStills"

    /// The island's strip in the Live Activity, points: wide and low, as it opens under the island.
    static let size = CGSize(width: 360, height: 72)

    /// Each light's held sky (WorldSky.Moment), by the names WorldStill reads.
    private static let lights: [(name: String, moment: WorldSky.Moment)] = [
        ("night", .night), ("dawn", .dawn), ("day", .noon), ("dusk", .dusk),
    ]

    /// The render under way, so a second ask waits for it instead of rendering again.
    private static var running: Task<Void, Never>?

    /// Renders the stills unless they are already there. Quiet when the container can't be
    /// reached (no App Group): the island then shows a plain sky (WorldStill.plainSky).
    static func renderIfNeeded() async {
        if let running {
            await running.value
            return
        }
        let task = Task { await render() }
        running = task
        await task.value
        running = nil
    }

    private static func render() async {
        let mark = "\(version)"
        guard UserDefaults.standard.string(forKey: doneKey) != mark, let folder = WorldStill.folder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for light in lights {
            let renderer = ImageRenderer(content:
                WorldScene(sky: light.moment.sky, layout: .island)
                    .frame(width: size.width, height: size.height)
                    .environment(\.displayScale, 3))
            renderer.scale = 3
            guard let data = renderer.uiImage?.jpegData(compressionQuality: 0.9),
                  let url = WorldStill.url(light: light.name) else { continue }
            try? data.write(to: url, options: .atomic)
            // One at a time, so the app stays responsive while they render.
            await Task.yield()
        }
        UserDefaults.standard.set(mark, forKey: doneKey)
    }
}
