import Foundation

/// Where the sky is worked out on the phone: the world's real sun and moon (WorldSky, from
/// Almanac.swift) are worked out from here, and the place never leaves the phone.
@MainActor
enum AlmanacSky {
    /// Where the sky is worked out: the phone's last fix, else the last place it kept. Nil
    /// when the phone has never had a place (Settings > Location off): the sky then claims no
    /// place at all rather than borrowing someone else's.
    static var here: (latitude: Double, longitude: Double)? {
        #if os(iOS)
        if let fix = LocationReporter.shared.lastFix { return (fix.latitude, fix.longitude) }
        if let last = LastPlace.load() { return (last.latitude, last.longitude) }
        #endif
        return nil
    }
}
