import Foundation
import notify
import UIKit

/// Hands the memo island your voice while a memo records. It reads the loudness the
/// mic tap already measures (Listener.level, one value a buffer), eight times a second,
/// smooths it (MemoVoice.Envelope), and sends the island a new shape only when the shape
/// changes, never closer together than `gap`. Quiet sends nothing at all, and so does a phone
/// that's locked or dark (PhoneScreen): a memo mostly records in a pocket, where the island
/// was still fed its voice with no one to see it. Each send is awaited before the next listen,
/// so updates never pile up behind a slow one.
@MainActor
final class MemoIslandVoice {
    /// How often it listens.
    static let tick: Duration = .milliseconds(125)
    /// How often it listens while the phone is locked or dark: only to keep the voice current
    /// for when it wakes.
    static let darkTick: Duration = .milliseconds(500)
    /// The closest two sends may be: at most two a second (it was five).
    static let gap = 0.5

    private var task: Task<Void, Never>?
    /// Sends so far, and when this run began: the rate the island actually got.
    private(set) var sent = 0
    private(set) var began = Date.now

    var rate: Double {
        let seconds = Date.now.timeIntervalSince(began)
        return seconds > 0 ? Double(sent) / seconds : 0
    }

    /// Starts listening; `level` is read on each tick, `send` hands the island a shape, and
    /// nothing is sent while `dark` holds (the phone locked or its screen off).
    func start(level: @escaping @MainActor () -> Double, send: @escaping @MainActor ([Int]) async -> Void,
               dark: @escaping @MainActor () -> Bool = { PhoneScreen.isDark }) {
        stop()
        sent = 0
        began = .now
        task = Task { [weak self] in
            var envelope = MemoVoice.Envelope()
            var middle = 1
            var shown = MemoVoice.calm
            var last = Date.distantPast
            var heard = ContinuousClock.now
            var asleep = false
            #if DEBUG
            var logged = Date.now
            #endif
            while !Task.isCancelled {
                try? await Task.sleep(for: asleep ? Self.darkTick : Self.tick)
                guard !Task.isCancelled else { return }
                let now = ContinuousClock.now
                let elapsed = now - heard
                heard = now
                envelope.hear(level(), after: Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
                let next = MemoVoice.middle(envelope.value)
                let bars = MemoVoice.bars(middle: next, before: middle)
                middle = next
                // Locked or dark, the island hears nothing; awake again, the next change goes.
                asleep = dark()
                guard !asleep, bars != shown, Date.now.timeIntervalSince(last) >= Self.gap else { continue }
                shown = bars
                last = .now
                await send(bars)
                self?.sent += 1
                #if DEBUG
                if let self, Date.now.timeIntervalSince(logged) >= 10 {
                    logged = .now
                    print(String(format: "memo island: %d updates in %.0fs, %.1f a second", self.sent,
                                 Date.now.timeIntervalSince(self.began), self.rate))
                }
                #endif
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}

/// Whether the phone is locked or its screen dark. SpringBoard keeps both as the
/// state of a Darwin notification, 1 while it holds (read here, not waited on), and a locked
/// phone with a passcode takes its protected data away too, the public backstop.
@MainActor
enum PhoneScreen {
    private static let locked = token("com.apple.springboard.lockstate")
    private static let blanked = token("com.apple.springboard.hasBlankedScreen")

    static var isDark: Bool {
        !UIApplication.shared.isProtectedDataAvailable || holds(locked) || holds(blanked)
    }

    private static func token(_ name: String) -> Int32? {
        var token: Int32 = 0
        return notify_register_check(name, &token) == NOTIFY_STATUS_OK ? token : nil
    }

    private static func holds(_ token: Int32?) -> Bool {
        guard let token else { return false }
        var state: UInt64 = 0
        return notify_get_state(token, &state) == NOTIFY_STATUS_OK && state != 0
    }
}
