#if DEBUG
import Foundation
import UserNotifications

/// -demoVoiceNote <path to an .apns file>: a voice note push as the notification service
/// dresses it, posted by the app. simctl push hands a notification straight to SpringBoard
/// and never runs a service extension, so the banner's picture can't be seen from it in the
/// simulator. The service's own steps (VoiceNote.files), then a local notification
/// five seconds on: time to leave the app or lock the phone.
enum VoiceNoteDemo {
    static func post(_ path: String) async {
        guard let data = FileManager.default.contents(atPath: path),
              var payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let aps = payload.removeValue(forKey: "aps") as? [String: Any],
              let note = VoiceNote(payload)
        else {
            print("VoiceNoteDemo: couldn't read a voice note from \(path)")
            return
        }
        payload["Simulator Target Bundle"] = nil
        let alert = aps["alert"] as? [String: Any] ?? [:]
        let content = UNMutableNotificationContent()
        content.title = alert["title"] as? String ?? ""
        content.subtitle = alert["subtitle"] as? String ?? ""
        content.body = alert["body"] as? String ?? ""
        content.categoryIdentifier = aps["category"] as? String ?? ""
        content.threadIdentifier = aps["thread-id"] as? String ?? ""
        content.userInfo = payload
        content.attachments = VoiceNote.attachments(await note.files(budget: 8) ?? [])
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content,
                                            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false))
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            print("VoiceNoteDemo: couldn't post: \(error)")
        }
    }
}
#endif
