import Foundation
import UserNotifications

/// Voice notes get their own notification design. The server's push carries the note's
/// upload; this fetches it and attaches the audio for the long-press view to play. Everything else passes through untouched, and
/// a note whose audio doesn't arrive in time goes out as the server sent it.
final class NotificationService: UNNotificationServiceExtension {
    /// Seconds for the download. The system allows about 30 for all of it; the rest is
    /// room to read the audio and draw.
    static let budget: TimeInterval = 8

    private var delivery: Delivery?
    private var work: Task<Void, Never>?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        guard request.content.categoryIdentifier == VoiceNote.category, let note = VoiceNote(request.content.userInfo) else {
            contentHandler(request.content)
            return
        }
        let delivery = Delivery(original: request.content, handler: contentHandler)
        self.delivery = delivery
        work = Task {
            delivery.deliver(await note.files(budget: Self.budget) ?? [])
        }
    }

    /// Out of time: the server's notification as it came.
    override func serviceExtensionTimeWillExpire() {
        work?.cancel()
        delivery?.deliver([])
    }
}

/// The system's handler and the server's content, handed back exactly once. Locked: time running
/// out arrives on another thread than the work finishing.
private final class Delivery: @unchecked Sendable {
    private let lock = NSLock()
    private let original: UNNotificationContent
    private var handler: ((UNNotificationContent) -> Void)?

    init(original: UNNotificationContent, handler: @escaping (UNNotificationContent) -> Void) {
        self.original = original
        self.handler = handler
    }

    /// The files attached (the audio); none, or
    /// none that attach, sends the original.
    func deliver(_ files: [VoiceNote.File]) {
        lock.lock()
        let handler = handler
        self.handler = nil
        lock.unlock()
        guard let handler else { return }
        let attachments = VoiceNote.attachments(files)
        guard !attachments.isEmpty, let content = original.mutableCopy() as? UNMutableNotificationContent else {
            handler(original)
            return
        }
        content.attachments = attachments
        handler(content)
    }
}
