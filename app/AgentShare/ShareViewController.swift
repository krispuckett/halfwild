import SwiftUI
import UIKit

/// The share sheet's door into your agent: a link, text, or photos, with a note,
/// sent into the Messages thread. The answer arrives in the app.
final class ShareViewController: UIViewController {
    private let model = ShareModel()
    private let flight = ShareFlight()
    /// The flight's own layer, over the whole window: the sheet clips to itself, but the
    /// extension's window covers the screen, island and all.
    private var overlay: UIHostingController<ShareFlightView>?

    override func viewDidLoad() {
        super.viewDidLoad()
        // The app's appearance, handed over through the shared keychain (Keychain.shareLook).
        switch Keychain.load(account: Keychain.appearanceAccount, group: Keychain.sharedGroup) {
        case "light": overrideUserInterfaceStyle = .light
        case "dark": overrideUserInterfaceStyle = .dark
        default: break
        }
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        providers = items.flatMap { $0.attachments ?? [] }
        showSend()
    }

    /// What was shared.
    private var providers: [NSItemProvider] = []

    /// The thread's sheet: the shared things as a card, a note, Send.
    private func showSend() {
        model.load(providers)
        #if DEBUG && targetEnvironment(simulator)
        // The simulator has no pairing: a pretend send, so a real share can be tried there.
        if LiveBrainClient.sharedPairing() == nil { model.practice = true }
        #endif
        let root = ShareView(model: model, flight: flight,
                             done: { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) },
                             cancel: { [weak self] in
                                 self?.model.letGo()
                                 self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
                             })
        // Before the note's keyboard comes up, so the slide hears it come. The system's sheet whole,
        // corners and shadow: the window's view that holds it, since UIKit resets the sheet's own
        // transform as the keyboard goes.
        slide = ShareSlide(flight: flight) { [weak self] in
            guard let self, let window = view.window else { return nil }
            var sheet: UIView = view
            while let up = sheet.superview, up !== window { sheet = up }
            return sheet
        }
        embed(UIHostingController(rootView: root))
    }

    /// The sheet out of the way while the card flies.
    private var slide: ShareSlide?

    private func embed(_ host: UIViewController) {
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        installOverlay()
    }

    /// The flight's layer over the window.
    private func installOverlay() {
        guard overlay == nil, let window = view.window else { return }
        flight.island = IslandGeometry.island(width: window.bounds.width, safeTop: window.safeAreaInsets.top)
        flight.safeTop = window.safeAreaInsets.top
        let overlay = UIHostingController(rootView: ShareFlightView(flight: flight))
        overlay.overrideUserInterfaceStyle = overrideUserInterfaceStyle
        overlay.view.backgroundColor = .clear
        overlay.view.isUserInteractionEnabled = false
        overlay.view.frame = window.bounds
        overlay.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.addSubview(overlay.view)
        self.overlay = overlay
    }
}

/// As the card lifts, the sheet slides down out of the way, so the island plays over the page you
/// shared from: emptied, it covered that page until the send was over. A card the server didn't
/// take brings it back up. Reduce Motion never flies, so its sheet stays. Down goes inside the
/// keyboard's own hide, so the two leave as one, and Core Animation runs both ways, off the main
/// thread the island draws on.
@MainActor
final class ShareSlide: NSObject {
    private let flight: ShareFlight
    private let sheet: () -> UIView?
    private var away = false
    private var keyboardUp = false

    /// Theme.panelCollapse and Theme.panelExpand, as springs UIKit takes.
    private static let collapse = Spring(response: 0.3, dampingRatio: 0.94)
    private static let expand = Spring(response: 0.42, dampingRatio: 0.9)

    init(flight: ShareFlight, sheet: @escaping () -> UIView?) {
        self.flight = flight
        self.sheet = sheet
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(keyboardWillShow), name: UIResponder.keyboardWillShowNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        follow()
    }

    @objc private func keyboardWillShow() { keyboardUp = true }

    /// Send takes the keyboard down: the sheet goes in the same animation.
    @objc private func keyboardWillHide(_ note: Notification) {
        keyboardUp = false
        guard flight.flying, !away,
              let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double,
              let curve = note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int else { return }
        move(away: true) {
            UIView.animate(withDuration: duration, delay: 0, options: UIView.AnimationOptions(rawValue: UInt(curve) << 16), animations: $0)
        }
    }

    private func follow() {
        withObservationTracking { _ = flight.flying } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.flight.flying, !self.away, !self.keyboardUp {
                    // No keyboard to go down with (a hardware one): on its own.
                    self.move(away: true) { UIView.animate(springDuration: Self.collapse.duration, bounce: Self.collapse.bounce, animations: $0) }
                } else if !self.flight.flying, self.away {
                    self.move(away: false) { UIView.animate(springDuration: Self.expand.duration, bounce: Self.expand.bounce, animations: $0) }
                }
                self.follow()
            }
        }
    }

    private func move(away: Bool, animate: (@escaping () -> Void) -> Void) {
        guard let sheet = sheet(), let window = sheet.window else { return }
        self.away = away
        animate {
            sheet.transform = away ? CGAffineTransform(translationX: 0, y: window.bounds.height) : .identity
            // Moved, its safe area changes and UIKit lays the sheet out again, higher: here, in the same
            // animation, not as a jump on the first frame.
            sheet.setNeedsLayout()
            sheet.superview?.layoutIfNeeded()
        }
    }
}
