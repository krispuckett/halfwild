import Foundation

/// The Almanac: the real sky the world follows (WorldSky, World.swift). The sun's height where
/// you are now and tonight's moon, worked out on the phone from standard solar and lunar math; no
/// network, and the place never leaves the phone. Only the sky, pure, so it can be held to known
/// dates.
enum Almanac {
    // MARK: The sun

    /// Where the sun stands: its height above the horizon in degrees (geometric, no refraction;
    /// it rises and sets at about -0.83), and its hour angle, negative before solar noon.
    struct Sun: Equatable, Sendable {
        var elevation: Double
        var hourAngle: Double
        /// Its ecliptic longitude, degrees, for the moon's phase.
        var longitude: Double
        var morning: Bool { hourAngle < 0 }
    }

    /// The Astronomical Almanac's low-precision sun (good to about a hundredth of a degree in
    /// these years, the accuracy of NOAA's calculator), at a place: latitude north, longitude east.
    static func sun(at date: Date, latitude: Double, longitude: Double) -> Sun {
        let d = days(date)
        let g = rad(357.529 + 0.98560028 * d)
        let q = 280.459 + 0.98564736 * d
        let lambda = q + 1.915 * sin(g) + 0.020 * sin(2 * g)
        let tilt = rad(23.439 - 0.00000036 * d)
        let l = rad(lambda)
        let ra = deg(atan2(cos(tilt) * sin(l), cos(l)))
        let dec = asin(sin(tilt) * sin(l))
        let hour = wrap180(siderealDegrees(d) + longitude - ra)
        return Sun(elevation: altitude(dec: dec, hourAngle: hour, latitude: latitude), hourAngle: hour,
                   longitude: wrap360(lambda))
    }

    // MARK: The moon

    struct Moon: Equatable, Sendable {
        /// How far round its month: 0 new, 0.25 first quarter, 0.5 full, 0.75 last quarter.
        var cycle: Double
        /// How much of the disc is lit, 0...1.
        var lit: Double
        /// Above the horizon (its rim clear of it, refraction and parallax allowed for).
        var up: Bool
        /// Its height above the horizon, degrees, seen from the earth's center.
        var altitude: Double
        var waxing: Bool { cycle < 0.5 }
    }

    /// The Astronomical Almanac's low-precision moon (about a third of a degree, Meeus's
    /// Astronomical Algorithms chapter 47 cut to its largest terms): plenty for its phase to a
    /// percent and for whether it's up within a few minutes of its rising.
    static func moon(at date: Date, latitude: Double, longitude: Double) -> Moon {
        let d = days(date)
        let t = d / 36525
        func s(_ a: Double) -> Double { sin(rad(a)) }
        func c(_ a: Double) -> Double { cos(rad(a)) }
        let lambda = 218.32 + 481267.881 * t
            + 6.29 * s(135.0 + 477198.87 * t) - 1.27 * s(259.3 - 413335.36 * t)
            + 0.66 * s(235.7 + 890534.22 * t) + 0.21 * s(269.9 + 954397.74 * t)
            - 0.19 * s(357.5 + 35999.05 * t) - 0.11 * s(186.5 + 966404.03 * t)
        let beta = 5.13 * s(93.3 + 483202.02 * t) + 0.28 * s(228.2 + 960400.89 * t)
            - 0.28 * s(318.3 + 6003.15 * t) - 0.17 * s(217.6 - 407332.21 * t)
        let parallax = 0.9508 + 0.0518 * c(135.0 + 477198.87 * t) + 0.0095 * c(259.3 - 413335.36 * t)
            + 0.0078 * c(235.7 + 890534.22 * t) + 0.0028 * c(269.9 + 954397.74 * t)
        let l = rad(lambda), b = rad(beta)
        let x = cos(b) * cos(l)
        let y = 0.9175 * cos(b) * sin(l) - 0.3978 * sin(b)
        let z = 0.3978 * cos(b) * sin(l) + 0.9175 * sin(b)
        let ra = deg(atan2(y, x))
        let dec = asin(z)
        let hour = wrap180(siderealDegrees(d) + longitude - ra)
        let alt = altitude(dec: dec, hourAngle: hour, latitude: latitude)
        // The phase: how far it has drawn ahead of the sun along the ecliptic.
        let ahead = wrap360(lambda - sun(at: date, latitude: latitude, longitude: longitude).longitude)
        let elongation = cos(b) * cos(rad(ahead))
        return Moon(cycle: ahead / 360, lit: (1 - elongation) / 2,
                    // Meeus's rising altitude for the moon: its parallax lifts it, refraction too.
                    up: alt > 0.7275 * parallax - 0.5667, altitude: alt)
    }

    // MARK: Helpers

    /// Days from the J2000 epoch (2000 January 1, 12:00 TT; UT here, the difference is a minute).
    static func days(_ date: Date) -> Double {
        date.timeIntervalSince1970 / 86400 + 2440587.5 - 2451545.0
    }

    /// Greenwich mean sidereal time, degrees.
    static func siderealDegrees(_ d: Double) -> Double {
        wrap360(280.46061837 + 360.98564736629 * d)
    }

    static func altitude(dec: Double, hourAngle: Double, latitude: Double) -> Double {
        let phi = rad(latitude)
        return deg(asin(sin(phi) * sin(dec) + cos(phi) * cos(dec) * cos(rad(hourAngle))))
    }

    static func rad(_ d: Double) -> Double { d * .pi / 180 }
    static func deg(_ r: Double) -> Double { r * 180 / .pi }
    static func wrap360(_ a: Double) -> Double { let m = a.truncatingRemainder(dividingBy: 360); return m < 0 ? m + 360 : m }
    static func wrap180(_ a: Double) -> Double { let m = wrap360(a + 180); return m - 180 }
}
