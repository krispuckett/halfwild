import Foundation
import os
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

    /// A text file, the same: its words go, whatever kind of text it is and however it's encoded.
    @Test(arguments: ["beans.txt", "beans.md", "beans.csv", "beans.json", "beans.rtf", "utf16.txt", "latin1.txt"])
    func aTextFileIsItsWords(_ name: String) async throws {
        let folder = scratchFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: name), words = "Water the jalape\u{F1}os"
        let written: Data? = switch name {
        case "beans.rtf": Data(#"{\rtf1\ansi Water the jalape\'f1os}"#.utf8)
        case "utf16.txt": words.data(using: .utf16)
        case "latin1.txt": words.data(using: .isoLatin1)
        default: Data(words.utf8)
        }
        try #require(written).write(to: file)
        let provider = try #require(NSItemProvider(contentsOf: file))
        provider.registerObject(file as NSURL, visibility: .all)
        let model = await loaded([provider])
        #expect(model.text == words)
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

    /// A PDF among photos: the photo goes, and the sheet says the PDF doesn't. The photo went alone, without a word.
    @Test func aPDFAmongPhotosIsSaid() async throws {
        let photo = NSItemProvider(object: UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { $0.fill(CGRect(x: 0, y: 0, width: 40, height: 40)) })
        let pdf = NSItemProvider(item: Data("%PDF-1.7".utf8) as NSData, typeIdentifier: UTType.pdf.identifier)
        let model = await loaded([photo, pdf])
        #expect(model.images.count == 1 && model.canSend)
        #expect(model.missing == "Only photos, links and text go from here")
        #expect(await loaded([photo]).missing == nil)
        // Beside what else isn't going, a line each.
        #expect(await loaded(Array(repeating: photo, count: 5) + [pdf]).missing == "Only 4 photos at a time\nOnly photos, links and text go from here")
        // An app's own file beside a link, as Maps shares a place, is the same thing twice.
        let link = NSItemProvider(object: URL(string: "https://maps.apple.com/place?q=Cafe")! as NSURL)
        #expect(await loaded([link, pdf]).missing == nil)
    }

    /// Leaving the sheet while it sends: iOS is asked for time until the server has it, or it failed, or
    /// Cancel. The time running out ends the asking, never the send.
    @Test(.timeLimit(.minutes(1)), arguments: ["taken", "failed", "out of time", "cancelled"])
    func aShareIsGivenTimeToFinish(_ end: String) async throws {
        let time = AskedTime(), model = ShareModel(), host = "\(UUID().uuidString.lowercased()).test"
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [SlowServer.self]
        let client = LiveBrainClient(base: try #require(URL(string: "https://\(host)/app/v1/")), token: "t",
                                     session: URLSession(configuration: settings))
        model.pairing = { client }
        model.askForTime = { time.begin($0) }
        model.note = "For the weekend"
        let sending = Task { await model.send() }
        await until { SlowServer.asked(host) }
        #expect(SlowServer.body(host)?["timeZone"] as? String == TimeZone.current.identifier)
        #expect(time.isHeld, "nothing keeps it going once you leave")
        switch end {
        case "out of time":
            time.runOut()
            await until { !time.isHeld }
            #expect(!time.isHeld, "iOS ends an extension that holds on past its time")
            #expect(model.state == .sending)
        case "cancelled":
            model.letGo()
            await until { !time.isHeld }
            #expect(!time.isHeld)
        default:
            break
        }
        SlowServer.answer(host, taken: end != "failed")
        #expect(await sending.value == (end != "failed"))
        await until { !time.isHeld }
        #expect(!time.isHeld, "let go once the send is over")
    }
}

/// iOS's time for an extension you've left: held while the block it was given runs.
private final class AskedTime: Sendable {
    private let asked = Mutex<(held: Bool, block: (@Sendable (Bool) -> Void)?)>((false, nil))
    var isHeld: Bool { asked.withLock { $0.held } }

    func begin(_ block: @escaping @Sendable (Bool) -> Void) {
        asked.withLock { $0 = (true, block) }
        Thread.detachNewThread {
            block(false)
            self.asked.withLock { $0.held = false }
        }
    }

    func runOut() { asked.withLock { $0.block }?(true) }
}

/// A server that has been asked and says nothing until the test tells it to.
private final class SlowServer: URLProtocol {
    private static let waiting = OSAllocatedUnfairLock<[String: SlowServer]>(uncheckedState: [:])
    static func asked(_ host: String) -> Bool { waiting.withLockUnchecked { $0[host] != nil } }

    /// What it was sent.
    static func body(_ host: String) -> [String: Any]? {
        guard let stream = waiting.withLockUnchecked({ $0[host] })?.request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        return try? JSONSerialization.jsonObject(with: stream) as? [String: Any]
    }

    static func answer(_ host: String, taken: Bool) {
        guard let one = waiting.withLockUnchecked({ $0.removeValue(forKey: host) }), let url = one.request.url else { return }
        guard taken else {
            one.client?.urlProtocol(one, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let answer = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
        one.client?.urlProtocol(one, didReceive: answer, cacheStoragePolicy: .notAllowed)
        one.client?.urlProtocol(one, didLoad: Data("event: accepted\ndata: {\"id\":\"m_1\"}\n\n".utf8))
        one.client?.urlProtocolDidFinishLoading(one)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let host = request.url?.host() else { return }
        Self.waiting.withLockUnchecked { $0[host] = self }
    }
    override func stopLoading() {}
}
