import SwiftUI
import Testing
import UIKit
@testable import Agent

/// The welcome run as the app runs it, on a server that answers what the test says.
@Suite(.serialized)
@MainActor
struct WelcomeTests {
    /// Answers each try with the next of `answers`, and holds the line open once they run out.
    private final class Server: ConnectClient, @unchecked Sendable {
        var answers: [Result<[ConnectEvent], ConnectFailure>]
        var asked: [PairingLink.Proof] = []

        init(_ answers: [Result<[ConnectEvent], ConnectFailure>] = []) { self.answers = answers }

        func connect(_ link: PairingLink) -> AsyncThrowingStream<ConnectEvent, Error> {
            asked.append(link.proof)
            let answer = answers.isEmpty ? nil : answers.removeFirst()
            return AsyncThrowingStream { continuation in
                switch answer {
                case .success(let events):
                    events.forEach { continuation.yield($0) }
                    continuation.finish()
                case .failure(let failure): continuation.finish(throwing: failure)
                case nil: break
                }
            }
        }

        func health(_ link: PairingLink) async throws -> Health { throw ConnectFailure.unknownCode }
    }

    private let code = "9f2c4be17a0d4c6e8b35d1f07a62c9e4"
    private func link() throws -> PairingLink { try #require(PairingLink("\(Brand.scheme)://pair?host=a.b&code=\(code)")) }

    private func until(_ seconds: Double, _ met: () -> Bool) async -> Bool {
        let end = Date.now.addingTimeInterval(seconds)
        while !met(), Date.now < end { try? await Task.sleep(for: .milliseconds(20)) }
        return met()
    }

    /// Paired at hello, as with a real server: the thread mounts once, with the island already told
    /// what is coming, so the scene has somewhere to go.
    @Test func theIslandIsThereWhenTheSceneGoesUp() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: folder.lastPathComponent))
        defer { defaults.removePersistentDomain(forName: folder.lastPathComponent) }
        let model = AppModel(client: UnpairedBrainClient(), offlineFolder: folder, defaults: defaults)
        let brain = FixtureBrainClient(newlyPaired: ())
        await brain.greet(id: "m_1", words: "Hi Sam.")
        let server = Server([.success([
            .answered, .hello(name: "Halfwild", mac: nil, phone: "p_1", token: "t"), .agent(.init(id: "codex", label: "Codex", state: .checking)),
            .delta(markdown: "Hi Sam.", replace: true), .done(id: "m_1", first: true),
        ])])
        model.startWelcome(at: .connect, client: server)
        let welcome = try #require(model.welcome)
        welcome.adopt = { _, _ in model.connect(brain); return true }

        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: RootView().environment(model))
        window.isHidden = false
        defer { window.isHidden = true }
        welcome.begin(try link())

        try #require(await until(15) { welcome.sung })
        welcome.tapped()
        guard window.safeAreaInsets.top >= IslandGeometry.islandSafeTop, !UIAccessibility.isReduceMotionEnabled else { return }
        try #require(await until(5) { welcome.handoff != nil })
        #expect(welcome.arrival.open.map { $0.minY > 0 && $0.width == ThinkingIsland.width } == true)
        #expect(welcome.arrival.words != nil)
        #expect(await until(3) { model.welcome == nil } && welcome.arrival.landed)
    }

    /// A code read twice keeps its first retry key, or the server takes this phone for another.
    @Test func theSameCodeTwiceIsOnePhone() async throws {
        let server = Server([.failure(.notRunning)])
        let welcome = Welcome(client: server, screen: CGSize(width: 402, height: 874))
        defer { welcome.stop() }
        welcome.begin(try link())
        #expect(await until(5) { welcome.pace.troubled })
        welcome.begin(try link())
        #expect(await until(2) { server.asked.count == 2 })
        // Again while it's on its way: nothing new.
        welcome.begin(try link())
        try await Task.sleep(for: .milliseconds(200))
        #expect(server.asked.count == 2 && server.asked.first == server.asked.last)
    }

    /// Mended while the app was away: the failure that was waiting is tried again, unsaid.
    @Test func backInTheAppItTriesAgain() async throws {
        let server = Server([.failure(.unreachable)])
        let welcome = Welcome(client: server, screen: CGSize(width: 402, height: 874))
        defer { welcome.stop() }
        welcome.begin(try link())
        #expect(await until(1) { welcome.connecting.trouble != nil } && !welcome.pace.troubled)
        welcome.cameBack()
        #expect(await until(1) { server.asked.count == 2 })
        #expect(welcome.connecting.trouble == nil && !welcome.pace.troubled)
    }

    /// The time limit that ran out while the app was away lands just after the return.
    @Test func aFailureOnTheWayBackIsTriedOnce() async throws {
        let server = Server([.failure(.unreachable), .failure(.unreachable)])
        let welcome = Welcome(client: server, screen: CGSize(width: 402, height: 874))
        defer { welcome.stop() }
        welcome.begin(try link())
        welcome.cameBack()
        #expect(await until(1) { welcome.connecting.trouble != nil })
        #expect(server.asked.count > 1)
    }

    /// A flight can be called off, and nothing of it goes on.
    @Test func calledOff() async throws {
        let welcome = Welcome(client: Server(), screen: CGSize(width: 402, height: 874))
        defer { welcome.stop() }
        welcome.begin(try link())
        welcome.startOver()
        try await Task.sleep(for: .milliseconds(100))
        #expect(welcome.step == .code && welcome.runner.sim.cues?.flying == false)
        welcome.begin(try link())
        #expect(welcome.step == .connect)
    }
}
