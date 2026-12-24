import Foundation
import Synchronization
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Agent

/// What the share sheet reads out of what was shared, and its way to the server.
@MainActor
@Suite(.serialized)
struct ShareTests {
    /// The sheet's model once everything given it has loaded, or hasn't.
    private func loaded(_ providers: [NSItemProvider]) async -> ShareModel {
        let model = ShareModel()
        model.load(providers)
        await until { model.loading == 0 }
        return model
    }

    /// A photo shared from Files arrives as a file: it's the photo that goes. Its address on the phone
    /// went instead, a link nothing else can open.
    @Test func aPhotoFromFilesIsAPhoto() async throws {
        let folder = scratchFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "beans.jpg")
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { $0.fill(CGRect(x: 0, y: 0, width: 40, height: 40)) }
        try #require(picture.jpegData(compressionQuality: 0.8)).write(to: file)
        let provider = try #require(NSItemProvider(contentsOf: file))
        // Files says where the file is, too.
        provider.registerObject(file as NSURL, visibility: .all)
        try #require(provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
        let model = await loaded([provider])
        #expect(model.images.count == 1)
        #expect(model.url == nil && model.lostWords == nil && model.canSend)
    }

    /// A text file, the same: its words go.
    @Test func aTextFileIsItsWords() async throws {
        let folder = scratchFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "beans.txt")
        try Data("Water the beans".utf8).write(to: file)
        let provider = try #require(NSItemProvider(contentsOf: file))
        provider.registerObject(file as NSURL, visibility: .all)
        let model = await loaded([provider])
        #expect(model.text == "Water the beans")
        #expect(model.url == nil && model.lostWords == nil && model.canSend)
    }

    /// A web page stays a link, and so does one shared with its words.
    @Test func aWebLinkIsALink() async throws {
        let page = try #require(URL(string: "https://example.com/beans"))
        let withWords = NSItemProvider(object: page as NSURL)
        withWords.registerObject("Beans" as NSString, visibility: .all)
        for provider in [NSItemProvider(object: page as NSURL), withWords] {
            let model = await loaded([provider])
            #expect(model.url == page)
            #expect(model.text == nil && model.images.isEmpty)
        }
    }
}
