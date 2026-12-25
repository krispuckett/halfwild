import SwiftUI
import UIKit

/// Whether a message's long-press menu is up over the chat. While it is, the chat's glass holds still
/// (`Glass.answering`): interactive glass goes on taking the touches that land on it, whatever lies
/// over it, so a menu's row over the message field did nothing when tapped.
///
/// SwiftUI doesn't say when its menu comes and goes, so this asks the window: a menu is a view over the
/// chat's own. Asked for a moment as each finger lifts, and while a menu is up, until it has gone.
/// Whatever took it away (a row, a tap outside, another thread), the glass answers again.
@MainActor @Observable
final class MenuWatch {
    static let shared = MenuWatch()
    private(set) var isUp = false
    @ObservationIgnored private var watching: Task<Void, Never>?
    /// Looks left before a lift is taken for a plain tap: the menu can come up just behind it.
    @ObservationIgnored private var looks = 0

    /// A finger left the window, lifted or taken over by the menu it raised.
    func lifted(in window: UIWindow?) {
        looks = 5
        guard watching == nil else { return }
        watching = Task { [weak window] in
            while looks > 0 || isUp {
                let covered = Self.covered(window)
                if covered != isUp { isUp = covered }
                looks = covered ? 0 : looks - 1
                try? await Task.sleep(for: .milliseconds(100))
            }
            watching = nil
        }
    }

    /// Something that takes touches lies over the window's own screen.
    static func covered(_ window: UIWindow?) -> Bool {
        guard let screen = window?.rootViewController?.viewIfLoaded,
              let top = window?.subviews.last(where: { !$0.isHidden && $0.alpha > 0.01 && $0.isUserInteractionEnabled })
        else { return false }
        return !screen.isDescendant(of: top)
    }
}

extension Glass {
    /// The chat's interactive glass: it answers a finger, except under a message's menu.
    @MainActor var answering: Glass { interactive(!MenuWatch.shared.isUp) }

    /// Interactive glass with a text field in it, still while you type. Interactive as the keyboard goes
    /// down, it took the whole screen's layout to its end in one frame: the bar was gone under the
    /// keyboard, and the thread jumped.
    @MainActor func answering(typing: Bool) -> Glass { typing ? self : answering }
}

/// Behind the chat: sees each finger lift from its window, and never takes a touch from anything.
struct MenuWatcher: UIViewRepresentable {
    func makeUIView(context: Context) -> Watcher { Watcher() }
    func updateUIView(_ view: Watcher, context: Context) {}

    final class Watcher: UIView {
        private let lift = FingerLift()

        override func willMove(toWindow newWindow: UIWindow?) {
            super.willMove(toWindow: newWindow)
            lift.view?.removeGestureRecognizer(lift)
            newWindow?.addGestureRecognizer(lift)
        }
    }

    final class FingerLift: UIGestureRecognizer {
        init() {
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesEnded = false
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lifted() }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lifted() }
        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

        private func lifted() {
            MenuWatch.shared.lifted(in: view as? UIWindow)
            state = .failed
        }
    }
}
