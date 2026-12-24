import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Something chosen in the composer, waiting to be sent with the next message.
struct PendingAttachment: Identifiable, Equatable {
    enum Kind: Equatable {
        case photo(jpeg: Data)
        case file(name: String, data: Data)
    }

    let id = UUID()
    /// The Photos picker's identifier, so deselecting in the grid removes it here.
    var pickerID: String?
    let kind: Kind
    let preview: UIImage?
    /// The words printed on a photo, read on the phone (PhotoWords): sent with it so later
    /// turns can read them. Nothing shows it. Nil for a file, and for a photo with no words on it.
    var readText: String?

    var name: String {
        switch kind {
        case .photo: "Photo"
        case .file(let name, _): name
        }
    }

    var isPhoto: Bool {
        if case .photo = kind { true } else { false }
    }

    /// What the server takes in one message; past these it answers 413.
    /// Photos are downscaled first, so only files are held to the byte limits.
    static let maxPhotos = 6
    static let maxFiles = 3
    static let maxFileBytes = 6_000_000
    static let maxTotalFileBytes = 7_000_000
    /// Photos and files together in one message: the server's limit, which keeps the send,
    /// once base64, under its 25 MB body limit.
    static let maxMessageBytes = 18 * 1024 * 1024

    /// The bytes this one adds to a send, before base64.
    var bytes: Int {
        switch kind {
        case .photo(let jpeg): jpeg.count
        case .file(_, let data): data.count
        }
    }

    /// A photo's long side for the trip, in pixels: plenty for the agent to read.
    private static let side = 1600

    /// Downscaled for the trip.
    static func photo(_ image: UIImage, pickerID: String? = nil) -> PendingAttachment? {
        let longest = max(image.size.width, image.size.height)
        let scale = min(1, CGFloat(side) / max(longest, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1 // pixels, not points: at screen scale "1600" came out 4800
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let jpeg = resized.jpegData(compressionQuality: 0.8) else { return nil }
        return PendingAttachment(pickerID: pickerID, kind: .photo(jpeg: jpeg), preview: resized)
    }

    /// A picked photo, off the main thread. Decoded at the size it's sent at: a 48 MP one opened whole
    /// first took about 190 MB, and six picked together could get the app closed.
    @concurrent
    static func photo(from data: Data?, pickerID: String?) async -> PendingAttachment? {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: side,
              ] as CFDictionary) else { return nil }
        return photo(UIImage(cgImage: image), pickerID: pickerID)
    }

    /// A photo just taken, off the main thread.
    @concurrent
    static func photo(taken image: UIImage) async -> PendingAttachment? { photo(image) }

    /// What's too big to send as a file, by the file system: a long video is never read whole only
    /// to be refused.
    static func isTooBig(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map { $0 > maxFileBytes } ?? false
    }

    /// A file's bytes, read off the main thread: a large one held the screen still.
    @concurrent
    static func read(_ url: URL) async -> Data? { try? Data(contentsOf: url) }
}

/// Photos sent from the app live here until the server has them, so the bubble can show them at once.
@MainActor
enum LocalImageStore {
    /// About 7 MB each decoded, so only the latest twenty stay; an older
    /// one loads the server's copy instead.
    private static let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 20
        return cache
    }()
    /// The server's path for each local key, once the sent message comes back stored.
    private static var stored: [String: String] = [:]

    static func put(_ image: UIImage, key: String) { images.setObject(image, forKey: key as NSString) }
    static func get(_ key: String) -> UIImage? { images.object(forKey: key as NSString) }
    static func remember(_ path: String, for key: String) { stored[key] = path }
    static func storedPath(for key: String) -> String? { stored[key] }
}

/// A photo taken off the pasteboard by the attach menu's Paste row. The field itself pastes
/// only words: a SwiftUI text field offers no Paste for a picture, and pasteDestination on it
/// never receives one.
struct PastedPhoto: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .image) { PastedPhoto(data: $0) }
    }
}
