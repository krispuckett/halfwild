import SwiftUI

/// The world: a small land of mountains under a real sky. Layered ranges fade into haze under
/// towering sunlit clouds and a deep clean blue. One Metal shader draws it (WorldPeaks.metal, on
/// WorldKit.h and ShapeKit.h).
///
/// It shows as stills rendered here (WorldStills.swift), in the thinking island's Live Activity.
/// Inside the app the island opens onto an animal instead (IslandScene.swift), and a new thread
/// onto that animal at home (AnimalHome.swift), both lit by the same sky. In debug builds,
/// `-worldSky dawn|noon|dusk|night` holds the sky at that moment for stills, whatever the clock
/// says. A number is the sun's height in degrees (`-worldSky 12`), in the afternoon unless
/// `-worldMorning YES`.
///
/// The sky follows the real sun and moon (Almanac.swift) where the phone has a place (Settings >
/// Location, off until turned on). With no place it follows the clock alone and claims no place
/// at all: a generic day of sunrise at six and sunset at six, and the moon's phase, which is the
/// same everywhere on earth.
enum World {
    /// The land's color, 0 to 1 sRGB: green valleys in full sun. The shader sets its lightness by
    /// the hour; the sky is true sky color and takes nothing from it.
    static let land = SIMD3<Float>(84, 136, 76) / 255

    /// Which frame the world is composed for. Each has its own view of it: a window a close,
    /// contained one; the island's Live Activity a strip with one tower, kept clear of the camera
    /// at its top. Only `island` is in use: `full` is a whole screen, and both are there to build with.
    enum Layout: Float, Sendable {
        case full = 0, window = 1, island = 2
    }

    static func shader(size: CGSize, scale: CGFloat, sky: WorldSky, layout: Layout) -> Shader {
        Shader(function: ShaderFunction(library: .default, name: "world"),
               arguments: [.float2(size), .float(scale), .float(layout.rawValue),
                           .float4(Float(sky.elevation), sky.morning ? -1 : 1, sky.morning ? 1 : 0, 0),
                           .float4(Float(sky.moonCycle), Float(sky.moonAltitude), sky.moonRising ? -1 : 1, sky.south ? 1 : 0),
                           .float3(land.x, land.y, land.z)])
    }
}

// MARK: The sky

/// Where the sun and the moon are, as the world draws them.
struct WorldSky: Equatable, Sendable {
    /// The sun's height above the horizon, degrees.
    var elevation: Double
    /// Before solar noon: the sun is in the east, on the left of the world.
    var morning: Bool
    /// How far round its month the moon is: 0 new, 0.5 full.
    var moonCycle: Double
    /// The moon's height, degrees.
    var moonAltitude: Double
    /// Still climbing: in the east, on the left.
    var moonRising: Bool
    /// South of the equator, where the moon is lit from the other side.
    var south = false

    /// The four held moments for stills (`-worldSky`).
    enum Moment: String, CaseIterable, Sendable {
        case dawn, noon, dusk, night

        var sky: WorldSky {
            switch self {
            // Before sunrise: the bands, and only the towers' heads in the light.
            case .dawn: WorldSky(elevation: -2.5, morning: true, moonCycle: 0.32, moonAltitude: -10, moonRising: false)
            case .noon: WorldSky(elevation: 58, morning: false, moonCycle: 0.32, moonAltitude: -20, moonRising: true)
            // The sun on the horizon, its path across the water.
            case .dusk: WorldSky(elevation: 1.2, morning: false, moonCycle: 0.32, moonAltitude: -10, moonRising: true)
            // A waxing gibbous moon high in the south west.
            case .night: WorldSky(elevation: -32, morning: false, moonCycle: 0.38, moonAltitude: 38, moonRising: false)
            }
        }
    }

    /// The held sky from the launch arguments, if any.
    static var held: WorldSky? {
        #if DEBUG
        let defaults = UserDefaults.standard
        guard let raw = defaults.string(forKey: "worldSky") else { return nil }
        if let moment = Moment(rawValue: raw.lowercased()) { return moment.sky }
        if let degrees = Double(raw) {
            var sky = Moment.noon.sky
            sky.elevation = degrees
            sky.morning = defaults.bool(forKey: "worldMorning")
            return sky
        }
        #endif
        return nil
    }

    /// The sky at a moment: the held one, else the real sun and moon here, else the clock alone.
    @MainActor
    static func at(_ date: Date) -> WorldSky {
        if let held { return held }
        if let here = AlmanacSky.here { return real(at: date, latitude: here.latitude, longitude: here.longitude) }
        return clock(at: date)
    }

    /// The real sky over a place (Almanac.swift).
    static func real(at date: Date, latitude: Double, longitude: Double) -> WorldSky {
        let sun = Almanac.sun(at: date, latitude: latitude, longitude: longitude)
        let moon = Almanac.moon(at: date, latitude: latitude, longitude: longitude)
        let later = Almanac.moon(at: date.addingTimeInterval(600), latitude: latitude, longitude: longitude)
        return WorldSky(elevation: sun.elevation, morning: sun.morning, moonCycle: moon.cycle,
                        moonAltitude: moon.altitude, moonRising: later.altitude > moon.altitude, south: latitude < 0)
    }

    /// No place: the clock alone. A plain day, the sun up at six and down at six and 52 degrees
    /// high at noon. The moon's phase is the same everywhere; it rides the same arc as the sun,
    /// running behind it by its age (a full moon rises as the sun sets).
    static func clock(at date: Date, calendar: Calendar = .current) -> WorldSky {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let hour = Double(parts.hour ?? 12) + Double(parts.minute ?? 0) / 60
        func height(_ h: Double) -> Double { 52 * sin(.pi * (h - 6) / 12) }
        let cycle = Almanac.moon(at: date, latitude: 0, longitude: 0).cycle
        var moonHour = (hour - cycle * 24).truncatingRemainder(dividingBy: 24)
        if moonHour < 0 { moonHour += 24 }
        return WorldSky(elevation: height(hour), morning: hour < 12, moonCycle: cycle,
                        moonAltitude: height(moonHour), moonRising: moonHour < 12)
    }
}

// MARK: Drawing it

/// A world filling its frame, edge to edge, composed for the frame it is in (`layout`). It is
/// still: it changes once a minute, only as the sun and moon move.
struct WorldScene: View {
    /// A sky to hold (a still's light); nil follows the real one.
    var sky: WorldSky?
    var layout: World.Layout = .full
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let scale = displayScale
        let layout = layout
        TimelineView(.everyMinute) { context in
            let sky = sky ?? WorldSky.at(context.date)
            Rectangle()
                .fill(.black)
                .visualEffect { content, proxy in
                    content.colorEffect(World.shader(size: proxy.size, scale: scale, sky: sky, layout: layout))
                }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
