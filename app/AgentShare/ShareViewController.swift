import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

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

@MainActor @Observable
final class ShareModel {
    enum State: Equatable { case composing, sending, sent, notPaired, failed }

    var url: URL?
    var text: String?
    var images: [UIImage] = []
    var note = ""
    var state: State = .composing
    /// Shared items still loading: Send waits for them, or a photo still coming was left
    /// out of what went.
    private(set) var loading = 0
    /// Photos past the four that go, said rather than dropped without a word.
    private(set) var leftOut = 0
    /// Shared things that didn't load: said, not dropped without a word, and Send waits for
    /// something to send (an iCloud photo with no signal, or a link that failed, left
    /// "Reading what you shared" up and sent your note alone, or an empty message).
    private(set) var lostPhotos = 0
    private(set) var lostLink = false
    private(set) var lostText = false
    /// How long a shared thing gets to load before it's said as not loaded: one
    /// whose app never answered held Send off for good under "Reading what you shared".
    var patience: Duration = .seconds(30)
    /// The shared things on their way, each answered once: by its app, or by the wait running out.
    @ObservationIgnored private var awaited: Set<UUID> = []

    /// One per shared item, made once: a retry after a lost response is the same turn to
    /// the server (a clientId is idempotent), never a second one in Messages.
    private let clientId = "share-\(UUID().uuidString)"
    /// Debug only: a pretend send, taken after a beat, for a share in the simulator, which has
    /// no pairing.
    var practice = false

    var canSend: Bool {
        (state == .composing || state == .failed) && loading == 0
            && (arrived || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    /// Something shared came through: a link, words, a photo.
    var arrived: Bool {
        url != nil || !(text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty
    }

    /// What didn't load, plainly; nil when everything did.
    var lostWords: String? { Self.lostWords(photos: lostPhotos, link: lostLink, text: lostText) }

    nonisolated static func lostWords(photos: Int, link: Bool, text: Bool) -> String? {
        switch (photos, link, text) {
        case (0, false, false): nil
        case (_, false, false): photos == 1 ? "1 photo didn't load" : "\(photos) photos didn't load"
        case (0, true, false): "The link didn't load"
        case (0, false, true): "The text didn't load"
        default: "Some of it didn't load"
        }
    }

    /// Every completion here arrives off the main thread, so each closure is
    /// explicitly @Sendable and hops back itself (a main-actor closure would trap).
    func load(_ providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                let token = expect { self.lostLink = true }
                _ = provider.loadObject(ofClass: URL.self) { @Sendable url, _ in
                    Task { @MainActor in
                        guard self.answered(token) else { return }
                        if url == nil { self.lostLink = true }
                        if self.url == nil { self.url = url }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                photosToLoad.append(provider)
            } else if provider.hasItemConformingToTypeIdentifier(UTType.text.identifier) {
                let token = expect { self.lostText = true }
                let took = { @Sendable (text: String?) -> Void in
                    Task { @MainActor in
                        guard self.answered(token) else { return }
                        if text == nil { self.lostText = true }
                        if self.text == nil { self.text = text }
                    }
                }
                // Plain text, or the words of rich text from an app that shares only that.
                if !provider.canLoadObject(ofClass: String.self), provider.canLoadObject(ofClass: NSAttributedString.self) {
                    _ = provider.loadObject(ofClass: NSAttributedString.self) { @Sendable reading, _ in
                        took((reading as? NSAttributedString)?.string)
                    }
                } else {
                    _ = provider.loadObject(ofClass: String.self) { @Sendable text, _ in took(text) }
                }
            }
        }
        if !photosToLoad.isEmpty {
            loading += 1
            loadNextPhoto()
        }
    }

    /// The photos still to load, in the order you picked them: loading and decoding every one at
    /// once was the kind of spike that ends an extension, and the four kept were whichever
    /// finished first.
    @ObservationIgnored private var photosToLoad: [NSItemProvider] = []

    /// One photo at a time until four have come; the rest are left out unloaded, and said.
    private func loadNextPhoto() {
        guard images.count < 4, !photosToLoad.isEmpty else {
            leftOut = photosToLoad.count
            photosToLoad = []
            loading -= 1
            return
        }
        let provider = photosToLoad.removeFirst()
        let token = expect {
            self.lostPhotos += 1
            self.loadNextPhoto()
        }
        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { @Sendable data, _ in
            // Shrunk as it loads: a full-size photo decoded in an extension can
            // blow its memory limit, and 1600 px is all your agent needs.
            let image = data.flatMap { Self.downsample($0, maxPixel: 1600) }
            Task { @MainActor in
                guard self.answered(token) else { return }
                if let image { self.images.append(image) } else { self.lostPhotos += 1 }
                self.loadNextPhoto()
            }
        }
    }

    /// One shared thing on its way: counted in `loading` until its app answers, or until the
    /// wait runs out and `lost` says it didn't load.
    private func expect(lost: @escaping @MainActor () -> Void) -> UUID {
        let token = UUID()
        awaited.insert(token)
        loading += 1
        Task { [patience] in
            try? await Task.sleep(for: patience)
            if answered(token) { lost() }
        }
        return token
    }

    /// The app's answer or the wait's end, whichever comes first: true once, taking it off `loading`.
    private func answered(_ token: UUID) -> Bool {
        guard awaited.remove(token) != nil else { return false }
        loading -= 1
        return true
    }

    func send() async -> Bool {
        #if DEBUG
        if practice {
            state = .sending
            try? await Task.sleep(for: .seconds(0.9))
            state = .sent
            return true
        }
        #endif
        guard var client = LiveBrainClient.sharedPairing() else {
            state = .notPaired
            return false
        }
        state = .sending
        let parts = [note, url?.absoluteString ?? "", text ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        // Each picture and the words on it, kept in step (PhotoWords), as the chat sends them.
        var photos: [String] = []
        var read: [String] = []
        for image in images {
            guard let jpeg = Self.jpegBase64(image) else { continue }
            photos.append(jpeg)
            read.append(await PhotoWords.read(image) ?? "")
        }
        let request = SendRequest(text: parts.joined(separator: "\n\n"), images: photos.isEmpty ? nil : photos,
                                  imageText: read.contains(where: { !$0.isEmpty }) ? read : nil,
                                  clientId: clientId)
        do {
            // The answer lands in the Messages thread in the app. With the sheet away nothing can be
            // tapped, so a Mac that says nothing can't hold it. Photos still going up aren't cut off: each
            // try started them over.
            let upload = UploadWatch()
            client.upload = upload
            try await client.deliver(request, threadID: "messages", within: .seconds(30), upload: upload)
            state = .sent
            return true
        } catch {
            state = .failed
            return false
        }
    }

    /// Already 1600 px on the long side from `downsample`, like the app's own photo attachments.
    private static func jpegBase64(_ image: UIImage) -> String? {
        image.jpegData(compressionQuality: 0.8)?.base64EncodedString()
    }

    /// Decodes straight to a thumbnail, never the full bitmap, honoring the photo's orientation.
    nonisolated static func downsample(_ data: Data, maxPixel: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
