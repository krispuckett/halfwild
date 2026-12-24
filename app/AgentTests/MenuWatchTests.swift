import SwiftUI
import Testing
import UIKit
@testable import Agent

/// The chat's glass lets a menu's rows have their taps, and answers a finger again once the menu goes.
@MainActor
@Suite struct MenuWatchTests {
    private func screen() throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }

    /// Waits up to two seconds for the flag to read as it should.
    private func turns(_ watch: MenuWatch, _ up: Bool) async -> Bool {
        for _ in 0..<40 where watch.isUp != up { try? await Task.sleep(for: .milliseconds(50)) }
        return watch.isUp == up
    }

    @Test func onlyAViewThatTakesTouchesCoversTheScreen() throws {
        let window = try screen()
        #expect(!MenuWatch.covered(nil))
        #expect(!MenuWatch.covered(window))
        let menu = UIView(frame: window.bounds)
        window.addSubview(menu)
        #expect(MenuWatch.covered(window))
        // What the system leaves behind for a menu's lift: there, and out of the way.
        menu.alpha = 0
        #expect(!MenuWatch.covered(window))
        menu.alpha = 1
        menu.isUserInteractionEnabled = false
        #expect(!MenuWatch.covered(window))
    }

    @Test func theGlassAnswersAgainOnceTheMenuGoes() async throws {
        let window = try screen()
        let watch = MenuWatch()
        let menu = UIView(frame: window.bounds)
        window.addSubview(menu)
        watch.lifted(in: window)
        #expect(await turns(watch, true))
        // However long it's up, through the background too.
        try await Task.sleep(for: .milliseconds(700))
        #expect(watch.isUp)
        menu.removeFromSuperview()
        #expect(await turns(watch, false))
        // And for the next menu.
        window.addSubview(menu)
        watch.lifted(in: window)
        #expect(await turns(watch, true))
        menu.removeFromSuperview()
        #expect(await turns(watch, false))
    }

    @Test func aMenuJustBehindTheFingerCounts() async throws {
        let window = try screen()
        let watch = MenuWatch()
        watch.lifted(in: window)
        try await Task.sleep(for: .milliseconds(150))
        #expect(!watch.isUp)
        let menu = UIView(frame: window.bounds)
        window.addSubview(menu)
        #expect(await turns(watch, true))
        menu.removeFromSuperview()
        #expect(await turns(watch, false))
    }

    @Test func aWindowThatGoesAwayLeavesNothingUp() async throws {
        let watch = MenuWatch()
        var window: UIWindow? = try screen()
        window?.addSubview(UIView(frame: window!.bounds))
        watch.lifted(in: window)
        #expect(await turns(watch, true))
        window?.subviews.last?.removeFromSuperview()
        window?.isHidden = true
        window = nil
        #expect(await turns(watch, false))
    }
}
