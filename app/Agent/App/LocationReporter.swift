import CoreLocation
import UIKit

/// Where you are, coarsely, for the world's sky alone: the Almanac works out the real sun and
/// moon from it (AlmanacSky). Nothing leaves the phone. Only while Settings > Location is on; a
/// fresh fix comes on coming back to the app, and the last one is kept for the next launch.
@MainActor
final class LocationReporter: NSObject {
    static let shared = LocationReporter()
    /// Settings > Location; off until you turn it on.
    nonisolated static let key = "location"

    nonisolated static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }

    private let manager = CLLocationManager()

    private override init() {
        super.init()
        manager.delegate = self
        // The sky needs no more than a coarse fix; it's quicker and lighter.
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    /// At launch and when the setting is turned on: asks once, then takes a fix.
    func start() {
        guard Self.isOn else { return }
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
        case .denied, .restricted:
            // iOS won't ask again: the switch goes back off here too, since no change is coming.
            UserDefaults.standard.set(false, forKey: Self.key)
        default:
            break
        }
    }

    /// The setting turned off: nothing more is asked for.
    func stop() {}

    /// Back in the app: one fresh fix.
    func foreground() {
        guard Self.isOn, isAuthorized else { return }
        manager.requestLocation()
    }

    var isAuthorized: Bool {
        [.authorizedAlways, .authorizedWhenInUse].contains(manager.authorizationStatus)
    }

    /// The last fix Core Location holds, without asking for a new one: where the Almanac works
    /// out the sun and the moon. It stays on the phone.
    var lastFix: CLLocationCoordinate2D? {
        isAuthorized ? manager.location?.coordinate : nil
    }

    fileprivate func authorizationChanged() {
        guard Self.isOn else { return }
        switch manager.authorizationStatus {
        case .denied, .restricted:
            // Turned off in iOS Settings: the switch goes back off rather than claim it's on.
            UserDefaults.standard.set(false, forKey: Self.key)
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
        default:
            break
        }
    }

    fileprivate func received(_ location: CLLocation) {
        guard Self.isOn else { return }
        LastPlace(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude).save()
    }
}

// Core Location calls these on the thread the manager was made on, but nothing
// promises the main actor, and a main-actor method called off it traps under Swift 6:
// each is nonisolated and hops over explicitly, carrying only plain values.
extension LocationReporter: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let coordinate = locations.last?.coordinate else { return }
        Task { @MainActor in
            self.received(CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude))
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in self.authorizationChanged() }
    }

    /// requestLocation needs this; a missed fix waits for the next one.
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

/// The last place the phone had, kept across launches, so the sky has a place before the first
/// fix comes in. On the phone only.
struct LastPlace: Codable, Equatable, Sendable {
    var latitude: Double
    var longitude: Double

    private static let key = "location.last"

    static func load() -> LastPlace? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(LastPlace.self, from: $0) }
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
