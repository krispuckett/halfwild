import AVFoundation
import Foundation
import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Agent

/// Photos on their way into a message.
@MainActor
struct AttachTests {
    /// Tiles keep their size while they fit. When they don't, half of the sixth shows at the field's edge.
    @Test @MainActor func aFullTrayShowsThereIsMore() {
        #expect(AttachmentTray.tile(1, in: 370) == 64)
        #expect(AttachmentTray.tile(4, in: 370) == 64)
        for width: CGFloat in [343, 370, 408] {
            let tile = AttachmentTray.tile(6, in: width)
            let sixth = 14 + 5 * (tile + 8)
            #expect(sixth < width - tile * 0.3 && sixth + tile + 14 > width, "\(width)")
        }
    }

    /// The + menu's Camera says the camera is off only once the person has said no: before iOS has asked,
    /// the camera itself asks.
    @Test(arguments: [(AVAuthorizationStatus.notDetermined, false), (.authorized, false), (.denied, true), (.restricted, true)])
    func cameraSaysWhenItsOff(_ status: AVAuthorizationStatus, off: Bool) {
        #expect(CameraAccess.isOff(status) == off)
    }

    /// A picture of one color as a JPEG, `turned` as a phone held upright writes it.
    private static func jpeg(_ width: Int, _ height: Int, turned: Bool = false) throws -> Data {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let size = CGSize(width: width, height: height)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let data = NSMutableData()
        let out = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(out, try #require(image.cgImage),
                                   [kCGImagePropertyOrientation: turned ? 6 : 1] as CFDictionary)
        #expect(CGImageDestinationFinalize(out))
        return data as Data
    }

    /// 1600 on the long side, the way up it was taken; a small one isn't blown up.
    @Test func aPickedPhotoGoesAt1600() async throws {
        let wide = try #require(await PendingAttachment.photo(from: Self.jpeg(4000, 3000), pickerID: "p1"))
        #expect(wide.preview?.size == CGSize(width: 1600, height: 1200))
        #expect(wide.pickerID == "p1")
        guard case .photo(let sent) = wide.kind else { Issue.record("not a photo"); return }
        #expect(UIImage(data: sent)?.size == CGSize(width: 1600, height: 1200))

        let upright = try #require(await PendingAttachment.photo(from: Self.jpeg(4000, 3000, turned: true), pickerID: nil))
        #expect(upright.preview?.size == CGSize(width: 1200, height: 1600))
        let small = try #require(await PendingAttachment.photo(from: Self.jpeg(300, 200), pickerID: nil))
        #expect(small.preview?.size == CGSize(width: 300, height: 200))
        #expect(await PendingAttachment.photo(from: Data("not a photo".utf8), pickerID: nil) == nil)
    }

    /// A long video chosen in Files is refused by its size, before any of it is read.
    @Test func aFileTooBigIsKnownByItsSize() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(FileManager.default.createFile(atPath: file.path, contents: Data(count: 10)))
        #expect(!PendingAttachment.isTooBig(file))
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 4_000_000_000)
        try handle.close()
        var fresh = file
        fresh.removeAllCachedResourceValues()
        #expect(PendingAttachment.isTooBig(fresh))
    }
}
