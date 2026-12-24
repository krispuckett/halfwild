import SwiftUI
import Testing
import UIKit
@testable import Agent

/// The animal at home in a new thread, and the threads panel over it.
@MainActor
@Suite(.serialized)
struct NewThreadTests {
    /// Frames drawn, counted by the screen.
    @MainActor private final class Frames: NSObject {
        private(set) var count = 0
        private var link: CADisplayLink?
        func start() {
            count = 0
            link = CADisplayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }
        func stop() { link?.invalidate(); link = nil }
        @objc private func tick() { count += 1 }
    }

    /// The panel open over a new thread keeps up with the screen. The animal went on being drawn behind it,
    /// each frame held the app for a tenth of a second, and the panel's list wouldn't scroll.
    @Test func thePanelKeepsUpOverANewThread() async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        // Only this test's screen: with the app's own under it, the panel kept up either way.
        for window in scene.windows where window.windowLevel == .normal { window.rootViewController = UIViewController() }
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel(client: StandInClient(), offlineFolder: folder)
        model.open(threadID: "t_new")
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: RootView().environment(model))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        await until { model.showsEmptyThread }
        try #require(model.showsEmptyThread)
        try await Task.sleep(for: .milliseconds(500))
        model.showsThreads = true
        try await Task.sleep(for: .seconds(1))
        let frames = Frames()
        frames.start()
        try await Task.sleep(for: .seconds(2))
        frames.stop()
        // Nine a second when it was held up.
        #expect(frames.count > 50, "\(frames.count) frames in 2 seconds")
    }

    /// Covered only once nothing of the window can be seen, on every width of phone, and not before.
    @Test(arguments: [375, 402, 420, 440])
    func theAnimalStopsOnlyOutOfSight(_ width: CGFloat) {
        let margin = Theme.glassInset - 7
        #expect(!ChatCover.covers(0, of: width) && !ChatCover.covers(width / 2, of: width) && ChatCover.covers(width, of: width))
        #expect(!ChatCover.covers(width - margin - 1, of: width))
        #expect(!ChatCover.covers(0, of: 0))
    }

    /// Stopped for a while, it carries on from where it was.
    @Test func theAnimalCarriesOnFromWhereItWas() {
        let resident = AnimalResident(), start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var seen = 0.0
        for frame in 0...60 { seen = resident.seconds(at: start.addingTimeInterval(Double(frame) / 30)) }
        #expect(abs(seen - 2) < 0.001)
        let back = start.addingTimeInterval(120)
        #expect(resident.seconds(at: back) == seen)
        // Asked twice for one frame, as a frame does, it's the same moment.
        #expect(abs(resident.seconds(at: back.addingTimeInterval(0.1)) - seen - 0.1) < 0.001)
        #expect(abs(resident.seconds(at: back.addingTimeInterval(0.1)) - seen - 0.1) < 0.001)
    }
}
