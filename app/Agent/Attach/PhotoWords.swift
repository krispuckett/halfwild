#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import CoreGraphics
import Vision

/// The words printed on a picture you send, read on the phone.
///
/// The agent sees a picture only in the turn it was sent. So the phone reads the picture with
/// Vision and sends the words along with it; the server keeps them beside the message, and
/// later turns read them as something you sent.
///
/// Nothing is shown: no bubble, no chip, no Settings row.
/// A picture that still arrives without words is left for the server to read.
enum PhotoWords {
    /// What the server keeps of one picture's words; past this it holds the first 4,000.
    /// A boarding pass or a confirmation fits in well under a thousand.
    static let maxCharacters = 4_000

    #if canImport(UIKit)
    /// The words on one picture, top to bottom, or nil when there are none worth sending.
    /// Off the main actor, as the resize and the JPEG beside it are (PendingAttachment.photo).
    @concurrent
    static func read(_ image: UIImage) async -> String? {
        guard let cg = image.cgImage else { return nil }
        return await read(cg)
    }
    #else
    /// The words on one picture.
    @concurrent
    static func read(_ image: NSImage) async -> String? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return await read(cg)
    }
    #endif

    /// Vision's first reading of the run loads its models, which has taken as long as twelve
    /// seconds, and a photo sent before its reading is done goes without it. So a throwaway one runs at launch,
    /// off on its own, and the first picture you hand over is read in a fifth of a second like the
    /// rest.
    static func warm() {
        Task.detached(priority: .utility) {
            let size = 32
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
            guard let blank = ctx.makeImage() else { return }
            _ = await read(blank)
        }
    }

    /// The reading itself, the same on both: every line Vision is sure enough of, down the page.
    @concurrent
    static func read(_ cg: CGImage) async -> String? {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        guard let found = try? await request.perform(on: cg), !Task.isCancelled else { return nil }
        let lines = found
            // An unsure line is left out.
            .filter { $0.confidence >= 0.3 }
            // Vision's y runs from the bottom, and its order is its own: a screenshot reads down
            // the page, and two lines on the same line of it read left to right.
            .sorted {
                if abs($0.topLeft.y - $1.topLeft.y) > 0.005 { return $0.topLeft.y > $1.topLeft.y }
                return $0.topLeft.x < $1.topLeft.x
            }
            .compactMap { $0.topCandidates(1).first?.string }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { return nil }
        let words = lines.joined(separator: "\n")
        return String(words.prefix(maxCharacters))
    }
}
