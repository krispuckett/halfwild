import Foundation
import os
import Synchronization
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// Whether the server can be reached, and the offline store's writes. The store itself is in
// Offline.swift.

/// Where the server stands, from the phone. With no signal the composer and the threads panel
/// say so, in `words`, until it's back.
enum Reach: Equatable, Sendable {
    /// Not heard yet: sends go as usual.
    case unknown
    case up
    /// No network at all.
    case offline
    /// A network, but the server isn't answering (its computer asleep, the tunnel down).
    case unreachable
    /// Something answers there without the server's certificate: another program has its port now.
    case elsewhere

    /// Sends go now; otherwise they wait in the outbox.
    var sends: Bool { self == .unknown || self == .up }

    /// Short enough for the message field, which cuts a long one off: a long command waits for `reason`.
    /// `command` is what to type on this Mac.
    func words(command: String = "./halfwild") -> String? {
        switch self {
        case .offline: "Offline"
        case .unreachable: "Can't reach your Mac."
        case .elsewhere: command.count > 19 ? "Something's wrong on your Mac." : "On your Mac, run \(command)."
        case .unknown, .up: nil
        }
    }

    /// Why, where there's room for it: in the thread.
    func reason(command: String = "./halfwild") -> String? {
        switch self {
        case .unreachable: "Your Mac is asleep, or \(Brand.name) isn't running there."
        case .elsewhere: "Something's wrong at your Mac's address. On your Mac, run \(command)."
        case .unknown, .up, .offline: nil
        }
    }

    /// Why something failed, in a sentence, `short` for the message field. iOS's own words for a Mac out of
    /// reach talk of servers and certificates.
    static func why(_ error: Error, short: Bool = false, command: String = "./halfwild") -> String {
        guard let down = down(for: error), down != .offline else { return error.localizedDescription }
        return (short ? down.words(command: command) : down.reason(command: command)) ?? error.localizedDescription
    }

    /// The server answered but won't do what was asked. Reach had no word for it, so a revoked
    /// pairing or the server's own failure looked fine while sends sat unsent.
    enum Refusal: Equatable, Sendable {
        /// The token is gone: the server answers 401, or 404 for the thread list every server has.
        case unpaired
        /// The server itself failing, with its own words (a 5xx that isn't the tunnel's page).
        case failing

        var words: String {
            switch self {
            case .unpaired: BrainError.unknownPhone
            case .failing: "The server hit an error"
            }
        }
    }

    /// What a failed request says about the server refusing. `threadList`: the request was the
    /// thread list, which every server has, so a 404 there is the token (bad tokens answer 404 by
    /// design).
    static func refusal(for error: Error, threadList: Bool = false) -> Refusal? {
        guard let error = error as? BrainError else { return nil }
        switch error {
        case .unauthorized: return .unpaired
        case .notFound: return threadList ? .unpaired : nil
        case .server(let status, _) where status >= 500 && down(for: error) == nil: return .failing
        default: return nil
        }
    }

    /// What a failed request says about reaching the server. Nil when the server answered (a
    /// refusal, a bad token) or the failure says nothing about the way there.
    static func down(for error: Error) -> Reach? {
        if let failure = error as? URLError {
            switch failure.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
                return .offline
            case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut, .networkConnectionLost,
                 .secureConnectionFailed, .cannotLoadFromNetwork:
                return .unreachable
            case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate, .serverCertificateNotYetValid:
                return .elsewhere
            default:
                return nil
            }
        }
        // The tunnel answering for the server with its own error page. The server's own refusals
        // carry its {error} words, so those are the server answering.
        if case BrainError.server(let status, .none) = error, [502, 503, 504].contains(status) || (520...530).contains(status) {
            return .unreachable
        }
        return nil
    }
}

/// The offline store's writes, off the main thread: the thread list, each thread's
/// page and the outbox, photos and all, were encoded and written on it with every change. One
/// serial queue keeps them in order, and of a burst of writes to one file only the last runs.
/// A read waits for what's queued for its file, and the queue is emptied before the app is suspended or
/// quits, so nothing kept is lost: the outbox least of all.
enum OfflineWrites {
    private static let log = Logger(subsystem: Brand.appID, category: "OfflineWrites")

    private static let queue = DispatchQueue(label: "\(Brand.appID).offline", qos: .utility)
    /// The newest write asked for, per file.
    private static let newest = Mutex<[String: Int]>([:])
    /// What's queued and not yet on disk, by file, and by folder (ending in "/") on its way out: a
    /// read waits only for its own. Waiting for all of it, a thread opened behind the outbox's photos.
    private static let unwritten = Mutex<[String: Int]>([:])

    private static func began(_ path: String) { unwritten.withLock { $0[path, default: 0] += 1 } }

    private static func ended(_ path: String) {
        unwritten.withLock { counts in
            let left = counts[path, default: 1] - 1
            counts[path] = left > 0 ? left : nil
        }
    }

    static func write<T: Encodable & Sendable>(_ value: T, to file: URL, in folder: URL) {
        enqueue(file, in: folder, burst: file.path) { value }
    }

    /// As `write`, the copy made on the queue once what was queued before it is on disk, for a copy
    /// that keeps some of what the file holds (the outbox). Of a burst of
    /// these only the last runs, and a plain write between them always does.
    static func write<T: Encodable & Sendable>(to file: URL, in folder: URL, making make: @escaping @Sendable () -> T) {
        enqueue(file, in: folder, burst: file.path + "#made", make)
    }

    private static func enqueue<T: Encodable & Sendable>(_ file: URL, in folder: URL, burst: String,
                                                       _ make: @escaping @Sendable () -> T) {
        _ = exitWatch
        let ticket = newest.withLock { tickets in
            tickets[burst, default: 0] += 1
            return tickets[burst]!
        }
        began(file.path)
        queue.async {
            defer { ended(file.path) }
            // A newer copy of this file is on its way: it's the one to write.
            guard newest.withLock({ $0[burst] }) == ticket else { return }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try JSONEncoder.brain.encode(make()).write(to: file, options: .atomic)
            } catch {
                log.failed("couldn't keep \(file.lastPathComponent)", error)
            }
        }
    }

    /// A change to what the file holds, made on the queue once everything queued before it is on
    /// disk, so nothing waits on the main thread for the whole queue. Unlike a write, every
    /// change runs, in order.
    static func change<T: Codable & Sendable>(_ file: URL, in folder: URL, as type: T.Type,
                                              _ change: @escaping @Sendable (T?) -> T) {
        _ = exitWatch
        began(file.path)
        queue.async {
            defer { ended(file.path) }
            let kept = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder.brain.decode(T.self, from: $0) }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try JSONEncoder.brain.encode(change(kept)).write(to: file, options: .atomic)
            } catch {
                log.failed("couldn't keep \(file.lastPathComponent)", error)
            }
        }
    }

    /// The folder goes after what was queued before, and nothing queued for it is written.
    static func erase(_ folder: URL) {
        let prefix = folder.path + "/"
        newest.withLock { tickets in tickets = tickets.filter { !$0.key.hasPrefix(prefix) } }
        began(prefix)
        queue.async {
            defer { ended(prefix) }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Returns once everything queued is on disk.
    static func settle() { queue.sync {} }

    /// Returns once what's queued for `file` is on disk: at once when nothing is.
    static func settle(_ file: URL) {
        let path = file.path
        let waits = unwritten.withLock { counts in
            counts[path] != nil || counts.keys.contains { $0.hasSuffix("/") && path.hasPrefix($0) }
        }
        if waits { settle() }
    }

    #if os(macOS)
    /// Quitting waits for the queue (on the main thread, which posts it); the Mac app is never
    /// suspended.
    private static let exitWatch: Bool = {
        _ = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            settle()
        }
        return true
    }()
    #else
    /// Going to the background or quitting waits for the queue (on the main thread, which
    /// posts both), so the app is never suspended with a write still waiting.
    private static let exitWatch: Bool = {
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification] {
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in settle() }
        }
        return true
    }()
    #endif
}
