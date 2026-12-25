import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// What was shared, and its way to the server.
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
    /// Something of a kind that doesn't go from here: a PDF among photos brings the sheet up with them, and was
    /// dropped without a word. Said only with no link: a place from Maps is a link with its own file beside it,
    /// and the link is all of it.
    private(set) var leftFile = false
    /// How long a shared thing gets to load before it's said as not loaded: one
    /// whose app never answered held Send off for good under "Reading what you shared".
    var patience: Duration = .seconds(30)
    /// The shared things on their way, each answered once: by its app, or by the wait running out.
    @ObservationIgnored private var awaited: Set<UUID> = []

    /// One per shared item, made once: a retry after a lost response is the same turn to
    /// the server (a clientId is idempotent), never a second one in Messages.
    private let clientId = "share-\(UUID().uuidString)"
    /// The server, paired through the shared keychain; a test's own in the tests.
    @ObservationIgnored var pairing: () -> LiveBrainClient? = { LiveBrainClient.sharedPairing() }
    /// Asks iOS for time: the block holds it for as long as it runs, and is called again with true when the
    /// time is up. The tests stand in for it.
    @ObservationIgnored var askForTime: (@escaping @Sendable (Bool) -> Void) -> Void = {
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Share", using: $0)
    }
    /// Gives back the time asked for; nothing to do outside a send. Cancel calls it.
    @ObservationIgnored private(set) var letGo: @Sendable () -> Void = {}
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

    /// What isn't going, plainly, a line each; nil when everything is.
    var missing: String? {
        let lines = [lostWords, leftOut > 0 ? "Only 4 photos at a time" : nil,
                     leftFile && url == nil ? "Only photos, links and text go from here" : nil].compactMap(\.self)
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// What didn't load; nil when everything did.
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
            // A web address. A photo or a text file shared from Files says where it is on the phone as well,
            // which is a kind of address too: that went in its place, a link nothing else can open.
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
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
                // A file's words are read from the file: asked for as a string, one that isn't plain text (notes in
                // Markdown, a CSV) answers with where it is on the phone. Then plain text, or the words of rich text
                // from an app that shares only that.
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    let rich = provider.hasItemConformingToTypeIdentifier(UTType.rtf.identifier)
                    _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.text.identifier) { @Sendable data, _ in
                        took(data.flatMap { Self.words(in: $0, rich: rich) })
                    }
                } else if !provider.canLoadObject(ofClass: String.self), provider.canLoadObject(ofClass: NSAttributedString.self) {
                    _ = provider.loadObject(ofClass: NSAttributedString.self) { @Sendable reading, _ in
                        took((reading as? NSAttributedString)?.string)
                    }
                } else {
                    _ = provider.loadObject(ofClass: String.self) { @Sendable text, _ in took(text) }
                }
            } else {
                leftFile = true
            }
        }
        if !photosToLoad.isEmpty {
            loading += 1
            loadNextPhoto()
        }
    }

    /// A text file's words, whichever way it's encoded; a rich text file's without its styles.
    nonisolated private static func words(in data: Data, rich: Bool) -> String? {
        if rich {
            return try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                           documentAttributes: nil).string
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        var text: NSString?
        _ = NSString.stringEncoding(for: data, convertedString: &text, usedLossyConversion: nil)
        return text as String?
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

    /// The send goes on if you leave the sheet before the server has it: iOS could stop the extension where
    /// it was, reading a picture's words or partway up, and the share went nowhere without a word. Held until
    /// `letGo`. The time running out lets go and no more: a send still on its way may yet get there.
    private func keepGoing() {
        let over = DispatchSemaphore(value: 0)
        letGo = { over.signal() }
        askForTime { expired in
            if expired { over.signal() } else { over.wait() }
        }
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
        guard var client = pairing() else {
            state = .notPaired
            return false
        }
        state = .sending
        keepGoing()
        defer { letGo() }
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
